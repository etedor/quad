"""Tests for the LL player log: rate-limited notes, silence, summaries and edge positions."""

import pytest
import structlog.testing

from quadlink.relay import players as watch
from quadlink.relay.players import Players, Request, position


def _ask(players: Players, key: str, at: float, path: str = "/streams/ll/1", took: float = 0.1):
    player = players.begin(key, at)
    players.end(player, Request(at + took, path, 200, took))
    return player


def _events(logs: list[dict], event: str) -> list[dict]:
    return [e for e in logs if e["event"] == event]


class TestPosition:
    # newest segment 10 has 2 parts out, more to come
    OPEN = (10, 2, False)
    # newest segment 10 is out whole
    WHOLE = (10, 4, True)

    @pytest.mark.parametrize(
        "seq, part, edge, where",
        [
            (10, 1, OPEN, None),
            # the preload hint: the next part of the open segment
            (10, 2, OPEN, None),
            (10, 3, OPEN, "ahead"),
            (11, 0, OPEN, "ahead"),
            (11, 0, WHOLE, None),
            (11, 1, WHOLE, "ahead"),
            (8, 0, OPEN, None),
            (7, 3, OPEN, "behind"),
            (10, 0, None, None),
        ],
    )
    def test_parts(self, seq, part, edge, where):
        assert position(seq, part, edge) == where

    @pytest.mark.parametrize(
        "seq, edge, where",
        [(9, OPEN, None), (10, OPEN, "ahead"), (10, WHOLE, None), (11, WHOLE, "ahead")],
    )
    def test_whole_segments(self, seq, edge, where):
        assert position(seq, None, edge) == where


class TestNotes:
    def test_one_line_per_gap_and_a_count_of_the_rest(self):
        players = Players(3)
        player = _ask(players, "mac", 0.0)
        with structlog.testing.capture_logs() as logs:
            for at in (1.0, 2.0, 3.0, 1.0 + watch.LOG_GAP):
                players.note(player, at, "relay ll player off edge", seq=at)
        lines = _events(logs, "relay ll player off edge")
        assert [line["seq"] for line in lines] == [1.0, 1.0 + watch.LOG_GAP]
        assert "left_out" not in lines[0] and lines[1]["left_out"] == 2
        assert lines[0]["slot"] == 3 and lines[0]["player"] == "mac"

    def test_each_event_has_its_own_gap(self):
        players = Players(0)
        player = _ask(players, "mac", 0.0)
        with structlog.testing.capture_logs() as logs:
            players.note(player, 1.0, "relay ll player off edge")
            players.note(player, 1.0, "relay ll player slow block")
        assert len(logs) == 2


class TestSilence:
    def test_a_quiet_player_is_logged_once_and_again_when_it_resumes(self):
        players = Players(3)
        _ask(players, "mac", 0.0)
        with structlog.testing.capture_logs() as logs:
            players.sweep(watch.SILENT)
            players.sweep(watch.SILENT + 0.2)
            players.sweep(watch.SILENT + 1.0)
            _ask(players, "mac", 8.0)
        [silent] = _events(logs, "relay ll player silent")
        assert silent["last_path"] == "/streams/ll/1" and silent["last_status"] == 200
        # a lone player on its slot still leaves its history
        assert silent["requests"] == ["5.1s ago /streams/ll/1 200 100ms"]
        [resumed] = _events(logs, "relay ll player resumed")
        assert resumed["silent"] == pytest.approx(7.9)

    def test_a_player_waiting_on_a_request_is_not_quiet(self):
        players = Players(3)
        players.begin("mac", 0.0)
        with structlog.testing.capture_logs() as logs:
            players.sweep(60.0)
        assert not logs

    def test_a_quiet_player_beside_an_active_one_logs_its_last_requests(self):
        players = Players(3)
        for n in range(12):
            _ask(players, "mac", n * 0.5, path=f"/streams/ll/4/part/{n}.0.ts")
        start = 6.0
        with structlog.testing.capture_logs() as logs:
            for t in range(16):
                at = start + t
                _ask(players, "tv", at)
                players.sweep(at)
        [summary] = _events(logs, "relay ll player gone quiet while others play")
        assert summary["player"] == "mac"
        requests = summary["requests"]
        assert len(requests) == watch.HISTORY
        assert requests[-1].endswith("/streams/ll/4/part/11.0.ts 200 100ms")
        assert requests[0].split(" ")[2] == "/streams/ll/4/part/2.0.ts"

    def test_a_quiet_player_alone_logs_no_summary(self):
        players = Players(3)
        _ask(players, "mac", 0.0)
        with structlog.testing.capture_logs() as logs:
            players.sweep(watch.GONE + 1.0)
        assert not _events(logs, "relay ll player gone quiet while others play")
        assert _events(logs, "relay ll player silent")

    def test_a_long_gone_player_is_forgotten(self):
        players = Players(3)
        _ask(players, "mac", 0.0)
        players.sweep(watch.FORGET + 1.0)
        assert not players.players
