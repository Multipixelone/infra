"""Run the frozen Today v1 oracle without a producer checkout or live clock."""

import json
from datetime import datetime

from today import SchemaError, SemanticError
from today.snapshot import validate_schema, validate_snapshot
from today_test_support import WORK, IsolatedCacheCase, read_fixture


class WireContractTests(IsolatedCacheCase):
    def test_frozen_manifest(self):
        cases = json.loads(read_fixture("cases.json"))
        self.assertTrue(cases)
        for case in cases:
            with self.subTest(case=case["id"], guards=case["guards"]):
                raw = read_fixture(case["file"])
                self.clock.set(case["now"])
                expected = case["expect"]
                if expected["schema_valid"]:
                    validate_schema(raw)
                else:
                    with self.assertRaises(SchemaError):
                        validate_schema(raw)

                if expected["semantic_valid"]:
                    snapshot = validate_snapshot(raw, now=self.clock())
                    freshness = "fresh" if snapshot.fresh(self.clock()) else "expired"
                    for branch in ("phone", "playback"):
                        if branch in expected:
                            effective = getattr(snapshot, f"{branch}_state")(
                                self.clock()
                            )
                            self.assertEqual(effective, expected[branch])
                else:
                    error = SemanticError if expected["schema_valid"] else SchemaError
                    with self.assertRaises(error):
                        validate_snapshot(raw, now=self.clock())
                    freshness = "invalid"
                self.assertEqual(freshness, expected["freshness"])

                # Compact must apply these decisions to the actual bytes on disk.
                self.seed_cache(raw)
                self.assertEqual(self.compact(), expected["compact"])

    def test_hostile_label_cannot_reach_compact_stdout(self):
        payload = json.loads(WORK)
        payload["timeline"]["commitments"][0]["label"] = "\x1b[2J\nnot a prompt\u202e"
        self.seed_cache(json.dumps(payload).encode("utf-8"))
        self.assertEqual(self.invoke("--compact"), (0, "4h48 · prep 16:30\n", ""))

    def test_fractional_timestamps_compare_as_instants(self):
        # A sub-microsecond future observation must not round back to the read
        # clock. Equivalent spellings of the same instant, however, are equal.
        now = datetime.fromisoformat("2026-12-21T16:42:00Z")
        equivalent = WORK.replace(b"16:42:00Z", b"16:42:00.000000000Z")
        validate_snapshot(equivalent, now=now)
        future = WORK.replace(b"16:42:00Z", b"16:42:00.000000001Z")
        with self.assertRaises(SemanticError):
            validate_snapshot(future, now=now)
