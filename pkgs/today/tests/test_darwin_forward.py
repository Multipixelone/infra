"""Exercise the Darwin supervisor with synthetic clocks and subprocesses."""

import os
import socket
import stat
import subprocess
import unittest
from contextlib import redirect_stderr
from importlib.util import module_from_spec, spec_from_file_location
from io import StringIO
from itertools import pairwise
from pathlib import Path
from tempfile import TemporaryDirectory
from unittest.mock import Mock, call, patch

_spec = spec_from_file_location(
    "darwin_forward", Path(__file__).resolve().parents[1] / "darwin-forward.py"
)
forward = module_from_spec(_spec)
_spec.loader.exec_module(forward)

SSH = "/synthetic/bin/ssh"
TODAY = "/synthetic/bin/today"


class ForwardClock:
    def __init__(self, events):
        self.tick = 0.0
        self.wall_offset = 1_000_000
        self.reads = 0
        self.events = iter(events)
        self.pending = next(self.events, None)

    def monotonic(self):
        self.reads += 1
        if self.reads > 10_000:
            raise AssertionError("supervisor did not finish in bounded simulated time")
        return self.tick

    def time(self):
        return self.wall_offset + self.monotonic()

    def sleep(self, seconds):
        self.tick = round(self.tick + seconds, 3)
        while self.pending is not None and self.pending[0] <= self.tick:
            _, action = self.pending
            self.pending = next(self.events, None)
            action()

    def resume(self):
        # Simulate two minutes of suspend that the monotonic clock didn't count.
        self.wall_offset += 120


