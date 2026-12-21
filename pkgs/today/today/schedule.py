"""Select and render the current activity and next verified preparation."""

from typing import NamedTuple

from .presentation import _label
from .snapshot import _instant, _read_time

_BAR_WIDTH = 10


class _Activity(NamedTuple):
    phase: str
    start: tuple[int, str]
    end: tuple[int, str]
    label: str | None


def _prefer(current, candidate):
    # A contained activity starts later or, at the same start, ends earlier.
    # Keep the original span so an enclosing event resumes at its true progress.
    if (
        current is None
        or candidate.start > current.start
        or (candidate.start == current.start and candidate.end < current.end)
    ):
        return candidate
    return current


def _select(snapshot, now):
    if snapshot.timeline_state(now) not in ("available", "partial"):
        return None, None
    instant = _read_time(now)
    active = upcoming = None
    for item in snapshot.data["timeline"]["commitments"]:
        start = _instant(item["start_at"])
        end = _instant(item["end_at"])
        if start <= instant < end:
            event = _Activity("event", start, end, item["label"])
            active = _prefer(active, event)
            continue
        prep = _instant(item["prep_at"])
        if prep is None or instant >= start:
            continue
        if instant < prep:
            if upcoming is None or prep < upcoming:
                upcoming = prep
            continue
        leave = _instant(item["leave_at"])
        if leave is None:
            phase = _Activity("remote", prep, start, "Getting ready")
        elif instant < leave:
            phase = _Activity("prep", prep, leave, "Getting ready")
        else:
            phase = _Activity("commute", leave, start, "Commute")
        active = _prefer(active, phase)
    return active, upcoming


def _minutes_between(start, end):
    return (end[0] - start[0] - (end[1] < start[1])) // 60


def _duration(minutes):
    hours, minutes = divmod(minutes, 60)
    return f"{hours}h{minutes:02}" if hours else f"{minutes}m"


def render_prompt(snapshot, now):
    active, upcoming = _select(snapshot, now)
    instant = _read_time(now)
    if active is not None and active.phase != "event":
        target = "leave" if active.phase == "prep" else "start"
        return f"{_duration(_minutes_between(instant, active.end))} until {target}"
    if upcoming is None:
        return ""
    return f"{_duration(_minutes_between(instant, upcoming))} until prep"


def _elapsed(start, end):
    # Subtract the whole seconds first, without converting absolute UTC times
    # to floats. Only the visual bar needs an approximate fraction.
    return end[0] - start[0] + float(f"0.{end[1]}") - float(f"0.{start[1]}")


def render_progress(snapshot, now):
    active, _ = _select(snapshot, now)
    if active is None:
        return ""
    instant = _read_time(now)
    span = _elapsed(active.start, active.end)
    filled = int(_BAR_WIDTH * _elapsed(active.start, instant) / span) if span > 0 else 0
    filled = max(0, min(filled, _BAR_WIDTH - 1))
    bar = "█" * filled + "░" * (_BAR_WIDTH - filled)
    label = _label(active.label, limit=32)
    return f"{label} {bar} {_duration(_minutes_between(instant, active.end))} left"
