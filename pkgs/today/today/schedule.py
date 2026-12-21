"""Render schedule milestones and planned wake times from validated evidence."""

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


def _select_wake(snapshot, now, instant):
    state = snapshot.alarm_evidence_state("planned", now)
    if state != "scheduled":
        return None, {
            "disabled": "wake scheduling is disabled",
            "none": "no planned wake",
            "stale": "planned alarm evidence is stale",
            "unknown": "planned alarm state is unknown",
        }[state]
    plan = snapshot.data["alarm"]["planned"]
    if plan["kind"] != "wake":
        return None, "the scheduled alarm is a nap, not a planned wake"
    wake = _instant(plan["wake_at"])
    if wake <= instant:
        return None, "the planned wake is not in the future"
    return wake, None


def _passive_wake(snapshot, now, instant):
    if snapshot.timeline_state(now) not in ("available", "partial"):
        return None
    hour = snapshot.local_datetime(instant).hour
    if 4 <= hour < 22:
        return None
    wake, _ = _select_wake(snapshot, now, instant)
    alarm_off = wake is None
    if alarm_off:
        target = snapshot.disabled_wake_target(now)
        if target is None or not target[1]:
            return None
        wake, _ = target
    if wake > (instant[0] + 12 * 3600, instant[1]):
        return None
    return wake, alarm_off


def _wake_prompt(snapshot, now, instant):
    cue = _passive_wake(snapshot, now, instant)
    if cue is None:
        return ""
    wake, alarm_off = cue
    description = "target (alarm off)" if alarm_off else "planned wake"
    return f"{_duration(_minutes_between(instant, wake))} until {description}"


def render_prompt(snapshot, now):
    active, upcoming = _select(snapshot, now)
    instant = _read_time(now)
    if active is not None and active.phase != "event":
        target = "leave" if active.phase == "prep" else "start"
        return f"{_duration(_minutes_between(instant, active.end))} until {target}"
    if upcoming is not None:
        return f"{_duration(_minutes_between(instant, upcoming))} until prep"
    if active is not None:
        return ""
    return _wake_prompt(snapshot, now, instant)


def render_sleep(snapshot, now, goal_minutes):
    instant = _read_time(now)
    wake, explanation = _select_wake(snapshot, now, instant)
    disabled_target = None
    if wake is None:
        disabled_target = snapshot.disabled_wake_target(now)
        if disabled_target is None:
            return f"Sleep planning unavailable: {explanation}."
        wake, _ = disabled_target
        wire_target = snapshot.data["alarm"]["wake_target"]["wake_at"]
        lines = [
            f"Wake target (alarm disabled): {snapshot.local_time(wire_target)}",
            f"Time until target: {_duration(_minutes_between(instant, wake))}",
        ]
    else:
        plan = snapshot.data["alarm"]["planned"]
        lines = [
            f"Planned wake: {snapshot.local_time(plan['wake_at'])}",
            f"Time until wake: {_duration(_minutes_between(instant, wake))}",
        ]
        deadline = plan["deadline_at"]
        if deadline is not None and _instant(deadline) > wake:
            lines.append(f"Final deadline: {snapshot.local_time(deadline)}")
    if goal_minutes is not None:
        lines.append(f"Time-in-bed goal: {_duration(goal_minutes)}")
        bedtime = (wake[0] - goal_minutes * 60, wake[1])
        try:
            target = snapshot.format_local_instant(bedtime)
        except (OverflowError, ValueError):
            lines.append("Bedtime target: outside the supported calendar range")
        else:
            qualifier = " (already past)" if bedtime < instant else ""
            lines.append(f"Bedtime target: {target}{qualifier}")
    if disabled_target is not None:
        if not disabled_target[1]:
            lines.append("Warning: skip status is unverified.")
    else:
        if snapshot.phone_state(now) == "mismatch":
            lines.append(
                "Warning: the phone acknowledgment differs from the planned wake."
            )
        lines.append("A schedule is not confirmation that an alarm will ring.")
    return "\n".join(lines)


def _elapsed(start, end):
    # Subtract the whole seconds first, without converting absolute UTC times
    # to floats. Only the visual bar needs an approximate fraction.
    return end[0] - start[0] + float(f"0.{end[1]}") - float(f"0.{start[1]}")


def _wake_progress(snapshot, now, instant):
    cue = _passive_wake(snapshot, now, instant)
    if cue is None or any(
        _instant(item["end_at"]) > instant
        for item in snapshot.data["timeline"]["commitments"]
    ):
        return ""
    wake, alarm_off = cue
    local = snapshot.local_datetime(wake)
    clock = f"{local.hour:02}:{local.minute:02}"
    remaining = _minutes_between(instant, wake)
    if alarm_off:
        return f"Target {clock} (alarm off) · {_duration(remaining)} left"
    text = f"Wake {clock} · {_duration(remaining)} left"
    if remaining >= 31:
        text += f" · {_duration(remaining - 30)} in 30m"
    return text


def render_progress(snapshot, now):
    active, _ = _select(snapshot, now)
    instant = _read_time(now)
    if active is None:
        return _wake_progress(snapshot, now, instant)
    span = _elapsed(active.start, active.end)
    filled = int(_BAR_WIDTH * _elapsed(active.start, instant) / span) if span > 0 else 0
    filled = max(0, min(filled, _BAR_WIDTH - 1))
    bar = "█" * filled + "░" * (_BAR_WIDTH - filled)
    label = _label(active.label, limit=32)
    return f"{label} {bar} {_duration(_minutes_between(instant, active.end))} left"