class DarwinForwardTests(unittest.TestCase):
    def setUp(self):
        # Keep AF_UNIX paths short even when the inherited TMPDIR is long.
        temporary = self.enterContext(
            TemporaryDirectory(prefix="today-fwd-", dir="/tmp")
        )
        self.root = Path(temporary)
        self.identity = self.root / "synthetic-identity"
        self.identity.write_text("not an SSH key\n", encoding="utf-8")
        self.identity.chmod(0o600)
        self.endpoint = (
            "today-test",
            "forward.example.invalid",
            "test-account",
            "2222",
            str(self.identity),
            "/synthetic/known_hosts",
        )
        self.child = Mock(spec=["poll", "terminate", "wait", "kill"])
        self.child.poll.return_value = None

    def launch(self, argv, **_kwargs):
        self.path = Path(argv[argv.index("-L") + 1].split(":", 1)[0])
        self.assertEqual(self.path.parent.parent, self.root)
        self.assertEqual(stat.S_IMODE(self.path.parent.stat().st_mode), 0o700)
        self.assertFalse(os.path.lexists(self.path))
        return self.child

    def bind_socket(self, *, mode=0o600, path=None):
        path = self.path if path is None else path
        listener = self.enterContext(socket.socket(socket.AF_UNIX, socket.SOCK_STREAM))
        listener.bind(str(path))
        path.chmod(mode)

    def disconnect(self):
        self.child.poll.return_value = 255

    def run_worker(self, argv, **_kwargs):
        self.refresh_ticks.append(self.clock.tick)
        return subprocess.CompletedProcess(argv, 0)

    def invoke(self, *events, expect_ssh=True):
        self.clock = ForwardClock(events)
        self.refresh_ticks = []
        with (
            patch.object(forward, "_RUNTIME_ROOT", str(self.root)),
            patch.object(forward, "_stopping", False),
            patch.object(forward, "time", self.clock),
            patch.object(forward.os, "umask") as umask,
            patch.object(forward.signal, "signal"),
            patch.object(
                forward.sys, "argv", ["darwin-forward.py", SSH, TODAY, *self.endpoint]
            ),
            patch.object(forward.subprocess, "Popen", side_effect=self.launch) as ssh,
            patch.object(
                forward.subprocess, "run", side_effect=self.run_worker
            ) as worker,
            redirect_stderr(StringIO()),
        ):
            status = forward.main()
        if expect_ssh:
            umask.assert_called_once_with(0o077)
            ssh.assert_called_once()
        else:
            ssh.assert_not_called()
        self.ssh = ssh.call_args
        self.worker_calls = worker.call_args_list
        return status

    def test_ssh_uses_a_single_noninteractive_forward_with_explicit_trust(self):
        self.disconnect()
        self.invoke()
        (argv,), kwargs = self.ssh

        def values(flag):
            return [value for arg, value in pairwise(argv) if arg == flag]

        alias, host, user, port, identity, known_hosts = self.endpoint
        self.assertEqual((argv[0], argv[-1]), (SSH, alias))
        self.assertFalse(kwargs.get("shell", False))
        self.assertTrue({"-N", "-T", "-n"}.issubset(argv))
        self.assertFalse({"-R", "-D", "-A", "-X", "-Y"}.intersection(argv))
        self.assertEqual(values("-F"), ["/dev/null"])
        self.assertEqual(values("-l"), [user])
        self.assertEqual(values("-p"), [port])
        self.assertEqual(values("-i"), [identity])
        self.assertEqual(values("-L"), [f"{self.path}:/run/commutecompass/today.sock"])

        # Assert the isolation and trust policy without freezing option order.
        options = [option.split("=", 1) for option in values("-o")]
        for expected in (
            f"HostName={host}",
            f"HostKeyAlias={alias}",
            f"UserKnownHostsFile={known_hosts}",
            "GlobalKnownHostsFile=/dev/null",
            "StrictHostKeyChecking=yes",
            "VerifyHostKeyDNS=no",
            "UpdateHostKeys=no",
            "BatchMode=yes",
            "PreferredAuthentications=publickey",
            "IdentitiesOnly=yes",
            "IdentityAgent=SSH_AUTH_SOCK",
            "ForwardAgent=no",
            "ForwardX11=no",
            "ControlMaster=no",
            "ControlPath=none",
            "ControlPersist=no",
            "ExitOnForwardFailure=yes",
            "StreamLocalBindMask=0177",
            "StreamLocalBindUnlink=no",
        ):
            key, value = expected.split("=", 1)
            with self.subTest(option=key):
                self.assertEqual(
                    [
                        setting
                        for name, setting in options
                        if name.lower() == key.lower()
                    ],
                    [value],
                )

    def test_unavailable_identity_exits_before_starting_ssh(self):
        # Simulate denial without relying on mode bits, which root can bypass.
        access = os.access

        def deny_identity(path, mode, *args, **kwargs):
            if Path(path) == self.identity and mode & os.R_OK:
                return False
            return access(path, mode, *args, **kwargs)

        with (
            self.subTest(problem="unreadable"),
            patch.object(forward.os, "access", side_effect=deny_identity),
        ):
            status = self.invoke(expect_ssh=False)
            self.assertIsInstance(status, int)
            self.assertNotEqual(status, 0)
            self.assertFalse(self.worker_calls)

        with self.subTest(problem="missing"):
            self.identity.unlink()
            status = self.invoke(expect_ssh=False)
            self.assertIsInstance(status, int)
            self.assertNotEqual(status, 0)
            self.assertFalse(self.worker_calls)

    def test_refresh_waits_for_socket_then_runs_about_once_a_minute(self):
        self.invoke((3, self.bind_socket), (125, self.disconnect))
        self.assertEqual(len(self.refresh_ticks), 3, self.refresh_ticks)
        first, second, third = self.refresh_ticks
        self.assertTrue(3 <= first <= 4, self.refresh_ticks)
        for interval in (second - first, third - second):
            self.assertTrue(60 <= interval <= 61, self.refresh_ticks)
        for (argv,), kwargs in self.worker_calls:
            self.assertEqual(argv, [TODAY, "refresh", "--socket", str(self.path)])
            self.assertEqual(kwargs.get("timeout"), 5)

    def test_absent_startup_socket_times_out_without_running_worker(self):
        self.assertNotEqual(self.invoke(), 0)
        self.assertFalse(self.worker_calls)
        self.assertTrue(20 <= self.clock.tick <= 21, self.clock.tick)
        self.child.terminate.assert_called_once_with()
        self.child.wait.assert_called_once_with(timeout=2)
        self.assertFalse(self.path.parent.exists())

    def test_resume_refreshes_immediately_and_restarts_the_minute_interval(self):
        self.clock_resume_at = None

        def resume():
            self.clock_resume_at = self.clock.tick
            self.clock.resume()

        self.invoke((1, self.bind_socket), (11, resume), (75, self.disconnect))
        self.assertEqual(len(self.refresh_ticks), 3, self.refresh_ticks)
        first, on_wake, after_wake = self.refresh_ticks
        self.assertTrue(first < self.clock_resume_at)
        self.assertTrue(0 <= on_wake - self.clock_resume_at <= 1, self.refresh_ticks)
        self.assertTrue(60 <= after_wake - on_wake <= 61, self.refresh_ticks)

    def test_ssh_exit_cleans_up_the_socket_and_returns_nonzero(self):
        self.assertNotEqual(
            self.invoke((1, self.bind_socket), (11, self.disconnect)), 0
        )
        self.assertEqual(len(self.worker_calls), 1)
        self.assertTrue(11 <= self.clock.tick <= 12, self.clock.tick)
        self.child.terminate.assert_not_called()
        self.assertFalse(os.path.lexists(self.path))
        self.assertFalse(self.path.parent.exists())

    def test_missing_established_socket_stops_and_reaps_a_stuck_ssh(self):
        self.child.wait.side_effect = [subprocess.TimeoutExpired(SSH, 2), -9]
        status = self.invoke((1, self.bind_socket), (11, lambda: self.path.unlink()))
        self.assertNotEqual(status, 0)
        self.assertEqual(len(self.worker_calls), 1)
        self.assertTrue(11 <= self.clock.tick <= 12, self.clock.tick)
        self.assertEqual(
            self.child.mock_calls[-4:],
            [call.terminate(), call.wait(timeout=2), call.kill(), call.wait()],
        )
        self.assertFalse(self.path.parent.exists())

    def test_unsafe_socket_entries_never_trigger_refresh(self):
        target = self.root / "target.sock"
        self.bind_socket(path=target)

        for defect, create in (
            ("readable by group", lambda: self.bind_socket(mode=0o660)),
            ("symlink to a private socket", lambda: self.path.symlink_to(target)),
            ("private regular file", lambda: self.path.touch(mode=0o600)),
        ):
            with self.subTest(defect=defect):
                self.child.reset_mock()
                self.assertNotEqual(self.invoke((1, create)), 0)
                self.assertFalse(self.worker_calls)
                self.child.terminate.assert_called_once_with()
                # A fail-closed readiness check must not take over these paths.
                if defect.startswith("symlink"):
                    self.assertTrue(self.path.is_symlink())
                    self.assertTrue(target.is_socket())
                elif defect == "private regular file":
                    self.assertTrue(self.path.is_file())
