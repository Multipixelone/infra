"""Local CLI presentation and diagnostic wire output, at frozen read times."""

import json
from unittest.mock import patch

from today_test_support import ASSEMBLY, EXPIRY, WORK, IsolatedCacheCase, read_fixture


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
        raw = (
            read_fixture("valid/phone-mismatch.json")
            .rstrip()
            .replace(b"{\n", '{\n  "extension": "café",\n'.encode(), 1)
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
