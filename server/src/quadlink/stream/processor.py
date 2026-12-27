"""Stream processing with filtering and prioritization."""

import asyncio
import random
from dataclasses import dataclass

import structlog

from quadlink.config.models import Config, StreamGroup
from quadlink.explore import Directory, DirectoryError, Sort
from quadlink.explore import Stream as Listed
from quadlink.stream.fetcher import LookupFailed, StreamlinkFetcher
from quadlink.stream.filters import StreamFilter
from quadlink.stream.source import SourceChecker
from quadlink.types import (
    ChannelState,
    ChannelStatus,
    Metadata,
    PrioritizedStream,
    Stream,
    channel_login,
)

logger = structlog.get_logger()


# priority of a channel added beside the config; it reaches the quad only pinned,
# so its priority never competes
EXTRA_PRIORITY = 0
# a category pick stays while it ranks this high in its category by viewers
STICKY_RANK = 3


@dataclass(frozen=True)
class CategoryEntry:
    """A config group's categories, which pick streamers at the group's priority.

    Attributes:
        key: Identifies the entry across refreshes and config reloads.
    """

    key: tuple[object, ...]
    priority: int
    categories: tuple[str, ...]
    rulesets: list[str]
    pick: int
    min_viewers: int | None

    @classmethod
    def of(cls, priority: int, index: int, group: StreamGroup) -> "CategoryEntry":
        categories = tuple(group.categories)
        return cls(
            key=(priority, index, categories),
            priority=priority,
            categories=categories,
            rulesets=group.rulesets,
            pick=group.pick,
            min_viewers=group.min_viewers,
        )


