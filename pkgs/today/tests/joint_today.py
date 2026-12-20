"""Opt-in Pass 1 gate with the real synthetic CommuteCompass producer."""

import json
import unittest
from datetime import datetime
from pathlib import Path

from commutecompass.today import (
    Commitment,
    SnapshotStore,
    SourceObservation,
    TodayServer,
    waking_day,
)
from jsonschema import Draft202012Validator
from today_test_support import EXPIRY, IsolatedCacheCase


class JointTodayTests(IsolatedCacheCase):
    def test_typed_shift_survives_get_refresh_and_compact_until_original_expiry(self):
        schema_path = Path(__file__).resolve().parents[1] / "today/today.schema.json"
        schema = json.loads(schema_path.read_bytes())
        validator = Draft202012Validator(
            schema, format_checker=Draft202012Validator.FORMAT_CHECKER
        )
        store = SnapshotStore(self.clock, validate_document=validator.validate)
        zone = "America/New_York"
        at = datetime.fromisoformat
        shift = Commitment(
            "synthetic-shift",
            at("2026-12-21T23:00:00Z"),
            at("2026-12-22T04:00:00Z"),
            label="Sample shift",
            mode="in_person",
            prep_at=at("2026-12-21T21:30:00Z"),
            leave_at=at("2026-12-21T22:12:00Z"),
        )
        source = SourceObservation(
            "synthetic-calendar",
            self.clock(),
            at(EXPIRY),
            commitments=(shift,),
            covered_day=waking_day(self.clock(), zone),
        )
        with TodayServer(self.socket_path, store):
            published = store.publish(zone, (source,))
            self.assertEqual(
                self.invoke("refresh", "--socket", str(self.socket_path)), (0, "", "")
            )
            self.assertEqual(self.cache_file.read_bytes(), published.body)
            self.assertEqual(self.invoke("--compact"), (0, "4h48 · prep 16:30\n", ""))

        self.assertFalse(self.socket_path.exists())
        # A failed refresh just before expiry must not clear or renew the cache.
        before = self.cache_file.stat()
        self.clock.set("2026-12-21T16:44:59Z")
        status, stdout, stderr = self.invoke(
            "refresh", "--socket", str(self.socket_path)
        )
        self.assertNotEqual(status, 0)
        self.assertEqual(stdout, "")
        self.assertTrue(stderr)
        self.assertEqual(self.invoke("--compact"), (0, "4h45 · prep 16:30\n", ""))
        self.clock.set(EXPIRY)
        self.assertEqual(self.invoke("--compact"), (0, "", ""))
        self.assertEqual(self.cache_file.read_bytes(), published.body)
        after = self.cache_file.stat()
        self.assertEqual(
            (after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns)
        )


if __name__ == "__main__":
    unittest.main()
