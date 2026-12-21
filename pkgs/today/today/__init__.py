"""Refresh and read the local CommuteCompass Today v1 snapshot."""

from datetime import datetime

from . import cache
from .errors import SchemaError, SemanticError, TodayError, TransportError
from .snapshot import UTC, _validate_wire_snapshot, validate_snapshot

__all__ = [
    "SchemaError",
    "SemanticError",
    "TodayError",
    "TransportError",
    "briefing",
    "compact",
    "detail",
    "json_snapshot",
    "progress",
    "prompt",
    "read_snapshot",
    "refresh",
    "sleep",
]


def _utc_now():
    return datetime.now(UTC)


def read_snapshot(*, cache_home=None, clock=_utc_now):
    """Read a validated snapshot without modifying the cache or fetching.

    `cache_home` is the base (the equivalent of XDG_CACHE_HOME), and `clock`
    returns an aware UTC datetime. Expired snapshots remain structurally valid;
    callers must use the snapshot's freshness methods before displaying them.
    """
    with cache.directory(cache_home) as directory:
        raw = cache.read(directory)
    return validate_snapshot(raw, now=clock())


def compact(*, cache_home=None, clock=_utc_now):
    """Return a current countdown or an empty string; never fetch or lock."""
    try:
        return read_snapshot(cache_home=cache_home, clock=clock).compact(clock())
    except TodayError:
        return ""


def _read_current(cache_home, clock):
    snapshot = read_snapshot(cache_home=cache_home, clock=clock)
    now = clock()
    if not snapshot.fresh(now):
        raise TodayError("cached snapshot is stale")
    return snapshot, now


def prompt(*, cache_home=None, clock=_utc_now):
    """Return a countdown to the next known milestone, or an empty string."""
    from .schedule import render_prompt

    try:
        return render_prompt(*_read_current(cache_home, clock))
    except TodayError:
        return ""


def progress(*, cache_home=None, clock=_utc_now):
    """Return one line for the active activity, or an empty string."""
    from .schedule import render_progress

    try:
        return render_progress(*_read_current(cache_home, clock))
    except TodayError:
        return ""


def sleep(*, cache_home=None, clock=_utc_now, goal_minutes=None):
    """Return a local wake plan and optional elapsed time-in-bed target."""
    from .schedule import render_sleep

    if goal_minutes is not None and (
        type(goal_minutes) is not int or not 1 <= goal_minutes <= 1440
    ):
        raise TodayError("goal minutes must be a whole number from 1 to 1440")
    snapshot, now = _read_current(cache_home, clock)
    return render_sleep(snapshot, now, goal_minutes)


def briefing(*, cache_home=None, clock=_utc_now):
    """Return a title-free briefing from a fresh cache, without fetching."""
    from .morning import render_briefing

    return render_briefing(*_read_current(cache_home, clock))


def detail(*, cache_home=None, clock=_utc_now):
    """Return human-readable detail from a fresh local snapshot, without fetching."""
    from .presentation import render_detail

    snapshot, now = _read_current(cache_home, clock)
    return render_detail(snapshot, now)


def json_snapshot(*, cache_home=None, clock=_utc_now):
    """Return the original fresh wire bytes; individual branches may be stale."""
    snapshot, _ = _read_current(cache_home, clock)
    return snapshot.raw


def refresh(*, socket_path=None, cache_home=None, clock=_utc_now):
    """Publish a fresh wire snapshot; return False for a byte-identical no-op.

    Failures raise TodayError. The injected UTC clock is for validation only;
    HTTP always uses its own absolute deadline on the monotonic clock.
    """
    from .transport import DEFAULT_SOCKET, fetch

    with (
        cache.directory(cache_home, create=True) as directory,
        cache.writer_lock(directory),
    ):
        raw = fetch(DEFAULT_SOCKET if socket_path is None else socket_path)
        now = clock()
        snapshot = validate_snapshot(raw, now=now)
        if not snapshot.fresh(now):
            raise TodayError("fetched snapshot is expired")

        def ensure_current():
            if not snapshot.fresh(clock()):
                raise TodayError("fetched snapshot is no longer current")

        try:
            # A valid prior file remains the high-water mark after expiry
            # or a wall-clock regression, even if readers cannot use it.
            previous = _validate_wire_snapshot(cache.read(directory))
        except (
            cache.MissingCache,
            cache.OversizedCache,
            SchemaError,
            SemanticError,
        ):
            previous = None
        if previous is not None:
            if snapshot.assembly < previous.assembly:
                raise TodayError("fetched snapshot is older than cache")
            if snapshot.assembly == previous.assembly:
                if raw != previous.raw:
                    raise TodayError(
                        "fetched snapshot conflicts with cache at the same assembly time"
                    )
                ensure_current()
                return False

        cache.publish(directory, raw, ensure_current)
        return True
