"""Offline protocol tests using the same LedFx dependencies as bedroom_test.py."""

import json
import sys
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from bedroom_controller import blend_weight, parse_request, read_request, write_ack

NOW = 1_800_000_000
PAYLOAD = {
    "id": "0123456789abcdef" * 2,
    "mode": "night",
    "at": NOW + 10,
    "end": NOW + 30,
    "observed": NOW,
}


class BedroomControllerTest(unittest.TestCase):
    def test_request_rejects_malformed_or_expired_observations(self):
        missing_end = {key: value for key, value in PAYLOAD.items() if key != "end"}
        for payload in (
            [],
            missing_end,
            {**PAYLOAD, "id": PAYLOAD["id"].upper()},
            {**PAYLOAD, "mode": "unknown"},
            {**PAYLOAD, "at": True},
            {**PAYLOAD, "end": float("inf")},
            {**PAYLOAD, "at": NOW + 31},
            {**PAYLOAD, "observed": NOW + 1},
            {**PAYLOAD, "observed": NOW - 91},
        ):
            with self.subTest(payload=payload):
                self.assertIsNone(parse_request(payload, NOW))
        # The age bound applies to the poll observation, not when the scene starts.
        self.assertIsNotNone(parse_request({**PAYLOAD, "observed": NOW - 90}, NOW))

    def test_request_file_missing_partial_then_expires(self):
        with TemporaryDirectory() as directory:
            path = Path(directory) / "request.json"
            self.assertIsNone(read_request(path, NOW))
            path.write_text('{"id":', encoding="utf-8")
            self.assertIsNone(read_request(path, NOW))
            path.write_text(json.dumps(PAYLOAD), encoding="utf-8")
            request = read_request(path, NOW)
            self.assertIsNotNone(request)
            self.assertEqual(request.id, PAYLOAD["id"])
            self.assertIsNone(read_request(path, NOW + 91))

    def test_night_and_wake_blend_in_opposite_directions_and_clamp(self):
        for mode, weights in (("night", [0, 0.5, 1]), ("wake", [1, 0.5, 0])):
            with self.subTest(mode=mode):
                request = parse_request({**PAYLOAD, "mode": mode}, NOW)
                self.assertIsNotNone(request)
                self.assertEqual(
                    [blend_weight(request, now) for now in (NOW, NOW + 20, NOW + 40)],
                    weights,
                )

    def test_ack_atomically_replaces_previous_record(self):
        request = parse_request(PAYLOAD, NOW)
        self.assertIsNotNone(request)
        expected = {"id": PAYLOAD["id"], "mode": "night", "observed": NOW + 12}
        with TemporaryDirectory() as directory:
            path = Path(directory) / "ack.json"
            previous = {"id": "b" * 32, "mode": "day", "observed": NOW}
            path.write_text(json.dumps(previous), encoding="utf-8")
            # An already-open reader must keep seeing the previous complete
            # record, while fresh readers see the replacement.
            with path.open(encoding="utf-8") as already_open:
                write_ack(path, request, NOW + 12)
                self.assertEqual(json.load(already_open), previous)
            self.assertEqual(json.loads(path.read_text(encoding="utf-8")), expected)


if __name__ == "__main__":
    unittest.main()
