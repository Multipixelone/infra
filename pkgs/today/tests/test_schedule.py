"""Offline prompt and progress behavior against isolated synthetic snapshots."""

import json
from datetime import timedelta
from functools import partial
from unittest.mock import patch

import today
import today.__main__ as cli
from today_test_support import WORK, IsolatedCacheCase, read_fixture


class ScheduleCliTests(IsolatedCacheCase):
    def setUp(self):
        super().setUp()
        self.enterContext(
            patch("socket.socket", side_effect=AssertionError("read opened a socket"))
        )

    def run_view(self, flag):
        # Match the existing harness: inject the clock into the real CLI
        # handlers, but keep cache reads and validation on the production path.
        name = flag.removeprefix("--")
        handler = getattr(today, name)
        with patch.object(cli, name, partial(handler, clock=self.clock)):
            status, stdout, stderr = self.invoke(flag)
        self.assertEqual((status, stderr), (0, ""))
        self.assertLessEqual(len(stdout.splitlines()), 1)
        return stdout

    def publish_at(self, payload, instant, *, root_ttl=180, timeline_ttl=180):
        self.clock.set(instant)
        for branch, ttl in ((payload, root_ttl), (payload["timeline"], timeline_ttl)):
            branch["observed_at"] = instant
            expiry = self.clock() + timedelta(seconds=ttl)
            branch["expires_at"] = expiry.isoformat().replace("+00:00", "Z")
        self.seed_cache(json.dumps(payload).encode())

    def test_prompt_counts_to_verified_prep_even_when_compact_has_no_window(self):
        for coverage, raw, compact in (
            ("available", WORK, "4h48 · prep 16:30\n"),
            ("partial", read_fixture("valid/partial.json"), ""),
        ):
            with self.subTest(coverage=coverage):
                self.seed_cache(raw)
                self.assertEqual(self.invoke("--compact"), (0, compact, ""))
                self.assertEqual(self.run_view("--prompt"), "4h48 until prep\n")

    def test_missing_cache_is_silent_without_creating_cache_state(self):
        for flag in ("--prompt", "--progress"):
            with self.subTest(flag=flag):
                self.assertEqual(self.run_view(flag), "")
                self.assertFalse(self.cache_home.exists())

    def test_partial_coverage_keeps_active_event_and_later_verified_prep(self):
        payload = json.loads(read_fixture("valid/partial.json"))
        # At 19:15Z the appointment is underway until 19:30Z. Its preparation
        # is unknown, but the shift still has a verified 21:30Z prep boundary.
        self.publish_at(payload, "2026-12-21T19:15:00Z")
        progress = self.run_view("--progress")
        self.assertIn("Sample unverified appointment", progress)
        self.assertIn("15m left", progress)
        self.assertNotIn("Getting ready", progress)
        self.assertNotIn("Commute", progress)
        self.assertEqual(self.run_view("--prompt"), "2h15 until prep\n")
        self.assertEqual(self.invoke("--compact"), (0, "", ""))

    def test_schedule_views_switch_at_exact_prep_leave_start_and_end(self):
        payload = json.loads(WORK)
        for instant, phase, prompt in (
            ("2026-12-21T21:29:59Z", None, None),
            ("2026-12-21T21:30:00Z", "Getting ready", "42m until leave\n"),
            ("2026-12-21T22:12:00Z", "Commute", "48m until start\n"),
            ("2026-12-21T23:00:00Z", "Sample shift", ""),
            ("2026-12-22T04:00:00Z", None, ""),
        ):
            with self.subTest(instant=instant):
                self.publish_at(payload, instant)
                output = self.run_view("--progress")
                if phase is None:
                    self.assertEqual(output, "")
                else:
                    self.assertIn(phase, output)
                    for other in {"Getting ready", "Commute"} - {phase}:
                        self.assertNotIn(other, output)
                if prompt is not None:
                    self.assertEqual(self.run_view("--prompt"), prompt)

    def test_active_event_progress_shows_remaining_and_advances_the_bar(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"][0]["end_at"] = "2026-12-22T00:00:00Z"
        bars = []
        for instant, remaining in (
            ("2026-12-21T23:30:00Z", "30m left"),
            ("2026-12-21T23:45:00Z", "15m left"),
        ):
            with self.subTest(instant=instant):
                self.publish_at(payload, instant)
                output = self.run_view("--progress")
                self.assertIn("Sample shift", output)
                self.assertIn(remaining, output)
                # Compare the visible remainder of the line after removing
                # the changing duration, without pinning bar width or glyphs.
                bar = output.replace("Sample shift", "").replace(remaining, "").strip()
                self.assertGreater(len(bar), 1)
                bars.append(bar)
        if len(bars) == 2:  # A failed subtest has already reported its assertion.
            self.assertNotEqual(*bars)

    def test_nested_prep_and_event_take_priority_until_parent_resumes(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"].append(
            {
                "id": "nested",
                "label": "Handoff call",
                "mode": "remote",
                "timing": "known",
                "prep_at": "2026-12-21T23:15:00Z",
                "leave_at": None,
                "start_at": "2026-12-21T23:20:00Z",
                "end_at": "2026-12-21T23:40:00Z",
            }
        )
        for instant, active, inactive, prompt in (
            ("2026-12-21T23:14:59Z", "Sample shift", "Handoff call", None),
            (
                "2026-12-21T23:15:00Z",
                "Getting ready",
                "Sample shift",
                "5m until start\n",
            ),
            ("2026-12-21T23:20:00Z", "Handoff call", "Sample shift", ""),
            ("2026-12-21T23:40:00Z", "Sample shift", "Handoff call", ""),
        ):
            with self.subTest(instant=instant):
                self.publish_at(payload, instant)
                output = self.run_view("--progress")
                self.assertIn(active, output)
                self.assertNotIn(inactive, output)
                if active != "Getting ready":
                    self.assertNotIn("Getting ready", output)
                if prompt is not None:
                    self.assertEqual(self.run_view("--prompt"), prompt)

    def test_stale_timeline_and_root_suppress_their_views(self):
        for flag, publication, deadline in (
            ("--prompt", "2026-12-21T16:42:00Z", "2026-12-21T16:43:00Z"),
            ("--progress", "2026-12-21T23:30:00Z", "2026-12-21T23:31:00Z"),
        ):
            for scope in ("root", "timeline"):
                with self.subTest(flag=flag, expired=scope):
                    payload = json.loads(WORK)
                    self.publish_at(
                        payload,
                        publication,
                        root_ttl=60 if scope == "root" else 180,
                        timeline_ttl=60 if scope == "timeline" else 180,
                    )
                    self.assertTrue(self.run_view(flag))
                    self.clock.set(deadline)
                    self.assertEqual(self.run_view(flag), "")

    def test_progress_sanitizes_controls_from_event_label(self):
        payload = json.loads(WORK)
        controls = "\x1b\x07\r\n\t\u202e"
        payload["timeline"]["commitments"][0]["label"] = (
            f"Sample shift{controls}FAKE STATUS"
        )
        self.publish_at(payload, "2026-12-21T23:30:00Z")
        output = self.run_view("--progress")
        self.assertIn("Sample shift", output)
        for control in controls:
            self.assertNotIn(control, output.removesuffix("\n"))
