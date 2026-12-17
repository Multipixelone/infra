"""Stock room control with read-only WebSocket render evidence, not delivery receipts."""

import base64
import json
import logging
import math
import re
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from tempfile import NamedTemporaryFile
from time import monotonic, sleep, time

from bedroom import DAY, HOLD_SECONDS, NIGHT, ROOM, SEGMENTS, overlay
from websockets.exceptions import WebSocketException
from websockets.sync.client import connect

ROOT = Path("/run/user/1000/bedroom-lighting")
VIRTUAL = "/api/virtuals/" + ROOM
EFFECTS = VIRTUAL + "/effects"
TOOLS = "/api/virtuals_tools/" + ROOM
PREVIOUS_DAY = {**DAY, "config": {**DAY["config"], "reactivity": 0.3}}
PREVIOUS_NIGHT = {**NIGHT, "config": {**NIGHT["config"], "brightness": 0.01}}


def api(method, path, body=None):
    conn = HTTPConnection("127.0.0.1", 8888, timeout=2)
    try:
        conn.request(
            method,
            path,
            json.dumps(body) if body else None,
            {"Content-Type": "application/json"},
        )
        response = conn.getresponse()
        if response.status != 200:
            raise ValueError("LedFx rejected room request")
        result = json.loads(response.read(65536))
        if not isinstance(result, dict) or result.get("status") != "success":
            raise ValueError("Unexpected LedFx response")
        return result
    finally:
        conn.close()


def valid(data, now):
    return (
        isinstance(data, dict)
        and set(data) == {"id", "mode", "at", "end", "observed"}
        and isinstance(data["id"], str)
        and re.fullmatch("[a-f0-9]{32}", data["id"])
        and data["mode"] in ("day", "night", "off", "wake", "fallback")
        and all(
            type(data[k]) in (float, int) and math.isfinite(data[k])
            for k in ("at", "end", "observed")
        )
        and 0 <= data["at"] <= now
        and data["at"] <= data["end"]
        and 0 <= now - data["observed"] <= 90
    )


def matches(effect, preset):
    return effect["type"] == preset["type"] and all(
        effect["config"].get(k) == v for k, v in preset["config"].items()
    )


# LedFx 2.2.1 sends visualisation_update, not raw device_update. A room
# preview alone can be pre-overlay or downsampled across the segment boundary.
# Require the room AND separate post-flush device previews. Neither is a
# physical receipt. Subscribe only after applying this particular request.
STREAMS = {1: (ROOM, False, 140), 2: ("nanoleaf", True, 7), 3: ("bedroom", True, 133)}


def pixels(event):
    index = event.get("id")
    if type(index) is not int or index not in STREAMS:
        raise ValueError("Unexpected subscription")
    name, device, length = STREAMS[index]
    if (
        event.get("type") != "event"
        or event.get("event_type") != "visualisation_update"
        or event.get("vis_id") != name
        or event.get("is_device") is not device
    ):
        raise ValueError("Unexpected stream")
    rows, cols = event["shape"]
    if (
        type(rows) is not int
        or type(cols) is not int
        or rows != 1
        or not min(7, length) <= cols <= length
    ):
        raise ValueError("Invalid preview geometry")
    data = event["pixels"]
    if isinstance(data, str):
        frame = base64.b64decode(data, validate=True)
    else:
        if (
            not isinstance(data, list)
            or len(data) != 3
            or not all(
                isinstance(c, list)
                and len(c) == cols
                and all(type(v) is int for v in c)
                for c in data
            )
        ):
            raise ValueError("Invalid preview channels")
        frame = bytes(v for rgb in zip(*data, strict=True) for v in rgb)
    if len(frame) != cols * 3 or not any(frame):
        raise ValueError("Empty or truncated preview")
    return index, frame


def sample():
    # New socket per bounded window: no old subscription, backlog, or frame
    # from an earlier request can survive a reconnect. Keep room control responsive.
    with connect(
        "ws://127.0.0.1:8888/api/websocket",
        proxy=None,
        open_timeout=1,
        close_timeout=0.25,
        max_size=16384,
    ) as ws:
        for index, (name, device, _) in STREAMS.items():
            ws.send(
                json.dumps(
                    {
                        "id": index,
                        "type": "subscribe_event",
                        "event_type": "visualisation_update",
                        "event_filter": {"vis_id": name, "is_device": device},
                    }
                )
            )
        deadline = monotonic() + 1.5
        first = {}
        changed = set()
        while len(changed) < 3 and (remaining := deadline - monotonic()) > 0:
            try:
                event = json.loads(ws.recv(timeout=remaining))
            except TimeoutError:
                break
            if not isinstance(event, dict):
                raise TypeError("Invalid event")
            if event.get("event_type") == "client_id":
                continue
            index, frame = pixels(event)
            previous = first.setdefault(index, frame)
            if len(previous) != len(frame):
                raise ValueError("Preview shape changed")
            if previous != frame:
                changed.add(index)
        if len(first) != 3:
            raise ValueError("Missing bedroom preview")
        return first, changed


