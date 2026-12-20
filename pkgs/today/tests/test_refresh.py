"""Refresh over temporary Unix HTTP sockets and verify the on-disk contract."""

import json
import socket
import stat
from concurrent.futures import ThreadPoolExecutor
from select import select
from threading import Event

from today import SchemaError, TodayError, TransportError
from today_test_support import (
    EXPIRY,
    WORK,
    IsolatedCacheCase,
    peer,
    read_fixture,
    response,
    response_headers,
)

LATER = "2026-12-21T16:43:00Z"
NEWER_WORK = WORK.replace(b"16:42:00Z", b"16:43:00Z").replace(
    b"16:45:00Z", b"16:46:00Z"
)


class RefreshTests(IsolatedCacheCase):
    def publish(self, body):
        with peer(self.socket_path, response(body)):
            return self.refresh()

    def test_publish_original_bytes_privately_and_skip_identical_writes(self):
        self.assertTrue(self.publish(WORK))
        self.assertEqual(stat.S_IMODE(self.cache_dir.stat().st_mode), 0o700)
        self.assertEqual(self.cache_file.read_bytes(), WORK)
        before = self.cache_file.stat()
        self.assertEqual(stat.S_IMODE(before.st_mode), 0o600)
        self.clock.set(LATER)
        self.assertFalse(self.publish(WORK))
        after = self.cache_file.stat()
        self.assertEqual(
            (after.st_ino, after.st_mtime_ns), (before.st_ino, before.st_mtime_ns)
        )
        self.assertEqual(self.cache_file.read_bytes(), WORK)
        self.clock.set(EXPIRY)
        self.assertEqual(self.invoke("--compact"), (0, "", ""))

    def test_unavailable_backend_is_nonzero_and_redacted_without_clobbering_cache(self):
        self.seed_cache(WORK)
        marker = "synthetic private upstream detail"
        raw = response(json.dumps({"version": 1, "error": marker}).encode()).replace(
            b"200 OK", b"503 Service Unavailable", 1
        )
        args = ("refresh", "--socket", str(self.socket_path))
        with peer(self.socket_path, raw):
            unavailable = self.invoke(*args)
        for failure, result in (
            ("503", unavailable),
            ("missing socket", self.invoke(*args)),
        ):
            with self.subTest(failure=failure):
                status, stdout, stderr = result
                self.assertNotEqual(status, 0)
                self.assertEqual(stdout, "")
                self.assertTrue(stderr)
                self.assertNotIn(marker, stderr)
        self.assertEqual(self.cache_file.read_bytes(), WORK)
        self.assertEqual(self.compact(), "4h48 · prep 16:30")

    def test_transport_rejects_invalid_responses_before_publication(self):
        self.seed_cache(WORK)
        self.clock.set(LATER)
        valid = response(NEWER_WORK)
        padded = NEWER_WORK.ljust(65_537, b" ")  # Valid JSON, one byte above the cap.
        cases = {
            "redirect": valid.replace(
                b"200 OK\r\n", b"302 Found\r\nLocation: /v1/today\r\n", 1
            ),
            "missing no-store": valid.replace(b"Cache-Control: no-store\r\n", b"", 1),
            "cacheable": valid.replace(
                b"Cache-Control: no-store", b"Cache-Control: max-age=60", 1
            ),
            "non-JSON media type": valid.replace(b"application/json", b"text/plain", 1),
            "truncated body": valid[:-1],
            "oversized with length": response(padded),
            "oversized without length": (
                b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
                b"Cache-Control: no-store\r\nConnection: close\r\n\r\n" + padded
            ),
        }
        for defect, raw in cases.items():
            with self.subTest(defect=defect), peer(self.socket_path, raw):
                with self.assertRaises(TransportError):
                    self.refresh()
                self.assertEqual(self.cache_file.read_bytes(), WORK)

    def test_trickle_cannot_reset_the_whole_request_deadline(self):
        self.seed_cache(WORK)
        self.clock.set(LATER)
        sent_all = Event()

        def trickle(connection, finished):
            status, headers = response_headers(NEWER_WORK).split(b"\r\n", 1)
            connection.sendall(status + b"\r\n")
            # Headers and body each take less than two seconds, but together
            # take over three. A per-read or per-phase timeout would accept it.
            parts = headers.splitlines(keepends=True) + [
                NEWER_WORK[offset : offset + 256]
                for offset in range(0, len(NEWER_WORK), 256)
            ]
            for part in parts:
                if finished.wait(0.35):
                    return
                connection.sendall(part)
            sent_all.set()

        with peer(self.socket_path, trickle), self.assertRaises(TransportError):
            self.refresh()
        self.assertFalse(sent_all.is_set())
        self.assertEqual(self.cache_file.read_bytes(), WORK)

    def test_strict_json_rejects_ambiguous_or_invalid_wire_bytes(self):
        self.seed_cache(WORK)
        self.clock.set(LATER)
        cases = {
            "duplicate nested key": NEWER_WORK.replace(
                b'"mode":', b'"mode": "in_person", "mode":', 1
            ),
            "non-JSON number in additive field": b'{"extra": NaN,' + NEWER_WORK[1:],
            "invalid UTF-8": NEWER_WORK.replace(
                b"Sample shift", b"Sample \xff shift", 1
            ),
            "extra JSON object": NEWER_WORK + b"{}",
            "malformed JSON": NEWER_WORK.rstrip()[:-1],
            "unsupported version": NEWER_WORK.replace(
                b'"version": 1', b'"version": 2', 1
            ),
        }
        for defect, raw in cases.items():
            with self.subTest(defect=defect):
                with self.assertRaises(SchemaError):
                    self.publish(raw)
                self.assertEqual(self.cache_file.read_bytes(), WORK)

    def test_expired_envelope_cannot_be_published_even_if_newer(self):
        self.seed_cache(WORK)
        self.clock.set("2026-12-21T16:46:00Z")
        with self.assertRaises(TodayError):
            self.publish(NEWER_WORK)
        self.assertEqual(self.cache_file.read_bytes(), WORK)
        self.assertEqual(self.invoke("--compact"), (0, "", ""))

    def test_older_assembly_cannot_replace_high_water_even_after_clock_regression(self):
        self.seed_cache(NEWER_WORK)
        with self.subTest(clock="current"):
            self.clock.set(LATER)
            self.assertTrue(self.compact())
            with self.assertRaises(TodayError):
                self.publish(WORK)  # Both snapshots are fresh.
            self.assertEqual(self.cache_file.read_bytes(), NEWER_WORK)
        with self.subTest(clock="regressed before last assembly"):
            self.clock.set("2026-12-21T16:42:30Z")
            self.assertEqual(self.compact(), "")
            with self.assertRaises(TodayError):
                self.publish(WORK)  # Only the incoming snapshot is fresh.
            self.assertEqual(self.cache_file.read_bytes(), NEWER_WORK)

    def test_equal_time_conflict_then_newer_partial_and_unavailable_replacement(self):
        self.seed_cache(WORK)
        partial = read_fixture("valid/partial.json")
        with self.assertRaises(TodayError):
            self.publish(
                partial
            )  # Frozen fixture shares the complete snapshot's assembly.
        self.assertEqual(self.cache_file.read_bytes(), WORK)
        self.assertEqual(self.compact(), "4h48 · prep 16:30")

        self.clock.set(LATER)
        newer_partial = partial.replace(b"16:42:00Z", b"16:43:00Z")
        self.assertTrue(self.publish(newer_partial))
        self.assertEqual(self.cache_file.read_bytes(), newer_partial)
        self.assertEqual(
            self.compact(), ""
        )  # Still before the prior root/timeline expiry.

        # Refresh a complete cache again, then independently exercise a fresh 200
        # that reports total timeline loss rather than a 503 or an empty free day.
        self.seed_cache(WORK)
        unavailable = json.loads(read_fixture("valid/unavailable.json"))
        unavailable["observed_at"] = (
            LATER  # Preserve the independent alarm observations.
        )
        newer_unavailable = json.dumps(unavailable).encode("utf-8")
        self.assertTrue(self.publish(newer_unavailable))
        self.assertEqual(self.cache_file.read_bytes(), newer_unavailable)
        self.assertEqual(self.compact(), "")

    def test_readers_during_refresh_and_other_writer_cannot_fetch(self):
        self.seed_cache(WORK)
        self.clock.set(LATER)
        fetching, release = Event(), Event()

        def stalled_reply(connection, finished):
            fetching.set()
            if not release.wait(4):
                raise AssertionError("test did not release the writer")
            connection.sendall(response(NEWER_WORK))

        alternate = self.root / "second.sock"
        with (
            self.cache_file.open("rb") as old_file,
            socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as second_peer,
            peer(self.socket_path, stalled_reply),
            ThreadPoolExecutor(max_workers=4) as workers,
        ):
            second_peer.bind(str(alternate))
            second_peer.listen(1)
            writer = workers.submit(self.refresh)
            try:
                self.assertTrue(
                    fetching.wait(1), "refresh did not reach the fixture peer"
                )
                contender = workers.submit(self.refresh, alternate)
                readers = [workers.submit(self.compact) for _ in range(2)]
                for reader in readers:
                    self.assertEqual(reader.result(timeout=1), "4h47 · prep 16:30")
                with self.assertRaises(TodayError):
                    contender.result(timeout=1)
                self.assertEqual(select([second_peer], [], [], 0)[0], [])
            finally:
                release.set()
            self.assertTrue(writer.result(timeout=3))
            self.assertEqual(self.cache_file.read_bytes(), NEWER_WORK)
            self.assertEqual(
                old_file.read(), WORK
            )  # Already-open readers keep the old inode.