class StreamProcessor:
    """Processes stream groups with filtering, deduplication, and prioritization."""

    def __init__(
        self,
        config: Config,
        max_concurrent: int = 4,
        lookup_timeout: float | None = None,
        directory: Directory | None = None,
    ):
        """
        Initialize stream processor.

        Args:
            config: Application configuration
            max_concurrent: Maximum concurrent stream fetches
            lookup_timeout: Seconds before one stream lookup is abandoned (None waits forever)
            directory: Twitch's category listings; without one, category groups pick nothing
        """
        self.config = config
        self.lookup_timeout = lookup_timeout
        self.directory = directory
        self.fetcher = StreamlinkFetcher(
            proxy_playlist=config.proxy_playlist,
            low_latency=config.low_latency,
            # a timed-out lookup keeps its thread until streamlink gives up; spare
            # threads stop the next lookups from timing out while they queue for one
            max_workers=2 * max_concurrent,
            timeout=lookup_timeout,
        )
        self.filter = StreamFilter(config)
        self.sources = SourceChecker()
        self.semaphore = asyncio.Semaphore(max_concurrent)
        # channel key -> this run's one lookup, shared by every configured entry of
        # the channel (one channel may sit in several groups with different rulesets)
        self._lookups: dict[str, asyncio.Future[Stream | None]] = {}
        # channel keys accepted this run; entries are evaluated in priority order,
        # so the highest-priority entry that passes its filters wins
        self._seen: set[str] = set()
        # channel key -> rejection reason of its highest-priority entry
        self._rejections: dict[str, str] = {}
        # channels whose lookup returned nothing this run; filter rejections are
        # absent, since those channels are known live and deliberately excluded
        self._unresolved: set[str] = set()
        # channel key -> this run's resolved stream
        self._streams: dict[str, Stream] = {}
        # channel key -> why this run's lookup failed
        self._failures: dict[str, str] = {}
        # channel key -> priority of the entry that put it in the live pool
        self._accepted: dict[str, int] = {}
        # channels added beside the config, looked up with no filters
        self.extras: frozenset[str] = frozenset()
        # configured channels the operator dropped on a tile: they pass their rules
        self.held: frozenset[str] = frozenset()
        # channels on screen, and channels holding a tile: a category picks neither
        self.on_wall: frozenset[str] = frozenset()
        self.holders: frozenset[str] = frozenset()
        # category entry key -> its picks, kept across refreshes for stickiness
        self.picks: dict[tuple[object, ...], list[str]] = {}
        # channel -> priority of the category entry that picked it this run
        self._picked: dict[str, int] = {}

    def close(self) -> None:
        """Release the lookup threads; a lookup still running finishes on its own."""
        self.fetcher.executor.shutdown(wait=False, cancel_futures=True)

    def lookup_failed(self, url: str) -> bool:
        """Whether the last run's lookup for this channel returned no stream.

        Covers offline, timed-out and errored lookups alike. False for a channel
        that resolved but a filter rejected.
        """
        return channel_login(url) in self._unresolved

    def statuses(self) -> list[ChannelStatus]:
        """Every configured channel's outcome in the last run, one row per channel.

        Rows follow config order, highest priority first.
        """
        priorities: dict[str, list[int]] = {}
        for priority in sorted(self.config.priorities, reverse=True):
            for group in self.config.priorities[priority]:
                for url in group.urls:
                    priorities.setdefault(channel_login(url), []).append(priority)

        for channel, priority in self._picked.items():
            priorities.setdefault(channel, [priority])
        for channel in sorted(self.extras):
            priorities.setdefault(channel, [])

        rows = []
        for channel, entries in priorities.items():
            stream = self._streams.get(channel)
            # accepted first: one entry may hit a filter error while another passes
            if stream is not None and channel in self._accepted:
                row = ChannelStatus(
                    channel,
                    ChannelState.LIVE,
                    entries,
                    stream=stream,
                    priority=self._accepted[channel],
                )
            elif channel in self._failures:
                row = ChannelStatus(
                    channel,
                    ChannelState.LOOKUP_FAILED,
                    entries,
                    reason=self._failures[channel],
                )
            elif stream is None:
                row = ChannelStatus(channel, ChannelState.OFFLINE, entries)
            elif not stream.has_video:
                row = ChannelStatus(channel, ChannelState.NO_VIDEO, entries, stream=stream)
            else:
                row = ChannelStatus(
                    channel,
                    ChannelState.REJECTED,
                    entries,
                    stream=stream,
                    reason=self._rejections.get(channel),
                )
            rows.append(row)
        return rows

    async def process_stream_groups(self) -> list[PrioritizedStream]:
        """Look up every configured channel and return the live candidates.

        Lookups for all priority levels run at once, bounded by the semaphore and
        started highest priority first. Entries are evaluated only after every
        lookup ends, in priority then config order, so which entry of a channel
        wins never depends on which lookup finished first.

        Returns:
            List of PrioritizedStream objects, sorted by priority (descending)
        """
        await self.fetcher.check_proxies()
        self._lookups.clear()
        self._seen.clear()
        self._rejections.clear()
        self._unresolved.clear()
        self._streams.clear()
        self._failures.clear()
        self._accepted.clear()
        self._picked.clear()

        entries = [
            (priority, url, group.rulesets)
            for priority in sorted(self.config.priorities, reverse=True)
            for group in self.config.priorities[priority]
            for url in group.urls
        ]
        configured = {channel_login(url) for _, url, _ in entries}
        for _, url, _ in entries:
            self._start_lookup(url)
        entries += await self._pick_from_categories(configured)
        entries += [
            (EXTRA_PRIORITY, f"https://twitch.tv/{channel}", [])
            for channel in sorted(self.extras - configured)
        ]
        # evaluated last, so a channel that passes a configured entry keeps that one
        entries += [
            (
                max(p for p, url, _ in entries if channel_login(url) == channel),
                f"https://twitch.tv/{channel}",
                [],
            )
            for channel in sorted(self.held & configured)
        ]
        for _, url, _ in entries:
            self._start_lookup(url)
        await asyncio.gather(*self._lookups.values(), return_exceptions=True)

        all_streams = []
        for priority, url, rulesets in entries:
            # the lookup is done, so this does not wait
            stream = await self._process_single_stream(url, priority, rulesets)
            if stream is not None:
                all_streams.append(stream)

        all_streams.sort(key=lambda s: (s.priority, s.tiebreaker), reverse=True)

        logger.debug(
            "stream processing complete",
            total_candidates=len(all_streams),
            priorities=len(self.config.priorities),
        )

        return all_streams

    async def _process_single_stream(
        self,
        url: str,
        priority: int,
        rulesets: list[str],
    ) -> PrioritizedStream | None:
        """
        Process a single stream URL.

        Args:
            url: Stream URL or username
            priority: Priority level
            rulesets: Rulesets to apply

        Returns:
            PrioritizedStream if successful and passes filters, None otherwise
        """
        channel = channel_login(url)
        try:
            stream = await self._lookup(url)
        except Exception as e:
            if not isinstance(e, LookupFailed):
                logger.error("error looking up stream", url=url, error=str(e))
            self._unresolved.add(channel)
            self._failures[channel] = str(e)
            return None

        try:
            if not stream:
                self._unresolved.add(channel)
                return None
            self._streams[channel] = stream

            # kept out of _unresolved: a failed lookup keeps a channel whose
            # segments still arrive, and audio-only segments do arrive
            if not stream.has_video:
                logger.debug("stream rejected", author=stream.metadata.author, reason="no video")
                self._rejections.setdefault(channel, "no video")
                return None

            passed, reason, ruleset = self.filter.apply_filters(stream, rulesets)
            if not passed:
                logger.debug(
                    "stream rejected",
                    author=stream.metadata.author,
                    reason=reason,
                    ruleset=ruleset,
                )
                self._rejections.setdefault(channel, reason)
                return None

            if stream.channel in self._seen:
                logger.debug("duplicate stream (already seen)", channel=stream.channel)
                self._rejections.setdefault(channel, "duplicate of another configured channel")
                return None

            self._seen.add(stream.channel)
            self._accepted[channel] = priority

            prioritized = PrioritizedStream(
                stream=stream,
                priority=priority,
                tiebreaker=random.random(),
            )

            logger.debug(
                "stream accepted",
                author=stream.metadata.author,
                category=stream.metadata.category,
                priority=priority,
            )

            return prioritized

        except Exception as e:
            logger.error(
                "error processing stream",
                url=url,
                error=str(e),
            )
            self._unresolved.add(channel)
            self._failures.setdefault(channel, str(e))
            return None

    @property
    def picked(self) -> set[str]:
        """Every channel a category entry holds as its pick."""
        return {c for picks in self.picks.values() for c in picks}

    def category_entries(self) -> list[CategoryEntry]:
        """The config's category groups, highest priority first, then in config order."""
        return [
            CategoryEntry.of(priority, index, group)
            for priority in sorted(self.config.priorities, reverse=True)
            for index, group in enumerate(self.config.priorities[priority])
            if group.categories
        ]

    async def _pick_from_categories(self, configured: set[str]) -> list[tuple[int, str, list[str]]]:
        """Choose each category entry's picks and return them as lookup entries.

        Every entry first keeps its sticky picks, so a higher entry never takes a
        lower one's current pick; then each fills its places, highest priority first.
        """
        category_entries = self.category_entries()
        names = sorted({c for e in category_entries for c in e.categories})
        found = await asyncio.gather(*(self._listing(name) for name in names))
        listings = dict(zip(names, found, strict=True))

        taken: set[str] = set()
        chosen: dict[tuple[object, ...], list[str]] = {}
        for entry in category_entries:
            failed = any(listings[c] is None for c in entry.categories)
            kept = [
                channel
                for channel in self.picks.get(entry.key, [])
                # the operator's drop outranks the category's rules, as for any channel;
                # a failed listing cannot tell, so the previous pick stands
                if channel in self.held or failed or self._sticks(channel, entry, listings)
            ]
            kept = [c for c in kept if c not in taken and c not in configured][: entry.pick]
            taken.update(kept)
            chosen[entry.key] = kept
        for entry in category_entries:
            if any(listings[c] is None for c in entry.categories):
                continue
            picks = chosen[entry.key]
            ranked = sorted(
                (s for c in entry.categories for s in listings[c] or []),
                key=lambda s: s.viewers,
                reverse=True,
            )
            busy = taken | configured | self.on_wall | self.holders
            for listed in ranked:
                if len(picks) >= entry.pick:
                    break
                if listed.login not in busy and self._passes(listed, entry):
                    picks.append(listed.login)
                    taken.add(listed.login)
                    busy.add(listed.login)

        self.picks = chosen
        lookups = []
        for entry in category_entries:
            for channel in chosen[entry.key]:
                self._picked.setdefault(channel, entry.priority)
                url = f"https://twitch.tv/{channel}"
                self._start_lookup(url)
                lookups.append(
                    (entry.priority, url, [] if channel in self.held else entry.rulesets)
                )
        return lookups

    async def _listing(self, name: str) -> list[Listed] | None:
        """A category's live streams, most viewers first; None when Twitch did not answer.

        A category Twitch does not know lists nothing.
        """
        if self.directory is None:
            return []
        try:
            async with asyncio.timeout(self.lookup_timeout):
                found = await self.directory.search(name)
                category = next((c for c in found if c.name.lower() == name.lower()), None)
                listing = None
                if category is not None:
                    listing = await self.directory.streams(category.id, Sort.VIEWERS)
        except (DirectoryError, TimeoutError) as e:
            logger.warning(
                "category lookup failed, its picks stay", category=name, error=str(e) or "timeout"
            )
            return None
        if listing is None:
            logger.warning("category not found on Twitch", category=name)
            return []
        return listing.streams

    def _sticks(
        self, channel: str, entry: CategoryEntry, listings: dict[str, list[Listed] | None]
    ) -> bool:
        """The pick is live in one of the entry's categories, near its top, and passes."""
        for category in entry.categories:
            ranked = listings[category] or []
            for rank, listed in enumerate(ranked):
                if listed.login == channel:
                    return rank < STICKY_RANK and self._passes(listed, entry)
        return False

    def _passes(self, listed: Listed, entry: CategoryEntry) -> bool:
        if entry.min_viewers is not None and listed.viewers < entry.min_viewers:
            return False
        stream = Stream(
            url=f"https://twitch.tv/{listed.login}",
            metadata=Metadata(listed.display_name, listed.category, listed.title),
        )
        return self.filter.apply_filters(stream, entry.rulesets)[0]

    async def look_up(self, channel: str) -> Stream | None:
        """One lookup of a channel outside any run."""
        return await self._fetch(f"https://twitch.tv/{channel}")

    def _start_lookup(self, url: str) -> asyncio.Future[Stream | None]:
        """Start this run's one lookup of the channel, unless an entry already did."""
        channel = channel_login(url)
        lookup = self._lookups.get(channel)
        if lookup is None:
            lookup = self._lookups[channel] = asyncio.ensure_future(self._fetch(url))
        return lookup

    async def _lookup(self, url: str) -> Stream | None:
        return await asyncio.shield(self._start_lookup(url))

    async def _fetch(self, url: str) -> Stream | None:
        source = self.config.source(channel_login(url))
        if source is not None:
            return await self.sources.check(source)
        async with self.semaphore:
            return await self.fetcher.fetch_stream_info(url)
