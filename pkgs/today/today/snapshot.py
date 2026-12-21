"""Offline validation and presentation for the pinned Today v1 contract.

The adjacent today.schema.json is verbatim from Commonplace commit
6594aba615f0a2ec491e3647568fdf10e9ac4016, contracts/commutecompass/v1/today.schema.json.
"""

import json
import math
import os
import re
from datetime import UTC, datetime, timedelta
from functools import lru_cache
from zoneinfo import ZoneInfo, ZoneInfoNotFoundError

from .errors import MAX_BODY, SchemaError, SemanticError

TTL = 180


def _object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise SchemaError("duplicate JSON member")
        result[key] = value
    return result


def _nonfinite(_):
    raise SchemaError("nonfinite JSON number")


def _decimal(token):
    from decimal import Decimal

    return Decimal(token)


def _fractional_number(token):
    if not math.isfinite(float(token)):
        return _nonfinite(token)
    # In particular, don't round a JSON number near 1 into a valid version.
    return _decimal(token)


def _integer_number(token):
    try:
        return int(token)
    except ValueError:
        # The interpreter can limit decimal-to-int conversions. Unknown
        # properties may still contain such perfectly valid JSON integers.
        return _decimal(token)


def _wire_object(raw):
    if len(raw) > MAX_BODY:
        raise SchemaError("snapshot is too large")
    try:
        return json.loads(
            raw.decode("utf-8"),
            object_pairs_hook=_object,
            parse_constant=_nonfinite,
            parse_float=_fractional_number,
            parse_int=_integer_number,
        )
    except (ValueError, ArithmeticError, RecursionError):
        raise SchemaError("invalid UTF-8 JSON snapshot") from None


@lru_cache(maxsize=1)
def _schema():
    path = os.path.join(os.path.dirname(__file__), "today.schema.json")
    with open(path, "rb") as file:
        return json.load(file)


_JSON_TYPES = {"null": type(None), "string": str, "object": dict, "array": list}


def _matches_type(value, name):
    if name == "integer":
        if type(value) is int:
            return True
        if type(value) in _JSON_TYPES.values() or type(value) is bool:
            return False
        # The decoder's only other numeric type is Decimal, loaded lazily.
        return value == value.to_integral_value()
    return type(value) is _JSON_TYPES[name]


def _matches(value, rule, definitions):
    # Only the vocabulary used by the vendored schema is supported. In
    # particular the annotations don't change validation of unknown properties.
    if "$ref" in rule and not _matches(
        value, definitions[rule["$ref"].removeprefix("#/$defs/")], definitions
    ):
        return False
    if "type" in rule:
        types = rule["type"]
        if not any(
            _matches_type(value, name)
            for name in ([types] if isinstance(types, str) else types)
        ):
            return False
    if "const" in rule and (type(value) is bool or value != rule["const"]):
        return False
    if "enum" in rule and value not in rule["enum"]:
        return False
    if isinstance(value, str):
        if "pattern" in rule:
            pattern = rule["pattern"]
            # ECMAScript's unqualified end anchor is strict; Python's `$`
            # also matches just before a final newline.
            if not re.search(
                pattern[:-1] + r"\Z" if pattern.endswith("$") else pattern, value
            ):
                return False
        if len(value) < rule.get("minLength", 0):
            return False
        if rule.get("format") == "date-time":
            # Both grammar and the UTC Z/no-leap-second constraints come
            # from the timestamp pattern. Check the actual calendar too.
            try:
                datetime.fromisoformat(value[:19])
            except ValueError:
                return False
    if isinstance(value, dict):
        if any(key not in value for key in rule.get("required", ())):
            return False
        if not all(
            key not in value or _matches(value[key], child, definitions)
            for key, child in rule.get("properties", {}).items()
        ):
            return False
    if isinstance(value, list):
        if "maxItems" in rule and len(value) > rule["maxItems"]:
            return False
        if "items" in rule and not all(
            _matches(item, rule["items"], definitions) for item in value
        ):
            return False
    if "not" in rule and _matches(value, rule["not"], definitions):
        return False
    if "allOf" in rule and not all(
        _matches(value, child, definitions) for child in rule["allOf"]
    ):
        return False
    if "anyOf" in rule and not any(
        _matches(value, child, definitions) for child in rule["anyOf"]
    ):
        return False
    if "if" in rule:
        branch = "then" if _matches(value, rule["if"], definitions) else "else"
        if branch in rule and not _matches(value, rule[branch], definitions):
            return False
    return True


def validate_schema(raw):
    """Decode wire bytes and return a schema-valid object, or raise SchemaError."""
    value = _wire_object(raw)
    schema = _schema()
    if not _matches(value, schema, schema["$defs"]):
        raise SchemaError("snapshot violates the v1 schema")
    return value


def _instant(value):
    # Use whole UTC seconds plus a normalized decimal fraction. datetime alone
    # would truncate legal sub-microsecond timestamps at comparison boundaries.
    if value is None:
        return None
    dt = datetime.fromisoformat(value[:19])
    return (_whole_seconds(dt), value[20:-1].rstrip("0") if value[19] == "." else "")