def identity(request):
    return tuple(request[k] for k in ("id", "mode", "at", "end"))


def read_request():
    with (ROOT / "request.json").open("rb") as source:
        return json.loads(source.read(2048))


def acknowledge(request, observed):
    latest = read_request()
    if (
        not valid(latest, time())
        or identity(latest) != identity(request)
        or not 0 <= time() - observed <= 5
    ):
        return
    with NamedTemporaryFile(mode="w", dir=ROOT, delete=False) as file:
        json.dump({"id": request["id"], "mode": "wake", "observed": observed}, file)
    Path(file.name).replace(ROOT / "ack.json")


class Controller:
    def __init__(self, call=api):
        self.call = call
        self.current = None
        self.cover_until = 0
        self.change_at = None
        self.last_write = -math.inf
        self.baseline = None
        self.next_sample = 0

    def room(self):
        room = self.call("GET", VIRTUAL)[ROOM]
        config = room["config"]
        if (
            room["id"] != ROOM
            or tuple(map(tuple, room["segments"])) != SEGMENTS
            or config["mapping"] != "span"
            or config["grouping"] != 1
            or config["center_offset"]
            or config["rotate"]
            or config["preview_only"]
            or room["streaming"]
        ):
            raise ValueError("Bedroom span unavailable")
        effect = room["effect"]
        if not (
            matches(effect, NIGHT)
            or matches(effect, PREVIOUS_NIGHT)
            or matches(effect, DAY)
            or matches(effect, PREVIOUS_DAY)
        ):
            raise ValueError("Unexpected room effect")
        return room

    def verify(self, request, now):
        if now < self.next_sample:
            return
        prior, self.baseline = self.baseline, None
        started = monotonic()
        frames, changed = sample()
        observed = time()
        room = self.room()
        if (
            not room["active"]
            or not matches(room["effect"], DAY)
            or monotonic() - started > 4
        ):
            return
        # During the first few dim seconds 8-bit samples may be identical
        # within a window. Compare independent windows, never across requests.
        if prior and 0 < observed - prior[0] <= 8:
            changed.update(
                i
                for i, frame in frames.items()
                if len(frame) == len(prior[1][i]) and frame != prior[1][i]
            )
        if changed == set(STREAMS):
            acknowledge(request, observed)
            self.next_sample = observed + 4
        else:
            self.baseline = (
                prior if prior and observed - prior[0] < 6 else (observed, frames)
            )

    def update(self, request, now):
        if not valid(request, now):
            self.baseline = None
            return
        mode = request["mode"]
        key = identity(request)
        pending = self.change_at is not None and now >= self.change_at
        if key == self.current and not pending:
            if mode == "wake":
                self.verify(request, now)
            return
        self.baseline = None
        self.next_sample = 0
        if (
            mode == "fallback"
            and self.current
            and self.current[1] == "wake"
            and self.current[2:] == key[2:]
        ):
            self.current = key
            return
        room = self.room()
        config = room["config"]
        effect = room["effect"]
        if key != self.current:
            if now < self.cover_until:
                self.call("PUT", TOOLS, {"tool": "oneshot"})
            self.change_at = None
            self.cover_until = 0
        if mode != "off" and now - self.last_write < 5:
            return
        if mode == "off":
            if room["active"]:
                self.call("PUT", VIRTUAL, {"active": False})
        else:
            target = NIGHT if mode == "night" else DAY
            if not room["active"]:
                self.call("PUT", VIRTUAL, {"active": True})
            if not matches(effect, target):
                remaining = request["end"] - now
                if (
                    mode == "night"
                    and request["end"] - request["at"] > 5
                    and remaining > 0
                ):
                    self.call("POST", TOOLS, overlay(remaining, HOLD_SECONDS, 3))
                    self.cover_until = request["end"] + HOLD_SECONDS + 3
                    self.change_at = request["end"]
                    self.current = key
                    return
                if mode in ("wake", "fallback") and remaining > HOLD_SECONDS:
                    hold = min(5, max(0, config.get("transition_time", 5))) + 1
                    self.call(
                        "POST",
                        TOOLS,
                        overlay(0, hold, remaining - hold),
                    )
                    self.cover_until = request["end"]
                self.last_write = now
                self.call("POST", EFFECTS, target)
        self.current = key
        self.change_at = None
        # A subsequent observation window, never the HTTP result, can ack.


def main():
    ROOT.mkdir(exist_ok=True)
    controller = Controller()
    while True:
        try:
            controller.update(read_request(), time())
        except FileNotFoundError:
            pass
        except (
            ValueError,
            TypeError,
            KeyError,
            OverflowError,
            OSError,
            HTTPException,
            WebSocketException,
        ):
            logging.getLogger(__name__).warning(
                "Bedroom request unavailable; no render acknowledgement"
            )
            sleep(5)
        sleep(1)


if __name__ == "__main__":
    main()
