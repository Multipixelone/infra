"""Read optional weather advice without applying CommuteCompass's rules."""

from .snapshot import _instant, _matches, _read_time, _schema

_KEYS = {"version", "source", "location_scope", "observed_at", "expires_at", "windows"}
_WINDOW_KEYS = {
    "commitment_id",
    "kind",
    "start_at",
    "end_at",
    "max_precipitation_probability_pct",
    "min_apparent_temperature_f",
    "advice",
}
_RETURN_KEYS = _WINDOW_KEYS | {"evidence", "commitment_start_at", "commitment_end_at"}
_ADVICE = ([], ["raincoat"], ["layers"], ["raincoat", "layers"])
_MAX_AGE_SECONDS = 30 * 60
_MAX_RETURN_SECONDS = 6 * 60 * 60


def _timestamps(*texts):
    definitions = _schema()["$defs"]
    if all(_matches(text, definitions["timestamp"], definitions) for text in texts):
        return tuple(map(_instant, texts))
    return None


def _within(later, earlier, seconds):
    return later <= (earlier[0] + seconds, earlier[1])


def _return_bounds(window, trip, rows):
    if (
        window["evidence"] != "explicit_plan"
        or window["commitment_start_at"] != trip["start_at"]
        or window["commitment_end_at"] != trip["end_at"]
    ):
        return None
    bounds = _timestamps(window["start_at"], window["end_at"])
    if bounds is None:
        return None
    start, end = bounds
    anchor = _instant(trip["end_at"])
    if not (
        anchor <= start < end
        and _within(start, anchor, _MAX_RETURN_SECONDS)
        and _within(end, start, _MAX_RETURN_SECONDS)
    ):
        return None
    if any(
        row["id"] != trip["id"]
        and _instant(row["prep_at"] or row["start_at"]) < end
        and start < _instant(row["end_at"])
        for row in rows
    ):
        return None
    return bounds


def _branch_windows(snapshot, clock, branch, kind):
    value = snapshot.data.get(branch)
    if (
        not isinstance(value, dict)
        or value.keys() != _KEYS
        or (
            type(value["version"]) is not int
            or value["version"] != 1
            or value["source"] != "open_meteo"
            or value["location_scope"] != "nyc"
        )
    ):
        return []
    windows = value["windows"]
    if not isinstance(windows, list) or not 1 <= len(windows) <= 8:
        return []
    # _instant assumes a validated timestamp. Reuse the wire schema's strict
    # UTC grammar for these two otherwise unconstrained additive fields.
    timestamps = _timestamps(value["observed_at"], value["expires_at"])
    if timestamps is None:
        return []
    seen, expires = timestamps
    if not seen <= snapshot.assembly <= clock < expires or not _within(
        expires, seen, _MAX_AGE_SECONDS
    ):
        return []

    rows = snapshot.data["timeline"]["commitments"]
    trips = {
        row["id"]: row
        for row in rows
        if row["mode"] == "in_person" and row["timing"] == "known"
    }
    seen_ids = set()
    previous_start = previous_end = None
    visible = []
    keys = _RETURN_KEYS if kind == "return" else _WINDOW_KEYS
    for window in windows:
        if not isinstance(window, dict) or window.keys() != keys:
            return []
        key = window["commitment_id"]
        trip = trips.get(key) if isinstance(key, str) else None
        if trip is None or key in seen_ids or window["kind"] != kind:
            return []
        if kind == "return":
            bounds = _return_bounds(window, trip, rows)
            if bounds is None:
                return []
            start, end = bounds
            if previous_end is not None and start < previous_end:
                return []
        else:
            if (
                window["start_at"] != trip["leave_at"]
                or window["end_at"] != trip["start_at"]
            ):
                return []
            start, end = _instant(trip["leave_at"]), _instant(trip["start_at"])
        if start >= end or (previous_start is not None and start < previous_start):
            return []
        probability = window["max_precipitation_probability_pct"]
        temperature = window["min_apparent_temperature_f"]
        advice = window["advice"]
        if (
            type(probability) is not int
            or not 0 <= probability <= 100
            or type(temperature) is not int
            or not -150 <= temperature <= 180
            or not isinstance(advice, list)
            or advice not in _ADVICE
        ):
            return []
        seen_ids.add(key)
        previous_start, previous_end = start, end
        if clock < end and advice:
            visible.append(window)
    return visible


def weather_windows(snapshot, now):
    """Return both directions in UTC start order, or no displayable advice."""
    if snapshot.timeline_state(now) not in ("available", "partial"):
        return []
    clock = _read_time(now)
    windows = _branch_windows(snapshot, clock, "weather_advice", "outbound")
    windows.extend(_branch_windows(snapshot, clock, "return_weather_advice", "return"))
    return sorted(windows, key=lambda window: _instant(window["start_at"]))
