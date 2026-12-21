"""Catppuccin Mocha for the two human views. Never imported by the prompt."""

import re
import textwrap
import unicodedata

# Foreground only: keep the terminal's own background and transparency.
_HEADING = "203;166;247"  # Mauve
_TIME = "137;180;250"  # Blue
_REMAINING = "148;226;213"  # Teal, also used by Starship and Zellij
_MUTED = "166;173;200"  # Subtext 0
_GOOD = "166;227;161"  # Green
_CAUTION = "250;179;135"  # Peach
_ALERT = "243;139;168"  # Red


def _paint(text, color, *, bold=False):
    weight = "1;" if bold else ""
    return f"\033[{weight}38;2;{color}m{text}\033[0m"


def _paragraph(text, width, color, *, bold=False):
    lines = textwrap.wrap(text, max(1, width), break_on_hyphens=False)
    return "\n".join(_paint(line, color, bold=bold) for line in lines)


def _clip(label, width):
    # Keep a calendar label on one line, even when it contains wide glyphs.
    cells = 0
    for index, char in enumerate(label):
        if not unicodedata.combining(char):
            cells += 2 if unicodedata.east_asian_width(char) in "WF" else 1
        if cells > width - 1:
            return label[:index].rstrip() + "…"
    return label


_STAMP = re.compile(
    r"(\d{4}-\d\d-\d\d)[ T](\d\d:\d\d)(:\d\d(?:\.\d+)?)(Z|[+-]\d\d:\d\d(?::\d\d)?)"
)


def _clock(stamp):
    date, time, seconds, offset = stamp.groups()
    if seconds != ":00":
        time += seconds
    return time, f"{date} {offset}"


def _times(first, last, width):
    # Only share a date and offset when both match, including on DST nights.
    start, date = _clock(first)
    if last:
        end, end_date = _clock(last)
        if date == end_date:
            start += f" – {end}"
        elif len(start + date + end + end_date) + 7 <= width:
            return _times(first, None, width) + " → " + _times(last, None, width)
        else:
            return _times(first, None, width) + "\n→ " + _times(last, None, width - 2)
    gap = "  " if len(start + date) + 2 <= width else "\n"
    return _paint(start, _TIME, bold=True) + gap + _paint(date, _MUTED)


def _event(line, width):
    # Split off just the trusted framing. The opaque label never goes through
    # the field formatter, even if it looks like a warning, timestamp or state.
    span, _, description = line[2:].partition(": ")
    start, _, end = span.partition(" to ")
    first, last = _STAMP.fullmatch(start), _STAMP.fullmatch(end)
    if not first or not last:
        return _clip(line, width)
    label, _, mode = description.rpartition(" (")
    mode = " (" + mode.replace("_", " ")
    title = _clip(label, width - len(mode) - 2)
    times = textwrap.indent(_times(first, last, width - 2), "  ")
    return f"\n  {title}{_paint(mode, _MUTED)}\n{times}"


def _status(value):
    if value in ("mismatch", "failed"):
        return _paint(value, _ALERT, bold=True)
    if value in ("stale", "partial", "unavailable", "disabled", "snoozed"):
        return _paint(value, _CAUTION)
    if value in ("available", "confirmed"):
        return _paint(value, _GOOD)
    if value in ("scheduled", "running"):
        return _paint(value, _TIME)
    return _paint(value, _MUTED)


_DISABLED_TARGET = "Wake target (alarm disabled)"
_TIME_FIELDS = {
    "Waking day",
    "  Prep",
    "  Leave",
    "  Target (wake)",
    "  Target (nap)",
    "  Deadline",
    "  Acknowledged target",
    "  Checked",
    "Planned wake",
    _DISABLED_TARGET,
    "Final deadline",
    "Bedtime target",
}
_DURATIONS = {"Time until wake", "Time until target", "Time-in-bed goal"}
_STATES = {"Timeline", "Planned alarm", "Phone alarm", "Playback"}
_FIELDS = (
    _TIME_FIELDS
    | _DURATIONS
    | _STATES
    | {
        "Usable time",
        "Commitments",
        "  Preparation timing",
    }
)


def _field(key, value, width, column):
    label = key + ":"
    tone = {"Timeline": _HEADING, _DISABLED_TARGET: _CAUTION}.get(key, _MUTED)
    name = _paint(label, tone, bold=tone != _MUTED)
    # Align values in a full pane; in a split, stack longer timestamps as a unit.
    column = max(column, len(label) + 2)
    if column + (24 if key in _TIME_FIELDS else len(value)) > width:
        if len(label) > width:
            name = _paragraph(label, width, tone, bold=tone != _MUTED)
        gap, column = "\n  ", 2
    else:
        gap = " " * (column - len(label))
    room = width - column
    start, _, rest = value.partition(" to ")
    start, _, note = start.partition(" (")
    first = _STAMP.fullmatch(start)
    last = _STAMP.fullmatch(rest)
    if key in _TIME_FIELDS and first and (not rest or last):
        body = _times(first, last, room)
        if note:
            tone = _CAUTION if note == "already past)" else _MUTED
            body += "\n" + _paragraph("(" + note, room, tone)
    elif key in _DURATIONS:
        tone = _TIME if key == "Time-in-bed goal" else _REMAINING
        body = _paint(value, tone, bold=True)
    elif key == "Usable time" and " · prep " in value:
        duration, _, prep = value.partition(" · prep ")
        body = (
            _paint(duration, _REMAINING, bold=True) + " · prep " + _paint(prep, _TIME)
        )
    elif key in _STATES:
        body = _status(value)
    else:
        body = _paragraph(value, room, _MUTED)
    return name + gap + body.replace("\n", "\n" + " " * column)


def terminal_view(text, width):
    """Decorate known rows of the plain report; leave new copy readable."""
    lines = text.splitlines()
    keys = {line.partition(": ")[0] for line in lines} & _FIELDS
    column = max(map(len, keys), default=0) + 3
    if column + 24 > width:
        column = 0
    rows = []
    for line in lines:
        if line.startswith("Today ("):
            zone = line[6:]
            gap = "  " if len(zone) + 7 <= width else "\n"
            rows.append(
                _paint("Today", _HEADING, bold=True) + gap + _paint(zone, _MUTED)
            )
            continue
        if line.startswith("- "):
            rows.append(_event(line, width))
            continue
        key, sep, value = line.partition(": ")
        if key == "Sleep planning unavailable":
            rows.append(_paragraph(key + ":", width, _CAUTION, bold=True))
            rows.append(_paragraph(value, width, _MUTED))
        elif key == "Warning":
            rows.append(_paragraph(line, width, _ALERT, bold=True))
        elif sep and key in _FIELDS:
            if key in ("Timeline", "Time-in-bed goal"):
                rows.append("")
            if key == "Planned alarm":
                rows.append("\n" + _paint("Alarms", _HEADING, bold=True))
            rows.append(_field(key, value, width, column))
        else:
            if line.startswith("A schedule is not"):
                rows.append("")
            rows.append(_paragraph(line, width, _MUTED))
    return "\n".join(rows)
