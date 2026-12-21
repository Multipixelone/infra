"""Read one Firefox native message and return the original cached wire text."""

import json
import os
import struct
import sys

from . import json_snapshot
from .errors import MAX_BODY

_EXTENSION_ID = "commonplace-today@finnrut.is"
_HEADER = struct.Struct("=I")  # Unsigned 32-bit length in native byte order.
_MAX_REQUEST = 256
_MAX_RESPONSE = 1024 * 1024  # Firefox's host-to-browser limit.


def _object(pairs):
    result = {}
    for name, value in pairs:
        if name in result:
            raise ValueError("duplicate member")
        result[name] = value
    return result


def _read_request(stream):
    header = stream.read(_HEADER.size)
    if len(header) != _HEADER.size:
        raise ValueError("incomplete header")
    (size,) = _HEADER.unpack(header)
    if not 0 < size <= _MAX_REQUEST:
        raise ValueError("invalid request size")
    frame = stream.read(size)
    if len(frame) != size:
        raise ValueError("incomplete request")
    message = json.loads(frame.decode("utf-8"), object_pairs_hook=_object)
    if (
        not isinstance(message, dict)
        or message.keys() != {"version", "op"}
        or type(message["version"]) is not int
        or message["version"] != 1
        or message["op"] != "read"
    ):
        raise ValueError("unsupported request")


def _response(stream, value):
    payload = json.dumps(value, ensure_ascii=True, separators=(",", ":")).encode(
        "ascii"
    )
    if len(payload) > _MAX_RESPONSE:
        raise ValueError("response is too large")
    stream.write(_HEADER.pack(len(payload)) + payload)
    stream.flush()


def main():
    # The declarative launcher supplies the cache root. Firefox supplies the
    # following two arguments; the manifest path is never opened or trusted.
    if (
        len(sys.argv) != 4
        or sys.argv[3] != _EXTENSION_ID
        or not os.path.isabs(sys.argv[1])
    ):
        return 1
    try:
        _read_request(sys.stdin.buffer)
    except (ValueError, OSError, RecursionError):
        return 1
    # sendNativeMessage waits for a reply before closing stdin. Consume only
    # this one request; never wait for EOF or service a second frame.
    try:
        raw = json_snapshot(cache_home=sys.argv[1])
        if not 0 < len(raw) <= MAX_BODY:
            raise ValueError("invalid snapshot size")
        result = {"version": 1, "snapshot": raw.decode("utf-8")}
    except Exception:  # noqa: BLE001 — Firefox forwards host tracebacks to its console.
        # Do not put cache paths, provider contents or tracebacks on stderr.
        result = {"version": 1, "error": "unavailable"}
    try:
        _response(sys.stdout.buffer, result)
    except (OSError, ValueError):
        return 1
    return 0
