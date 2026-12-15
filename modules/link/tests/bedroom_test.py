"""Offline regression tests using the pinned LedFx effect classes, not its server."""

import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import bedroom
from bedroom_preview import ROOM, draw, frames


class BedroomTest(unittest.TestCase):
    def test_reference(self):
        for palette in bedroom.PALETTES:
            config = bedroom.day_config(ROOM, palette)
            self.assertEqual(
                {k: v for k, v in config.items() if k != "gradient"},
                ROOM["effect"]["config"],
            )
            day = np.stack(list(frames(palette, 0.025, "day", 0.04)))
            self.assertGreater(day[:, :, 0].max(), 50)
            self.assertGreater(day[:, :, 2].max(), 50)
            self.assertLess(day[:, :, 1].max(), 8)
        for change in (
            {"id": "melt"},
            {"segments": bedroom.SEGMENTS[::-1]},
            {"segments": [("nanoleaf", 0, 4, True), bedroom.SEGMENTS[1]]},
        ):
            with self.assertRaises(ValueError):
                bedroom.day_config({**ROOM, **change})

    def test_provisional_day_curve(self):
        samples = np.array([[0, 0, 0], [22.5, 0, 0], [45, 0, 15], [0, 0, 255]])
        np.testing.assert_allclose(
            bedroom.day_pixels(samples),
            [
                [0.31 * 91, 0, 91],
                np.array([0.655, 0, 0.5]) * (91 + 164 * (22.5 / 255) ** 0.65),
                np.array([1, 0, 1 / 3]) * (91 + 164 * (45 / 255) ** 0.65),
                [0, 0, 255],
            ],
        )

    def test_night(self):
        night = np.stack(list(frames("blue", 0.025, "night", 0)))
        self.assertEqual(night.shape, (301, 140, 3))
        np.testing.assert_array_equal(night, list(frames("blue", 0.025, "night", 0.04)))
        self.assertTrue((night[:, :7] == bedroom.STAIR_VIOLET * 0.025).all())
        self.assertFalse(night[:, :, 1].any())
        self.assertLess(night.max(), 7)
        self.assertLess(abs(np.diff(night, axis=0)).max(), 0.12)
        # Independent physical-coordinate reference over all sampled times.
        s = np.arange(301)[:, None] * 12 / 15
        u = np.arange(133) / 132
        v = (
            255
            * 0.025
            * (
                1
                + 0.05 * np.sin(2 * np.pi * (1 - u + s / 127))
                + 0.03 * np.sin(2 * np.pi * (1.7 * (1 - u) - s / 233))
            )
        )
        h = 0.50 + 0.30 * np.sin(2 * np.pi * (1.38 * u + s / 300))
        h += 0.17 * np.sin(2 * np.pi * (2.1 * u - s / 215))
        h = h * (1 - u**12) + 0.35 * u**12
        physical = night[:, 7:][:, ::-1]
        np.testing.assert_allclose(
            physical[:, :, 0], v * np.minimum(1, 0.18 + 1.05 * h)
        )
        np.testing.assert_allclose(
            physical[:, :, 2], v * np.minimum(1, 1.47 - 1.25 * h)
        )
        with self.assertRaises(ValueError):
            bedroom.night_config(1)

    def test_preview_direction(self):
        frame = np.zeros((140, 3))
        frame[:, 0] = np.arange(140)
        image = draw(frame, 1)
        self.assertEqual(
            [
                image.getpixel(p)[0]
                for p in [(180, 50), (640, 50), (22, 120), (816, 120)]
            ],
            [6, 0, 139, 7],
        )

    def test_transition_targets(self):
        def endpoints(mode):
            return list(frames("blue", 0.025, mode, 0))[::300]

        day = endpoints("day")
        night_start = endpoints("night")[0]
        fade, wake = endpoints("fade"), endpoints("wake")
        np.testing.assert_array_equal(fade[0], day[0])
        np.testing.assert_array_equal(wake[1], day[1])
        np.testing.assert_array_equal(wake[0], night_start)
        np.testing.assert_array_equal(fade[1][:7], night_start[:7])


if __name__ == "__main__":
    unittest.main()
