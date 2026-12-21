"""Human-readable detail without inferring missing evidence."""


def _label(value, *, limit=120):
    if not value:
        return "Untitled commitment"
    # Replace line/terminal controls and Unicode format characters, including
    # bidi overrides. Never let a label supply a new output line.
    text = "".join(
        char if char.isprintable() else " " for char in value[:limit]
    ).strip()
    return text or "Untitled commitment"


def _timeline_lines(snapshot, now):
    state = snapshot.timeline_state(now)
    yield f"Timeline: {state}"
    if state in ("stale", "unavailable"):
        return
    timeline = snapshot.data["timeline"]
    window = snapshot.compact(now)
    if window:
        yield f"Usable time: {window}"
    else:
        yield "Usable time: no verified current window"
    if not timeline["commitments"]:
        yield "Commitments: none" if state == "available" else "No known commitments"
    for item in timeline["commitments"]:
        start = snapshot.local_time(item["start_at"])
        end = snapshot.local_time(item["end_at"])
        yield f"- {start} to {end}: {_label(item['label'])} ({item['mode']})"
        if item["timing"] == "unknown":
            yield "  Preparation timing: unknown"
        else:
            yield f"  Prep: {snapshot.local_time(item['prep_at'])}"
            if item["leave_at"] is not None:
                yield f"  Leave: {snapshot.local_time(item['leave_at'])}"


def _weather_lines(snapshot, now):
    from .snapshot import _instant
    from .weather import weather_windows

    windows = weather_windows(snapshot, now)
    if not windows:
        return
    labels = {
        item["id"]: item["label"] for item in snapshot.data["timeline"]["commitments"]
    }
    lines = []
    for window in windows:
        label = _label(labels[window["commitment_id"]])
        try:
            departure = snapshot.format_local_instant(_instant(window["start_at"]))
        except OverflowError:
            # Don't present a UTC fallback as a local departure.
            continue
        chance = window["max_precipitation_probability_pct"]
        feels_like = window["min_apparent_temperature_f"]
        reasons = {
            "raincoat": f"raincoat — {chance}% precipitation chance (hourly peak)",
            "layers": f"layers — feels like {feels_like}°F (hourly low)",
        }
        detail = "; ".join(reasons[code] for code in window["advice"])
        prefix = "Planned return" if window.get("kind") == "return" else "Leave"
        lines.append(f"  {prefix} {departure} · {label}: {detail}")
    if lines:
        yield "NYC commute forecast · Open-Meteo"
        yield from lines


def _alarm_lines(snapshot, now):
    alarm = snapshot.data["alarm"]
    plan_state = snapshot.alarm_evidence_state("planned", now)
    phone_state = snapshot.alarm_evidence_state("phone", now)
    playback_state = snapshot.alarm_evidence_state("playback", now)
    yield f"Planned alarm: {plan_state}"
    if plan_state == "scheduled":
        plan = alarm["planned"]
        yield f"  Target ({plan['kind']}): {snapshot.local_time(plan['wake_at'])}"
        if plan["deadline_at"] is not None:
            yield f"  Deadline: {snapshot.local_time(plan['deadline_at'])}"
    yield f"Phone alarm: {phone_state}"
    if phone_state in ("confirmed", "mismatch"):
        target = snapshot.local_time(alarm["phone"]["wake_at"])
        yield f"  Acknowledged target: {target}"
    yield f"Playback: {playback_state}"
    if playback_state == "running":
        checked = snapshot.local_time(alarm["playback"]["checked_at"])
        yield f"  Checked: {checked} (process evidence, not proof of audibility)"


def render_detail(snapshot, now):
    zone = snapshot.data["timezone"]
    day = snapshot.data["waking_day"]
    start, end = (snapshot.local_time(day[key]) for key in ("start", "end"))
    return "\n".join(
        (
            f"Today ({zone})",
            f"Waking day: {start} to {end}",
            *_timeline_lines(snapshot, now),
            *_weather_lines(snapshot, now),
            *_alarm_lines(snapshot, now),
        )
    )
