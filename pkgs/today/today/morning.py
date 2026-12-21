"""Render a title-free briefing using only current Today evidence."""

from .schedule import _minutes_between
from .snapshot import _instant, _read_time
from .weather import weather_windows


def _local_time(snapshot, wire_time, today, *, include_date=False):
    try:
        local = snapshot.local_datetime(_instant(wire_time))
    except OverflowError:
        return None
    clock = local.strftime("%I:%M %p").lstrip("0")
    if local.utcoffset() != local.replace(fold=1 - local.fold).utcoffset():
        clock += " " + local.tzname()
    if include_date or local.date() != today:
        clock = f"{local:%B} {local.day}, {clock}"
    return clock


def _usable_time(snapshot, intervals, instant, today):
    for interval in intervals:
        start, end = _instant(interval["start"]), _instant(interval["end"])
        if start <= instant < end:
            prep = _local_time(snapshot, interval["end"], today)
            if prep is None:
                return None
            hours, minutes = divmod(_minutes_between(instant, end), 60)
            parts = []
            if hours:
                parts.append(f"{hours} {'hour' if hours == 1 else 'hours'}")
            if minutes:
                parts.append(f"{minutes} {'minute' if minutes == 1 else 'minutes'}")
            duration = " ".join(parts) or "Less than a minute"
            return f"{duration} of usable time before preparation at {prep}.", end
    return None


def _timing_lines(snapshot, now, today):
    state = snapshot.timeline_state(now)
    if state not in ("available", "partial"):
        return
    instant = _read_time(now)
    timeline = snapshot.data["timeline"]
    usable = _usable_time(snapshot, timeline["usable_intervals"], instant, today)
    prep_announced = None
    if usable:
        line, prep_announced = usable
        yield line

    for item in timeline["commitments"]:
        if _instant(item["start_at"]) <= instant:
            continue
        start = _local_time(snapshot, item["start_at"], today)
        if start is None:
            break
        qualifier = " known" if state == "partial" else ""
        yield f"Next{qualifier} commitment starts at {start}."
        for field, phrase in (("prep_at", "Preparation"), ("leave_at", "Departure")):
            target = item[field]
            when = _instant(target)
            if (
                when is None
                or when < instant
                or (field == "prep_at" and when == prep_announced)
            ):
                continue
            time = _local_time(snapshot, target, today)
            if time is not None:
                yield f"{phrase} for that commitment at {time}."
        break


def _weather_lines(snapshot, now, today):
    for window in weather_windows(snapshot, now):
        returning = window["kind"] == "return"
        time = _local_time(snapshot, window["start_at"], today, include_date=returning)
        if time is None:
            continue
        trip = "Planned return at" if returning else "Outbound commute at"
        chance = window["max_precipitation_probability_pct"]
        temperature = window["min_apparent_temperature_f"]
        reasons = {
            "raincoat": f"raincoat, peak hourly precipitation chance {chance} percent",
            "layers": f"layers, hourly feels-like low {temperature} degrees Fahrenheit",
        }
        advice = "; ".join(reasons[code] for code in window["advice"])
        yield f"{trip} {time}: {advice}."


def render_briefing(snapshot, now):
    """Return plain, speech-ready timing and NYC commute weather advice."""
    if not snapshot.fresh(now):
        return ""
    today = snapshot.local_datetime(_read_time(now)).date()
    timing = list(_timing_lines(snapshot, now, today))
    weather = list(_weather_lines(snapshot, now, today))
    if weather:
        timing.extend(("NYC commute forecast from Open-Meteo.", *weather))
    return "\n".join(timing)
