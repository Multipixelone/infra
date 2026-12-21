"""Explicit, offline speech delivery on Linux; never changes audio settings."""

import io
import shutil
import subprocess
import sys
import wave

from .errors import TodayError


def speak(text):
    if not text:
        return
    if sys.platform != "linux":
        raise TodayError("briefing speech requires a Linux PipeWire session")
    synth = shutil.which("espeak-ng")
    player = shutil.which("pw-play")
    if not synth or not player:
        raise TodayError("briefing speech requires espeak-ng and pw-play")

    try:
        wav = subprocess.run(
            [synth, "--stdin", "--stdout", "-b", "1", "-v", "en-us"],
            input=text.encode("utf-8"),
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            check=True,
            timeout=5,
        ).stdout
        # eSpeak streams a WAV header whose declared length need not be exact.
        # Feed just the samples to PipeWire, with the format from that header.
        with wave.open(io.BytesIO(wav), "rb") as audio:
            if audio.getsampwidth() != 2 or audio.getnchannels() != 1:
                raise TodayError("unexpected briefing speech format")
            samples = audio.readframes(audio.getnframes())
            rate = str(audio.getframerate())
        subprocess.run(
            [
                player,
                "--raw",
                "--format",
                "s16",
                "--channels",
                "1",
                "--rate",
                rate,
                "-",
            ],
            input=samples,
            stdout=subprocess.DEVNULL,
            stderr=subprocess.DEVNULL,
            check=True,
            timeout=120,
        )
    except (OSError, EOFError, wave.Error, subprocess.SubprocessError):
        raise TodayError("cannot play the offline briefing") from None
