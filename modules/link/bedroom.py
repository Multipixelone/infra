"""Bedroom effects in logical span order. Device reversal belongs to LedFx."""

from time import monotonic

import numpy as np
from ledfx.effects import Effect

SEGMENTS = (("nanoleaf", 0, 6, True), ("bedroom", 0, 132, True))
STAIRS = 7
LOFT = 133
STAIR_VIOLET = np.array([42, 0, 76]) * (255 / 76)
NIGHT_LEVEL = 0.025
NIGHT_SECONDS = 30 * 60

# Close the loop in blue; pass through violet rather than white on the return.
PALETTES = {
    "blue": "0000CC 1000FF 4500FF 7800D4 73008D C00024 F00000 4800A8 0000CC",
    "balanced": "0000CC 1800FF 6200FF 8500D0 B00050 EB0018 F00000 5800AD 0000CC",
    "violet": "000088 2500CE 4900CB 6300AC 630075 940031 AC0018 440080 000088",
}


def day_config(room, palette="blue"):
    config = room["config"]
    effect = room["effect"]
    original = effect["config"]
    if not (
        room["id"] == "room-lights"
        and tuple(map(tuple, room["segments"])) == SEGMENTS
        and config["mapping"] == "span"
        and config["grouping"] == 1
        and config["center_offset"] == 0
        and config["rotate"] == 0
        and effect["type"] == "melt"
        and original["speed"] == 0.2
        and original["reactivity"] == 0.3
    ):
        raise ValueError("Unexpected bedroom layout or Melt reference")
    stops = []
    for pos, color in zip(
        (0, 15, 32, 48, 62, 74, 82, 92, 100), PALETTES[palette].split(), strict=True
    ):
        r, g, b = bytes.fromhex(color)
        stops.append(f"rgb({r}, {g}, {b}) {pos}%")
    return {**original, "gradient": f"linear-gradient(90deg, {', '.join(stops)})"}


def day_pixels(pixels):
    """Lift shadows toward indigo and compress peak intensity, not hue."""
    peak = pixels.max(axis=-1, keepdims=True)
    # A dark pixel borrows the background hue. As Melt brightens, its own
    # hue takes over. Only the room's Day layer gets this transfer curve.
    hue = np.divide(
        pixels, peak, out=np.zeros_like(pixels, dtype=float), where=peak > 0
    )
    mix = np.minimum(peak / 45, 1.0)
    color = mix * hue + (1 - mix) * np.array([0.31, 0.0, 1.0])
    return color * (91 + 164 * (peak / 255) ** 0.65)


class BedroomNight(Effect):
    """Non-audio effect. Never blur across the stairs/loft boundary."""

    NAME = "Bedroom Night"
    CATEGORY = "Non-Reactive"

    def on_activate(self, pixel_count):
        if pixel_count != STAIRS + LOFT or self._virtual.id != "room-lights":
            raise ValueError("Expected the complete bedroom span")
        self.position = np.linspace(0, 1, LOFT)

    def render(self):
        # Preserve the original amplitude in logical order. Hue is defined
        # from the physical left edge, after the virtual's strip reversal.
        t = monotonic()
        phase = 2 * np.pi * self.position
        drift = 0.05 * np.sin(phase + 2 * np.pi * t / 127)
        drift += 0.03 * np.sin(1.7 * phase - 2 * np.pi * t / 233)
        v = 255 * (1 + drift)
        u = self.position[::-1]
        h = 0.50 + 0.30 * np.sin(2 * np.pi * (1.38 * u + t / 300))
        h += 0.17 * np.sin(2 * np.pi * (2.1 * u - t / 215))
        h = h * (1 - u**12) + 0.35 * u**12
        self.pixels[:STAIRS] = STAIR_VIOLET
        self.pixels[STAIRS:, 0] = v * np.minimum(1, 0.18 + 1.05 * h)
        self.pixels[STAIRS:, 1] = 0
        self.pixels[STAIRS:, 2] = v * np.minimum(1, 1.47 - 1.25 * h)


def night_config(level=NIGHT_LEVEL):
    if not 0 < level <= 0.04:
        raise ValueError("Night level outside the dim preview range")
    return {
        "brightness": level,
        "background_color": "#000000",
        "blur": 0,
        "flip": False,
        "mirror": False,
    }
