"""Supervise one private Today Unix-socket forward and its refresh worker."""

import os
import signal
import stat
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager

_RUNTIME_ROOT = "/private/tmp"
_SOCKET = "today.sock"
_REMOTE_SOCKET = "/run/commutecompass/today.sock"
_REFRESH_SECONDS = 60
_stopping = False


def _stop(_signum, _frame):
    global _stopping
    _stopping = True


def _stat_socket(directory):
    try:
        return os.stat(_SOCKET, dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return None


def _is_owned_socket(info):
    return (
        info is not None and stat.S_ISSOCK(info.st_mode) and info.st_uid == os.geteuid()
    )


@contextmanager
def _socket_directory():
    # Allocate a new, short private path per launch. Never take over a stale
    # pathname, even after an unclean shutdown or an interrupted login.
    path = tempfile.mkdtemp(prefix="cct-", dir=_RUNTIME_ROOT)
    directory = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_DIRECTORY)
    try:
        info = os.fstat(directory)
        if info.st_uid != os.geteuid() or stat.S_IMODE(info.st_mode) != 0o700:
            raise OSError("unsafe forward directory")
        try:
            yield directory, f"{path}/{_SOCKET}"
        finally:
            if _is_owned_socket(_stat_socket(directory)):
                os.unlink(_SOCKET, dir_fd=directory)
            current = os.stat(path, follow_symlinks=False)
            if (current.st_dev, current.st_ino) == (info.st_dev, info.st_ino):
                os.rmdir(path)
    finally:
        os.close(directory)


def _ssh_command(ssh, sock, alias, host, user, port, identity, known_hosts):
    # Do not load ~/.ssh/config (or the system config): those files may add
    # forwards, proxy commands, a multiplexed connection, or interactive hooks.
    options = (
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
        # Keep the explicit identity list nonempty even if SSH ignores -i.
        # OpenSSH skips this sentinel when loading keys.
        "IdentityFile=none",
        "IdentityAgent=SSH_AUTH_SOCK",
        "ForwardAgent=no",
        "ForwardX11=no",
        "ControlMaster=no",
        "ControlPath=none",
        "ControlPersist=no",
        "ExitOnForwardFailure=yes",
        "StreamLocalBindMask=0177",
        "StreamLocalBindUnlink=no",
        "ConnectTimeout=10",
        "ConnectionAttempts=1",
        "ServerAliveInterval=10",
        "ServerAliveCountMax=3",
    )
    command = [ssh, "-F", "/dev/null", "-N", "-T", "-n"]
    for option in options:
        command.extend(("-o", option))
    command.extend(
        (
            "-l",
            user,
            "-p",
            port,
            "-i",
            identity,
            "-L",
            f"{sock}:{_REMOTE_SOCKET}",
            alias,
        )
    )
    return command


def _refresh(today, sock):
    # Preserve the CLI's own lock and two-second HTTP bound. The outer timeout
    # also bounds local cache operations so SSH supervision can resume promptly.
    try:
        subprocess.run(
            [today, "refresh", "--socket", sock],
            stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL,
            timeout=5,
            check=False,
        )
    except subprocess.TimeoutExpired:
        print("today forward: refresh worker timed out", file=sys.stderr)


def _supervise(ssh, today, directory, sock, endpoint):
    child = subprocess.Popen(
        _ssh_command(ssh, sock, *endpoint),
        stdin=subprocess.DEVNULL,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.DEVNULL,
    )
    try:
        ready_by = time.monotonic() + 20
        next_refresh = None
        last_wall, last_tick = time.time(), time.monotonic()
        while not _stopping and child.poll() is None:
            tick, wall = time.monotonic(), time.time()
            info = _stat_socket(directory)
            if info is None:
                if next_refresh is not None or tick >= ready_by:
                    break
            elif not _is_owned_socket(info) or stat.S_IMODE(info.st_mode) != 0o600:
                break
            elif (
                next_refresh is None
                or tick >= next_refresh
                # If the monotonic clock stopped during sleep, refresh on the
                # first tick after wake instead of waiting out the old interval.
                or (wall - last_wall) - (tick - last_tick) >= 5
            ):
                _refresh(today, sock)
                next_refresh = tick + _REFRESH_SECONDS
            last_wall, last_tick = wall, tick
            time.sleep(0.2 if next_refresh is None else 1)
    finally:
        if child.poll() is None:
            child.terminate()
            try:
                child.wait(timeout=2)
            except subprocess.TimeoutExpired:
                child.kill()
                child.wait()


def main():
    ssh, today, alias, host, user, port, identity, known_hosts = sys.argv[1:]
    if not os.path.isfile(identity) or not os.access(identity, os.R_OK):
        print("today forward: configured SSH identity is unavailable", file=sys.stderr)
        return 1

    endpoint = (alias, host, user, port, identity, known_hosts)
    os.umask(0o077)
    signal.signal(signal.SIGTERM, _stop)
    signal.signal(signal.SIGINT, _stop)
    try:
        with _socket_directory() as (directory, sock):
            _supervise(ssh, today, directory, sock, endpoint)
    except OSError:
        print("today forward: private socket or worker setup failed", file=sys.stderr)
        return 1
    if not _stopping:
        print(
            "today forward: SSH forward unavailable; launchd will retry",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
