"""Stock LedFx presets and per-room oneshot envelopes. No renderer."""

ROOM = "room-lights"
SEGMENTS = (("nanoleaf", 0, 6, True), ("bedroom", 0, 132, True))
STAIRS = 7
LOFT = 133
NIGHT_LEVEL = 0.025
NIGHT_SECONDS = 1800
WAKE_SECONDS = 600
# Cover the stock transition (at most five seconds) during the change.
HOLD_SECONDS = 12


def gradient(colors):
    stops = []
    for pos, color in colors:
        r, g, b = bytes.fromhex(color)
        stops.append(f"rgb({r}, {g}, {b}) {pos}%")
    return f"linear-gradient(90deg, {', '.join(stops)})"


DAY = {
    "type": "melt",
    "config": {
        "gradient": gradient(
            [
                (0, "0000CC"),
                (15, "4200E8"),
                (32, "8000D8"),
                (48, "A000AD"),
                (62, "B80058"),
                (74, "DF0010"),
                (82, "F00000"),
                (92, "6500A8"),
                (100, "0000CC"),
            ]
        ),
        "speed": 0.2,
        "reactivity": 0.8,
        "gradient_roll": 0.15,
        "blur": 0.6,
        # Stock additive background approximates the lifted floor, not the
        # nonlinear Day v2 curve. Brightness applies to the sum.
        "brightness": 0.65,
        "background_color": "#35008c",
        "background_brightness": 1.0,
    },
}
NIGHT = {
    "type": "gradient",
    "config": {
        "gradient": gradient(
            [
                (0, "8D00FF"),
                (10, "8D00FF"),
                (26, "4000FF"),
                (48, "E000BB"),
                (66, "A000F0"),
                (83, "3800FF"),
                (100, "8D00FF"),
            ]
        ),
        "brightness": NIGHT_LEVEL,
        "speed": 1.0,
        "gradient_roll": 0.05,
        "background_color": "#000000",
        "blur": 0,
    },
}


def overlay(ramp, hold, fade):
    # Flash operates after virtual/global scaling. Use a dim absolute RGB
    # value, not the magnification used for the offline preview.
    return {
        "tool": "oneshot",
        "color": "#8d00ff",
        "brightness": NIGHT_LEVEL,
        "ramp": round(ramp * 1000),
        "hold": round(hold * 1000),
        "fade": round(fade * 1000),
    }
