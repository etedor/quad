"""Main daemon loop for stream monitoring and quad selection."""

import asyncio
import os
import shutil
import signal
import time
from collections.abc import Callable
from dataclasses import dataclass, replace
from pathlib import Path

import httpx
import structlog
from aiohttp import web

from quadlink import overrides as actions
from quadlink.config.loader import ConfigLoader, ConfigNotFoundError
from quadlink.config.models import Config
from quadlink.dashboard import QuadStreamLogin, Snapshot, snapshot
from quadlink.explore import Directory, GQLDirectory
from quadlink.health import HealthServer
from quadlink.logconfig import apply_config_level
from quadlink.overrides import OverrideError
from quadlink.quad import Hold, Overrides, QuadState, compose, successor
from quadlink.quadstream import QuadStreamClient
from quadlink.relay.segments import SegmentProxy
from quadlink.relay.server import SlotRelay
from quadlink.relay.store import SlotStore
from quadlink.state import DEFAULT_STATE_PATH, StateStore
from quadlink.stream.processor import EXTRA_PRIORITY, StreamProcessor
from quadlink.types import ChannelState, ChannelStatus, PrioritizedStream, channel_login
from quadlink.viewers import GQLStats, ViewerCounts, provider_for
from quadlink.webui import WebUI

logger = structlog.get_logger()

# seconds one segment fetch may take in all; httpx's timeout bounds each read only,
# so a trickling origin could hold the slot's worker, and every tile behind it, for longer
SEGMENT_FETCH_WAIT = 8.0
# refreshes a channel whose source died stays out of the pool: Twitch reports an
# ended stream as live for about a minute, and the next refresh would bring it back
DEAD_QUARANTINE = 2
# seconds a successor's lookup may be old before a promotion looks it up again;
# refreshes renew every lookup well within it, unless they are failing
SUCCESSOR_STALE = 120.0
# seconds an ad break may hold a tile for its channel; Twitch ad pods run 180 s at most
CLAIM_MAX = 240.0


@dataclass
class _Claim:
    """A tile lent to a guest while its channel shows an ad break; never saved.

    Attributes:
        url: The playlist URL the tile played the channel at; its Twitch session,
            and its ad state, carry on there.
        entry: The channel's pool candidate, for its return.
        opened: Monotonic time the break opened.
        guest_in: Seconds from the break to the guest's first part.
    """

    channel: str
    url: str
    entry: PrioritizedStream
    opened: float
    guest: str | None = None
    guest_in: float | None = None
    over_after: float | None = None


