"""Local CLI presentation and diagnostic wire output, at frozen read times."""

import json
from functools import partial
from unittest.mock import patch

import today
from today_test_support import ASSEMBLY, EXPIRY, WORK, IsolatedCacheCase, read_fixture


def commute_forecast():
    # Synthetic before-work trip from the optional weather advice contract.
    return {
        "version": 1,
        "source": "open_meteo",
        "location_scope": "nyc",
        "observed_at": "2026-12-21T16:41:30Z",
        "expires_at": "2026-12-21T17:11:30Z",
        "windows": [
            {
                "commitment_id": "fixture-c01",
                "kind": "outbound",
                "start_at": "2026-12-21T22:12:00Z",
                "end_at": "2026-12-21T23:00:00Z",
                "max_precipitation_probability_pct": 70,
                "min_apparent_temperature_f": 38,
                "advice": ["raincoat", "layers"],
            }
        ],
    }


def overnight_weather():
    payload = json.loads(WORK)
    payload["weather_advice"] = commute_forecast()
    payload["return_weather_advice"] = {
        **commute_forecast(),
        "windows": [
            {
                "commitment_id": "fixture-c01",
                "kind": "return",
                "evidence": "explicit_plan",
                "commitment_start_at": "2026-12-21T23:00:00Z",
                "commitment_end_at": "2026-12-22T04:00:00Z",
                # A separate plan, not a trip starting when the shift ends.
                "start_at": "2026-12-22T05:15:00Z",
                "end_at": "2026-12-22T06:00:00Z",
                "max_precipitation_probability_pct": 70,
                "min_apparent_temperature_f": 34,
                "advice": ["layers"],
            }
        ],
    }
    return payload


