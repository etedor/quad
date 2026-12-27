"""Tests for category groups: picks by viewers, filters, duplicates and stickiness."""

from datetime import UTC, datetime
from typing import Any
from unittest.mock import AsyncMock, MagicMock

import structlog.testing

from quadlink.config.models import Config, Filters, Ruleset
from quadlink.explore import Category, DirectoryError, Listing, Sort
from quadlink.explore import Stream as Listed
from quadlink.quad import Overrides, QuadState, compose
from quadlink.stream.processor import StreamProcessor
from quadlink.types import ChannelState, Metadata, PrioritizedStream, Stream, channel_login

STARTED = datetime(2026, 11, 30, 12, 0, tzinfo=UTC)


def listed(login: str, viewers: int, category: str = "Marathon", title: str = "run") -> Listed:
    return Listed(login, login.title(), title, category, viewers, STARTED, "EN", (), "")


class World:
    """Fake Twitch: category listings for the directory, and every live channel's lookup."""

    def __init__(self) -> None:
        self.listings: dict[str, list[Listed]] = {}
        # named channels live outside any listing: login -> category
        self.named: dict[str, str] = {}
        self.failing = False

    def put(self, category: str, *streams: Listed) -> None:
        self.listings[category] = list(streams)

    async def search(self, query: str) -> list[Category]:
        if self.failing:
            raise DirectoryError("GQL is down")
        return [Category(n, n, "", 0, 0) for n in self.listings if n.lower() == query.lower()]

    async def streams(
        self, category_id: str | None, sort: Sort, language: str | None = None
    ) -> Listing | None:
        assert sort is Sort.VIEWERS and category_id is not None
        ranked = sorted(self.listings[category_id], key=lambda s: s.viewers, reverse=True)
        return Listing(None, ranked, False)

    async def fetch(self, url: str) -> Stream | None:
        login = channel_login(url)
        for streams in self.listings.values():
            for s in streams:
                if s.login == login:
                    return Stream(url, Metadata(s.display_name, s.category, s.title))
        if login in self.named:
            return Stream(url, Metadata(login, self.named[login], "t"))
        return None


def make(
    world: World, priorities: dict[int, list[dict[str, Any]]], **extra: Any
) -> StreamProcessor:
    config = Config(mode="local", priorities=priorities, **extra)  # type: ignore[arg-type]
    processor = StreamProcessor(config, lookup_timeout=5.0, directory=world)  # type: ignore[arg-type]
    processor.fetcher = MagicMock()
    processor.fetcher.fetch_stream_info = AsyncMock(side_effect=world.fetch)
    processor.fetcher.check_proxies = AsyncMock()
    return processor


async def picks(processor: StreamProcessor) -> list[str]:
    """This refresh's category picks, in candidate order."""
    found = await processor.process_stream_groups()
    return [c.stream.channel for c in found if c.stream.channel in processor.picked]


MARATHON = {60: [{"categories": ["Marathon"]}]}


class TestPicking:
    async def test_the_most_watched_streamer_is_picked_at_the_group_priority(self):
        world = World()
        world.put("Marathon", listed("low", 10), listed("top", 50), listed("mid", 30))
        processor = make(world, MARATHON)
        found = await processor.process_stream_groups()
        assert [(c.stream.channel, c.priority) for c in found] == [("top", 60)]

    async def test_pick_takes_that_many_in_viewer_order(self):
        world = World()
        world.put("Marathon", listed("low", 10), listed("top", 50), listed("mid", 30))
        processor = make(world, {60: [{"categories": ["Marathon"], "pick": 2}]})
        assert sorted(await picks(processor)) == ["mid", "top"]

    async def test_an_entry_ranks_all_its_categories_together(self):
        world = World()
        world.put("Marathon", listed("runner", 40))
        world.put("Chess", listed("player", 90, category="Chess"))
        processor = make(world, {60: [{"categories": ["Marathon", "Chess"]}]})
        assert await picks(processor) == ["player"]

    async def test_the_group_rulesets_filter_the_category(self):
        world = World()
        world.put("Marathon", listed("rerun", 90, title="RERUN of day 1"), listed("live", 40))
        rules = [Ruleset(name="no_reruns", filters=Filters(block_titles=["(?i)rerun"]))]
        processor = make(
            world, {60: [{"categories": ["Marathon"], "rulesets": ["no_reruns"]}]}, rulesets=rules
        )
        assert await picks(processor) == ["live"]

    async def test_min_viewers_is_a_floor(self):
        world = World()
        world.put("Marathon", listed("big", 50), listed("small", 30))
        processor = make(world, {60: [{"categories": ["Marathon"], "pick": 2, "min_viewers": 40}]})
        assert await picks(processor) == ["big"]

    async def test_a_pick_is_listed_as_an_ordinary_live_channel(self):
        world = World()
        world.put("Marathon", listed("top", 50))
        processor = make(world, MARATHON)
        await processor.process_stream_groups()
        [row] = processor.statuses()
        assert (row.channel, row.state, row.priorities, row.priority) == (
            "top",
            ChannelState.LIVE,
            [60],
            60,
        )


