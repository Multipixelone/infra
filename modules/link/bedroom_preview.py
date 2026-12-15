"""Offline samples of pinned stock effects and Flash, not a live API client."""

import argparse
import sys
from types import SimpleNamespace
from unittest.mock import patch

import numpy as np
from bedroom import (
    DAY,
    HOLD_SECONDS,
    LOFT,
    NIGHT,
    NIGHT_SECONDS,
    ROOM,
    STAIRS,
    WAKE_SECONDS,
    overlay,
)
from ledfx.color import parse_color
from ledfx.effects import Effect
from ledfx.effects.gradient import TemporalGradientEffect
from ledfx.effects.melt import Melt
from ledfx.effects.oneshots.oneshot import Flash
from PIL import Image, ImageDraw


def frames(mode, bass=0.04, night_speed=1):
    virtual = SimpleNamespace(id=ROOM, effective_pixel_count=STAIRS + LOFT)
    day = Melt(None, DAY["config"].copy())
    night = TemporalGradientEffect(None, NIGHT["config"].copy())
    with (
        patch("time.time_ns", return_value=0) as clock,
        patch("timeit.default_timer", return_value=0) as timer,
        patch("ledfx.effects.temporal.Thread"),
    ):
        # Drive the stock 10 Hz temporal loop deterministically without a
        # background thread or microphone. Only the overlay clock is compressed.
        Effect.activate(day, virtual)
        night.activate(virtual)
        envelope = None
        if mode in ("fade", "wake"):
            env = (
                overlay(NIGHT_SECONDS, HOLD_SECONDS, 3)
                if mode == "fade"
                else overlay(0, HOLD_SECONDS, WAKE_SECONDS - HOLD_SECONDS)
            )
            envelope = Flash(
                parse_color(env["color"]),
                env["ramp"],
                env["hold"],
                env["fade"],
                env["brightness"],
            )
        step = 0
        try:
            for tick in range(1201):
                seconds = tick / 60
                clock.return_value = round(seconds * 1e9)
                day._lows_power = bass * np.exp(-9 * (seconds % 0.5))
                day.render()
                if tick % 4:
                    continue
                elapsed = seconds
                if mode == "fade":
                    elapsed = seconds * (NIGHT_SECONDS + HOLD_SECONDS + 3) / 20
                elif mode == "wake":
                    elapsed = seconds * WAKE_SECONDS / 20
                use_night = mode == "night" or (
                    mode == "fade" and elapsed >= NIGHT_SECONDS
                )
                if use_night:
                    phase = (
                        seconds * night_speed
                        if mode == "night"
                        else elapsed - NIGHT_SECONDS
                    )
                    while step <= int(phase * 10):
                        night.effect_loop()
                        step += 1
                frame = np.clip((night if use_night else day).get_pixels(), 0, 255)
                if envelope:
                    timer.return_value = max(1e-6, elapsed)
                    envelope.update()
                    envelope.apply(frame, 0, len(frame))
                yield frame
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
    parser.add_argument("--silence", action="store_true")
    parser.add_argument(
        "--magnify-night", action="store_true", help="12x preview gain and speed"
    )
    args = parser.parse_args()
    if args.magnify_night and args.mode != "night":
        parser.error("Only Night can be magnified")
    if sys.stdout.isatty():
        parser.error("Redirect stdout to a .webp file")
    gain = 12 if args.magnify_night else 1
    images = (
        draw(frame, gain)
        for frame in frames(args.mode, 0 if args.silence else 0.04, gain)
    )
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
