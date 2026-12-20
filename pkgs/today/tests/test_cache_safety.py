"""Compact is a bounded local read and refresh must not reuse unsafe files."""

import os
import subprocess
import sys
from unittest.mock import patch

from today import TodayError
from today_test_support import WORK, IsolatedCacheCase, peer, response


class CacheSafetyTests(IsolatedCacheCase):
    def test_missing_cache_is_silent_without_fetching_or_creating_state(self):
        with patch(
            "socket.socket", side_effect=AssertionError("compact opened a socket")
        ):
            self.assertEqual(self.invoke("--compact"), (0, "", ""))
        self.assertFalse(self.cache_home.exists())

    def test_compact_ignores_noncached_file_types_and_nonprivate_modes(self):
        self.seed_cache(WORK)
        with self.subTest(path="world-readable snapshot"):
            self.cache_file.chmod(0o644)
            self.assertEqual(self.compact(), "")
            self.cache_file.chmod(0o600)
        with self.subTest(path="world-searchable directory"):
            self.cache_dir.chmod(0o711)
            self.assertEqual(self.compact(), "")
            self.cache_dir.chmod(0o700)
        with self.subTest(path="oversized regular file"):
            self.cache_file.write_bytes(WORK.ljust(65_537, b" "))
            self.assertEqual(self.compact(), "")
            self.cache_file.write_bytes(WORK)
        with self.subTest(path="symlink to private file"):
            outside = self.root / "outside.json"
            self.cache_file.rename(outside)
            self.cache_file.symlink_to(outside)
            self.assertEqual(self.compact(), "")
            self.cache_file.unlink()
            self.assertEqual(outside.read_bytes(), WORK)
        with self.subTest(path="symlink to private directory"):
            self.seed_cache(WORK)
            outside = self.root / "outside-dir"
            self.cache_dir.rename(outside)
            self.cache_dir.symlink_to(outside, target_is_directory=True)
            self.assertEqual(self.compact(), "")

    def test_compact_cannot_hang_opening_named_pipe(self):
        self.cache_dir.mkdir(mode=0o700, parents=True)
        os.mkfifo(self.cache_file, mode=0o600)
        # A subprocess gives the test a hard bound if a regression opens the
        # FIFO in blocking mode before checking the opened object's type.
        result = subprocess.run(
            [sys.executable, "-B", "-m", "today", "--compact"],
            env={**os.environ, "XDG_CACHE_HOME": str(self.cache_home)},
            capture_output=True,
            timeout=3,
            check=False,
        )
        self.assertEqual(
            (result.returncode, result.stdout, result.stderr), (0, b"", b"")
        )

    def test_refresh_refuses_symlinked_snapshot_without_touching_either_path(self):
        self.seed_cache(WORK)
        outside = self.root / "outside.json"
        self.cache_file.rename(outside)
        self.cache_file.symlink_to(outside)
        # The target's valid, older bytes ensure a writer following the link
        # cannot pass the test by merely skipping an identical write.
        self.clock.set("2026-12-21T16:43:00Z")
        newer = WORK.replace(b"16:42:00Z", b"16:43:00Z")
        with (
            peer(self.socket_path, response(newer), allow_no_request=True),
            self.assertRaises(TodayError),
        ):
            self.refresh()
        self.assertTrue(self.cache_file.is_symlink())
        self.assertEqual(outside.read_bytes(), WORK)
