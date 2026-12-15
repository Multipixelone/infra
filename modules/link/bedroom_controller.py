"""Single-room client for an unmodified local LedFx. No pixel or device access."""

import json
import logging
import math
import re
from http.client import HTTPConnection, HTTPException
from pathlib import Path
from time import sleep, time

from bedroom import DAY, HOLD_SECONDS, NIGHT, ROOM, SEGMENTS, overlay

ROOT = Path("/run/user/1000/bedroom-lighting")
VIRTUAL = "/api/virtuals/" + ROOM
EFFECTS = VIRTUAL + "/effects"
TOOLS = "/api/virtuals_tools/" + ROOM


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


class Controller:
    def __init__(self, call=api):
        self.call = call
        self.current = None
        self.cover_until = 0
        self.change_at = None
        self.last_write = -math.inf

    def update(self, request, now):
        if not valid(request, now):
            return
        mode = request["mode"]
        key = (request["id"], mode, request["at"], request["end"])
        # HA's WLED override is authoritative during fallback. Do not restart
        # the same wake fade when the acknowledgement deadline passes.
        if mode in ("wake", "fallback"):
            key = ("wake", request["end"])
        pending = self.change_at is not None and now >= self.change_at
        if key == self.current and not pending:
            return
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
            or (
                effect["type"] == "melt"
                and effect["config"]["speed"] == 0.2
                and effect["config"]["reactivity"] == 0.3
            )
        ):
            raise ValueError("Unexpected room effect")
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
                    self.call(
                        "POST",
                        TOOLS,
                        overlay(0, HOLD_SECONDS, remaining - HOLD_SECONDS),
                    )
                    self.cover_until = request["end"]
                self.last_write = now
                self.call("POST", EFFECTS, target)
        self.current = key
        self.change_at = None
        # The virtual API cannot verify an overlay or both device outputs.
        # Never mint a render acknowledgement: retain HA's guarded fallback.


def main():
    ROOT.mkdir(exist_ok=True)
    controller = Controller()
    while True:
        try:
            with (ROOT / "request.json").open("rb") as source:
                controller.update(json.loads(source.read(2048)), time())
        except FileNotFoundError:
            pass
        except (ValueError, TypeError, KeyError, OverflowError, OSError, HTTPException):
            logging.getLogger(__name__).warning(
                "Bedroom request unavailable; no render acknowledgement"
            )
            sleep(5)
        sleep(1)


if __name__ == "__main__":
    main()
