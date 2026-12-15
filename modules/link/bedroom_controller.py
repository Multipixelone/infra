"""In-process scene actuator for the existing LedFx 2.2.1 bedroom virtual."""

import json
import logging
import math
import os
import re
import stat
from dataclasses import dataclass
from pathlib import Path
from tempfile import NamedTemporaryFile
from time import monotonic, time

import numpy as np
from voluptuous import Invalid

if __package__ == "ledfx":
    from ledfx.effects import bedroom
else:  # Offline tests import the source file, without patching LedFx.
    import bedroom

LOFT, SEGMENTS, STAIRS = bedroom.LOFT, bedroom.SEGMENTS, bedroom.STAIRS

ROOM = "room-lights"
RUNTIME = Path("/run/user/1000/bedroom-lighting")
MODES = {"day", "night", "wake", "off", "fallback"}
STALE_AFTER = 90
POLL_INTERVAL = 0.5
ACK_INTERVAL = 5
WLED_KEEPALIVE = 0.5  # Prevent realtime mode from timing out on identical frames.
MANUAL_DURATION = 3
MAX_REQUEST_BYTES = 2048
_LOGGER = logging.getLogger(__name__)


@dataclass(frozen=True)
class Request:
    id: str
    mode: str
    at: float
    end: float
    observed: float

    @property
    def scene(self):
        return self.id, self.mode, self.at, self.end


def parse_request(payload, now):
    if not isinstance(payload, dict) or set(payload) != {
        "id",
        "mode",
        "at",
        "end",
        "observed",
    }:
        return None
    request = Request(**payload)
    if not isinstance(request.id, str) or not re.fullmatch(r"[a-f0-9]{32}", request.id):
        return None
    if not isinstance(request.mode, str) or request.mode not in MODES:
        return None
    try:
        if not all(
            type(value) in (int, float) and math.isfinite(value) and value >= 0
            for value in (request.at, request.end, request.observed)
        ):
            return None
    except OverflowError:
        return None
    if request.at > request.end or not 0 <= now - request.observed <= STALE_AFTER:
        return None
    return request


def read_request(path, now):
    try:
        fd = os.open(path, os.O_RDONLY | os.O_NONBLOCK | os.O_NOFOLLOW)
        with os.fdopen(fd, "rb") as file:
            if not stat.S_ISREG(os.fstat(file.fileno()).st_mode):
                return None
            data = file.read(MAX_REQUEST_BYTES + 1)
        if len(data) <= MAX_REQUEST_BYTES:
            return parse_request(json.loads(data), now)
    except (OSError, ValueError, RecursionError):
        pass
    return None


def write_ack(path, request, observed):
    temporary = None
    try:
        with NamedTemporaryFile(
            mode="w", encoding="utf-8", dir=path.parent, delete=False
        ) as file:
            temporary = Path(file.name)
            json.dump(
                {"id": request.id, "mode": request.mode, "observed": observed}, file
            )
            file.write("\n")
        temporary.replace(path)
    finally:
        if temporary is not None:
            temporary.unlink(missing_ok=True)


def _progress(at, end, now):
    if now >= end:
        return 1.0
    if now <= at:
        return 0.0
    return (now - at) / (end - at)


def blend_weight(request, now):
    """Nominal violet mix when no earlier visible transition is known."""
    if request.mode == "night":
        return _progress(request.at, request.end, now)
    if request.mode in {"day", "wake", "fallback"}:
        return 1.0 - _progress(request.at, request.end, now)
    return 0.0


def _layout_matches(virtual):
    cfg = virtual.config
    return (
        tuple(map(tuple, virtual.segments)) == SEGMENTS
        and cfg["mapping"] == "span"
        and cfg["grouping"] == cfg["rows"] == 1
        and cfg["center_offset"] == cfg["rotate"] == 0
        and not cfg["preview_only"]
        and virtual.effective_pixel_count == STAIRS + LOFT
    )


