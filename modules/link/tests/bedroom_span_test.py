"""Drive bedroom frames with the pinned span mapper and recording devices."""

import json
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from types import SimpleNamespace
from unittest.mock import Mock, patch

import numpy as np
from ledfx.effects import Effect
from ledfx.effects.melt import Melt
from ledfx.virtuals import Virtual

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bedroom_controller as controller
from bedroom_preview import ROOM


class SpanTest(unittest.TestCase):
    def test_real_effects_and_dispatch(self):
        devices = {name: Mock(id=name) for name in ("nanoleaf", "bedroom", "pc")}
        virtual = SimpleNamespace(
            id="room-lights",
            segments=ROOM["segments"],
            _segments=ROOM["segments"],
            config=dict(ROOM["config"], rows=1, preview_only=False, max_brightness=1),
            effective_pixel_count=140,
            _ledfx=SimpleNamespace(
                devices=devices,
                config={"global_brightness": 1},
                effects=SimpleNamespace(create=lambda **kw: Melt(None, kw["config"])),
            ),
        )
        for device in devices.values():
            device.priority_virtual = virtual
            device.type = "recording"
        virtual._segments_by_device = Virtual._segments_by_device.func(virtual)
        with (
            TemporaryDirectory() as directory,
            patch.object(controller, "time", return_value=1000),
            patch.object(controller, "monotonic", return_value=0) as clock,
        ):
            root = Path(directory)
            actuator = controller.BedroomController(virtual, ROOM, root)
            virtual.active_effect = actuator.day
            Effect.activate(actuator.day, virtual)
            actuator.day._lows_power = 0
            self.addCleanup(actuator.day.deactivate)
            self.addCleanup(actuator.night.deactivate)

            def send(mode, at, end):
                clock.return_value += 1
                payload = {
                    "id": f"{clock.return_value:032x}",
                    "mode": mode,
                    "at": at,
                    "end": end,
                    "observed": 1000,
                }
                (root / "request.json").write_text(json.dumps(payload))
                frame = actuator.assemble_frame()
                actuator.flush(frame)
                self.assertEqual(
                    json.loads((root / "ack.json").read_text())["id"], payload["id"]
                )
                return frame

            night = send("night", 0, 900)
            self.assertLess(night.max(), 7)
            for device, pixels in [("nanoleaf", night[:7]), ("bedroom", night[7:])]:
                sent = devices[device].update_pixels.call_args.args[1][0][0]
                np.testing.assert_array_equal(sent, pixels[::-1])
            send("night", 1000, 2800)
            self.assertEqual(actuator.applied_weight, 1)
            send("wake", 700, 1300)
            self.assertEqual(actuator.applied_weight, 0.5)
            devices["bedroom"].update_pixels.reset_mock()
            send("fallback", 700, 1300)
            self.assertEqual(actuator.applied_weight, 0.5)
            devices["bedroom"].update_pixels.assert_not_called()
            devices["nanoleaf"].update_pixels.reset_mock()
            send("off", 1000, 1000)
            for device in devices.values():
                device.update_pixels.assert_not_called()


if __name__ == "__main__":
    unittest.main()