def _whole_seconds(dt):
    return (dt.toordinal() * 24 + dt.hour) * 3600 + dt.minute * 60 + dt.second


def _read_time(now):
    if not isinstance(now, datetime) or now.utcoffset() != timedelta(0):
        raise SemanticError("read clock must return an aware UTC datetime")
    return (_whole_seconds(now), f"{now.microsecond:06d}".rstrip("0"))


def _display_time(instant, zone):
    day, seconds = divmod(instant[0], 86_400)
    return (
        datetime.fromordinal(day).replace(tzinfo=UTC) + timedelta(seconds=seconds)
    ).astimezone(zone)


def _require(predicate, message):
    if not predicate:
        raise SemanticError(message)


def _check_ttl(observed, expires):
    _require(
        observed < expires <= (observed[0] + TTL, observed[1]),
        "invalid evidence lifetime",
    )


def _check_branch(data, assembly):
    observed = _instant(data["observed_at"])
    expires = _instant(data["expires_at"])
    if observed is not None:
        _check_ttl(observed, expires)
        _require(observed <= assembly, "branch observation is after assembly")
    return expires


def _check_day(day, timezone_name, assembly, expiry):
    if timezone_name in ("localtime", "posixrules") or timezone_name.startswith(
        ("right/", "posix/")
    ):
        raise SemanticError("invalid IANA timezone")
    try:
        zone = ZoneInfo(timezone_name)
    except (ZoneInfoNotFoundError, ValueError):
        raise SemanticError("invalid IANA timezone") from None

    start, end = _instant(day["start"]), _instant(day["end"])
    _require(
        start <= assembly < end and expiry <= end, "snapshot is outside its waking day"
    )
    try:
        local_start, local_end = _display_time(start, zone), _display_time(end, zone)
    except (ValueError, OverflowError):
        raise SemanticError("invalid waking day boundary") from None
    _require(
        not (start[1] or end[1])
        and all(
            (dt.hour, dt.minute, dt.second) == (4, 0, 0)
            for dt in (local_start, local_end)
        )
        and local_end.date() - local_start.date() == timedelta(days=1),
        "invalid waking day boundary",
    )
    return start, end, zone


def _check_timeline(timeline, assembly, day_start, day_end):
    expiry = _check_branch(timeline, assembly)
    if timeline["availability"] == "available":
        _require(assembly < expiry, "available timeline is stale at assembly")

    prep_by_id = {}
    protected = []
    last = None
    for commitment in timeline["commitments"]:
        cid = commitment["id"]
        start = _instant(commitment["start_at"])
        end = _instant(commitment["end_at"])
        prep = _instant(commitment["prep_at"])
        leave = _instant(commitment["leave_at"])
        _require(
            cid not in prep_by_id and (last is None or last < (start, cid)),
            "invalid commitment order or ID",
        )
        _require(start < end, "invalid commitment boundaries")
        _require(prep is None or prep <= start, "invalid preparation boundary")
        _require(leave is None or prep <= leave <= start, "invalid departure boundary")
        # Unknown timing may hide preparation before the day ends, even
        # for an event starting after it. An end at/before day start can
        # never overlap, since preparation must precede the event.
        _require(
            day_start < end and (prep is None or prep < day_end),
            "commitment does not overlap the waking day",
        )
        if prep is not None:
            protected.append((prep, end))
        prep_by_id[cid] = prep
        last = (start, cid)

    # Both interval lists can be swept once the protected spans are sorted.
    protected.sort()
    intervals = []
    protected_index = 0
    last_end = day_start
    for interval in timeline["usable_intervals"]:
        start, end = _instant(interval["start"]), _instant(interval["end"])
        _require(
            last_end <= start < end <= day_end, "invalid usable interval boundaries"
        )
        _require(
            prep_by_id.get(interval["before_id"]) == end,
            "invalid usable interval commitment reference",
        )
        while (
            protected_index < len(protected) and protected[protected_index][1] <= start
        ):
            protected_index += 1
        _require(
            protected_index == len(protected) or end <= protected[protected_index][0],
            "usable interval overlaps a protected commitment",
        )
        intervals.append((start, end))
        last_end = end
    return expiry, intervals


def _check_alarm(alarm, assembly):
    planned, phone, playback = (alarm[key] for key in ("planned", "phone", "playback"))
    plan_expiry, phone_expiry, playback_expiry = (
        _check_branch(branch, assembly) for branch in (planned, phone, playback)
    )
    plan_target = _instant(planned["wake_at"])
    deadline = _instant(planned["deadline_at"])
    _require(
        deadline is None or plan_target <= deadline,
        "alarm deadline precedes wake target",
    )
    if phone["state"] != "unknown":
        _require(
            planned["state"] == "scheduled"
            and assembly < plan_expiry
            and assembly < phone_expiry,
            "phone evidence requires a fresh scheduled plan and acknowledgment at assembly",
        )
        matches = _instant(phone["wake_at"]) == plan_target
        _require(
            matches == (phone["state"] == "confirmed"),
            "phone state disagrees with plan target",
        )
    checked = _instant(playback["checked_at"])
    _require(checked is None or checked <= assembly, "playback check is after assembly")
    if playback["state"] == "running":
        _require(
            _instant(playback["original_at"])
            <= checked
            <= _instant(playback["observed_at"]),
            "invalid running playback chronology",
        )
        # The daemon-poll-dependent cap is already encoded in playback expiry;
        # the consumer has no daemon settings with which to recompute it.
    return plan_expiry, phone_expiry, playback_expiry


