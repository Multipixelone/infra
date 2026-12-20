"""Synthetic clock, isolated cache and one-shot HTTP peer for the Today tests."""

import os
import socket
import unittest
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, redirect_stderr, redirect_stdout
from dataclasses import dataclass, field
from datetime import datetime
from functools import partial
from io import BytesIO, StringIO, TextIOWrapper
from pathlib import Path
from select import select
from tempfile import TemporaryDirectory
from threading import Event
from unittest.mock import patch

import today
import today.__main__ as cli

FIXTURES = Path(__file__).with_name("fixtures")
ASSEMBLY = "2026-12-21T16:42:00Z"
EXPIRY = "2026-12-21T16:45:00Z"


def read_fixture(name):
    return (FIXTURES / name).read_bytes()


WORK = read_fixture("valid/before-work.json")


@dataclass
class Clock:
    now: datetime = field(default_factory=lambda: datetime.fromisoformat(ASSEMBLY))

    def __call__(self):
        return self.now

    def set(self, timestamp):
        self.now = datetime.fromisoformat(timestamp)


class IsolatedCacheCase(unittest.TestCase):
    def setUp(self):
        temporary = TemporaryDirectory(prefix="today-")
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name)
        self.cache_home = self.root / "cache"
        self.cache_dir = self.cache_home / "commonplace"
        self.cache_file = self.cache_dir / "commutecompass-v1.json"
        self.socket_path = self.root / "today.sock"
        self.clock = Clock()

    def compact(self):
        return today.compact(cache_home=self.cache_home, clock=self.clock)

    def refresh(self, socket_path=None):
        return today.refresh(
            socket_path=str(self.socket_path if socket_path is None else socket_path),
            cache_home=self.cache_home,
            clock=self.clock,
        )

    def invoke(self, *argv, binary_stdout=False):
        # Inject only the read clock; exercise real commands and XDG path resolution.
        output = BytesIO() if binary_stdout else StringIO()
        stdout = TextIOWrapper(output, encoding="ascii") if binary_stdout else output
        stderr = StringIO()
        with (
            stdout,
            patch.dict(os.environ, {"XDG_CACHE_HOME": str(self.cache_home)}),
            patch.multiple(
                cli,
                compact=partial(today.compact, clock=self.clock),
                detail=partial(today.detail, clock=self.clock),
                json_snapshot=partial(today.json_snapshot, clock=self.clock),
                refresh=partial(today.refresh, clock=self.clock),
            ),
            redirect_stdout(stdout),
            redirect_stderr(stderr),
        ):
            status = cli.main(argv)
            stdout.flush()
            return status, output.getvalue(), stderr.getvalue()

    def seed_cache(self, body):
        self.cache_dir.mkdir(mode=0o700, parents=True, exist_ok=True)
        self.cache_file.write_bytes(body)
        self.cache_file.chmod(0o600)


def response_headers(body):
    return (
        b"HTTP/1.1 200 OK\r\nContent-Type: application/json\r\n"
        b"Cache-Control: no-store\r\nContent-Length: "
        + str(len(body)).encode("ascii")
        + b"\r\n\r\n"
    )


def response(body):
    return response_headers(body) + body


@contextmanager
def peer(path, reply, *, allow_no_request=False):
    """Serve one bounded request, surfacing errors in the peer thread."""
    finished = Event()
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as listener:
        listener.bind(str(path))
        listener.listen(1)
        listener.settimeout(4)

        def serve():
            while not select([listener], [], [], 0.1)[0]:
                if finished.is_set():
                    if allow_no_request:
                        return
                    raise AssertionError("no request reached the fixture peer")
            with listener.accept()[0] as connection:
                connection.settimeout(4)
                request = bytearray()
                while b"\r\n\r\n" not in request and len(request) < 4096:
                    part = connection.recv(4096 - len(request))
                    if not part:
                        break
                    request.extend(part)
                head, separator, body = request.partition(b"\r\n\r\n")
                if (
                    not separator
                    or body
                    or head.split(b"\r\n", 1)[0].split()[:2] != [b"GET", b"/v1/today"]
                ):
                    raise AssertionError(
                        f"expected a bodyless GET /v1/today; got {request!r}"
                    )
                try:
                    if callable(reply):
                        reply(connection, finished)
                    else:
                        connection.sendall(reply)
                except (BrokenPipeError, ConnectionResetError):
                    # A client can reject a response before the peer finishes writing.
                    pass

        try:
            with ThreadPoolExecutor(max_workers=1) as executor:
                served = executor.submit(serve)
                try:
                    yield
                finally:
                    finished.set()
                served.result(timeout=5)
        finally:
            path.unlink()
