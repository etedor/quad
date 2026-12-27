"""Streamlink-based stream fetcher using Python library."""

import asyncio
import atexit
import logging
import threading
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from typing import Any
from urllib.parse import urlsplit

import httpx
import structlog
from streamlink.exceptions import NoPluginError, PluginError, StreamlinkError
from streamlink.options import Options
from streamlink.session.session import Streamlink

from quadlink.types import Metadata, Stream, channel_login, channel_url

# plugin directory (ttvlol twitch.py fetched by nix)
PLUGINS_DIR = Path(__file__).parent.parent / "plugins"

logger = structlog.get_logger()

# suppress Streamlink logging, we handle errors ourselves
logging.getLogger("streamlink").setLevel(logging.CRITICAL)


# seconds one request of a lookup may take: the plugin moves to the next proxy only
# when a request fails, and streamlink's default (20 s) would hold every lookup on
# a dead first proxy
REQUEST_TIMEOUT = 3.0
# seconds a proxy's health probe may take, once per refresh
PROBE_TIMEOUT = 2.0


class LookupFailed(Exception):
    """A lookup that ended without telling whether the channel is live."""


# a channel whose last lookup timed out waits this many timeouts on the next
SLOW_TIMEOUT_FACTOR = 3

_VIDEO_CODECS = ("avc1", "avc3", "hvc1", "hev1", "av01", "vp09")


def _has_video(stream: Any) -> bool:
    """Whether the multivariant playlist lists this rendition with video.

    Rendition names do not tell: Twitch calls an audio rendition "audio_only",
    but through a playlist proxy the same rendition is named by bitrate
    ("160k"). A rendition missing from the multivariant counts as video.
    """
    multivariant = getattr(stream, "multivariant", None)
    url = getattr(stream, "url", None)
    for playlist in getattr(multivariant, "playlists", None) or []:
        if playlist.uri != url:
            continue
        info = playlist.stream_info
        codecs = info.codecs or []
        if info.resolution is not None or not codecs:
            return True
        return any(codec.startswith(_VIDEO_CODECS) for codec in codecs)
    return True


def _release_plugin_cache(plugin: Any) -> None:
    """Drop the atexit save hook streamlink adds for a plugin's Cache.

    streamlink's Cache.__init__ calls atexit.register(cache._save), and a new
    plugin (hence a new Cache) is built on every resolve. Each hook pins its
    Cache for the life of the process, so one leaks per resolve without this.
    """
    cache = getattr(plugin, "cache", None)
    save = getattr(cache, "_save", None)
    if save is not None:
        atexit.unregister(save)


