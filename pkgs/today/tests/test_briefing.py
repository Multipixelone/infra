"""The briefing CLI reads only current local evidence and speaks only on request."""

import io
import json
import subprocess
import wave
from functools import partial
from unittest.mock import patch

import today
import today.__main__ as cli
from test_cli import commute_forecast
from today import speech
from today_test_support import ASSEMBLY, EXPIRY, WORK, IsolatedCacheCase, read_fixture

TITLE = "Synthetic private appointment title"
BRIEFING = ("--briefing",)
SPEAK = ("--briefing", "--speak")


def return_forecast():
    forecast = commute_forecast()
    forecast["windows"] = [
        {
            "commitment_id": "fixture-c01",
            "kind": "return",
            "evidence": "explicit_plan",
            "commitment_start_at": "2026-12-21T23:00:00Z",
            "commitment_end_at": "2026-12-22T04:00:00Z",
            "start_at": "2026-12-22T05:15:00Z",
            "end_at": "2026-12-22T06:00:00Z",
            "max_precipitation_probability_pct": 95,
            "min_apparent_temperature_f": 47,
            "advice": ["layers"],
        }
    ]
    return forecast


class BriefingCliTests(IsolatedCacheCase):
    def setUp(self):
        super().setUp()
        self.enterContext(
            patch.object(cli, "briefing", partial(today.briefing, clock=self.clock))
        )
        self.enterContext(
            patch(
                "socket.socket", side_effect=AssertionError("briefing opened a socket")
            )
        )
        self.which = self.enterContext(
            patch.object(
                speech.shutil,
                "which",
                side_effect=AssertionError("unexpected tool lookup"),
            )
        )
        self.run = self.enterContext(
            patch.object(
                speech.subprocess,
                "run",
                side_effect=AssertionError("unexpected process"),
            )
        )

    def seed_payload(self, payload):
        raw = json.dumps(payload).encode()
        self.seed_cache(raw)
        return raw

    def text(self):
        status, stdout, stderr = self.invoke(*BRIEFING)
        self.assertEqual((status, stderr), (0, ""))
        self.assertNotIn(TITLE, stdout)
        return stdout

    def test_uses_verified_prep_boundary_and_keeps_commitment_title_private(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"][0]["label"] = TITLE
        raw = self.seed_payload(payload)
        text = self.text()
        # The contract's example: 11:42 to 16:30, not until departure or shift start.
        self.assertIn("4 hours 48 minutes of usable time", text)
        self.assertIn("4:30 PM", text)
        self.assertIn("5:12 PM", text)
        self.assertIn("6:00 PM", text)
        self.assertEqual(self.cache_file.read_bytes(), raw)

        self.seed_cache(read_fixture("valid/prep-boundary.json"))
        self.clock.set("2026-12-21T21:30:00Z")
        text = self.text()
        self.assertNotIn("usable time", text.lower())
        self.assertIn("6:00 PM", text)
        self.assertNotIn("Sample shift", text)

    def test_partial_coverage_keeps_known_start_without_claiming_usable_time(self):
        self.seed_cache(read_fixture("valid/partial.json"))
        text = self.text()
        self.assertIn("next known commitment", text.lower())
        self.assertIn("2:00 PM", text)
        for unsupported in (
            "usable time",
            "departure",
            "preparation",
            "sample unverified appointment",
        ):
            self.assertNotIn(unsupported, text.lower())

        # Known trip timing is still useful if a second calendar is unavailable.
        payload = json.loads(WORK)
        payload["timeline"].update(availability="partial", usable_intervals=[])
        self.seed_payload(payload)
        text = self.text()
        self.assertIn("next known commitment", text.lower())
        for time in ("4:30 PM", "5:12 PM", "6:00 PM"):
            self.assertIn(time, text)
        self.assertNotIn("usable time", text.lower())
        self.assertNotIn("Sample shift", text)

    def test_fresh_cache_without_current_facts_is_silent_in_both_modes(self):
        expired_timeline = json.loads(WORK)
        expired_timeline["timeline"]["expires_at"] = "2026-12-21T16:43:00Z"
        expired_timeline["weather_advice"] = commute_forecast()
        expired_timeline["return_weather_advice"] = return_forecast()
        self.clock.set("2026-12-21T16:43:00Z")
        for reason, raw in (
            ("verified empty", read_fixture("valid/empty.json")),
            (
                "unavailable timeline with alarm evidence",
                read_fixture("valid/unavailable.json"),
            ),
            ("expired timeline", json.dumps(expired_timeline).encode()),
        ):
            with self.subTest(reason=reason):
                self.seed_cache(raw)
                self.assertEqual(self.invoke(*BRIEFING), (0, "", ""))
                self.assertEqual(self.invoke(*SPEAK), (0, "", ""))

    def test_unreadable_or_expired_root_is_a_redacted_cli_error_not_speech(self):
        invalid = WORK.replace(b'"version": 1', f'"version": "{TITLE}"'.encode(), 1)
        for reason, raw in (("missing", None), ("invalid", invalid), ("stale", WORK)):
            with self.subTest(reason=reason):
                if raw is not None:
                    self.seed_cache(raw)
                self.clock.set(EXPIRY if reason == "stale" else ASSEMBLY)
                for argv in (BRIEFING, SPEAK):
                    status, stdout, stderr = self.invoke(*argv)
                    self.assertEqual((status, stdout), (1, ""))
                    self.assertTrue(stderr.strip())
                    if reason in ("missing", "stale"):
                        self.assertIn(reason, stderr.lower())
                    self.assertNotIn(TITLE, stderr)
                    self.assertNotIn(str(self.cache_home), stderr)

    def test_bad_flag_combinations_fail_before_reading_or_speaking(self):
        with patch.object(
            today, "read_snapshot", side_effect=AssertionError("read cache")
        ):
            for argv in (
                ("--speak",),
                ("--json", "--speak"),
                ("--briefing", "--compact"),
            ):
                with self.subTest(argv=argv):
                    status, stdout, stderr = self.invoke(*argv)
                    self.assertEqual((status, stdout), (2, ""))
                    self.assertIn("--briefing [--speak]", stderr)

    def test_renders_both_weather_directions_but_omits_unsupported_return(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"][0]["label"] = TITLE
        payload["weather_advice"] = commute_forecast()
        forecast = payload["return_weather_advice"] = return_forecast()
        forecast["expires_at"] = "2026-12-21T16:43:00Z"
        for reason, evidence, now in (
            ("current explicit plan", "explicit_plan", ASSEMBLY),
            ("inferred trip", "inferred", ASSEMBLY),
            ("expired return forecast", "explicit_plan", forecast["expires_at"]),
        ):
            with self.subTest(reason=reason):
                forecast["windows"][0]["evidence"] = evidence
                self.seed_payload(payload)
                self.clock.set(now)
                text = self.text()
                self.assertIn("NYC", text)
                self.assertIn("Open-Meteo", text)
                outbound = [
                    line for line in text.splitlines() if "outbound" in line.lower()
                ]
                self.assertEqual(len(outbound), 1, text)
                for fact in (
                    "5:12 PM",
                    "raincoat",
                    "70 percent",
                    "layers",
                    "38 degrees",
                ):
                    self.assertIn(fact, outbound[0])
                if reason == "current explicit plan":
                    returning = [
                        line for line in text.lower().splitlines() if "return" in line
                    ]
                    self.assertEqual(len(returning), 1, text)
                    for fact in (
                        "planned",
                        "december 22",
                        "12:15 am",
                        "layers",
                        "47 degrees",
                    ):
                        self.assertIn(fact, returning[0])
                    self.assertNotIn("raincoat", returning[0])
                else:
                    self.assertNotIn("return", text.lower())
                    self.assertIn("6:00 PM", text)
                    self.assertIn("of usable time", text)

    def enable_fake_speech(self):
        self.enterContext(patch.object(speech.sys, "platform", "linux"))
        tools = {"espeak-ng": "/fake/espeak-ng", "pw-play": "/fake/pw-play"}
        self.which.side_effect = tools.__getitem__

    def test_speak_sends_the_same_title_free_briefing_to_offline_audio(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"][0]["label"] = TITLE
        self.seed_payload(payload)
        text = self.text()
        self.assertTrue(text.strip())
        self.which.assert_not_called()
        self.run.assert_not_called()
        self.enable_fake_speech()
        samples = b"\x01\x00\xff\xff"
        wav = io.BytesIO()
        with wave.open(wav, "wb") as audio:
            audio.setparams((1, 2, 16000, 0, "NONE", "not compressed"))
            audio.writeframes(samples)
        self.run.side_effect = [
            subprocess.CompletedProcess([], 0, wav.getvalue()),
            None,
        ]
        self.assertEqual(self.invoke(*SPEAK), (0, "", ""))

        synth, player = self.run.call_args_list
        self.assertEqual(synth.args[0][0], "/fake/espeak-ng")
        self.assertIn("--stdin", synth.args[0])
        self.assertNotIn(text.rstrip("\n"), synth.args[0])
        self.assertEqual(synth.kwargs["input"], text.rstrip("\n").encode())
        self.assertEqual(player.args[0][0], "/fake/pw-play")
        self.assertIn("16000", player.args[0])
        self.assertEqual(player.kwargs["input"], samples)

    def test_synth_failure_is_redacted_and_does_not_start_playback(self):
        self.seed_cache(WORK)
        self.enable_fake_speech()
        self.run.side_effect = subprocess.CalledProcessError(
            1, ["espeak-ng"], stderr=TITLE
        )
        status, stdout, stderr = self.invoke(*SPEAK)
        self.assertEqual((status, stdout), (1, ""))
        self.assertTrue(stderr.strip())
        self.assertNotIn(TITLE, stderr)
        self.run.assert_called_once()