class Daemon:
    """Main daemon for Quadlink stream curation.

    Two loops share the event loop. Refresh (every interval) reloads the config,
    looks up every channel and caches the live pool. Recompose (on request)
    composes the quad from that pool, feeds the relay, then logs in to QuadStream
    if needed and pushes. A refresh requests a recompose; so can anything else,
    via request_recompose(). Neither loop waits on quadstream.tv: while it refuses
    the login, the relay keeps following the pool.

    Attributes:
        interval: Seconds between refreshes.
        one_shot: If True, run once and exit instead of looping.
    """

    def __init__(
        self,
        interval: int = 30,
        one_shot: bool = False,
        enable_health_server: bool = False,
        config_path: str | None = None,
        enable_webui: bool = False,
        webui_host: str = "0.0.0.0",
        webui_port: int = 8081,
        webui_allowed_hosts: list[str] | None = None,
        state_path: str | None = None,
    ):
        """Initialize daemon.

        Args:
            interval: Seconds between quad updates.
            one_shot: If True, run once and exit.
            enable_health_server: If True, start health check server on port 8080.
            config_path: Optional explicit path to config file (default: auto-discover).
            enable_webui: If True, start web UI for config editing.
            webui_host: Host address for web UI server.
            webui_port: Port for web UI server.
            webui_allowed_hosts: Host names beyond loopback the web UI answers to.
            state_path: File that keeps pins, benches and slot positions across
                restarts (default: $QL_STATE_FILE, else /var/lib/quadlink/state.json).
        """
        self.interval = interval
        self.one_shot = one_shot
        self.enable_health_server = enable_health_server
        self.enable_webui = enable_webui
        self.webui_host = webui_host
        self.webui_port = webui_port
        self.webui_allowed_hosts = webui_allowed_hosts or []
        self.config_loader = ConfigLoader(explicit_path=config_path)
        self.health_server = HealthServer(max_age=3 * interval) if enable_health_server else None
        self.slot_store = SlotStore()
        self.ffmpeg = shutil.which("ffmpeg")
        if self.ffmpeg is None:
            logger.warning("relay ffmpeg not found, audio passes through")
        # a hung fetch holds the slot's serial fetch queue; segments arrive every 2s
        self._segment_client = httpx.AsyncClient(timeout=5)
        self.segments = SegmentProxy(self._fetch_segment, self.ffmpeg)
        self.slot_relay = SlotRelay(self.slot_store, segments=self.segments)
        self.webui: WebUI | None = None
        self.webui_runner: web.AppRunner | None = None
        self.running = False
        self.processor: StreamProcessor | None = None
        self.state_store = StateStore(
            Path(state_path or os.environ.get("QL_STATE_FILE") or DEFAULT_STATE_PATH)
        )
        # survives config reloads, so a save in the web UI does not reshuffle tiles
        self.overrides, self.quad_state = self.state_store.load()
        # channels per slot of the last quad QuadStream accepted; None until the
        # current login has accepted one
        self._pushed: tuple[str, ...] | None = None
        self.quadstream_client: QuadStreamClient | None = None
        self._config_hash: int | None = None
        # (username, secret) the current QuadStream client logged in with
        self._credentials: tuple[str | None, str | None] | None = None
        # one login attempt per refresh, so web-requested recomposes do not hammer
        # quadstream.tv while it refuses the login
        self._login_due = False
        # the last login attempt failed; the warning is logged once per streak
        self._login_failing = False
        # channel -> its last-cycle candidate (raw priority), for channels on screen
        self._on_screen: dict[str, PrioritizedStream] = {}
        # relay clock at the end of the last refresh; the next refresh keeps an
        # on-screen channel whose lookup failed if its video arrived since
        self._refreshed_at: float | None = None
        # config and live pool of the last completed refresh, which recompose reads
        self._config: Config | None = None
        self._pool: list[PrioritizedStream] = []
        self._recompose_requested = asyncio.Event()
        # every configured channel's outcome in the last refresh
        self.channel_statuses: list[ChannelStatus] = []
        # wall-clock time (epoch seconds) of that refresh; None before the first
        self.statuses_at: float | None = None
        # last display name seen live per channel: an offline channel has no stream to name it
        self.display_names: dict[str, str] = {}
        # called after anything the snapshot shows may have changed
        self._watchers: list[Callable[[], None]] = []
        self._stats_client = httpx.AsyncClient()
        self.viewers = ViewerCounts(GQLStats(self._stats_client))
        self.directory: Directory = GQLDirectory(self._stats_client)
        # channel -> refreshes it stays out of the pool after its source died
        self._quarantine: dict[str, int] = {}
        # slot -> (channel, why, seconds stalled) of a dead source awaiting its successor
        self._dying: dict[int, tuple[str, str, float]] = {}
        # slot -> the channel it is lent out for, during an ad break
        self._claims: dict[int, _Claim] = {}
        # claims whose break ended: to put back, then to time until their first part
        self._returning: dict[int, _Claim] = {}
        self._returned: dict[int, _Claim] = {}
        self.slot_relay.on_dead = self._source_dead
        self.slot_relay.on_swap = self._swap_done
        self.slot_relay.on_ad_over = self._ad_over
        # runs beside the lookups, never awaited by a refresh: the quad does not wait on it
        self._viewers_task: asyncio.Task[None] | None = None

    async def _fetch_segment(self, uri: str) -> bytes:
        """Fetch one relay segment from its origin URI."""
        # streamed: resp.content would keep the body on a Response that sits in a
        # reference cycle until the cyclic GC runs, holding up to ~120 MiB of old segments
        async with (
            asyncio.timeout(SEGMENT_FETCH_WAIT),
            self._segment_client.stream("GET", uri) as resp,
        ):
            resp.raise_for_status()
            return b"".join([chunk async for chunk in resp.aiter_bytes()])

    async def start(self) -> None:
        """Start the daemon and optional health/webui servers."""
        if self.health_server:
            self.health_server.start()
        if self.enable_webui:
            # register /streams routes only when the local relay is served; with no
            # config yet the web UI still starts, so the user can write one
            try:
                mode = (await self.config_loader.load_or_cache()).mode
            except ConfigNotFoundError:
                mode = "both"
            self.webui = WebUI(
                self.config_loader,
                host=self.webui_host,
                port=self.webui_port,
                allowed_hosts=self.webui_allowed_hosts,
                slot_relay=self.slot_relay if mode in ("both", "local") else None,
                dashboard=self,
            )
            self.webui_runner = await self.webui.start()
        self.running = True
        await self._main_loop()

    @staticmethod
    def _dropped_from_pool(
        previous_positions: dict[str, int],
        candidates: list[PrioritizedStream],
    ) -> list[str]:
        """Quad channels no longer in the live candidate pool.

        Offline/unresolved streams drop out silently, so surfacing this makes a
        "channel disappeared" event visible instead of looking like a re-rank.
        """
        live = {c.stream.channel for c in candidates}
        return sorted(c for c in previous_positions if c not in live)

    def _still_playing(self, candidates: list[PrioritizedStream]) -> list[PrioritizedStream]:
        """On-screen channels whose lookup failed but whose video still arrives.

        A failed lookup is weak evidence (it also fails on a transient Twitch or
        proxy error); new segments reaching the relay since the last cycle prove
        the channel is live, so it keeps its slot instead of swapping out and back.
        A channel that resolved but a filter rejected is not kept.
        """
        assert self.processor is not None
        if self._refreshed_at is None:
            return []
        positions = self.quad_state.positions
        kept = []
        for channel in self._dropped_from_pool(positions, candidates):
            previous = self._on_screen.get(channel)
            if previous is None or not self.processor.lookup_failed(channel):
                continue
            slot = positions[channel]
            if self.slot_relay.video_arrived_since(slot, channel, self._refreshed_at):
                logger.info(
                    "kept channel: lookup failed but video still arriving",
                    channel=channel,
                    slot=slot,
                )
                kept.append(previous)
        return kept

    def request_recompose(self) -> None:
        """Compose the quad again from the cached pool, without new lookups.

        Requests made while a recompose runs are served by one more recompose.
        """
        self._recompose_requested.set()

    async def _main_loop(self) -> None:
        """Run the refresh loop, with the recompose loop beside it until it ends."""
        recomposer = None if self.one_shot else asyncio.create_task(self._recompose_loop())
        try:
            await self._refresh_loop()
        finally:
            tasks = [t for t in (recomposer, self._viewers_task) if t is not None]
            for task in tasks:
                task.cancel()
            await asyncio.gather(*tasks, return_exceptions=True)

    async def _refresh_loop(self) -> None:
        while self.running:
            try:
                delay = await (self._cycle() if self.one_shot else self._refresh())
            except asyncio.CancelledError:
                break
            except Exception as e:
                if self.one_shot:
                    raise
                logger.error(
                    "unexpected error in main loop",
                    error=str(e),
                    exc_info=True,
                )
                delay = 30
            if self.one_shot:
                self.running = False
                break
            logger.debug("sleeping", interval=delay)
            await asyncio.sleep(delay)

    async def _recompose_loop(self) -> None:
        # the only caller of _recompose while the daemon runs, so it never overlaps itself
        while True:
            await self._recompose_requested.wait()
            self._recompose_requested.clear()
            try:
                await self._recompose()
            except Exception as e:
                logger.error("unexpected error in recompose", error=str(e), exc_info=True)
            self._notify()

    async def _cycle(self) -> float:
        """Run one refresh and the recompose it requests; return the seconds to wait."""
        delay = await self._refresh()
        if self._recompose_requested.is_set():
            self._recompose_requested.clear()
            await self._recompose()
        return delay

    async def _refresh(self) -> float:
        """Look up every channel and cache the live pool; return the seconds to wait."""
        try:
            config = await self.config_loader.load_or_cache()
        except ConfigNotFoundError as e:
            # one-shot has nothing to wait for; a daemon waits for the web UI or an operator
            if self.one_shot:
                raise
            logger.warning("waiting for a config file", error=str(e))
            return self.interval

        apply_config_level(config.log_level)

        # detect config changes and recreate components
        config_hash = hash(str(config.model_dump(exclude={"credentials"})))
        if self._config_hash != config_hash:
            if self._config_hash is not None:
                logger.info("config changed, reloading")
            self._config_hash = config_hash
            picks = {} if self.processor is None else self.processor.picks
            if self.processor is not None:
                self.processor.close()
            self.processor = StreamProcessor(
                config, lookup_timeout=config.lookup_timeout, directory=self.directory
            )
            # a reload keeps the category picks its entries still have, as it keeps tiles
            self.processor.picks = picks
            self.viewers.provider = provider_for(config, self._stats_client)

        assert self.processor is not None

        serve_local = config.mode in ("both", "local")
        self.slot_relay.proxy_segments = config.relay_segments

        if self.quadstream_client and self._credentials_of(config) != self._credentials:
            logger.info("quadstream credentials changed, logging in again")
            self.quadstream_client = None
        if not self.one_shot:
            self._start_viewer_counts(config)
        looked_up, held = self.overrides.extras, _dropped(self.overrides)
        self.processor.extras, self.processor.held = looked_up, held
        self.processor.on_wall = frozenset(c for c in self.quad_state.channels if c)
        self.processor.holders = frozenset(self.overrides.pins)
        candidates = await self.processor.process_stream_groups()
        # a channel placed while these lookups ran is not among them, or not past its
        # rules: its placement's pooling stands until the next refresh
        late = (self.overrides.extras - looked_up) | (_dropped(self.overrides) - held)
        self.channel_statuses = [
            *(s for s in self.processor.statuses() if s.channel not in late),
            *(s for s in self.channel_statuses if s.channel in late),
        ]
        candidates += [c for c in self._pool if c.stream.channel in late]
        self.statuses_at = time.time()
        self.display_names |= {
            s.channel: s.stream.metadata.author for s in self.channel_statuses if s.stream
        }
        if serve_local:
            candidates += self._still_playing(candidates)
        if self._quarantine:
            candidates = [c for c in candidates if c.stream.channel not in self._quarantine]
            self._quarantine = {c: n - 1 for c, n in self._quarantine.items() if n > 1}
        claimed = self._renew_claims(candidates)
        candidates = [c for c in candidates if c.stream.channel not in claimed]
        self._refreshed_at = self.slot_relay.clock()

        if not candidates:
            logger.info("no stream candidates available")
        else:
            # surface quad channels that fell out of the live pool this
            # cycle (offline/unresolved), which otherwise looks like a re-rank
            dropped = self._dropped_from_pool(self.quad_state.positions, candidates)
            if dropped:
                logger.info(
                    "quad channels dropped from live pool",
                    dropped=dropped,
                    candidates=len(candidates),
                )

        overrides, state = actions.drop_unconfigured(
            self.overrides, self.quad_state, self._known(config) | self.overrides.extras
        )
        # an empty pool usually means every lookup failed (network or proxy down),
        # which must not run out the grace of every hold
        if candidates:
            # a channel off its tile for an ad break is still live: its lock keeps its grace
            present = {c.stream.channel for c in candidates} | claimed
            overrides, state = actions.age(overrides, state, present)
        if overrides != self.overrides or state != self.quad_state:
            ended = sorted(self.overrides.pins.keys() - overrides.pins.keys())
            if ended:
                logger.info("holds ended", channels=ended)
            self.overrides, self.quad_state = overrides, state
            self._save_state()

        self._config = config
        self._pool = candidates
        # set with the config, so the login uses this refresh's credentials
        self._login_due = config.mode in ("both", "remote")
        self.request_recompose()
        self._mark_cycle()
        self._notify()
        return self.interval

    def _source_dead(self, slot: int, channel: str, why: str, stalled: float) -> None:
        """An LL slot's source died: put the best successor on its tile at once.

        why "ad": the channel lends its tile to a guest for its ad break instead.
        """
        if self.quad_state.channels[slot] != channel:
            return
        if why == "ad":
            self._ad_break(slot, channel)
            return
        self._dying[slot] = (channel, why, stalled)
        self._quarantine[channel] = DEAD_QUARANTINE
        self._pool = [c for c in self._pool if c.stream.channel != channel]
        self.request_recompose()

    def _ad_break(self, slot: int, channel: str) -> None:
        if slot in self._claims:
            # the guest's own break: it just leaves, and the tile stays lent
            self._dying[slot] = (channel, "ad", 0.0)
            self._pool = [c for c in self._pool if c.stream.channel != channel]
            self.request_recompose()
            return
        entry = next((c for c in self._pool if c.stream.channel == channel), None)
        playing = self.slot_store.get(slot)
        rest = [c for c in self._pool if c.stream.channel != channel]
        best = None
        if self._config is not None and entry is not None:
            best = successor(rest, self.quad_state, self.overrides, self._config)
        if entry is None or playing is None or best is None:
            # filler covers the break on the tile, as before, with no stall reflexes
            logger.info("slot ad break: no guest", slot=slot, channel=channel)
            return
        self._claims[slot] = _Claim(channel, playing.url, entry, time.monotonic())
        self.slot_relay.watch(channel, playing.url)
        self._dying[slot] = (channel, "ad", 0.0)
        self._pool = rest
        self.request_recompose()

    def _ad_over(self, channel: str) -> None:
        """Ads left a lent-out channel's edge: give it its tile back at once."""
        slot = next((s for s, c in self._claims.items() if c.channel == channel), None)
        if slot is None or slot in self._returning:
            return
        claim = self._claims[slot]
        claim.over_after = time.monotonic() - claim.opened
        self._returning[slot] = claim
        self.request_recompose()

    def _swap_done(self, slot: int, channel: str, seconds: float) -> None:
        """An LL slot cut the first part of the channel a swap put on it."""
        claim = self._claims.get(slot)
        if claim is not None and claim.guest == channel and claim.guest_in is None:
            claim.guest_in = seconds
        back = self._returned.get(slot)
        if back is not None and back.channel == channel:
            del self._returned[slot]
            guest_in = back.guest_in or 0.0
            logger.info(
                "slot ad over, channel back",
                slot=slot,
                channel=channel,
                after=round(back.over_after or 0.0, 1),
                guest=back.guest,
                filler=round(guest_in + seconds, 2),
                guest_in=round(guest_in, 2),
                back_in=round(seconds, 2),
            )

    def _renew_claims(self, candidates: list[PrioritizedStream]) -> set[str]:
        """Keep each claim whose channel is still live and in its break; return them."""
        live = {c.stream.channel: c for c in candidates}
        for slot, claim in list(self._claims.items()):
            if slot in self._returning:
                continue
            if claim.channel not in live:
                self._lapse(slot, "offline")
            elif time.monotonic() - claim.opened > CLAIM_MAX:
                self._lapse(slot, "too long")
            else:
                claim.entry = replace(live[claim.channel], stream=claim.entry.stream)
        return {c.channel for c in self._claims.values()}

    def _lapse(self, slot: int, why: str) -> None:
        """End a tile's ad claim: its guest stays."""
        claim = self._claims.pop(slot, None)
        self._returning.pop(slot, None)
        if claim is None:
            return
        self.slot_relay.unwatch(claim.channel)
        logger.info(
            "slot ad claim lapsed, guest stays",
            slot=slot,
            channel=claim.channel,
            why=why,
            guest=claim.guest,
        )

    def _promotion_holds(
        self,
        dying: dict[int, tuple[str, str, float]],
        pool: list[PrioritizedStream],
        returning: dict[int, _Claim] | None = None,
    ) -> Overrides:
        """The overrides, plus a hold on every other live tile for this composition only.

        A dead source's successor takes its tile alone: nothing else moves until the
        next refresh. A lock on the dead tile stays and is honoured as for any
        absent holder; the successor plays meanwhile. A channel back from its ad
        break holds its tile hard for the step, whatever its own lock.
        """
        returning = returning or {}
        if not dying and not returning:
            return self.overrides
        live = {c.stream.channel for c in pool}
        holds = dict(self.overrides.holds)
        held = {h.holder for h in holds.values()} | self.overrides.replaced
        for slot, channel in enumerate(self.quad_state.channels):
            if (
                slot not in dying
                and slot not in returning
                and slot not in holds
                and channel in live
                and channel not in held
            ):
                holds[slot] = Hold(channel)
        for slot, claim in returning.items():
            elsewhere = {h.holder for s, h in holds.items() if s != slot}
            if claim.channel not in elsewhere and claim.channel not in self.overrides.replaced:
                holds[slot] = Hold(claim.channel)
        return replace(self.overrides, holds=holds)

    async def _fresh_successors(
        self,
        pool: list[PrioritizedStream],
        dying: dict[int, tuple[str, str, float]],
        config: Config,
    ) -> list[PrioritizedStream]:
        """The pool, with the successors looked up again if the last refresh is stale."""
        if self.statuses_at is not None and time.time() - self.statuses_at <= SUCCESSOR_STALE:
            return pool
        assert self.processor is not None
        on_screen = {c for c in self.quad_state.channels if c}
        trial = compose(pool, self.quad_state, self._promotion_holds(dying, pool), config)
        for slot in dying:
            successor = trial.channels[slot]
            if not successor or successor in on_screen:
                continue
            try:
                stream = await self.processor.look_up(successor)
            except Exception as e:
                logger.warning("successor lookup failed", channel=successor, error=str(e))
                stream = None
            if stream is None:
                pool = [c for c in pool if c.stream.channel != successor]
            else:
                pool = [
                    replace(c, stream=stream) if c.stream.channel == successor else c for c in pool
                ]
        return pool

    def _log_guest(self, slot: int, channel: str, state: QuadState) -> None:
        guest = state.channels[slot] or None
        claim = self._claims.get(slot)
        if claim is not None and claim.channel != channel:
            # the guest left for its own break; the next guest takes its place
            claim.guest, claim.guest_in = guest, None
        elif claim is not None:
            claim.guest = guest
        logger.info("slot ad break, guest in", slot=slot, channel=channel, guest=guest)

    def _log_promotion(
        self,
        slot: int,
        channel: str,
        why: str,
        stalled: float,
        state: QuadState,
        pool: list[PrioritizedStream],
        on_screen: set[str],
    ) -> None:
        promoted = state.channels[slot] or None
        # the pool is best first: rank among the channels that were off the wall
        waiting = [c.stream.channel for c in pool if c.stream.channel not in on_screen]
        rank = waiting.index(promoted) + 1 if promoted in waiting else None
        age = None if self.statuses_at is None else round(time.time() - self.statuses_at, 1)
        warm = self.slot_relay.warm_age(promoted) if promoted else None
        logger.info(
            "slot source dead, successor promoted",
            slot=slot,
            channel=channel,
            why=why,
            after=round(stalled, 1),
            promoted=promoted,
            successor_rank=rank,
            lookup_age=age,
            warm_age=None if warm is None else round(warm, 1),
        )

    def _start_viewer_counts(self, config: Config) -> None:
        # FETCH_WAIT ends every fetch well within an interval; a fetch still running
        # then has its result arrive late rather than twice
        if self._viewers_task is not None and not self._viewers_task.done():
            return
        # a source's name may also be some Twitch user's login
        sources = {source.name for source in config.sources}
        channels = sorted((self._known(config) | self.overrides.extras) - sources)
        self._viewers_task = asyncio.create_task(self._viewer_counts(channels))

    async def _viewer_counts(self, channels: list[str]) -> None:
        before = self.viewers.stats
        await self.viewers.refresh(channels)
        if self.viewers.stats != before:
            self._notify()

    async def _recompose(self) -> None:
        """Compose the quad from the cached pool, feed the relay and push when needed.

        The only writer of the slot store and the QuadStream push, and of
        quad_state except for swap, which moves channels ahead of it.
        """
        config, pool = self._config, self._pool
        # an empty pool keeps the quad on screen as it is
        if config is None or not pool:
            return

        peers = {c for c in self.quad_state.channels if c}
        dying, self._dying = self._dying, {}
        returning = {s: c for s, c in self._returning.items() if self._claims.get(s) is c}
        self._returning = {}
        if dying:
            pool = self._pool = await self._fresh_successors(pool, dying, config)
        for claim in returning.values():
            if all(c.stream.channel != claim.channel for c in pool):
                pool = self._pool = [claim.entry, *pool]
        self.quad_state = state = compose(
            pool, self.quad_state, self._promotion_holds(dying, pool, returning), config
        )
        for slot, (channel, why, stalled) in dying.items():
            if why == "ad":
                self._log_guest(slot, channel, state)
            else:
                self._log_promotion(slot, channel, why, stalled, state, pool, peers)
        for slot, claim in returning.items():
            del self._claims[slot]
            if state.channels[slot] == claim.channel:
                self._returned[slot] = claim
        overrides = actions.lose(self.overrides, state, {c.stream.channel for c in pool}, peers)
        if overrides != self.overrides:
            lost = sorted(self.overrides.pins.keys() - overrides.pins.keys())
            logger.info("soft holds lost", channels=lost)
            self._set_overrides(overrides)
            # a fixed source off its hold is due on its own slot now, not at the next refresh
            if any((source := config.source(c)) and source.slot is not None for c in lost):
                self.request_recompose()
        self._save_state()
        quad = state.quad
        self._on_screen = {}
        for c in pool:
            if c.stream.channel in state.positions:
                self._on_screen.setdefault(c.stream.channel, c)

        if config.mode in ("both", "local"):
            # a channel that was warm keeps the URL, and the Twitch session, it was polled at
            urls = [
                self.slot_relay.warm_url(channel) or url if channel else url
                for url, channel in zip(quad.to_list(), state.channels, strict=True)
            ]
            self.slot_store.update(urls, list(state.channels))
            for slot in dying:
                self.slot_relay.low_latency.wake(slot)
            for slot, claim in returning.items():
                self.slot_relay.unwatch(claim.channel)
                if slot in self._returned:
                    self.slot_relay.low_latency.mark_swap(slot, claim.guest or "")
                    self.slot_relay.low_latency.wake(slot)
            best = successor(pool, state, self.overrides, config)
            self.slot_relay.warm(
                best.stream.channel if best else None,
                (best.stream.master_url or best.stream.url) if best else None,
            )

        if config.mode not in ("both", "remote"):
            return
        client = self.quadstream_client or await self._login(config)
        # push until QuadStream holds this lineup; compared by channel, since every
        # refresh re-mints the playlist URLs. A failed push is sent again by the next
        # recompose, at the latest after the next refresh.
        if client and state.channels != self._pushed:
            if not await client.update_quad(quad):
                # one-shot has no later refresh to retry the push; it exits 1
                if self.one_shot:
                    raise RuntimeError("QuadStream did not accept the quad update")
                logger.error("quadstream update failed")
                return
            # a refresh that logged in again during the push reset _pushed for the
            # new account, which has not seen this quad
            if client is self.quadstream_client:
                self._pushed = state.channels
            if config.webhook.enabled and config.webhook.url:
                await client.send_webhook(config.webhook.url, quad)

    async def place(self, channel: str, slot: int) -> None:
        """Make channel hold the tile; what it showed is put off it (see overrides.place).

        A channel outside the config must be live with video; it is looked up
        until its hold ends. Every operator action raises OverrideError for
        invalid input, and otherwise saves the overrides and requests one recompose.
        """
        channel = channel.strip().lower()
        configured = self._configured()
        if channel not in configured and channel not in self.overrides.extras:
            await self._look_up_outside(channel)
        elif channel in configured:
            # a drop overrides the channel's rules, which may have kept it out of the pool
            self._pool_past_rules(channel)
        # reversed: the pool is best first, and a channel's first entry is the one that counts
        priorities = {c.stream.channel: c.priority for c in reversed(self._pool)}
        result = actions.place(
            self.overrides, self.quad_state, channel, slot, configured, priorities
        )
        # the operator's choice for a lent tile outranks its channel's return
        self._lapse(slot, "operator")
        self._apply(*result)

    async def swap(self, a: int, b: int) -> None:
        """Move a's channel onto b and b's onto a; each holds its new tile softly."""
        # with nothing to recompose from, the moved quad_state would never reach the relay
        if self._config is None or not self._pool:
            raise OverrideError("no live channels yet: wait for a refresh that finds one")
        result = actions.swap(self.overrides, self.quad_state, a, b)
        self._lapse(a, "operator")
        self._lapse(b, "operator")
        self._apply(*result)

    async def unpin(self, slot: int) -> None:
        """End the tile's hold; the channel it replaced gets the tile back."""
        result = actions.unpin(self.overrides, self.quad_state, slot)
        self._lapse(slot, "operator")
        self._apply(*result)

    async def unpin_all(self) -> None:
        """End every hold."""
        result = actions.unpin_all(self.overrides, self.quad_state)
        for slot in list(self._claims):
            self._lapse(slot, "operator")
        self._apply(*result)

    async def lock(self, slot: int, soft: bool) -> None:
        """Make the tile's hold soft or hard; a tile with no hold gets one for its channel."""
        result = actions.lock(self.overrides, self.quad_state, slot, soft)
        self._lapse(slot, "operator")
        self._apply(*result)

    def _pool_past_rules(self, channel: str) -> None:
        """Pool a rejected channel now: the next refresh would come too late for the drop.

        Its last lookup stands in for one until the refresh, when the processor passes
        it for as long as it is held.
        """
        row = next((s for s in self.channel_statuses if s.channel == channel), None)
        if row is None or row.state is not ChannelState.REJECTED or row.stream is None:
            return
        if not row.stream.has_video:
            return
        priority = max(row.priorities, default=EXTRA_PRIORITY)
        self._pool = sorted(
            [*self._pool, PrioritizedStream(row.stream, priority, 0.0)],
            key=lambda c: (c.priority, c.tiebreaker),
            reverse=True,
        )
        live = ChannelStatus(
            channel, ChannelState.LIVE, row.priorities, stream=row.stream, priority=priority
        )
        self.channel_statuses = [live if s is row else s for s in self.channel_statuses]

    async def _look_up_outside(self, channel: str) -> None:
        """Check a channel outside the config is live with video, and pool it at once."""
        # a bad name fails before the lookup, which takes seconds
        if not actions.is_login(channel):
            raise OverrideError(f"{channel!r} is not a Twitch channel name")
        assert self.processor is not None
        try:
            stream = await self.processor.look_up(channel)
        except Exception as e:
            raise OverrideError(f"the Twitch lookup of {channel} failed: {e}") from e
        if stream is None:
            raise OverrideError(f"{channel} is not live or does not exist")
        if not stream.has_video:
            raise OverrideError(f"{channel} is live without video")
        # pooled now instead of after the next refresh's lookups
        self._pool = [*self._pool, PrioritizedStream(stream, EXTRA_PRIORITY, 0.0)]
        self.channel_statuses = [
            *self.channel_statuses,
            ChannelStatus(channel, ChannelState.LIVE, [], stream=stream, priority=EXTRA_PRIORITY),
        ]

    def snapshot(self) -> Snapshot:
        """The quad and every configured channel's dashboard state."""
        return snapshot(
            self.channel_statuses,
            self.quad_state,
            self.overrides,
            self.statuses_at,
            self._quadstream_login(),
            self.viewers.stats,
            self.display_names,
        )

    def watch(self, callback: Callable[[], None]) -> None:
        """Call callback (on the event loop) whenever the snapshot may have changed."""
        self._watchers.append(callback)

    def _notify(self) -> None:
        for callback in self._watchers:
            callback()

    def _quadstream_login(self) -> QuadStreamLogin:
        if self._config is None or self._config.mode not in ("both", "remote"):
            return QuadStreamLogin.OFF
        if self.quadstream_client is not None:
            return QuadStreamLogin.LOGGED_IN
        if self._login_failing:
            return QuadStreamLogin.FAILED
        return QuadStreamLogin.PENDING

    def _configured(self) -> set[str]:
        if self._config is None or self.processor is None:
            raise OverrideError("no config is loaded yet: wait for the first refresh")
        return self._known(self._config)

    def _known(self, config: Config) -> set[str]:
        """Channels the config names, and its categories' current picks."""
        picked = self.processor.picked if self.processor is not None else set()
        return configured_channels(config) | picked

    def _apply(self, overrides: Overrides, state: QuadState | None = None) -> None:
        # swap moves channels between slots ahead of the recompose that seats them
        if state is not None:
            self.quad_state = state
        self._set_overrides(overrides)
        self._save_state()
        self.request_recompose()
        self._notify()

    def _set_overrides(self, overrides: Overrides) -> None:
        """Take overrides; outside channels that no longer hold a tile leave the pool."""
        if gone := self.overrides.extras - overrides.extras:
            self._pool = [c for c in self._pool if c.stream.channel not in gone]
            self.channel_statuses = [s for s in self.channel_statuses if s.channel not in gone]
        self.overrides = overrides
        if self.processor is not None:
            self.processor.extras = overrides.extras
            self.processor.held = _dropped(overrides)

    def _save_state(self) -> None:
        self.state_store.save(self.overrides, self.quad_state)

    @staticmethod
    def _credentials_of(config: Config) -> tuple[str | None, str | None] | None:
        if config.credentials is None:
            return None
        return config.credentials.username, config.credentials.secret

    async def _login(self, config: Config) -> QuadStreamClient | None:
        """Log in to QuadStream, at most once per refresh; return the client or None."""
        if not self._login_due:
            return None
        self._login_due = False
        credentials = self._credentials_of(config)
        assert credentials is not None
        username, secret = credentials
        assert username is not None
        assert secret is not None
        client = QuadStreamClient(username=username, secret=secret)
        if not await client.login():
            # one-shot has no later refresh to try again; it exits 1 after the local work
            if self.one_shot:
                raise RuntimeError("QuadStream did not accept the login")
            if not self._login_failing:
                logger.warning(
                    "quadstream login failed, retrying after each refresh",
                    reason=client.login_error,
                )
                self._login_failing = True
            return None
        if self._login_failing:
            logger.info("quadstream login recovered")
            self._login_failing = False
        self.quadstream_client = client
        self._credentials = credentials
        # a new login may be another account, which has not seen any quad
        self._pushed = None
        return client

    def _mark_cycle(self) -> None:
        if self.health_server:
            self.health_server.mark_cycle()


