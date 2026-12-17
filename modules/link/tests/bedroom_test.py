"""Stock LedFx effect and native overlay samples, without hardware."""

import sys
import unittest
from pathlib import Path

import numpy as np

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from bedroom_preview import draw, frames


class StockTest(unittest.TestCase):
    def test_night(self):
        night = np.stack(list(frames("night")))
        np.testing.assert_array_equal(night, list(frames("night", 0)))
        self.assertEqual(night.shape, (301, 140, 3))
        self.assertAlmostEqual(night.max(), 6.375, delta=1e-6)
        self.assertGreater(np.ptp(night[:, 7:], axis=0).max(), 0.1)
        self.assertFalse(night[:, :, 1].any())

    def test_day_and_fades(self):
        day = np.stack(list(frames("day")))
        self.assertGreater(abs(day - list(frames("day", 0))).max(), 1)
        # Stock blur attenuates the two outer edges of the span.
        self.assertGreaterEqual(day[:, 2:-2, 2].min(), 90)
        self.assertGreater(day[:, :, 2].min(), 75)
        fade = list(frames("fade"))
        wake = list(frames("wake"))
        np.testing.assert_allclose(fade[0], day[0])
        np.testing.assert_allclose(wake[-1], day[-1])
        self.assertLess(fade[-1].max(), 7)
        self.assertLess(wake[0].max(), 7)
        self.assertGreater(fade[100].max(), fade[220].max())
        self.assertLess(wake[100].max(), wake[220].max())

    def test_direction(self):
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


if __name__ == "__main__":
    unittest.main()
