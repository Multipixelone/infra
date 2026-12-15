"""Render an offline WebP to stdout with LedFx's Python dependencies.

No LedFx server, configuration files, audio device or network access. Top row:
seven panels. Bottom row: 133 LEDs. The sample uses synthetic bass and nominal
brightness/roll, not a measurement of the installed devices.
"""

import argparse
import sys
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np
from bedroom import (
    LOFT,
    NIGHT_LEVEL,
    PALETTES,
    SEGMENTS,
    STAIRS,
    BedroomNight,
    day_config,
    day_pixels,
    night_config,
)
from ledfx.effects import Effect
from ledfx.effects.melt import Melt
from PIL import Image, ImageDraw

ROOM = {
    "id": "room-lights",
    "segments": SEGMENTS,
    "config": {"mapping": "span", "grouping": 1, "center_offset": 0, "rotate": 0},
    "effect": {
        "type": "melt",
        "config": {
            "speed": 0.2,
            "reactivity": 0.3,
            "brightness": 0.43,
            "gradient_roll": 0.15,
            "blur": 0.6,
            "background_color": "#000010",
        },
    },
}


def frames(palette, level, mode, bass, *, night_speed=1):
    virtual = SimpleNamespace(id=ROOM["id"], effective_pixel_count=STAIRS + LOFT)
    day = Melt(None, day_config(ROOM, palette))
    night = BedroomNight(None, night_config(level))
    with (
        patch("time.time_ns", return_value=0) as clock,
        patch("bedroom.monotonic") as timer,
    ):
        # Bypass AudioReactiveEffect.activate: never subscribe to an audio source.
        Effect.activate(day, virtual)
        night.activate(virtual)
        try:
            for tick in range(20 * 60 + 1):
                seconds = tick / 60
                clock.return_value = round(seconds * 1e9)
                timer.return_value = seconds * (night_speed if mode == "night" else 1)
                day._lows_power = bass * np.exp(-9 * (seconds % 0.5))
                day.render()
                if tick % 4:
                    continue
                night.render()
                # Accelerated visual target, not a simulation of REST handoff timing.
                weight = {
                    "day": 0,
                    "night": 1,
                    "fade": seconds / 20,
                    "wake": 1 - seconds / 20,
                }[mode]
                yield (1 - weight) * day_pixels(
                    day.get_pixels()
                ) + weight * night.get_pixels()
        finally:
            day.deactivate()
            night.deactivate()


def draw(frame, gain):
    colors = np.clip(frame * gain, 0, 255).astype(np.uint8).tolist()
    image = Image.new("RGB", (840, 160))
    pen = ImageDraw.Draw(image)
    for i, color in enumerate(reversed(colors[:STAIRS])):
        x = 159 + i * 76
        pen.rounded_rectangle((x, 18, x + 65, 83), 7, fill=tuple(color))
    for i, color in enumerate(reversed(colors[STAIRS:])):
        x = 21 + i * 6
        pen.rectangle((x, 113, x + 5, 139), fill=tuple(color))
    return image


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mode", choices=["day", "night", "fade", "wake"])
    parser.add_argument("--palette", choices=PALETTES, default="blue")
    parser.add_argument("--level", type=float, default=NIGHT_LEVEL)
    parser.add_argument("--silence", action="store_true")
    parser.add_argument(
        "--magnify-night", action="store_true", help="12x preview gain and speed"
    )
    args = parser.parse_args()
    if args.magnify_night and args.mode != "night":
        parser.error("Only Night can be magnified")
    if sys.stdout.isatty():
        parser.error("Redirect stdout to a .webp file")
    data = frames(
        args.palette,
        args.level,
        args.mode,
        0 if args.silence else 0.04,
        night_speed=12 if args.magnify_night else 1,
    )
    images = (draw(frame, 12 if args.magnify_night else 1) for frame in data)
    next(images).save(
        sys.stdout.buffer,
        format="WEBP",
        save_all=True,
        append_images=list(images),
        duration=67,
        loop=1,
        lossless=True,
    )


if __name__ == "__main__":
    main()
