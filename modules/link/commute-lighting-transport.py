"""Optional file relay for the bedroom controller, fed by the alarm daemon's HA poll."""

from __future__ import annotations

import json
import logging
import math
import os
import re
import stat
import tempfile
import time
from collections.abc import Callable
from dataclasses import dataclass
from pathlib import Path
from threading import Event, Thread
from typing import Any

REQUEST_ENTITY = "input_text.bedroom_lighting_request"
ACK_ENTITY = "sensor.bedroom_lighting_ack"
REQUEST_MAX_AGE = 90
ACK_MAX_AGE = 15
_MAX_MESSAGE = 255
_MODES = frozenset({"day", "night", "wake", "off", "fallback"})
_ID = re.compile(r"[0-9a-f]{32}")
_LOG = logging.getLogger(__name__)


@dataclass(frozen=True)
class _Request:
    id: str
    mode: str
    at: float | int
    end: float | int


@dataclass(frozen=True)
class _Sample:
    raw: str | None
    observed: float


@dataclass(frozen=True)
class _Published:
    sample: _Sample
    request: _Request
    first: float


def _finite(value: Any) -> bool:
    try:
        return type(value) in (int, float) and math.isfinite(value)
    except OverflowError:
        return False


def _object(text: str | bytes, keys: set[str]) -> dict[str, Any] | None:
    def no_duplicates(pairs: list[tuple[str, Any]]) -> dict[str, Any]:
        data = dict(pairs)
        if len(data) != len(pairs):
            raise ValueError("duplicate key")
        return data

    try:
        data = json.loads(text, object_pairs_hook=no_duplicates)
    except (ValueError, RecursionError):
        return None
    if not isinstance(data, dict) or set(data) != keys:
        return None
    if not isinstance(data["id"], str) or not _ID.fullmatch(data["id"]):
        return None
    if not isinstance(data["mode"], str) or data["mode"] not in _MODES:
        return None
    return data


def _parse_request(raw: str | None) -> _Request | None:
    if raw is None or not raw.startswith("v1:"):
        return None
    data = _object(raw[3:], {"id", "mode", "at", "end"})
    if data is None or not (_finite(data["at"]) and _finite(data["end"])):
        return None
    if not 0 <= data["at"] <= data["end"]:
        return None
    return _Request(**data)


def _write_request(directory: Path, request: _Request, observed: float) -> None:
    # Same-directory rename is atomic. Do not create the controller's directory.
    payload = {
        "id": request.id,
        "mode": request.mode,
        "at": request.at,
        "end": request.end,
        "observed": observed,
    }
    temp = None
    try:
        with tempfile.NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=directory, prefix=".request-", delete=False
        ) as handle:
            temp = Path(handle.name)
            json.dump(payload, handle, separators=(",", ":"), allow_nan=False)
        temp.replace(directory / "request.json")
    finally:
        if temp is not None:
            temp.unlink(missing_ok=True)


def _read_ack(directory: Path) -> dict[str, Any] | None:
    # Do not follow symlinks or block opening a FIFO in the runtime directory.
    try:
        fd = os.open(
            directory / "ack.json", os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
        )
    except FileNotFoundError:
        return None
    with os.fdopen(fd, "rb") as handle:
        if not stat.S_ISREG(os.fstat(handle.fileno()).st_mode):
            return None
        raw = handle.read(_MAX_MESSAGE + 1)
    if len(raw) > _MAX_MESSAGE:
        return None
    data = _object(raw, {"id", "mode", "observed"})
    return data if data is not None and _finite(data["observed"]) else None


class BedroomLightingTransport:
    """One latest-value slot and two single-flight daemon workers, with no alarm-loop I/O."""

    def __init__(
        self,
        publish_ack: Callable[[dict[str, Any]], bool],
        *,
        directory: Path = Path("/run/user/1000/bedroom-lighting"),
        clock: Callable[[], float] = time.time,
    ) -> None:
        self._publish_ack = publish_ack
        self._directory = directory
        self._clock = clock
        self._stop = Event()
        self._sample: _Sample | None = None
        self._published: _Published | None = None

    def observe(self, raw: object) -> None:
        """Called by the single HA poller. Replace the slot, never queue or wait."""
        state = raw if isinstance(raw, str) and len(raw) <= _MAX_MESSAGE else None
        self._sample = _Sample(state, self._clock())

    def start(self) -> None:
        for name, action in (("request", self._requests), ("ack", self._acks)):
            Thread(name=f"bedroom-lighting-{name}", target=action, daemon=True).start()

    def stop(self) -> None:
        # Best-effort side effects must not delay alarm shutdown.
        self._stop.set()

    def _requests(self) -> None:
        handled: _Sample | None = None
        failed = False
        while not self._stop.is_set():
            sample = self._sample
            if sample is not None and sample is not handled:
                request = _parse_request(sample.raw)
                if (
                    request is None
                    or not 0 <= self._clock() - sample.observed <= REQUEST_MAX_AGE
                ):
                    # Leave the old file to expire based on its last good observation.
                    self._published = None
                    handled = sample
                else:
                    try:
                        _write_request(self._directory, request, sample.observed)
                    except OSError as exc:
                        if not failed:
                            _LOG.warning(
                                "bedroom lighting: request write failed: %s",
                                type(exc).__name__,
                            )
                        failed = True
                    else:
                        failed = False
                        previous = self._published
                        first = self._clock()
                        if (
                            previous is not None
                            and previous.request == request
                            and 0 <= first - previous.sample.observed <= REQUEST_MAX_AGE
                        ):
                            first = previous.first
                        self._published = _Published(sample, request, first)
                        handled = sample
            self._stop.wait(1)

    def _acks(self) -> None:
        last_sent: tuple[float, float] | None = None
        failed = False
        while not self._stop.is_set():
            published = self._published
            if published is not None and published.sample is self._sample:
                try:
                    ack = _read_ack(self._directory)
                    now = self._clock()
                    if (
                        ack is not None
                        and ack["id"] == published.request.id
                        and ack["mode"] == published.request.mode
                        and max(published.first, published.request.at)
                        <= ack["observed"]
                        and 0 <= now - ack["observed"] <= ACK_MAX_AGE
                        and 0 <= now - published.sample.observed <= REQUEST_MAX_AGE
                        and (
                            last_sent is None
                            or published.first != last_sent[0]
                            or ack["observed"] > last_sent[1]
                        )
                        and published.sample is self._sample
                        and not self._stop.is_set()
                    ):
                        sent = self._publish_ack(
                            {
                                "state": ack["id"],
                                "attributes": {
                                    "mode": ack["mode"],
                                    "observed": ack["observed"],
                                },
                            }
                        )
                        if sent:
                            last_sent = (published.first, ack["observed"])
                    failed = False
                except Exception as exc:  # noqa: BLE001 - isolate advisory publisher failures.
                    if not failed:
                        _LOG.warning(
                            "bedroom lighting: ack relay failed: %s", type(exc).__name__
                        )
                    failed = True
            self._stop.wait(1)
