"""Private snapshot storage, with lock-free readers and a stable writer lock."""

import os
import stat
from contextlib import contextmanager

from .errors import MAX_BODY, TodayError

CACHE_DIR = "commonplace"
CACHE_FILE = "commutecompass-v1.json"
LOCK_FILE = "commutecompass-v1.lock"
_DFLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | os.O_NONBLOCK
_FFLAGS = os.O_NOFOLLOW | os.O_NONBLOCK


class MissingCache(TodayError):
    """The private directory or snapshot is absent."""


class OversizedCache(TodayError):
    """The cache is safely readable but cannot be a valid snapshot."""


def _cache_home(cache_home):
    if cache_home is None:
        cache_home = os.environ.get("XDG_CACHE_HOME") or os.path.join(
            os.path.expanduser("~"), ".cache"
        )
    base = os.fspath(cache_home)
    separator = b"/" if isinstance(base, bytes) else "/"
    # A trailing slash would follow a final symlink despite O_NOFOLLOW.
    return (base.rstrip(separator) or separator) if base else base


def _check_mode(fd, mode, file_type):
    info = os.fstat(fd)
    if (
        not file_type(info.st_mode)
        or info.st_uid != os.geteuid()
        or stat.S_IMODE(info.st_mode) != mode
        or (file_type is stat.S_ISREG and info.st_nlink > 1)
    ):
        raise TodayError("unsafe cache permissions or file type")
    return info


@contextmanager
def directory(cache_home, *, create=False):
    base = _cache_home(cache_home)
    try:
        if create:
            os.makedirs(base, exist_ok=True)
        base_fd = os.open(base, _DFLAGS)
        try:
            if create:
                try:
                    os.mkdir(CACHE_DIR, 0o700, dir_fd=base_fd)
                except FileExistsError:
                    pass
            fd = os.open(CACHE_DIR, _DFLAGS, dir_fd=base_fd)
        finally:
            os.close(base_fd)
    except FileNotFoundError:
        raise MissingCache("snapshot cache is missing") from None
    except OSError:
        raise TodayError("cannot open private cache directory") from None

    try:
        try:
            _check_mode(fd, 0o700, stat.S_ISDIR)
        except OSError:
            raise TodayError("cannot inspect private cache directory") from None
        yield fd
    finally:
        os.close(fd)


def read(fd):
    try:
        file = os.open(CACHE_FILE, os.O_RDONLY | _FFLAGS, dir_fd=fd)
    except FileNotFoundError:
        raise MissingCache("snapshot cache is missing") from None
    except OSError:
        raise TodayError("cannot open cached snapshot") from None
    try:
        if _check_mode(file, 0o600, stat.S_ISREG).st_size > MAX_BODY:
            raise OversizedCache("cached snapshot is too large")
        data = bytearray()
        while len(data) <= MAX_BODY:
            part = os.read(file, MAX_BODY + 1 - len(data))
            if not part:
                return bytes(data)
            data.extend(part)
        raise OversizedCache("cached snapshot is too large")
    except OSError:
        raise TodayError("cannot read cached snapshot") from None
    finally:
        os.close(file)


@contextmanager
def writer_lock(fd):
    import fcntl

    try:
        lock = os.open(LOCK_FILE, os.O_RDWR | os.O_CREAT | _FFLAGS, 0o600, dir_fd=fd)
    except OSError:
        raise TodayError("cannot open snapshot writer lock") from None
    try:
        try:
            _check_mode(lock, 0o600, stat.S_ISREG)
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise TodayError("snapshot refresh is already running") from None
        except OSError:
            raise TodayError("cannot acquire snapshot writer lock") from None
        # Keep this inode in place, including after errors. Unlinking a lock
        # lets competing processes acquire locks on two different inodes.
        yield
    finally:
        os.close(lock)


def publish(fd, raw, before_replace):
    name = f".{CACHE_FILE}.{os.urandom(16).hex()}.tmp"
    try:
        tmp = os.open(
            name, os.O_WRONLY | os.O_CREAT | os.O_EXCL | _FFLAGS, 0o600, dir_fd=fd
        )
    except OSError:
        raise TodayError("cannot create temporary snapshot") from None
    replaced = False
    try:
        with os.fdopen(tmp, "wb") as file:
            os.fchmod(file.fileno(), 0o600)
            file.write(raw)
            file.flush()
            os.fsync(file.fileno())
        before_replace()
        os.replace(name, CACHE_FILE, src_dir_fd=fd, dst_dir_fd=fd)
        replaced = True
    except OSError:
        raise TodayError("cannot publish cached snapshot") from None
    finally:
        if not replaced:
            try:
                os.unlink(name, dir_fd=fd)
            except OSError:
                pass
