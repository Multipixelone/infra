r"""Opt-in Pass 3 gate for Commonplace 6594aba615f0a2ec491e3647568fdf10e9ac4016.

Run from the infra root with the producer package and its runtime dependencies
on the Python import path (not either source tree):

    "$PRODUCER_PYTHON" -B -P -s pkgs/today/tests/joint_binary.py \
        --producer-package "$PRODUCER_OUT" --today "$TODAY_OUT/bin/today" \
        --faketime-lib "$FAKETIME_OUT/lib/libfaketime.so.1" -v

No daemon/collector startup: the producer's packaged snapshot API gets typed
synthetic inputs only. Each test has a temporary socket and private XDG cache.
The fake wall clock applies only to each child process; transport deadlines
continue to use real monotonic time. Requires a preloadable Linux today runtime.
"""

import argparse
import json
import os
import subprocess
import sys
import unittest
from dataclasses import dataclass, field
from datetime import datetime, timedelta
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Lock

import commutecompass.today as producer
from commutecompass.config import AlarmConfig
from commutecompass.today import (
    AlarmEvidence,
    Commitment,
    PhoneObservation,
    PlannedObservation,
    PlaybackObservation,
    SnapshotStore,
    SourceObservation,
    TodayServer,
    WakingDay,
)
from commutecompass.today.ha import observe_alarm
from commutecompass.today.schema import document_validator

at = datetime.fromisoformat
WORKDAY = at("2026-12-21T16:42:00Z")  # 11:42 EST
PREP = at("2026-12-21T21:30:00Z")
ZONE = "America/New_York"
DAY = WakingDay(at("2026-12-21T09:00:00Z"), at("2026-12-22T09:00:00Z"))
SHIFT = Commitment(
    "synthetic-shift",
    at("2026-12-21T23:00:00Z"),
    at("2026-12-22T04:00:00Z"),
    label="Sample shift",
    mode="in_person",
    prep_at=PREP,
    leave_at=at("2026-12-21T22:12:00Z"),
)


@dataclass
class Clock:
    _now: datetime = WORKDAY
    _lock: Lock = field(default_factory=Lock, init=False)

    def __call__(self):
        with self._lock:
            return self._now

    def set(self, instant):
        with self._lock:
            self._now = instant


def child_env(root, instant, library, *, cache_home=None):
    # Build an allowlist, not an inherited environment: no live HOME, shell
    # hooks, credentials, socket settings or other faketime configuration.
    return {
        "HOME": str(root),
        "XDG_CACHE_HOME": str(root / "cache" if cache_home is None else cache_home),
        "XDG_CONFIG_HOME": str(root / "config"),
        "XDG_DATA_HOME": str(root / "data"),
        "XDG_RUNTIME_DIR": str(root),
        "XDG_STATE_HOME": str(root / "state"),
        "TMPDIR": str(root),
        "LC_ALL": "C",
        "TZ": "UTC",
        "LD_PRELOAD": str(library),
        # An absolute date without @ stops, rather than starts, the clock.
        "FAKETIME": instant.strftime("%Y-%m-%d %H:%M:%S"),
        "FAKETIME_DONT_FAKE_MONOTONIC": "1",
        "FAKETIME_DISABLE_SHM": "1",
        "NO_FAKE_STAT": "1",
    }


class PackagedTodayTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        options = cls.options
        origin = Path(producer.__file__).resolve()
        if not origin.is_relative_to(options.producer_package):
            raise RuntimeError(
                f"Expected packaged producer from {options.producer_package}; got {origin}"
            )
        # Probe the preload independently so a missing/incompatible library is
        # not mistaken for a Today freshness bug. The CLI still runs unchanged.
        code = (
            "from datetime import UTC, datetime\n"
            "from time import monotonic, sleep\n"
            "before = monotonic()\n"
            "first = datetime.now(UTC)\n"
            "sleep(0.02)\n"
            f"assert first.isoformat() == {WORKDAY.isoformat()!r}, first\n"
            "assert datetime.now(UTC) == first, 'wall clock is not frozen'\n"
            "assert monotonic() > before, 'monotonic clock is frozen'\n"
        )
        with TemporaryDirectory(prefix="today-clock-", dir=options.tmp_dir) as tmp:
            probe = subprocess.run(
                [sys.executable, "-I", "-S", "-B", "-c", code],
                cwd=tmp,
                env=child_env(Path(tmp), WORKDAY, options.faketime_lib),
                capture_output=True,
                check=False,
                timeout=5,
            )
        if (probe.returncode, probe.stdout, probe.stderr) != (0, b"", b""):
            raise RuntimeError(
                f"Clock preflight failed ({probe.returncode}): {probe.stdout!r}, {probe.stderr!r}"
            )

    def setUp(self):
        temporary = TemporaryDirectory(prefix="today-bin-", dir=self.options.tmp_dir)
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.root.chmod(0o700)
        self.socket = self.root / "today.sock"
        self.cache = self.root / "cache/commonplace/commutecompass-v1.json"
        self.clock = Clock()
        self.validate_document = document_validator()
        self.store = self.new_store()

    def new_store(self):
        return SnapshotStore(self.clock, validate_document=self.validate_document)

    def publish(self, *, store=None, second_calendar=True, alarm=None):
        now = self.clock()
        deadline = now + timedelta(minutes=3)
        sources = (
            SourceObservation(
                "synthetic-work", now, deadline, commitments=(SHIFT,), covered_day=DAY
            ),
            SourceObservation("synthetic-other", now, deadline, covered_day=DAY)
            if second_calendar
            else SourceObservation("synthetic-other", None, None),
        )
        return (self.store if store is None else store).publish(
            ZONE, sources, alarm=alarm
        )

    def invoke(self, *args, cache_home=None):
        result = subprocess.run(
            [str(self.options.today), *args],
            cwd=self.root,
            env=child_env(
                self.root,
                self.clock(),
                self.options.faketime_lib,
                cache_home=cache_home,
            ),
            capture_output=True,
            check=False,
            timeout=5,
        )
        return result.returncode, result.stdout, result.stderr

    def refresh(self, socket_path=None, *, cache_home=None):
        return self.invoke(
            "refresh",
            "--socket",
            str(self.socket if socket_path is None else socket_path),
            cache_home=cache_home,
        )

    def assertCompact(self, expected):
        stdout = f"{expected}\n".encode() if expected else b""
        self.assertEqual(self.invoke("--compact"), (0, stdout, b""))

    def assertDiagnostic(self, result):
        status, stdout, stderr = result
        self.assertGreater(status, 0, result)
        self.assertEqual(stdout, b"")
        self.assertTrue(stderr, result)
        self.assertNotIn(b"Traceback (most recent call last)", stderr)

    def detail_lines(self):
        status, stdout, stderr = self.invoke()
        self.assertEqual((status, stderr), (0, b""), stdout)
        return stdout.decode("utf-8").splitlines()

    def test_packaged_countdown_clears_at_prep_with_a_fresh_cache(self):
        # The frozen consumer cases and Pass 1 don't exercise the installed
        # wrapper, its clock or zoneinfo across successive fresh publications.
        with TodayServer(self.socket, self.store):
            self.publish()
            self.assertEqual(self.refresh(), (0, b"", b""))
            self.assertCompact("4h48 · prep 16:30")

            self.clock.set(PREP - timedelta(seconds=1))
            near_prep = self.publish()
            self.assertEqual(self.refresh(), (0, b"", b""))
            self.assertCompact("0h00 · prep 16:30")

            self.clock.set(PREP)
            # Do not refresh between these reads: prove a positive, still-fresh
            # countdown disappears at prep, not because publication failed.
            self.assertEqual(self.invoke("--json"), (0, near_prep.body, b""))
            self.assertCompact("")

    def test_packaged_reader_stops_at_original_expiry_during_downtime(self):
        # Pass 1 covers the injected Python reader. Distinct installed processes
        # must preserve the same cache and not rebase expiry on read/refresh.
        with TodayServer(self.socket, self.store):
            original = self.publish()
            self.assertEqual(self.refresh(), (0, b"", b""))
        self.assertFalse(self.socket.exists())

        self.clock.set(original.expires_at - timedelta(seconds=1))
        self.assertDiagnostic(self.refresh())
        self.assertEqual(self.invoke("--json"), (0, original.body, b""))
        status, stdout, stderr = self.invoke("--compact")
        self.assertEqual((status, stderr), (0, b""))
        self.assertTrue(stdout)

        self.clock.set(original.expires_at)
        self.assertCompact("")
        self.assertDiagnostic(self.invoke("--json"))
        self.assertEqual(self.cache.read_bytes(), original.body)

    def test_live_partial_supersedes_complete_and_older_reply_cannot_restore_it(self):
        # Lower-level refresh tests script the wire. This uses the producer's
        # actual downgrade and an independently served old but valid response.
        old_store = self.new_store()
        original = self.publish(store=old_store)
        old_socket = self.root / "old.sock"
        with TodayServer(old_socket, old_store), TodayServer(self.socket, self.store):
            self.assertEqual(self.refresh(old_socket), (0, b"", b""))
            self.assertCompact("4h48 · prep 16:30")

            self.clock.set(at("2026-12-21T16:43:00Z"))
            partial = self.publish(second_calendar=False)
            self.assertEqual(self.refresh(), (0, b"", b""))
            self.assertIn("Timeline: partial", self.detail_lines())
            self.assertCompact("")

            # Control: the same endpoint and clock work against an empty cache.
            # A failure in the main cache cannot be explained by HTTP expiry.
            empty = self.root / "control-cache"
            self.assertEqual(self.refresh(old_socket, cache_home=empty), (0, b"", b""))
            self.assertEqual(
                self.invoke("--json", cache_home=empty), (0, original.body, b"")
            )
            self.assertDiagnostic(self.refresh(old_socket))
            self.assertEqual(self.invoke("--json"), (0, partial.body, b""))
            self.assertCompact("")

    def test_packaged_sleep_shows_legacy_wake_target_without_scheduling_alarm(self):
        # The sleep fixtures start with built wire JSON; exercise the actual
        # HA adapter so a missing next-alarm sensor cannot hide an off target.
        self.clock.set(at("2026-12-22T03:00:00Z"))  # 22:00 EST
        wake = "2026-12-22T10:30:00Z"  # 05:30 EST next morning
        config = AlarmConfig(enabled=True, schedule_contract="legacy")
        states = [
            {"entity_id": config.enabled_entity, "state": "off"},
            {"entity_id": config.wake_utc_entity, "state": wake},
            {"entity_id": config.skipped_utc_entity, "state": "1970-01-01T00:00:00Z"},
        ]
        alarm = observe_alarm(
            states,
            config,
            self.clock(),
            read_started_at=at("2026-12-22T02:59:59Z"),
        )
        with TodayServer(self.socket, self.store):
            published = self.publish(alarm=alarm)
            self.assertEqual(self.refresh(), (0, b"", b""))

        status, stdout, stderr = self.invoke("--sleep", "--goal-minutes", "480")
        self.assertEqual((status, stderr), (0, b""), stdout)
        text = stdout.decode("utf-8")
        self.assertRegex(
            text, r"(?m)^Wake target \(alarm disabled\):.*2026-12-22[ T]05:30"
        )
        self.assertIn("Time until target: 7h30", text.splitlines())
        self.assertIn("Time-in-bed goal: 8h00", text.splitlines())
        self.assertRegex(text, r"(?m)^Bedtime target:.*2026-12-21[ T]21:30")
        self.assertNotIn("Planned wake:", text)
        self.assertNotIn("Time until wake:", text)

        result = self.invoke("--json")
        self.assertEqual(result, (0, published.body, b""))
        evidence = json.loads(result[1])["alarm"]
        self.assertEqual(evidence["planned"]["state"], "disabled")
        self.assertIsNone(evidence["planned"]["wake_at"])
        self.assertEqual(evidence["wake_target"]["wake_at"], wake)
        self.assertIs(evidence["wake_target"]["skip_verified"], True)
        self.assertEqual(evidence["phone"]["state"], "unknown")
        self.assertIsNone(evidence["phone"]["wake_at"])

    def test_packaged_detail_keeps_independent_alarm_evidence(self):
        # Wire fixtures test effective states but not typed evidence crossing
        # real HTTP, cache and the human CLI. Same-minute targets disagree.
        wake = at("2026-12-21T17:15:00Z")
        plan_expiry = at("2026-12-21T16:42:30Z")
        deadline = at("2026-12-21T16:45:00Z")
        alarm = AlarmEvidence(
            planned=PlannedObservation(WORKDAY, plan_expiry, "scheduled", "wake", wake),
            phone=PhoneObservation(
                WORKDAY, deadline, "wake", wake, wake + timedelta(seconds=15)
            ),
            playback=PlaybackObservation(
                WORKDAY,
                deadline,
                "ringing",
                audio_failed=False,
                poll_seconds=10,
                session_id="synthetic-session",
                ring_id="synthetic-ring",
                player="running",
                original_at=at("2026-12-21T16:41:00Z"),
                checked_at=at("2026-12-21T16:41:50Z"),
            ),
        )
        with TodayServer(self.socket, self.store):
            self.publish(alarm=alarm)
            self.assertEqual(self.refresh(), (0, b"", b""))

        detail = self.detail_lines()
        self.assertIn("Planned alarm: scheduled", detail)
        self.assertIn("Phone alarm: mismatch", detail)
        self.assertIn("Playback: running", detail)

        self.clock.set(plan_expiry)
        detail = self.detail_lines()
        self.assertIn("Planned alarm: stale", detail)
        phone = [line for line in detail if line.startswith("Phone alarm: ")]
        self.assertIn(phone, (["Phone alarm: stale"], ["Phone alarm: unknown"]))
        self.assertIn("Playback: running", detail)

        # 90 seconds after the last successful check, not after assembly.
        self.clock.set(at("2026-12-21T16:43:20Z"))
        self.assertIn("Playback: stale", self.detail_lines())
        self.assertCompact("4h46 · prep 16:30")


def main():
    parser = argparse.ArgumentParser(
        usage="%(prog)s --producer-package DIR --today EXE --faketime-lib SO [unittest arguments]"
    )
    parser.add_argument("--producer-package", required=True, type=Path)
    parser.add_argument("--today", required=True, type=Path)
    parser.add_argument("--faketime-lib", required=True, type=Path)
    parser.add_argument(
        "--tmp-dir", type=Path, help="short, writable parent for temporary directories"
    )
    options, test_args = parser.parse_known_args()
    if sys.platform != "linux" or not Path("/proc/self/fd").is_dir():
        parser.error("the producer socket requires Linux procfs")
    options.producer_package = options.producer_package.resolve()
    options.today = options.today.absolute()
    options.faketime_lib = options.faketime_lib.resolve()
    if not options.producer_package.is_dir():
        parser.error("--producer-package must be the producer package output directory")
    if not options.today.is_file() or not os.access(options.today, os.X_OK):
        parser.error("--today must be an executable file")
    if not options.faketime_lib.is_file():
        parser.error("--faketime-lib must be the libfaketime shared library")
    PackagedTodayTests.options = options
    unittest.main(argv=[sys.argv[0], *test_args])


if __name__ == "__main__":
    main()
