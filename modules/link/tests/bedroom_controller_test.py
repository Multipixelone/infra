"""Exercise stock REST transactions with no live server or device."""

import sys
import unittest
from pathlib import Path
from unittest.mock import Mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from bedroom import DAY, NIGHT, ROOM, SEGMENTS
from bedroom_controller import EFFECTS, TOOLS, VIRTUAL, Controller


def request(mode, at, end, now):
    return {"id": "a" * 32, "mode": mode, "at": at, "end": end, "observed": now}


class ControllerTest(unittest.TestCase):
    def setUp(self):
        self.room = {
            "id": ROOM,
            "segments": SEGMENTS,
            "effect": DAY,
            "active": True,
            "streaming": False,
            "config": {
                "mapping": "span",
                "grouping": 1,
                "center_offset": 0,
                "rotate": 0,
                "preview_only": False,
            },
        }
        self.calls = []

        def api(method, path, body=None):
            if method == "GET":
                self.assertEqual(path, "/api/virtuals/room-lights")
                return {ROOM: self.room}
            self.calls.append((method, path, body))

        self.controller = Controller(api)

    def test_long_night(self):
        for now in range(100, 2000):
            self.controller.update(request("night", 100, 1900, now), now)
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(self.calls[0][:2], ("POST", "/api/virtuals_tools/room-lights"))
        self.assertEqual(self.calls[0][2]["ramp"], 1800000)
        self.assertEqual(
            self.calls[1], ("POST", "/api/virtuals/room-lights/effects", NIGHT)
        )

    def test_wake_then_fallback_does_not_restart(self):
        self.room["effect"] = NIGHT
        for mode, now in [("wake", 100), ("fallback", 145), ("fallback", 200)]:
            self.controller.update(request(mode, 100, 700, now), now)
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(self.calls[0][1], TOOLS)
        self.assertEqual(self.calls[0][2]["fade"] + self.calls[0][2]["hold"], 600000)
        self.assertEqual(self.calls[1], ("POST", EFFECTS, DAY))

    def test_manual_cancels_pending_night(self):
        self.controller.update(request("night", 100, 1900, 100), 100)
        self.controller.update(request("day", 200, 203, 200), 200)
        self.controller.update(request("day", 200, 203, 1900), 1900)
        self.assertEqual(self.calls[-1], ("PUT", TOOLS, {"tool": "oneshot"}))
        self.assertEqual(len(self.calls), 2)

    def test_off(self):
        self.controller.update(request("off", 100, 100, 100), 100)
        self.assertEqual(self.calls, [("PUT", VIRTUAL, {"active": False})])

    def test_invalid_observation(self):
        call = Mock()
        for observed in (0, 101, True, float("nan")):
            Controller(call).update(request("wake", 100, 700, observed), 100)
        call.assert_not_called()

    def test_no_takeover(self):
        for key, value in [
            ("id", "pc"),
            ("streaming", True),
            ("segments", SEGMENTS[::-1]),
            ("effect", {"type": "other"}),
        ]:
            original = self.room[key]
            self.room[key] = value
            with self.assertRaises(ValueError):
                self.controller.update(request("night", 100, 1900, 100), 100)
            self.room[key] = original
        self.assertFalse(self.calls)


if __name__ == "__main__":
    unittest.main()
