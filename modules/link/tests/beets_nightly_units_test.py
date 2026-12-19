"""Check evaluated nightly units without starting services or touching music."""

import configparser
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

CASES = json.loads(Path(sys.argv.pop(1)).read_text())


def unit(case, name):
    parser = configparser.ConfigParser(interpolation=None, strict=False)
    parser.optionxform = str
    parser.read_string(case["units"][name])
    # systemd accumulates repeated path declarations; ConfigParser otherwise
    # keeps only the last one, hiding sandbox paths from these assertions.
    for setting in ("ReadWritePaths", "ReadOnlyPaths"):
        paths = re.findall(rf"^{setting}=(.*)$", case["units"][name], re.MULTILINE)
        if paths:
            parser["Service"][setting] = " ".join(paths)
    return parser


def environment(case, unit_name):
    return dict(
        value.split("=", 1)
        for declaration in re.findall(
            r"^Environment=(.*)$",
            case["units"][unit_name],
            flags=re.MULTILINE,
        )
        for value in shlex.split(declaration)
    )


class NightlyUnitsTest(unittest.TestCase):
    def test_export_has_bounded_resources_and_readonly_live_inputs(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                service = unit(case, "beets-album-graph-export.service")["Service"]
                self.assertEqual(service["Slice"], "batch-indexing.slice")
                self.assertEqual(service["OOMScoreAdjust"], "600")
                self.assertEqual(service["Nice"], "10")
                self.assertEqual(service["CPUWeight"], "50")
                self.assertEqual(service["CPUQuota"], "200%")
                self.assertEqual(service["IOWeight"], "50")
                self.assertEqual(service["IOSchedulingClass"], "best-effort")
                self.assertEqual(service["IOSchedulingPriority"], "7")
                self.assertEqual(service["TimeoutStartSec"], "30m")
                readonly = shlex.split(service["ReadOnlyPaths"])
                self.assertIn("/home/tunnel/.config/beets/library.db", readonly)
                self.assertIn(
                    "-/home/tunnel/.local/share/beets/embeddings.sqlite3", readonly
                )
                self.assertIn("/home/tunnel/.config/beets", readonly)
                self.assertIn("-/home/tunnel/.local/share/beets", readonly)
                self.assertEqual(
                    shlex.split(service["ReadWritePaths"]),
                    ["/var/lib/beets-album-graph"],
                )

    def test_embed_scratch_and_persistent_caches(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                # noswap is available starting with Linux 6.4.
                version = tuple(map(int, case["kernelVersion"].split(".")[:2]))
                self.assertGreaterEqual(version, (6, 4))
                if "beets-embed-backfill" not in case["jobs"]:
                    continue
                service = unit(case, "beets-embed-backfill.service")["Service"]
                environment = dict(
                    value.split("=", 1)
                    for declaration in re.findall(
                        r"^Environment=(.*)$",
                        case["units"]["beets-embed-backfill.service"],
                        flags=re.MULTILINE,
                    )
                    for value in shlex.split(declaration)
                )
                scratch = "/run/beets-embed-tmp"
                self.assertEqual(environment["TMPDIR"], scratch)
                self.assertEqual(service["PrivateTmp"], "true")
                self.assertEqual(service["RuntimeDirectory"], "beets-embed-tmp")
                self.assertEqual(service["RuntimeDirectoryMode"], "0700")
                self.assertEqual(
                    service["TemporaryFileSystem"],
                    f"{scratch}:rw,size=2G,mode=1777,noswap",
                )
                self.assertIn(scratch, shlex.split(service["ReadWritePaths"]))
                self.assertEqual(service["MemoryAccounting"], "true")
                self.assertEqual(service["MemoryMax"], "20G")
                self.assertNotIn("MemorySwapMax", service)
                self.assertEqual(service["CacheDirectory"], "beets-embed")
                self.assertEqual(service["CacheDirectoryMode"], "0700")
                cache = "/var/cache/beets-embed"
                self.assertEqual(environment["XDG_CACHE_HOME"], cache)
                self.assertEqual(
                    environment["MIOPEN_CUSTOM_CACHE_DIR"], cache + "/miopen"
                )
                self.assertEqual(
                    environment["MIOPEN_USER_DB_PATH"], cache + "/miopen-db"
                )

    def test_transcode_uses_shared_user_runtime_without_namespace(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                service = case["transcodeService"]
                self.assertEqual(service["RuntimeDirectory"], "transcode-music")
                self.assertEqual(service["RuntimeDirectoryMode"], "0700")
                self.assertIn("TMPDIR=%t/transcode-music", service["Environment"])
                self.assertTrue(service["MemoryAccounting"])
                self.assertNotIn("PrivateUsers", service)
                self.assertNotIn("TemporaryFileSystem", service)
                self.assertEqual(case["runtimeDirectorySize"], "10%")

    def test_shared_budget_and_direct_batch_child(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                self.assertEqual(case["beetsSlices"], ["batch-beets"])
                self.assertEqual(case["workers"], 14)
                self.assertEqual(case["threads"], 4)
                quotas = (700, 300) if name == "quotaOverrides" else (1400, 400)
                shared = case["slices"]["batch-beets"]
                self.assertEqual(shared["CPUQuota"], f"{sum(quotas)}%")
                self.assertEqual(shared["CPUWeight"], 10)
                self.assertEqual(shared["IOWeight"], 10)
                self.assertNotIn("AllowedCPUs", shared)
                if name == "memoryHigh":
                    self.assertEqual(shared["MemoryHigh"], "8G")
                else:
                    self.assertNotIn("MemoryHigh", shared)
                parent = case["slices"]["batch"]
                self.assertEqual(parent["CPUWeight"], 20)
                self.assertEqual(parent["IOWeight"], 20)
                for sibling in ("batch", "batch-nix"):
                    self.assertNotIn("CPUQuota", case["slices"][sibling])
                    self.assertNotIn("MemoryHigh", case["slices"][sibling])
                    self.assertNotIn("MemoryMax", case["slices"][sibling])
                ci = case["slices"]["batch-ci"]
                self.assertEqual(ci["MemoryHigh"], "14G")
                self.assertEqual(ci["MemoryMax"], "20G")
                for job, quota in zip(
                    ("beets-xtractor-backfill", "beets-embed-backfill"), quotas
                ):
                    if job not in case["jobs"]:
                        continue
                    service = unit(case, job + ".service")["Service"]
                    if job == "beets-embed-backfill":
                        # The style backend default follows embedBackfill.rocm.
                        backend = "torch" if case["embedRocm"] else "onnx"
                        for suffix in (".service", "-now.service"):
                            self.assertEqual(
                                environment(case, job + suffix)[
                                    "BEETS_EMBED_STYLE_BACKEND"
                                ],
                                backend,
                            )
                            self.assertEqual(
                                unit(case, job + suffix)["Service"]["CPUQuota"],
                                f"{quota}%",
                            )
                    self.assertEqual(service["Slice"], "batch-beets.slice")
                    self.assertEqual(service["CPUQuota"], f"{quota}%")
                    self.assertEqual(service["CPUWeight"], "10")
                    self.assertNotIn("AllowedCPUs", service)
                    self.assertNotIn("CPUAffinity", service)
                    self.assertEqual(service["User"], "tunnel")
                    self.assertEqual(service["KillMode"], "control-group")
                    self.assertEqual(service["TimeoutStopSec"], "60s")
                    self.assertEqual(service["RuntimeMaxSec"], "8h")

    def test_target_keeps_group_lifecycle(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                expected = ["beets-xtractor-backfill"]
                if name != "embedDisabled":
                    expected.append("beets-embed-backfill")
                self.assertEqual(case["jobs"], expected)
                target = unit(case, "beets-nightly.target")["Unit"]
                self.assertEqual(target["StopWhenUnneeded"], "true")
                self.assertEqual(
                    target.get("Wants", "").split(),
                    [],
                )
                for job in expected:
                    dependencies = unit(case, job + ".service")["Unit"]
                    self.assertIn(
                        "beets-nightly.target", dependencies["Requires"].split()
                    )
                    self.assertIn(
                        "beets-nightly.target", dependencies["PartOf"].split()
                    )
                    # Target default ordering follows its workers: the reverse
                    # ordering here would introduce a cycle.
                    self.assertNotIn(
                        "beets-nightly.target", dependencies.get("After", "").split()
                    )

    def test_manual_target_and_worker_parity(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                target_name = "beets-nightly-now.target"
                target = unit(case, target_name)["Unit"]
                self.assertEqual(target["StopWhenUnneeded"], "true")
                self.assertEqual(
                    set(target["Wants"].split()),
                    {job + "-now.service" for job in case["jobs"]},
                )
                self.assertEqual(case["manualTimers"], [])
                lock_directory = "/run/beets-backfill-locks"
                self.assertIn(
                    f"d {lock_directory} 0700 tunnel users - -", case["tmpfiles"]
                )
                for job in case["jobs"]:
                    nightly = unit(case, job + ".service")["Service"]
                    manual_unit = unit(case, job + "-now.service")
                    manual = manual_unit["Service"]
                    dependencies = manual_unit["Unit"]
                    self.assertIn(target_name, dependencies["Requires"].split())
                    self.assertIn(target_name, dependencies["PartOf"].split())
                    self.assertNotIn(target_name, dependencies.get("After", "").split())
                    self.assertNotIn("Conflicts", dependencies)
                    varying = {
                        "ExecStart",
                        "Environment",
                        "RuntimeDirectory",
                        "TemporaryFileSystem",
                        "ReadWritePaths",
                        "RestartForceExitStatus",
                        "RestartSec",
                    }
                    self.assertEqual(
                        {k: v for k, v in nightly.items() if k not in varying},
                        {k: v for k, v in manual.items() if k not in varying},
                    )
                    for mode, service in (("nightly", nightly), ("now", manual)):
                        args = shlex.split(service["ExecStart"])
                        self.assertTrue(
                            args[0].endswith("/bin/beets-backfill-mode-lock")
                        )
                        self.assertEqual(args[1:3], [lock_directory, mode])
                        self.assertEqual(args[-1], mode)
                        self.assertIn(
                            lock_directory, shlex.split(service["ReadWritePaths"])
                        )
                    if job == "beets-embed-backfill":
                        self.assertEqual(
                            manual["RuntimeDirectory"], "beets-embed-now-tmp"
                        )
                        self.assertEqual(
                            manual["TemporaryFileSystem"],
                            "/run/beets-embed-now-tmp:rw,size=2G,mode=1777,noswap",
                        )
                        replacements = lambda value: value.replace(
                            "/run/beets-embed-now-tmp", "/run/beets-embed-tmp"
                        )
                        self.assertEqual(
                            replacements(manual["ReadWritePaths"]),
                            nightly["ReadWritePaths"],
                        )
                    else:
                        self.assertEqual(
                            manual["ReadWritePaths"], nightly["ReadWritePaths"]
                        )

                    manual_env = environment(case, job + "-now.service")
                    if job == "beets-embed-backfill":
                        self.assertEqual(
                            manual_env["TMPDIR"], "/run/beets-embed-now-tmp"
                        )
                        manual_env["TMPDIR"] = "/run/beets-embed-tmp"
                    self.assertEqual(manual_env, environment(case, job + ".service"))

    def test_only_nightly_embed_retries_tempfail_with_bounded_attempts(self):
        for name, case in CASES.items():
            for job in case["jobs"]:
                for suffix in (".service", "-now.service"):
                    with self.subTest(case=name, job=job, suffix=suffix):
                        parsed = unit(case, job + suffix)
                        service = parsed["Service"]
                        self.assertEqual(service["Restart"], "no")
                        self.assertNotIn("75", service["SuccessExitStatus"].split())
                        if job == "beets-embed-backfill" and suffix == ".service":
                            self.assertEqual(service["RestartForceExitStatus"], "75")
                            self.assertEqual(service["RestartSec"], "5m")
                            self.assertEqual(
                                parsed["Unit"]["StartLimitIntervalSec"], "12h"
                            )
                            self.assertEqual(parsed["Unit"]["StartLimitBurst"], "4")
                        else:
                            self.assertNotIn("RestartForceExitStatus", service)

    def test_staggered_start_and_unchanged_cutoff_timers(self):
        for name, case in CASES.items():
            with self.subTest(case=name):
                for job in case["jobs"]:
                    for suffix, clock in (
                        (
                            ".timer",
                            "01:05:00" if job == "beets-embed-backfill" else "01:00:00",
                        ),
                        ("-stop.timer", "08:58:59"),
                    ):
                        timer = unit(case, job + suffix)
                        self.assertEqual(
                            timer["Timer"]["OnCalendar"],
                            f"*-*-* {clock} America/New_York",
                        )
                        self.assertEqual(timer["Timer"]["Persistent"], "false")
                        self.assertEqual(timer["Timer"]["AccuracySec"], "1s")
                        self.assertEqual(timer["Timer"]["RandomizedDelaySec"], "0")
                        self.assertIn(
                            "timers.target", timer["Install"]["WantedBy"].split()
                        )
                    stop = unit(case, job + "-stop.service")["Service"]
                    self.assertTrue(
                        stop["ExecStart"].endswith(" stop " + job + ".service")
                    )
                    self.assertEqual(stop["TimeoutStartSec"], "90s")

    def test_offline_systemd_graph(self):
        noop = shutil.which("true")
        self.assertIsNotNone(noop)
        for name, case in CASES.items():
            with (
                self.subTest(case=name),
                tempfile.TemporaryDirectory(prefix="beets-nightly-units-") as directory,
            ):
                root = Path(directory)
                for filename, text in case["units"].items():
                    # Replace executable paths only. Keep the evaluated unit
                    # dependencies and resource settings; verify never starts them.
                    text = re.sub(
                        r"^ExecStart=.*$",
                        lambda _: f"ExecStart={noop}",
                        text,
                        flags=re.MULTILINE,
                    )
                    (root / filename).write_text(text)
                for filename in (
                    "sysinit.target",
                    "basic.target",
                    "shutdown.target",
                    "timers.target",
                    "system.slice",
                ):
                    (root / filename).write_text("[Unit]\nDefaultDependencies=no\n")
                (root / "systemd-tmpfiles-setup.service").write_text(
                    "[Unit]\nDefaultDependencies=no\n[Service]\n"
                    f"Type=oneshot\nExecStart={noop}\n"
                )
                result = subprocess.run(
                    [
                        "systemd-analyze",
                        "verify",
                        "--man=no",
                        *[str(root / filename) for filename in case["units"]],
                    ],
                    env=os.environ | {"SYSTEMD_UNIT_PATH": str(root)},
                    capture_output=True,
                    text=True,
                    check=False,
                    timeout=15,
                )
                self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main(verbosity=2)