class TestDuplicates:
    async def test_a_channel_on_the_wall_is_not_picked(self):
        world = World()
        world.put("Marathon", listed("top", 50), listed("next", 30))
        processor = make(world, MARATHON)
        processor.on_wall = frozenset({"top"})
        assert await picks(processor) == ["next"]

    async def test_a_channel_holding_a_tile_is_not_picked(self):
        world = World()
        world.put("Marathon", listed("top", 50), listed("next", 30))
        processor = make(world, MARATHON)
        processor.holders = frozenset({"top"})
        assert await picks(processor) == ["next"]

    async def test_a_channel_named_in_the_config_keeps_its_own_entry(self):
        world = World()
        world.put("Marathon", listed("top", 50), listed("next", 30))
        processor = make(world, {100: [{"urls": ["top"]}], 60: [{"categories": ["Marathon"]}]})
        found = await processor.process_stream_groups()
        assert [(c.stream.channel, c.priority) for c in found] == [("top", 100), ("next", 60)]

    async def test_two_entries_never_pick_the_same_channel(self):
        world = World()
        world.put("Marathon", listed("top", 50), listed("next", 30))
        processor = make(
            world, {60: [{"categories": ["Marathon"]}], 40: [{"categories": ["Marathon"]}]}
        )
        found = await processor.process_stream_groups()
        assert [(c.stream.channel, c.priority) for c in found] == [("top", 60), ("next", 40)]


class TestStickiness:
    async def _picked(self, world: World) -> StreamProcessor:
        world.put("Marathon", listed("pick", 50), listed("b", 40), listed("c", 30))
        processor = make(world, MARATHON)
        assert await picks(processor) == ["pick"]
        # on screen, as the quad shows it
        processor.on_wall = frozenset({"pick"})
        return processor

    async def test_a_pick_still_in_the_top_three_stays(self):
        world = World()
        processor = await self._picked(world)
        world.put("Marathon", listed("x", 90), listed("y", 80), listed("pick", 50))
        assert await picks(processor) == ["pick"]

    async def test_a_pick_fourth_by_viewers_is_replaced(self):
        world = World()
        processor = await self._picked(world)
        world.put("Marathon", listed("x", 90), listed("y", 80), listed("z", 70), listed("pick", 5))
        assert await picks(processor) == ["x"]

    async def test_a_pick_gone_offline_is_replaced(self):
        world = World()
        processor = await self._picked(world)
        world.put("Marathon", listed("b", 40), listed("c", 30))
        assert await picks(processor) == ["b"]

    async def test_a_pick_that_changed_category_is_replaced(self):
        world = World()
        processor = await self._picked(world)
        world.put("Marathon", listed("b", 40), listed("c", 30))
        world.put("Just Chatting", listed("pick", 50, category="Just Chatting"))
        assert await picks(processor) == ["b"]

    async def test_a_pick_that_fails_the_filters_now_is_replaced(self):
        world = World()
        world.put("Marathon", listed("pick", 50), listed("b", 40))
        rules = [Ruleset(name="no_reruns", filters=Filters(block_titles=["(?i)rerun"]))]
        processor = make(
            world, {60: [{"categories": ["Marathon"], "rulesets": ["no_reruns"]}]}, rulesets=rules
        )
        assert await picks(processor) == ["pick"]
        processor.on_wall = frozenset({"pick"})
        world.put("Marathon", listed("pick", 50, title="rerun"), listed("b", 40))
        assert await picks(processor) == ["b"]

    async def test_a_higher_entry_never_takes_a_lower_ones_pick(self):
        world = World()
        world.put("Marathon", listed("top", 50), listed("next", 30), listed("third", 20))
        processor = make(
            world, {60: [{"categories": ["Marathon"]}], 40: [{"categories": ["Marathon"]}]}
        )
        assert await picks(processor) == ["top", "next"]
        processor.on_wall = frozenset({"top", "next"})
        world.put("Marathon", listed("next", 30), listed("third", 20))
        found = await processor.process_stream_groups()
        assert [(c.stream.channel, c.priority) for c in found] == [("third", 60), ("next", 40)]

    async def test_a_dropped_pick_stays_past_the_top_three(self):
        world = World()
        processor = await self._picked(world)
        processor.held = processor.holders = frozenset({"pick"})
        world.put("Marathon", listed("x", 90), listed("y", 80), listed("z", 70), listed("pick", 5))
        assert await picks(processor) == ["pick"]

    async def test_a_failed_category_lookup_keeps_the_previous_pick(self):
        world = World()
        processor = await self._picked(world)
        world.failing = True
        with structlog.testing.capture_logs() as logs:
            assert await picks(processor) == ["pick"]
        assert any(
            e["event"] == "category lookup failed, its picks stay" and e["category"] == "Marathon"
            for e in logs
        )

    async def test_a_category_twitch_does_not_know_picks_nothing(self):
        world = World()
        processor = make(world, {60: [{"categories": ["Nonexistent"]}]})
        with structlog.testing.capture_logs() as logs:
            assert await processor.process_stream_groups() == []
        assert any(e["event"] == "category not found on Twitch" for e in logs)


class TestScoring:
    async def _pool(self, diversity_bonus: int) -> tuple[Config, list[PrioritizedStream]]:
        world = World()
        world.named = dict.fromkeys(("g1", "g2", "g3", "g4"), "Games")
        world.put("Marathon", listed("runner", 50))
        processor = make(
            world,
            {
                100: [{"urls": ["g1", "g2", "g3"]}],
                70: [{"urls": ["g4"]}],
                60: [{"categories": ["Marathon"]}],
            },
            diversity_bonus=diversity_bonus,
        )
        return processor.config, await processor.process_stream_groups()

    async def test_the_diversity_bonus_lifts_a_category_pick(self):
        config, pool = await self._pool(diversity_bonus=25)
        # g4 (70, a fourth Games stream) loses to the pick (60 + a new category)
        assert "runner" in compose(pool, QuadState(), Overrides(), config).channels

    async def test_without_the_bonus_the_pick_loses_on_priority(self):
        config, pool = await self._pool(diversity_bonus=0)
        assert "runner" not in compose(pool, QuadState(), Overrides(), config).channels
