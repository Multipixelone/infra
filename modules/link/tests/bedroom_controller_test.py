"""Exercise stock REST transactions with no live server or device."""

import base64
import json
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from bedroom import DAY, NIGHT, ROOM, SEGMENTS
from bedroom_controller import EFFECTS, TOOLS, VIRTUAL, Controller


def request(mode, at, end, now):
    return {"id": "a" * 32, "mode": mode, "at": at, "end": end, "observed": now}


def day_effect(reactivity, **config):
    return {**DAY, "config": {**DAY["config"], "reactivity": reactivity, **config}}


def previous_night_effect(**config):
    # Keep the saved 1% preset independent of the current Night preset.
    return {
        "type": "gradient",
        "config": {
            "gradient": (
                "linear-gradient(90deg, rgb(141, 0, 255) 0%, rgb(141, 0, 255) 10%, "
                "rgb(64, 0, 255) 26%, rgb(224, 0, 187) 48%, rgb(160, 0, 240) 66%, "
                "rgb(56, 0, 255) 83%, rgb(141, 0, 255) 100%)"
            ),
            "brightness": 0.01,
            "speed": 1.0,
            "gradient_roll": 0.05,
            "background_color": "#000000",
            "blur": 0,
            **config,
        },
    }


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

    def setUpEvidence(self):
        self.root = Path(self.enterContext(TemporaryDirectory()))
        self.enterContext(patch("bedroom_controller.ROOT", self.root))
        self.socket = self.enterContext(
            patch("bedroom_controller.connect")
        ).return_value.__enter__.return_value
        self.clock = self.enterContext(
            patch("bedroom_controller.time", return_value=132)
        )
        self.room["effect"] = NIGHT
        self.room["config"]["transition_time"] = 0.4
        self.wake = request("wake", 100, 700, 130)
        self.path = self.root / "request.json"
        self.ack = self.root / "ack.json"
        self.path.write_text(json.dumps(self.wake))
        self.controller.update(self.wake, 132)
        self.assertFalse(self.ack.exists())
        self.assertEqual(self.calls[0][2]["hold"], 1400)
        self.room["effect"] = DAY

    def observe(self, now, static=(), missing=()):
        self.clock.return_value = now
        messages = []
        for v in (3, 4):
            for i, name, count in [
                (1, ROOM, 81),
                (2, "nanoleaf", 7),
                (3, "bedroom", 81),
            ]:
                if i in missing:
                    continue
                value = 3 if i in static else v
                data = (
                    [[value] * count, [0] * count, [6] * count]
                    if i == 2
                    else base64.b64encode(bytes([value, 0, 6]) * count).decode()
                )
                messages.append(
                    json.dumps(
                        {
                            "type": "event",
                            "event_type": "visualisation_update",
                            "id": i,
                            "vis_id": name,
                            "is_device": i != 1,
                            "shape": [1, count],
                            "pixels": data,
                        }
                    )
                )
        self.socket.recv.side_effect = [*messages, TimeoutError()]
        self.controller.update(self.wake, now)

    def test_fresh_both_after_idle_poll(self):
        self.setUpEvidence()
        self.observe(134, static=(1, 2, 3))
        self.assertFalse(self.ack.exists())
        self.observe(139)
        self.assertEqual(
            json.loads(self.ack.read_text()),
            {"id": self.wake["id"], "mode": "wake", "observed": 139},
        )
        self.observe(145, static=(2,))
        self.assertEqual(json.loads(self.ack.read_text())["observed"], 139)
        self.observe(149)
        self.assertEqual(json.loads(self.ack.read_text())["observed"], 149)
        self.assertEqual(len(self.calls), 2)

    def test_missing_frozen_replaced_or_wrong_effect(self):
        self.setUpEvidence()
        for i in (1, 2, 3):
            with self.assertRaises(ValueError):
                self.observe(134, missing=(i,))
            self.observe(135, static=(i,))
            self.assertFalse(self.ack.exists())
        self.room["effect"] = NIGHT
        self.observe(136)
        self.assertFalse(self.ack.exists())
        self.room["effect"] = DAY
        self.path.write_text(json.dumps({**self.wake, "id": "b" * 32}))
        self.observe(137)
        self.assertFalse(self.ack.exists())

    def test_legacy_day_does_not_acknowledge_wake(self):
        self.setUpEvidence()
        self.room["effect"] = day_effect(0.3)
        self.observe(139)
        self.assertFalse(self.ack.exists())

    def test_long_night(self):
        for reactivity in (0.8, 0.3):
            with self.subTest(reactivity=reactivity):
                self.room["effect"] = day_effect(reactivity)
                self.calls.clear()
                controller = Controller(self.controller.call)
                for now in range(100, 2000):
                    controller.update(request("night", 100, 1900, now), now)
                self.assertEqual(len(self.calls), 2)
                self.assertEqual(
                    self.calls[0][:2], ("POST", "/api/virtuals_tools/room-lights")
                )
                self.assertEqual(self.calls[0][2]["ramp"], 1800000)
                self.assertEqual(self.calls[0][2]["brightness"], 0.025)
                self.assertEqual(
                    self.calls[1], ("POST", "/api/virtuals/room-lights/effects", NIGHT)
                )
                self.assertEqual(self.calls[1][2]["config"]["brightness"], 0.025)

    def test_migrates_previous_night(self):
        for mode, target in (("night", NIGHT), ("day", DAY)):
            with self.subTest(mode=mode):
                self.room["effect"] = previous_night_effect()
                self.calls.clear()
                controller = Controller(self.controller.call)
                controller.update(request(mode, 100, 103, 100), 100)
                self.assertEqual(self.calls, [("POST", EFFECTS, target)])

    def test_wake_then_fallback_does_not_restart(self):
        self.room["effect"] = NIGHT
        for mode, now in [("wake", 100), ("fallback", 145), ("fallback", 200)]:
            self.controller.update(request(mode, 100, 700, now), now)
        self.assertEqual(len(self.calls), 2)
        self.assertEqual(self.calls[0][1], TOOLS)
        self.assertEqual(self.calls[0][2]["fade"] + self.calls[0][2]["hold"], 600000)
        self.assertEqual(self.calls[1], ("POST", EFFECTS, DAY))
        self.assertEqual(self.calls[1][2]["config"]["reactivity"], 0.8)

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
            ("effect", day_effect(0.3, brightness=0.5)),
            ("effect", day_effect(0.8, brightness=0.5)),
            ("effect", previous_night_effect(speed=2.0)),
        ]:
            original = self.room[key]
            self.room[key] = value
            with self.assertRaises(ValueError):
                self.controller.update(request("night", 100, 1900, 100), 100)
            self.room[key] = original
        self.assertFalse(self.calls)


if __name__ == "__main__":
    unittest.main()
