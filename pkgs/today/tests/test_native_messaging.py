"""Firefox native messaging over synthetic framed streams and temporary files."""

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
BOOKMARKS_REQUEST = b'{"version":1,"op":"bookmarks"}'
UNAVAILABLE = {"version": 1, "error": "unavailable"}
BOOKMARK = {"name": "Atlas 東京", "url": "https://atlas.invalid/", "icon": "map"}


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
        self.manifest_file = self.root / "manifest.json"
        self.bookmarks_file = self.root / "bookmarks.json"
        # Firefox appends the manifest path and extension ID, independently of
        # whether the launcher supplies a bookmarks file after the cache root.
        self.args = [str(self.cache_home), str(self.manifest_file), EXTENSION_ID]
        self.bookmarks_args = [self.args[0], str(self.bookmarks_file), *self.args[1:]]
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

    def assert_bookmarks_reply(self, expected, args=None):
        request = frame(BOOKMARKS_REQUEST)
        with patch.object(today.cache, "directory") as cache_directory:
            status, output, stderr, consumed = self.invoke_host(
                request, self.bookmarks_args if args is None else args
            )
        self.assertEqual((status, stderr, consumed), (0, "", len(request)))
        self.assertEqual(self.response(output), expected)
        self.cache_read.assert_not_called()
        cache_directory.assert_not_called()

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
            [*self.args[:-1], "commonplace-today@elsewhere.invalid"],
            [*self.bookmarks_args[:-1], "commonplace-today@elsewhere.invalid"],
            self.args[:2],
            ["relative-cache", *self.args[1:]],
            [self.args[0], "relative-bookmarks.json", *self.args[1:]],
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

    # A bookmarks request must work with no schedule and must not substitute
    # Firefox's manifest path for the fixed launcher path.
    def test_serves_launcher_bookmarks_in_configured_order_with_unicode(self):
        bookmarks = [
            {
                "name": "Zine café 🎵",
                "url": "https://zine.invalid/",
                "icon": "book",
                "handle": "@édition",
            },
            BOOKMARK,
        ]
        self.bookmarks_file.write_text(
            json.dumps(bookmarks, ensure_ascii=False), encoding="utf-8"
        )
        self.manifest_file.write_text("[]", encoding="utf-8")
        self.assert_bookmarks_reply({"version": 1, "bookmarks": bookmarks})
        self.assertFalse(self.cache_home.exists())

    def test_omitted_bookmarks_config_is_unavailable_but_explicit_empty_list_is_not(
        self,
    ):
        # A Home Manager null omits the launcher arg. Even a manifest path with
        # valid bookmark-shaped contents must not be treated as that arg.
        self.manifest_file.write_text(json.dumps([BOOKMARK]), encoding="utf-8")
        self.assert_bookmarks_reply(UNAVAILABLE, self.args)
        self.bookmarks_file.write_text("[]", encoding="utf-8")
        self.assert_bookmarks_reply({"version": 1, "bookmarks": []})

    def test_bookmarks_rejects_a_caller_selected_path_without_opening_it(self):
        candidate = self.root / "other.json"
        candidate.write_text(json.dumps([BOOKMARK]), encoding="utf-8")
        request = frame(
            json.dumps(
                {"version": 1, "op": "bookmarks", "path": str(candidate)}
            ).encode()
        )
        for args in (self.args, self.bookmarks_args):
            with self.subTest(configured=args == self.bookmarks_args):
                with patch("builtins.open", wraps=open) as opened:
                    status, output, stderr, _ = self.invoke_host(request, args)
                self.assertNotEqual(status, 0)
                self.assertEqual((output, stderr), (b"", ""))
                opened.assert_not_called()
        self.cache_read.assert_not_called()

    # Invalid input is unavailable, not an empty shelf, partial data or a
    # traceback. Use valid JSON for size cases so parsing alone cannot reject it.
    def test_missing_malformed_or_oversized_bookmark_file_is_unavailable(self):
        self.assert_bookmarks_reply(UNAVAILABLE)
        for reason, raw in {
            "broken JSON": b'["test-only marker"',
            "invalid UTF-8": b'["\xff"]',
            "not a list": json.dumps(BOOKMARK).encode(),
            "over 64 entries": json.dumps([BOOKMARK] * 65).encode(),
            "over 64 KiB": b"[]".ljust(65_537),
        }.items():
            with self.subTest(reason=reason):
                self.bookmarks_file.write_bytes(raw)
                self.assert_bookmarks_reply(UNAVAILABLE)

    def test_one_invalid_bookmark_makes_the_entire_list_unavailable(self):
        for reason, bad_entry in {
            "not an object": "invalid",
            "missing required field": {"name": "Atlas", "url": BOOKMARK["url"]},
            "extra field": {**BOOKMARK, "target": "unexpected"},
            "nonstring name": {**BOOKMARK, "name": 42},
            "name control": {**BOOKMARK, "name": "bad\u0085label"},
            "handle control": {**BOOKMARK, "handle": "bad\x00label"},
            "blank name": {**BOOKMARK, "name": " \u00a0"},
            "blank handle": {**BOOKMARK, "handle": " \u00a0"},
            "URL control": {**BOOKMARK, "url": "https://at\tlas.invalid/"},
            "non-HTTPS URL": {**BOOKMARK, "url": "http://atlas.invalid/"},
            "URL credentials": {**BOOKMARK, "url": "https://test:fake@atlas.invalid/"},
            "URL backslash": {**BOOKMARK, "url": r"https://atlas.invalid\other"},
            "unknown icon": {**BOOKMARK, "icon": "nonexistent"},
        }.items():
            with self.subTest(reason=reason):
                self.bookmarks_file.write_text(
                    json.dumps([BOOKMARK, bad_entry]), encoding="utf-8"
                )
                self.assert_bookmarks_reply(UNAVAILABLE)

    def test_read_returns_legacy_reply_regardless_of_configured_bookmarks_file(self):
        self.seed_cache(WORK)
        for reason, bookmarks in (
            ("missing", None),
            ("malformed", "["),
            ("valid", json.dumps([BOOKMARK])),
        ):
            with self.subTest(reason=reason):
                if bookmarks is not None:
                    self.bookmarks_file.write_text(bookmarks, encoding="utf-8")
                self.cache_read.reset_mock()
                status, output, stderr, _ = self.invoke_host(
                    frame(REQUEST), self.bookmarks_args
                )
                self.assertEqual((status, stderr), (0, ""))
                self.assertEqual(
                    self.response(output), {"version": 1, "snapshot": WORK.decode()}
                )
                self.cache_read.assert_called_once()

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
