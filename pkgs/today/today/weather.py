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
_ADVICE = ([], ["raincoat"], ["layers"], ["raincoat", "layers"])
_MAX_AGE_SECONDS = 30 * 60


def weather_windows(snapshot, now):
    """Return displayable advice from a validated snapshot, or no advice."""
    value = snapshot.data.get("weather_advice")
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
    if snapshot.timeline_state(now) not in ("available", "partial"):
        return []
    windows = value["windows"]
    if not isinstance(windows, list) or not 1 <= len(windows) <= 8:
        return []
    # _instant assumes a validated timestamp. Reuse the wire schema's strict
    # UTC grammar for these two otherwise unconstrained additive fields.
    definitions = _schema()["$defs"]
    timestamps = (value["observed_at"], value["expires_at"])
    if not all(
        _matches(text, definitions["timestamp"], definitions) for text in timestamps
    ):
        return []
    seen, expires = map(_instant, timestamps)
    clock = _read_time(now)
    if not seen <= snapshot.assembly <= clock < expires or (
        expires > (seen[0] + _MAX_AGE_SECONDS, seen[1])
    ):
        return []

    trips = {
        row["id"]: row
        for row in snapshot.data["timeline"]["commitments"]
        if row["mode"] == "in_person" and row["timing"] == "known"
    }
    seen_ids = set()
    previous_start = None
    visible = []
    for window in windows:
        if not isinstance(window, dict) or window.keys() != _WINDOW_KEYS:
            return []
        key = window["commitment_id"]
        trip = trips.get(key) if isinstance(key, str) else None
        if (
            trip is None
            or key in seen_ids
            or window["kind"] != "outbound"
            or (
                window["start_at"] != trip["leave_at"]
                or window["end_at"] != trip["start_at"]
            )
        ):
            return []
        # Exact wire identity is checked above; sort and compare as UTC instants.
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
        previous_start = start
        if clock < end and advice:
            visible.append(window)
    return visible