class StreamlinkFetcher:
    """Fetches Twitch stream metadata using Streamlink."""

    def __init__(
        self,
        proxy_playlist: list[str] | None = None,
        low_latency: bool = True,
        max_workers: int = 3,
        timeout: float | None = None,
    ):
        """
        Initialize Streamlink fetcher.

        Args:
            proxy_playlist: Twitch playlist proxies, tried in order; None or empty
                looks up from Twitch
            low_latency: Enable low-latency mode
            max_workers: Maximum thread pool workers for blocking Streamlink calls
            timeout: Seconds before a lookup is abandoned as unresolved (None waits forever)
        """
        self.proxy_playlist = list(proxy_playlist or [])
        # proxies whose last probe failed: lookups skip them while others answer
        self.down: frozenset[str] = frozenset()
        self.low_latency = low_latency
        self.timeout = timeout
        # channel URLs whose last lookup outlived the timeout; they get a longer one
        # until a lookup ends within the normal timeout, so a channel that is always
        # slow fails once and then resolves on every refresh
        self._slow: set[str] = set()
        self.executor = ThreadPoolExecutor(max_workers=max_workers)
        self._thread_local = threading.local()

    async def fetch_stream_info(self, url: str) -> Stream | None:
        """
        Fetch stream metadata from Twitch URL.

        Args:
            url: Twitch stream URL (e.g., https://twitch.tv/streamer or just 'streamer')

        Returns:
            Stream object with metadata, or None if the channel is offline

        Raises:
            LookupFailed: The lookup errored or outlived the timeout.
        """
        url = channel_url(url)

        loop = asyncio.get_running_loop()
        lookup = loop.run_in_executor(self.executor, self._fetch_stream_info_sync, url)
        if self.timeout is None:
            return await lookup
        timeout = self.timeout * SLOW_TIMEOUT_FACTOR if url in self._slow else self.timeout
        start = loop.time()
        try:
            return await asyncio.wait_for(lookup, timeout)
        except TimeoutError:
            # the worker thread can't be cancelled; it runs to completion and its
            # result is discarded. the caller stops waiting, so one hung lookup
            # can't stall the whole cycle.
            self._slow.add(url)
            logger.warning("stream lookup timed out", url=url, timeout=timeout)
            raise LookupFailed(f"timed out after {timeout:g}s") from None
        finally:
            # skip cancelled lookups: a shutdown can cancel one early, before it proves fast.
            # a timed-out lookup always measures > timeout (wait_for fires at or after the
            # deadline), so the slow mark it just got is never cleared here
            if not lookup.cancelled() and loop.time() - start <= self.timeout:
                self._slow.discard(url)

    def usable_proxies(self) -> list[str]:
        """The configured proxies that answered their last probe, in order; all if none did."""
        up = [p for p in self.proxy_playlist if p not in self.down]
        return up or list(self.proxy_playlist)

    async def check_proxies(self) -> None:
        """Probe every proxy at once, so lookups skip the ones that do not answer."""
        if not self.proxy_playlist:
            return
        answers = await asyncio.gather(*(_answers(p) for p in self.proxy_playlist))
        down = frozenset(p for p, ok in zip(self.proxy_playlist, answers, strict=True) if not ok)
        for proxy in down - self.down:
            logger.warning("playlist proxy down, lookups skip it", proxy=proxy)
        for proxy in self.down - down:
            logger.info("playlist proxy back", proxy=proxy)
        self.down = down

    def _get_session(self) -> Streamlink:
        """
        Get or create a thread-local Streamlink session.

        Reuses sessions within each worker thread to avoid file descriptor exhaustion.
        """
        if not hasattr(self._thread_local, "session"):
            session = Streamlink()
            session.set_option("http-timeout", REQUEST_TIMEOUT)

            # load ttvlol plugin (overrides built-in Twitch plugin)
            loaded = PLUGINS_DIR.is_dir() and session.plugins.load_path(PLUGINS_DIR)
            # the built-in plugin ignores the proxy options: its lookups would get
            # Twitch's own, ad-serving token. a ttvlol rebased on a newer streamlink
            # fails to import, and streamlink only logs that
            if self.proxy_playlist and not loaded:
                raise LookupFailed(
                    "the streamlink-ttvlol plugin did not load, so no proxy can be used"
                )

            self._thread_local.session = session

        cached: Streamlink = self._thread_local.session
        return cached

    def _fetch_stream_info_sync(self, url: str) -> Stream | None:
        """
        Fetch stream metadata synchronously.

        Args:
            url: Normalized Twitch stream URL

        Returns:
            Stream object with metadata, or None if the channel is offline

        Raises:
            LookupFailed: The lookup errored or gave no usable stream.
        """
        try:
            session = self._get_session()
            plugin_name, plugin_class, resolved_url = session.resolve_url(url)

            # pass options to constructor for ttvlol __init__
            opts = Options()
            opts.set("disable-ads", True)
            opts.set("low-latency", self.low_latency)
            opts.set("supported-codecs", ["h264"])
            if self.proxy_playlist:
                opts.set("proxy-playlist", self.usable_proxies())
                opts.set("proxy-playlist-fallback", False)

            # Any: streamlink's Plugin.streams() carries no annotations, and the
            # loaded class is the ttvlol plugin, typed only as Plugin
            plugin: Any = plugin_class(session, resolved_url, options=opts)
            try:
                streams = plugin.streams()

                if not streams:
                    logger.debug("stream unavailable", url=url)
                    return None

                if "best" not in streams:
                    logger.debug(
                        "no 'best' stream available", url=url, available=list(streams.keys())
                    )
                    raise LookupFailed("no 'best' rendition")

                stream = streams["best"]
                # Twitch lists only an audio rendition while a broadcast starts or
                # restarts, or for one that sends no video; a tile would play it as
                # a frozen or black picture
                has_video = stream is not streams.get("audio_only") and _has_video(stream)
                metadata = self._extract_metadata(plugin, url)

                if not metadata:
                    logger.warning("could not extract metadata", url=url)
                    raise LookupFailed("no stream metadata")

                master_url = stream.url if hasattr(stream, "url") else None

                # the plugin's login comes from the URL it matched; lowercase it
                # so every spelling of a channel gets one key
                login = getattr(plugin, "channel", None)
                return Stream(
                    url=url,
                    metadata=metadata,
                    master_url=master_url,
                    has_video=has_video,
                    channel=(
                        login.lower() if isinstance(login, str) and login else channel_login(url)
                    ),
                )
            finally:
                _release_plugin_cache(plugin)

        except LookupFailed:
            raise
        except NoPluginError:
            logger.debug("no plugin for url", url=url)
            raise LookupFailed("no plugin for this URL") from None
        except PluginError as e:
            error_msg = str(e).lower()
            if any(
                msg in error_msg
                for msg in [
                    "offline",
                    "not streaming",
                    "channel not found",
                    "user not found",
                    "no playable streams found",
                ]
            ):
                logger.debug("stream unavailable", url=url, reason=str(e))
                return None
            logger.warning("streamlink plugin error", url=url, error=str(e))
            raise LookupFailed(str(e)) from e
        except StreamlinkError as e:
            logger.warning("streamlink error", url=url, error=str(e))
            raise LookupFailed(str(e)) from e
        except Exception as e:
            logger.error("unexpected error fetching stream", url=url, error=str(e))
            raise LookupFailed(str(e)) from e

    def _extract_metadata(self, plugin: Any, url: str) -> Metadata | None:
        """
        Extract metadata from Streamlink plugin.

        Args:
            plugin: Streamlink plugin instance
            url: Stream URL (for fallback author extraction)

        Returns:
            Metadata object or None if extraction fails
        """
        try:
            author = None
            category = None
            title = None

            if hasattr(plugin, "get_author"):
                author = plugin.get_author()
            if hasattr(plugin, "get_category"):
                category = plugin.get_category()
            if hasattr(plugin, "get_title"):
                title = plugin.get_title()

            if not author:
                author = getattr(plugin, "author", None) or getattr(plugin, "channel", None)
            if not category:
                category = getattr(plugin, "category", None) or getattr(plugin, "game", None)
            if not title:
                title = getattr(plugin, "title", None)

            # extract author from URL as last resort
            if not author:
                parts = url.rstrip("/").split("/")
                if len(parts) > 0:
                    author = parts[-1]

            if not author:
                return None

            return Metadata(
                author=author or "",
                category=category or "",
                title=title or "",
            )

        except Exception as e:
            logger.warning("error extracting metadata", url=url, error=str(e))
            return None


async def _answers(proxy: str) -> bool:
    """Whether the proxy answers within PROBE_TIMEOUT: any HTTP response from a playlist
    proxy, an open port from an HTTP proxy (httpproxy://host:port)."""
    parts = urlsplit(proxy)
    try:
        if parts.scheme == "httpproxy":
            host, port = parts.hostname or "", parts.port or 80
            _, writer = await asyncio.wait_for(asyncio.open_connection(host, port), PROBE_TIMEOUT)
            writer.close()
            return True
        async with httpx.AsyncClient(timeout=PROBE_TIMEOUT) as client:
            await client.get(proxy)
        return True
    except (OSError, TimeoutError, httpx.HTTPError):
        return False