class Snapshot:
    """Original wire bytes with independently expiring validated evidence."""

    def __init__(self, raw, data):
        self.raw = raw
        self.data = data
        self.assembly = _instant(data["observed_at"])
        self._expiry = _instant(data["expires_at"])
        _check_ttl(self.assembly, self._expiry)
        day_start, day_end, self._zone = _check_day(
            data["waking_day"], data["timezone"], self.assembly, self._expiry
        )
        self._timeline_expiry, self._intervals = _check_timeline(
            data["timeline"], self.assembly, day_start, day_end
        )
        self._plan_expiry, self._phone_expiry, self._playback_expiry = _check_alarm(
            data["alarm"], self.assembly
        )

    def _fresh(self, now):
        return self.assembly <= now < self._expiry

    def fresh(self, now):
        return self._fresh(_read_time(now))

    def compact(self, now):
        instant = _read_time(now)
        if (
            not self._fresh(instant)
            or self._timeline_expiry is None
            or instant >= self._timeline_expiry
        ):
            return ""
        for start, end in self._intervals:
            if start <= instant < end:
                whole_seconds = end[0] - instant[0] - (end[1] < instant[1])
                hours, minutes = divmod(whole_seconds // 60, 60)
                prep = _display_time(end, self._zone)
                return f"{hours}h{minutes:02} · prep {prep.hour:02}:{prep.minute:02}"
        return ""

    def timeline_state(self, now):
        instant = _read_time(now)
        if not self._fresh(instant) or (
            self._timeline_expiry is not None and instant >= self._timeline_expiry
        ):
            return "stale"
        return self.data["timeline"]["availability"]

    def alarm_evidence_state(self, branch, now):
        """Return a branch state for display, distinguishing stale from unknown."""
        instant = _read_time(now)
        expiry = {
            "planned": self._plan_expiry,
            "phone": self._phone_expiry,
            "playback": self._playback_expiry,
        }[branch]
        if not self._fresh(instant):
            return "stale"
        if expiry is None:
            return "unknown"
        if instant >= expiry or (
            branch == "phone"
            and (self._plan_expiry is None or instant >= self._plan_expiry)
        ):
            return "stale"
        return self.data["alarm"][branch]["state"]

    def disabled_wake_target(self, now):
        """Return (wake instant, skip verified) for usable alarm-off evidence."""
        if self.alarm_evidence_state("planned", now) != "disabled":
            return None
        target = self.data["alarm"].get("wake_target")
        if not isinstance(target, dict) or (
            "deadline_at" not in target
            or target["deadline_at"] is not None
            or type(target.get("skip_verified")) is not bool
        ):
            return None

        # This additive field is optional evidence, not part of envelope
        # validation. Reuse the wire schema's exact UTC timestamp checks.
        definitions = _schema()["$defs"]
        timestamps = [
            target.get(key) for key in ("observed_at", "expires_at", "wake_at")
        ]
        if not all(
            _matches(value, definitions["timestamp"], definitions)
            for value in timestamps
        ):
            return None
        observed, expires, wake = map(_instant, timestamps)
        instant = _read_time(now)
        if not (observed <= self.assembly < expires and observed <= instant < expires):
            return None
        if expires > (observed[0] + TTL, observed[1]) or wake <= instant:
            return None
        return wake, target["skip_verified"]

    def _effective_alarm_state(self, branch, now):
        state = self.alarm_evidence_state(branch, now)
        return "unknown" if state == "stale" else state

    def planned_state(self, now):
        return self._effective_alarm_state("planned", now)

    def phone_state(self, now):
        return self._effective_alarm_state("phone", now)

    def playback_state(self, now):
        return self._effective_alarm_state("playback", now)

    def local_datetime(self, instant):
        """Convert the whole seconds of a UTC instant to the source time zone."""
        return _display_time(instant, self._zone)

    def format_local_instant(self, instant):
        """Format a UTC instant with the local date, fraction, and offset."""
        local = self.local_datetime(instant).isoformat(sep=" ", timespec="seconds")
        if instant[1]:
            return f"{local[:19]}.{instant[1]}{local[19:]}"
        return local

    def local_time(self, value):
        """Format a validated wire timestamp with the local date and offset."""
        try:
            return self.format_local_instant(_instant(value))
        except OverflowError:
            # A legal UTC alarm target can be out of local datetime range.
            return value


def _validate_wire_snapshot(raw):
    return Snapshot(raw, validate_schema(raw))


def validate_snapshot(raw, *, now):
    """Validate complete wire bytes and relationships, allowing expiration."""
    data = validate_schema(raw)
    _require(
        _instant(data["observed_at"]) <= _read_time(now),
        "snapshot assembly is in the future",
    )
    return Snapshot(raw, data)
