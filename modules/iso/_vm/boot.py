"""Drive the actual BIOS CD and Fish login with just a serial cable."""

import base64
import hashlib
import os
import select
import shlex
import subprocess
import sys
import time
from pathlib import Path

iso, script, *args = sys.argv[1:]
command = [
    "qemu-system-x86_64",
    "-machine",
    "pc,accel=tcg",
    "-cpu",
    "max",
    "-m",
    "4096",
    "-smp",
    "2",
    "-display",
    "none",
    "-monitor",
    "none",
    "-serial",
    "stdio",
    "-nic",
    "none",
    "-boot",
    "order=d,strict=on",
    "-drive",
    f"file={iso},media=cdrom,format=raw,readonly=on",
    "-drive",
    "file=iot.raw,if=virtio,format=raw",
    "-drive",
    "file=marin.raw,if=virtio,format=raw",
]


def expect(marker, seconds):
    print(f"\nWaiting up to {seconds}s for guest response")
    deadline = time.monotonic() + seconds
    tail = b""
    while marker not in tail:
        remaining = deadline - time.monotonic()
        if remaining <= 0 or not select.select([vm.stdout], [], [], remaining)[0]:
            raise TimeoutError(marker)
        data = os.read(vm.stdout.fileno(), 4096)
        if not data:
            raise RuntimeError(f"QEMU exited before {marker!r}")
        sys.stdout.buffer.write(data)
        tail = tail[-128:] + data
        if b"RECOVERY-FAILED" in tail:
            raise RuntimeError("guest checks failed")


def send(data):
    # Pace serial input even on builders where the emulated CPU is very slow.
    for start in range(0, len(data), 16):
        vm.stdin.write(data[start : start + 16])
        vm.stdin.flush()
        time.sleep(0.02)


# Keep reboot enabled: a reset must not appear to be a successful poweroff.
with subprocess.Popen(command, stdin=subprocess.PIPE, stdout=subprocess.PIPE) as vm:
    try:
        # ISOLINUX exports its menu via SERIAL 0. Escape to its command prompt
        # rather than counting arrow presses in the nested Options submenus.
        expect(b"Options", 90)
        send(b"\x1b")
        expect(b"boot:", 30)
        send(b"boot-serial\r")
        expect(b"NixOS recovery on ", 780)

        # Fish can still be initializing. A split printf marker distinguishes
        # the executing shell from line-editor echo. Read short canonical lines
        # with echo off; never type a multi-kilobyte command into Fish.
        source = Path(script).read_bytes()
        payload = base64.encodebytes(source)
        lines = len(payload.splitlines())
        receive = (
            'stty -echo; printf "VM-%s\\n" READY; '
            f"head -n {lines} | base64 -d >/tmp/check.sh; "
            f'echo "{hashlib.sha256(source).hexdigest()}  /tmp/check.sh" | sha256sum -c -; '
            'exec bash /tmp/check.sh "$@"'
        )
        login = ["exec", "bash", "-euo", "pipefail", "-c", receive, "check", *args]
        send(shlex.join(login).encode() + b"\r")
        expect(b"VM-READY", 120)
        send(payload.replace(b"\n", b"\r"))
        expect(b"RECOVERY-PASSED", 180)
        output, _ = vm.communicate(timeout=100)
        sys.stdout.buffer.write(output)
        if vm.returncode != 0 or b"RECOVERY-FAILED" in output:
            raise RuntimeError(f"unclean shutdown ({vm.returncode})")
    finally:
        if vm.poll() is None:
            vm.kill()