class LocalCliTests(IsolatedCacheCase):
    def setUp(self):
        super().setUp()
        self.enterContext(
            patch("socket.socket", side_effect=AssertionError("read opened a socket"))
        )

    def read_detail(self):
        status, stdout, stderr = self.invoke()
        self.assertEqual((status, stderr), (0, ""))
        return stdout

    def test_json_returns_original_utf8_bytes_even_with_expired_timeline(self):
        # At 16:43 the timeline has expired, but the root and playback have not.
        # Preserve extension fields, formatting and final-newline absence, even
        # when the CLI is writing to a process stream with an ASCII text layer.
        forecast = json.dumps(commute_forecast())
        raw = (
            read_fixture("valid/phone-mismatch.json")
            .rstrip()
            .replace(
                b"{\n",
                f'{{\n  "weather_advice": {forecast},\n  "extension": "café",\n'.encode(),
                1,
            )
        )
        self.seed_cache(raw)
        self.clock.set("2026-12-21T16:43:00Z")
        self.assertEqual(self.invoke("--json", binary_stdout=True), (0, raw, ""))
        self.assertEqual(self.cache_file.read_bytes(), raw)

    def test_local_diagnostics_for_missing_stale_and_invalid_cache_are_redacted(self):
        marker = "synthetic-private-marker"
        invalid = WORK.replace(b'"version": 1', f'"version": "{marker}"'.encode(), 1)
        for reason, body in (("missing", None), ("stale", WORK), ("invalid", invalid)):
            if body is not None:
                self.seed_cache(body)
            self.clock.set(EXPIRY if reason == "stale" else ASSEMBLY)
            for argv in ((), ("--json",)):
                with self.subTest(reason=reason, argv=argv):
                    status, stdout, stderr = self.invoke(
                        *argv, binary_stdout=bool(argv)
                    )
                    self.assertNotEqual(status, 0)
                    self.assertEqual(stdout, b"" if argv else "")
                    self.assertTrue(stderr.strip())
                    self.assertNotIn(marker, stderr)
                    self.assertNotIn(str(self.cache_home), stderr)
                    if reason in ("missing", "stale"):
                        self.assertIn(reason, stderr.lower())
            if body is None:
                self.assertFalse(self.cache_home.exists())
            else:
                self.assertEqual(self.cache_file.read_bytes(), body)

    def test_detail_does_not_infer_free_time_from_incomplete_coverage(self):
        for availability in ("partial", "unavailable"):
            with self.subTest(availability=availability):
                self.seed_cache(read_fixture(f"valid/{availability}.json"))
                text = self.read_detail()
                self.assertIn(f"Timeline: {availability}", text)
                self.assertNotIn("· prep", text)
                self.assertNotIn("Commitments: none", text)
                if availability == "partial":
                    self.assertIn("Sample unverified appointment", text)
                    self.assertIn("Preparation timing: unknown", text)
                    self.assertIn("Sample shift", text)
                else:
                    self.assertIn("Phone alarm: confirmed", text)
                    self.assertIn("Playback: unknown", text)

    def test_detail_preserves_local_dates_and_sanitizes_untrusted_labels(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"][0]["label"] = (
            "Sample shift\x1b[2J\nPlayback: running\u202e"
        )
        self.seed_cache(json.dumps(payload).encode())
        text = self.read_detail()
        self.assertIn("America/New_York", text)
        self.assertIn("4h48 · prep 16:30", text)
        # The UTC end is on December 22, but New York's is still December 21.
        self.assertIn("2026-12-21 18:00", text)
        self.assertIn("2026-12-21 23:00", text)
        self.assertIn("Sample shift", text)
        self.assertNotIn("\x1b", text)
        self.assertNotIn("\u202e", text)
        self.assertFalse(
            any(
                line.lstrip().startswith("Playback: running")
                for line in text.splitlines()
            )
        )
        self.assertIn("Playback: unknown", text.splitlines())

    def test_detail_shows_provider_weather_for_the_known_trip_even_if_partial(self):
        for availability, compact in (
            ("available", "4h48 · prep 16:30\n"),
            ("partial", ""),
        ):
            with self.subTest(availability=availability):
                fixture = "before-work" if availability == "available" else "partial"
                payload = json.loads(read_fixture(f"valid/{fixture}.json"))
                forecast = payload["weather_advice"] = commute_forecast()
                # Forecast cache lifetime is separate from the schedule TTL.
                forecast.update(
                    observed_at="2026-12-21T16:15:30Z",
                    expires_at="2026-12-21T16:45:30Z",
                )
                self.seed_cache(json.dumps(payload).encode())
                text = self.read_detail()
                self.assertIn(f"Timeline: {availability}", text)
                self.assertEqual(text.count("NYC commute forecast"), 1, text)
                section = text.split("NYC commute forecast", 1)[1].split(
                    "\nPlanned alarm:", 1
                )[0]
                self.assertEqual(section.count("Leave "), 1, section)
                departure = section.split("Leave ", 1)[1]
                for part in (
                    "17:12",
                    "Sample shift",
                    "raincoat",
                    "70% precipitation chance",
                    "layers",
                    "feels like 38°F",
                ):
                    self.assertIn(part, departure)
                self.assertLess(departure.index("raincoat"), departure.index("layers"))
                self.assertEqual(self.invoke("--compact"), (0, compact, ""))

    def test_detail_omits_bad_weather_without_rejecting_schedule_or_alarm(self):
        cases = (
            ("absent", None, None, None),
            ("wrong shape", "forecast", "windows", None),
            (
                "malformed observation",
                "forecast",
                "observed_at",
                "2026-12-21T16:41:61Z",
            ),
            (
                "forecast exceeds 30 minutes",
                "forecast",
                "expires_at",
                "2026-12-21T17:11:31Z",
            ),
            (
                "forecast newer than source but not read",
                "forecast",
                "observed_at",
                "2026-12-21T16:42:01Z",
            ),
            (
                "JSON boolean is not a probability",
                "window",
                "max_precipitation_probability_pct",
                True,
            ),
            ("unknown advice code", "window", "advice", ["umbrella"]),
            ("return journey", "window", "kind", "return"),
            ("departure rescheduled", "trip", "leave_at", "2026-12-21T22:20:00Z"),
            (
                "equal instant but different arrival string",
                "trip",
                "start_at",
                "2026-12-21T23:00:00.000Z",
            ),
        )
        self.clock.set("2026-12-21T16:42:02Z")
        for reason, target, key, value in cases:
            with self.subTest(reason=reason):
                payload = json.loads(read_fixture("valid/alarm-evidence.json"))
                if target is not None:
                    forecast = payload["weather_advice"] = commute_forecast()
                    fields = {
                        "forecast": forecast,
                        "window": forecast["windows"][0],
                        "trip": payload["timeline"]["commitments"][0],
                    }
                    fields[target][key] = value
                self.seed_cache(json.dumps(payload).encode())
                text = self.read_detail()
                self.assertNotIn("NYC commute forecast", text)
                self.assertIn("Timeline: available", text)
                self.assertIn("4h47 · prep 16:30", text)
                self.assertIn("Phone alarm: confirmed", text)
                self.assertIn("Playback: running", text)

    def test_forecast_and_schedule_expire_independently_at_read_time(self):
        cutoff = "2026-12-21T16:43:00Z"
        for branch in ("weather_advice", "timeline", "root"):
            with self.subTest(branch=branch):
                payload = json.loads(WORK)
                payload["weather_advice"] = commute_forecast()
                evidence = payload if branch == "root" else payload[branch]
                evidence["expires_at"] = cutoff
                self.seed_cache(json.dumps(payload).encode())
                self.clock.set(ASSEMBLY)
                self.assertIn("NYC commute forecast", self.read_detail())

                self.clock.set(cutoff)
                if branch == "root":
                    status, stdout, stderr = self.invoke()
                    self.assertNotEqual(status, 0)
                    self.assertEqual(stdout, "")
                    self.assertIn("stale", stderr)
                    self.assertEqual(self.compact(), "")
                else:
                    text = self.read_detail()
                    self.assertNotIn("NYC commute forecast", text)
                    if branch == "weather_advice":
                        self.assertIn("Timeline: available", text)
                        self.assertIn("4h47 · prep 16:30", text)
                    else:
                        self.assertIn("Timeline: stale", text)

    def test_weather_ends_at_arrival_not_departure_or_end_of_commitment(self):
        payload = json.loads(WORK)
        for evidence in (payload, payload["timeline"]):
            evidence.update(
                observed_at="2026-12-21T22:59:00Z", expires_at="2026-12-21T23:02:00Z"
            )
        forecast = payload["weather_advice"] = commute_forecast()
        forecast.update(
            observed_at="2026-12-21T22:50:00Z", expires_at="2026-12-21T23:20:00Z"
        )
        self.seed_cache(json.dumps(payload).encode())
        self.clock.set("2026-12-21T22:59:59Z")
        self.assertIn("NYC commute forecast", self.read_detail())
        self.clock.set("2026-12-21T23:00:00Z")
        text = self.read_detail()
        self.assertNotIn("NYC commute forecast", text)
        self.assertIn("Sample shift", text)

    def test_detail_does_not_infer_advice_or_an_all_clear(self):
        payload = json.loads(WORK)
        forecast = payload["weather_advice"] = commute_forecast()
        # Provider policy can differ from both defaults: show the supplied
        # layers code at 60°F, but don't add a raincoat for the wet reading.
        window = forecast["windows"][0]
        window.update(advice=["layers"], min_apparent_temperature_f=60)
        self.seed_cache(json.dumps(payload).encode())
        text = self.read_detail()
        self.assertIn("feels like 60°F", text)
        self.assertNotIn("raincoat", text)
        self.assertNotIn("precipitation chance", text)

        window.update(advice=[], min_apparent_temperature_f=38)
        self.seed_cache(json.dumps(payload).encode())
        text = self.read_detail()
        self.assertNotIn("NYC commute forecast", text)
        self.assertNotIn("all clear", text.lower())

    def test_detail_labels_both_trips_before_leaving_and_keeps_wire_siblings_separate(
        self,
    ):
        raw = json.dumps(overnight_weather()).encode()
        self.seed_cache(raw)
        text = self.read_detail()
        self.assertIn("4h48 · prep 16:30", text)
        heading, marker, forecast = text.partition(
            "NYC commute forecast · Open-Meteo\n"
        )
        self.assertTrue(marker, heading)
        outbound, returning = forecast.split("\nPlanned alarm:", 1)[0].splitlines()
        self.assertIn("Leave 2026-12-21 17:12", outbound)
        self.assertIn("raincoat", outbound)
        self.assertIn("Planned return 2026-12-22 00:15", returning)
        self.assertIn("layers", returning)
        self.assertIn("feels like 34°F", returning)
        self.assertNotIn("raincoat", returning)
        self.assertEqual(self.invoke("--json", binary_stdout=True), (0, raw, ""))

    def test_detail_preserves_the_valid_direction_despite_a_malformed_sibling(self):
        for anchor, invalid in (
            ("commitment_start_at", "2026-12-21T23:00:00.000Z"),
            ("commitment_end_at", "2026-12-22T04:00:00.000Z"),
            ("evidence", "estimated"),
        ):
            with self.subTest(anchor=anchor):
                payload = overnight_weather()
                payload["return_weather_advice"]["windows"][0][anchor] = invalid
                self.seed_cache(json.dumps(payload).encode())
                text = self.read_detail()
                self.assertIn("4h48 · prep 16:30", text)
                self.assertIn("NYC commute forecast", text)
                self.assertIn("raincoat", text)
                self.assertNotIn("Planned return", text)

        payload = overnight_weather()
        payload["weather_advice"]["windows"] = None
        self.seed_cache(json.dumps(payload).encode())
        text = self.read_detail()
        self.assertIn("4h48 · prep 16:30", text)
        self.assertIn("Planned return", text)
        self.assertNotIn("raincoat", text)

    def test_detail_does_not_apply_either_forecasts_deadline_to_its_sibling(self):
        cutoff = "2026-12-21T16:43:00Z"
        for branch, outbound, returning in (
            ("weather_advice", False, True),
            ("return_weather_advice", True, False),
            ("timeline", False, False),
        ):
            with self.subTest(branch=branch):
                payload = overnight_weather()
                payload[branch]["expires_at"] = cutoff
                self.seed_cache(json.dumps(payload).encode())
                self.clock.set(ASSEMBLY)
                pre_cutoff = self.read_detail()
                self.assertIn("Planned return", pre_cutoff)
                self.assertIn("raincoat", pre_cutoff)
                self.clock.set(cutoff)
                text = self.read_detail()
                self.assertEqual("raincoat" in text, outbound, text)
                self.assertEqual("Planned return" in text, returning, text)
                state = "stale" if branch == "timeline" else "available"
                self.assertIn(f"Timeline: {state}", text)

    def test_only_return_survives_outbound_arrival_in_detail_and_cached_briefing(self):
        payload = overnight_weather()
        for source in (payload, payload["timeline"]):
            source.update(
                observed_at="2026-12-21T22:59:00Z", expires_at="2026-12-21T23:02:00Z"
            )
        for branch in ("weather_advice", "return_weather_advice"):
            payload[branch].update(
                observed_at="2026-12-21T22:50:00Z", expires_at="2026-12-21T23:20:00Z"
            )
        self.seed_cache(json.dumps(payload).encode())
        self.clock.set("2026-12-21T23:00:00Z")
        text = self.read_detail()
        self.assertIn("Planned return 2026-12-22 00:15", text)
        self.assertNotIn("raincoat", text)

        # Use the real briefing reader and CLI with only the clock injected.
        with patch(
            "today.__main__.briefing", partial(today.briefing, clock=self.clock)
        ):
            status, briefing, stderr = self.invoke("--briefing")
            self.assertEqual((status, stderr), (0, ""))
            self.assertIn("NYC", briefing)
            self.assertIn("Planned return", briefing)
            self.assertIn("December 22, 12:15 AM", briefing)
            self.assertIn("34 degrees Fahrenheit", briefing)
            self.assertNotIn("Outbound", briefing)
            self.assertNotIn("raincoat", briefing)
            self.assertNotIn("Sample shift", briefing)

            payload["return_weather_advice"]["windows"][0]["advice"] = []
            self.seed_cache(json.dumps(payload).encode())
            detail_without_advice = self.read_detail()
            self.assertEqual(self.invoke("--briefing"), (0, "", ""))

        del payload["return_weather_advice"]
        self.seed_cache(json.dumps(payload).encode())
        self.assertEqual(detail_without_advice, self.read_detail())

    def test_detail_uses_already_published_alarm_evidence_at_each_deadline(self):
        self.seed_cache(read_fixture("valid/phone-mismatch.json"))
        text = self.read_detail()
        self.assertIn("Planned alarm: scheduled", text)
        self.assertIn("Phone alarm: mismatch", text)
        acknowledged = next(
            line for line in text.splitlines() if "Acknowledged target:" in line
        )
        self.assertIn("11:41:00", acknowledged)  # Acknowledged target, not observation.
        self.assertIn("Playback: running", text)

        self.clock.set("2026-12-21T16:42:30Z")  # Plan expires before the phone receipt.
        text = self.read_detail()
        self.assertIn("Planned alarm: stale", text)
        self.assertIn("Phone alarm: stale", text)
        self.assertNotIn("Acknowledged target:", text)
        self.assertIn("Playback: running", text)
        self.assertIn("4h47 · prep 16:30", text)

        self.clock.set("2026-12-21T16:43:00Z")  # Now the timeline expires, too.
        text = self.read_detail()
        self.assertIn("Timeline: stale", text)
        self.assertNotIn("Sample shift", text)
        self.assertNotIn("· prep", text)
        self.assertIn("Playback: running", text)

        self.seed_cache(read_fixture("valid/alarm-evidence.json"))
        self.clock.set("2026-12-21T16:43:20Z")  # Only playback expires in this vector.
        text = self.read_detail()
        self.assertIn("Timeline: available", text)
        self.assertIn("Planned alarm: scheduled", text)
        self.assertIn("Phone alarm: confirmed", text)
        self.assertIn("Playback: stale", text)
        self.assertNotIn("Checked:", text)

        self.seed_cache(read_fixture("valid/rollover-new.json"))
        self.clock.set("2026-12-22T09:00:30Z")  # Phone expires before the plan.
        text = self.read_detail()
        self.assertIn("Planned alarm: scheduled", text)
        self.assertIn("Phone alarm: stale", text)
        self.assertNotIn("Acknowledged target:", text)
        self.assertIn("Playback: unknown", text)