def configured_channels(config: Config) -> set[str]:
    """Channel key of every configured URL."""
    return {
        channel_login(url)
        for groups in config.priorities.values()
        for group in groups
        for url in group.urls
    }


def _dropped(overrides: Overrides) -> frozenset[str]:
    """Holders of hard holds: the operator dropped them, so they skip their rules."""
    return frozenset(h.holder for h in overrides.holds.values() if not h.soft)


async def run_daemon(
    one_shot: bool = False,
    interval: int = 30,
    enable_health_server: bool = False,
    config_path: str | None = None,
    enable_webui: bool = False,
    webui_host: str = "0.0.0.0",
    webui_port: int = 8081,
    webui_allowed_hosts: list[str] | None = None,
    state_path: str | None = None,
) -> None:
    """Entry point for running the daemon.

    Sets up signal handlers for graceful shutdown and runs the main loop.

    Args:
        one_shot: If True, run once and exit.
        interval: Seconds between quad updates.
        enable_health_server: If True, start health check server on port 8080.
        config_path: Optional explicit path to config file (default: auto-discover).
        enable_webui: If True, start web UI for config editing.
        webui_host: Host address for web UI server.
        webui_port: Port for web UI server.
        webui_allowed_hosts: Host names beyond loopback the web UI answers to.
        state_path: File that keeps pins, benches and slot positions (see Daemon).
    """
    daemon = Daemon(
        interval=interval,
        one_shot=one_shot,
        enable_health_server=enable_health_server,
        config_path=config_path,
        enable_webui=enable_webui,
        webui_host=webui_host,
        webui_port=webui_port,
        webui_allowed_hosts=webui_allowed_hosts,
        state_path=state_path,
    )
    task = asyncio.create_task(daemon.start())

    def handle_shutdown(sig: signal.Signals) -> None:
        logger.info("shutting down", signal=sig.name)
        daemon.running = False
        if daemon.health_server:
            daemon.health_server.stop()
        task.cancel()

    def make_handler(sig: signal.Signals) -> Callable[[], None]:
        return lambda: handle_shutdown(sig)

    loop = asyncio.get_event_loop()
    for sig in (signal.SIGINT, signal.SIGTERM):
        loop.add_signal_handler(sig, make_handler(sig))

    try:
        await task
    except asyncio.CancelledError:
        pass
    finally:
        if daemon.health_server:
            daemon.health_server.stop()
        if daemon.webui_runner:
            await daemon.webui_runner.cleanup()
        if daemon.processor:
            daemon.processor.close()
        await daemon.slot_relay.aclose()
        await daemon._segment_client.aclose()
        await daemon._stats_client.aclose()
