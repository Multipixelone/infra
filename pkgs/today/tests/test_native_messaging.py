"""Firefox native messaging over synthetic framed streams and a private temp cache."""

import json
import os
import struct
import sys
from functools import partial
from io import BytesIO, StringIO
from types import SimpleNamespace
from unittest.mock import patch

import today
from today import native_messaging
from today_test_support import ASSEMBLY, EXPIRY, WORK, IsolatedCacheCase

EXTENSION_ID = "commonplace-today@finnrut.is"
HEADER = struct.Struct("=I")
REQUEST = b'{"version":1,"op":"read"}'


def frame(body):
    return HEADER.pack(len(body)) + body


class OpenInput(BytesIO):
    """The peer waits for its reply, so reading to EOF would block."""

    def read(self, size=-1):
        if size < 0:
            raise AssertionError("native host tried to read until EOF")
        return super().read(size)


class NativeMessagingTests(IsolatedCacheCase):
    def setUp(self):
        super().setUp()
        self.args = [str(self.cache_home), str(self.root / "unused.json"), EXTENSION_ID]
        self.sockets = self.enterContext(
            patch("socket.socket", side_effect=AssertionError("host opened a socket"))
        )
        # A regression to the default cache location must never touch live files.
        self.enterContext(
            patch.dict(
                os.environ,
                {
                    "XDG_CACHE_HOME": str(self.root / "unused-cache"),
                    "HOME": str(self.root),
                },
            )
        )
        self.cache_read = self.enterContext(
            patch.object(
                native_messaging,
                "json_snapshot",
                wraps=partial(today.json_snapshot, clock=self.clock),
            )
        )

    def invoke_host(self, stdin, args=None):
        source, output, errors = OpenInput(stdin), BytesIO(), StringIO()
        with patch.multiple(
            sys,
            argv=["today-native-messaging", *(self.args if args is None else args)],
            stdin=SimpleNamespace(buffer=source),
            stdout=SimpleNamespace(buffer=output),
            stderr=errors,
        ):
            status = native_messaging.main()
        self.sockets.assert_not_called()
        return status, output.getvalue(), errors.getvalue(), source.tell()

    def response(self, output):
        (length,) = HEADER.unpack_from(output)
        payload = output[HEADER.size :]
        self.assertEqual(
            length, len(payload), "expected exactly one complete response frame"
        )
        return json.loads(payload.decode("utf-8"))

    # --json tests the cache reader, not the host's framing, explicit cache
    # root or one-request policy. A second queued frame must stay unread.
    def test_returns_original_wire_text_in_one_frame_without_reading_again(self):
        raw = WORK.rstrip().replace(
            b"{\n", '{\n  "extension": "café 🎵",\n'.encode(), 1
        )
        self.seed_cache(raw)
        before = self.cache_file.stat()
        request = frame(REQUEST.ljust(256))  # Legal maximum body, including whitespace.
        status, output, stderr, consumed = self.invoke_host(request + frame(REQUEST))
        self.assertEqual((status, stderr, consumed), (0, "", len(request)))
        self.assertEqual(
            self.response(output), {"version": 1, "snapshot": raw.decode()}
        )
        self.cache_read.assert_called_once()
        self.assertEqual(self.cache_file.read_bytes(), raw)
        self.assertEqual(self.cache_file.stat().st_mtime_ns, before.st_mtime_ns)
        self.assertEqual(list(self.cache_dir.iterdir()), [self.cache_file])

    # Cache validation cannot expose an authorization or framing regression
    # before the host gets there. Reject without reading or sending any data.
    def test_rejects_other_extension_ids_and_invalid_launcher_arguments(self):
        for args in (
            [*self.args[:2], "commonplace-today@elsewhere.invalid"],
            self.args[:2],
            ["relative-cache", *self.args[1:]],
        ):
            with self.subTest(args=args):
                status, output, stderr, consumed = self.invoke_host(
                    frame(REQUEST), args
                )
                self.assertNotEqual(status, 0)
                self.assertEqual((output, stderr, consumed), (b"", "", 0))
        self.cache_read.assert_not_called()

    def test_rejects_bad_frame_lengths_and_noncanonical_read_requests(self):
        cases = {
            "short header": b"\x01\x00",
            "empty frame": frame(b""),
            "truncated body": frame(REQUEST)[:-1],
            "body over limit": frame(REQUEST.ljust(257)),
            "invalid UTF-8": frame(b'{"version":1,"op":"r\xffead"}'),
            "trailing bytes inside frame": frame(REQUEST + b"{}"),
            "duplicate op": frame(b'{"version":1,"op":"read","op":"read"}'),
            "boolean version": frame(b'{"version":true,"op":"read"}'),
            "fractional version": frame(b'{"version":1.0,"op":"read"}'),
            "unknown version": frame(b'{"version":2,"op":"read"}'),
            "other operation": frame(b'{"version":1,"op":"refresh"}'),
            "extra key": frame(b'{"version":1,"op":"read","path":"other.json"}'),
        }
        for reason, request in cases.items():
            with self.subTest(reason=reason):
                status, output, stderr, _ = self.invoke_host(request)
                self.assertNotEqual(status, 0)
                self.assertEqual((output, stderr), (b"", ""))
        self.cache_read.assert_not_called()

    # CLI failures are redacted diagnostics. Firefox instead needs the same
    # framed unavailable message whether the cache is absent, stale or invalid.
    def test_unavailable_is_framed_and_does_not_refresh_or_write_cache(self):
        invalid = WORK.replace(b'"version": 1', b'"version": "synthetic marker"', 1)
        for reason, body, now in (
            ("missing", None, ASSEMBLY),
            ("stale", WORK, EXPIRY),
            ("invalid", invalid, ASSEMBLY),
        ):
            with self.subTest(reason=reason):
                self.clock.set(now)
                if body is not None:
                    self.seed_cache(body)
                status, output, stderr, _ = self.invoke_host(frame(REQUEST))
                self.assertEqual((status, stderr), (0, ""))
                self.assertEqual(
                    self.response(output), {"version": 1, "error": "unavailable"}
                )
                if body is None:
                    self.assertFalse(self.cache_home.exists())
                else:
                    self.assertEqual(self.cache_file.read_bytes(), body)
                    self.assertEqual(list(self.cache_dir.iterdir()), [self.cache_file])
