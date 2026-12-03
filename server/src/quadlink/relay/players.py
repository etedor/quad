"""Each LL player's requests on a slot, for diagnostics: what it asked for, and when it stopped.

Nothing here changes what the relay serves. Players are told apart by client address
and user agent; an AVPlayer that QuadStream or the Mac app rebuilds keeps both, so it
counts as the same player resuming.
"""

from collections import deque
from dataclasses import dataclass, field

import structlog

logger = structlog.get_logger()

# seconds a blocking playlist request may wait before it is logged
SLOW_BLOCK = 3.0
# seconds without a request before a player counts as silent
SILENT = 5.0
# seconds of silence, while another player on the slot carries on, before its history is logged
GONE = 10.0
# seconds of silence after which a player is forgotten
FORGET = 300.0
# requests kept per player for the summary
HISTORY = 10
# seconds between two lines of one event for one player; the rest are counted
LOG_GAP = 30.0
# segments behind the newest that no hold-back reaches
FAR_BEHIND = 2


@dataclass(frozen=True)
class Request:
    """One answered request.

    Attributes:
        at: Loop time it ended.
        path: Path and query.
        status: HTTP status; 0 when the handler raised or was cancelled.
        took: Seconds from arrival to answer.
    """

    at: float
    path: str
    status: int
    took: float


@dataclass
class Player:
    key: str
    # loop time of the last answer, or of the first request
    last: float
    inflight: int = 0
    history: deque[Request] = field(default_factory=lambda: deque(maxlen=HISTORY))
    # loop time the player went quiet, once that was logged
    silent_at: float | None = None
    summarised: bool = False
    # event -> (loop time last logged, lines left out since)
    logged: dict[str, tuple[float, int]] = field(default_factory=dict)


class Players:
    """The players of one slot."""

    def __init__(self, slot: int) -> None:
        self.slot = slot
        self.players: dict[str, Player] = {}

    def begin(self, key: str, now: float) -> Player:
        """A request from the player arrived."""
        player = self.players.get(key)
        if player is None:
            player = self.players[key] = Player(key, now)
        elif player.silent_at is not None and not player.inflight:
            logger.info(
                "relay ll player resumed",
                slot=self.slot,
                player=key,
                silent=round(now - player.last, 1),
            )
        player.silent_at = None
        player.summarised = False
        player.inflight += 1
        return player

    def end(self, player: Player, request: Request) -> None:
        """The request was answered."""
        player.inflight -= 1
        player.last = request.at
        player.history.append(request)

    def note(self, player: Player, now: float, event: str, **fields: object) -> None:
        """Log event for the player, at most once per LOG_GAP; later ones are counted."""
        at, left_out = player.logged.get(event, (None, 0))
        if at is not None and now - at < LOG_GAP:
            player.logged[event] = (at, left_out + 1)
            return
        player.logged[event] = (now, 0)
        if left_out:
            fields["left_out"] = left_out
        logger.info(event, slot=self.slot, player=player.key, **fields)

    def sweep(self, now: float) -> None:
        """Log players that went quiet, and forget long-gone ones."""
        for key, player in list(self.players.items()):
            if player.inflight:
                continue
            quiet = now - player.last
            if quiet > FORGET:
                del self.players[key]
                continue
            if quiet > SILENT and player.silent_at is None:
                player.silent_at = now
                last = player.history[-1] if player.history else None
                logger.info(
                    "relay ll player silent",
                    slot=self.slot,
                    player=key,
                    quiet=round(quiet, 1),
                    last_path=last.path if last else None,
                    last_status=last.status if last else None,
                    requests=_history(player, now),
                )
            if quiet > GONE and not player.summarised and self._others_active(key, now):
                player.summarised = True
                logger.info(
                    "relay ll player gone quiet while others play",
                    slot=self.slot,
                    player=key,
                    quiet=round(quiet, 1),
                    requests=_history(player, now),
                )

    def _others_active(self, key: str, now: float) -> bool:
        return any(p.inflight or now - p.last < SILENT for k, p in self.players.items() if k != key)


def _history(player: Player, now: float) -> list[str]:
    return [
        f"{now - r.at:.1f}s ago {r.path} {r.status} {r.took * 1000:.0f}ms" for r in player.history
    ]


def position(seq: int, part: int | None, edge: tuple[int, int, bool] | None) -> str | None:
    """Where a part (or, with part None, a whole segment) request lies against the edge.

    edge is (newest segment with parts out, its parts out, whether all of them are);
    "ahead" is past the next part a player may block on, "behind" is past any
    hold-back. None when the request is near the edge, or there is no edge yet.
    """
    if edge is None:
        return None
    newest, released, whole = edge
    if seq < newest - FAR_BEHIND:
        return "behind"
    if part is None:
        return "ahead" if seq > newest or (seq == newest and not whole) else None
    # the preload hint: the next part of the open segment, or the next segment's first
    hint = (newest + 1, 0) if whole else (newest, released)
    return "ahead" if (seq, part) > hint else None