class BedroomController:
    """After startup, run inside the room virtual's existing render/flush lock."""

    def __init__(self, virtual, settings, directory=None):
        if not _layout_matches(virtual):
            raise ValueError("expected the existing reversed 7+133 room-lights span")
        self.virtual = virtual
        self.directory = RUNTIME if directory is None else directory
        self.day = virtual._ledfx.effects.create(
            type="melt", ledfx=virtual._ledfx, config=bedroom.day_config(settings)
        )
        self.day_settings = dict(self.day.config)
        self.night = bedroom.BedroomNight(virtual._ledfx, bedroom.night_config())
        self.night.activate(virtual)
        self.request = None
        self.scene = None
        self.start_weight = None
        self.manual_start = None
        self.applied_weight = None
        self.frame_weight = None
        self.frame = None
        self.next_poll = 0
        self.next_ack = 0
        self.sent = {}

    def assemble_frame(self):
        self.frame = None
        if (
            not _layout_matches(self.virtual)
            or self.virtual.active_effect is not self.day
            or self.day.config != self.day_settings
        ):
            return None
        now, tick = time(), monotonic()
        if tick >= self.next_poll:
            self.request = read_request(self.directory / "request.json", now)
            self.next_poll = tick + POLL_INTERVAL
        request = self.request
        if request is None or not 0 <= now - request.observed <= STALE_AFTER:
            self.applied_weight = None
            self.scene = None
            self.sent.clear()
            return None
        if self.scene != request.scene:
            self.scene = request.scene
            self.start_weight = self.applied_weight
            # The producer encodes manual Day/Night as three-second spans.
            # Deliver them visibly even if polling receives them after end;
            # scheduled Night, Wake and Fallback stay on the absolute clock.
            if (
                self.start_weight is not None
                and request.mode in {"day", "night"}
                and request.end - request.at == MANUAL_DURATION
            ):
                self.manual_start = tick + max(0, request.at - now)
            else:
                self.manual_start = None
            self.next_ack = tick
            self.sent.clear()

        if request.mode == "off":
            self.frame_weight = None
            self.frame = np.zeros((STAIRS + LOFT, 3))
            return self.frame

        target = float(request.mode == "night")
        if self.manual_start is None:
            weight = blend_weight(request, now)
            # Never reverse an already advanced fade or flash Day at 1 AM
            # when the previous selection was already Night (and vice versa).
            if self.start_weight is not None:
                weight = (max if target else min)(weight, self.start_weight)
        else:
            mix = _progress(
                self.manual_start, self.manual_start + MANUAL_DURATION, tick
            )
            weight = self.start_weight * (1.0 - mix) + target * mix
        self.frame_weight = weight

        frame = np.zeros((STAIRS + LOFT, 3))
        if weight < 1.0:
            self.day._render()
            day = bedroom.day_pixels(self.day.get_pixels()).clip(0, 255)
            frame += (1.0 - weight) * day
        if weight > 0.0:
            self.night._render()
            night = self.night.get_pixels().clip(0, 255)
            frame += weight * night
        frame *= self.virtual.config["max_brightness"]
        frame *= self.virtual._ledfx.config["global_brightness"]
        self.frame = frame
        return frame

    def flush(self, frame):
        # Control/calibration and shutdown frames must not bypass the mask or ack.
        request = self.request
        if frame is None or frame is not self.frame or request is None:
            return
        # The frame and request are paired by the virtual render lock. Consume the
        # frame even if the driver raises, so no other caller can acknowledge it.
        self.frame = None
        destinations = {"off": (), "fallback": SEGMENTS[:1]}.get(request.mode, SEGMENTS)
        tick = monotonic()
        applied = True
        for device_id, *_ in destinations:
            # Nanoleaf TCP can block before the WLED dispatch.
            if not 0 <= time() - request.observed <= STALE_AFTER:
                return
            device = self.virtual._ledfx.devices.get(device_id)
            if (
                device is None
                or not device.is_active()
                or device.priority_virtual is not self.virtual
            ):
                self.sent.pop(device_id, None)
                applied = False
                continue
            # Let the pinned virtual's span mapping supply the reversal and
            # destination indices exactly as for its normal flush.
            segments = self.virtual._segments_by_device[device_id]
            data = [
                (frame[start:stop:step], first, last)
                for start, stop, step, first, last in segments
            ]
            quantized = b"".join(
                pixels.astype(np.uint8).tobytes() for pixels, _, _ in data
            )
            previous, sent_at = self.sent.get(device_id, (None, float("-inf")))
            keepalive = device_id == "bedroom" and tick - sent_at >= WLED_KEEPALIVE
            if previous != quantized or keepalive:
                device.update_pixels(self.virtual.id, data)
                self.sent[device_id] = quantized, tick
            # Drivers with datagram output cannot prove physical delivery.
            sender = getattr(device, "subdevice", None)
            if not device.is_online() or (
                sender is not None and not sender.is_online()
            ):
                self.sent.pop(device_id, None)
                applied = False

        now = time()
        if applied:
            self.applied_weight = self.frame_weight
        if (
            applied
            and tick >= self.next_ack
            and request.at <= now
            and 0 <= now - request.observed <= STALE_AFTER
        ):
            self.next_ack = tick + ACK_INTERVAL
            try:
                write_ack(self.directory / "ack.json", request, now)
            except OSError:
                _LOGGER.warning(
                    "Couldn't publish bedroom frame acknowledgement", exc_info=True
                )


def start(ledfx):
    """Attach once, after LedFx has restored every other virtual unchanged."""
    try:
        RUNTIME.mkdir(exist_ok=True)
    except OSError:
        _LOGGER.warning(
            "Couldn't create bedroom lighting runtime directory", exc_info=True
        )
        return

    virtual = ledfx.virtuals.get(ROOM)
    if not getattr(virtual, "_bedroom_managed", False):
        _LOGGER.warning("Bedroom lighting requires an existing %s virtual", ROOM)
        return
    settings = virtual.virtual_cfg
    if settings.get("active") is False:
        _LOGGER.warning(
            "Bedroom virtual is disabled in the existing LedFx configuration"
        )
        return

    for device_id, _, end, _ in SEGMENTS:
        device = ledfx.devices.get(device_id)
        if device is None or device.pixel_count <= end or device.active_virtuals:
            _LOGGER.warning(
                "Bedroom lighting cannot exclusively use the existing %s device",
                device_id,
            )
            return

    try:
        controller = BedroomController(virtual, settings)
        # Install before set_effect starts the render thread. LedFx's ordinary
        # startup transition isn't used by this virtual's own assembler.
        virtual._bedroom_controller = controller
        virtual.set_effect(controller.day)
    except (KeyError, TypeError, ValueError, RuntimeError, Invalid):
        virtual._bedroom_controller = None
        _LOGGER.warning(
            "Could not attach bedroom lighting to the existing virtual", exc_info=True
        )
