"""Answer one Firefox native message: the cached Today wire text or bookmarks.

Requests (exact members only):
  {"version":1,"op":"read"}      -> {"version":1,"snapshot":"..."}
  {"version":1,"op":"bookmarks"} -> {"version":1,"bookmarks":[{name,url,icon,handle?}]}
Either may answer {"version":1,"error":"unavailable"}. Bookmarks come only from
the fixed store file the declarative launcher supplies; they never touch the
cache or the network.
"""

import json
import os
import struct
import sys
import unicodedata
from urllib.parse import urlsplit

from . import json_snapshot
from .errors import MAX_BODY

_EXTENSION_ID = "commonplace-today@finnrut.is"
_HEADER = struct.Struct("=I")  # Unsigned 32-bit length in native byte order.
_MAX_REQUEST = 256
_MAX_RESPONSE = 1024 * 1024  # Firefox's host-to-browser limit.
_OPS = ("read", "bookmarks")
_MAX_BOOKMARKS = 64
_MAX_BOOKMARKS_BYTES = 64 * 1024
_ICONS = frozenset(
    [
        "book",
        "archive",
        "library",
        "train",
        "code",
        "package",
        "record",
        "film",
        "globe",
        "mail",
        "calendar",
        "chat",
        "video",
        "music",
        "map",
        "news",
        "shopping",
        "cloud",
        "tools",
        "star",
    ]
)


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
        or message["op"] not in _OPS
    ):
        raise ValueError("unsupported request")
    return message["op"]


# JavaScript String.prototype.trim() and RegExp \\s whitespace (main.js).
_JS_SPACE = frozenset("\t\n\v\f\r \u00a0\u1680\u2028\u2029\u202f\u205f\u3000\ufeff") | {
    chr(code) for code in range(0x2000, 0x200B)
}


def _control(char):
    return unicodedata.category(char) == "Cc"  # U+0000-001F and U+007F-009F.


def _text(value):
    if (
        type(value) is not str
        or any(_control(char) for char in value)
        or all(char in _JS_SPACE for char in value)
    ):
        raise ValueError("invalid text")
    return value


def _url(value):
    if (
        type(value) is not str
        or any(_control(char) or char in _JS_SPACE or char == "\\" for char in value)
        or value[:8].lower() != "https://"
    ):
        raise ValueError("invalid url")
    parts = urlsplit(value)
    if (
        parts.scheme != "https"
        or not parts.hostname
        or "@" in parts.netloc
        or parts.username is not None
        or parts.password is not None
    ):
        raise ValueError("invalid url")
    parts.port  # noqa: B018 — raises ValueError on an invalid port.
    return value


def _bookmark(item):
    if type(item) is not dict or not (
        {"name", "url", "icon"} <= item.keys() <= {"name", "url", "icon", "handle"}
    ):
        raise ValueError("invalid bookmark")
    icon = item["icon"]
    if type(icon) is not str or icon not in _ICONS:
        raise ValueError("invalid icon")
    result = {"name": _text(item["name"]), "url": _url(item["url"]), "icon": icon}
    if "handle" in item:
        result["handle"] = _text(item["handle"])
    return result


def _bookmarks(path):
    with open(path, "rb") as stream:
        raw = stream.read(_MAX_BOOKMARKS_BYTES + 1)
    if len(raw) > _MAX_BOOKMARKS_BYTES:
        raise ValueError("bookmarks are too large")
    items = json.loads(raw.decode("utf-8"), object_pairs_hook=_object)
    if not isinstance(items, list) or len(items) > _MAX_BOOKMARKS:
        raise ValueError("invalid bookmarks")
    result = [_bookmark(item) for item in items]
    # Same bound the extension applies to its own UTF-8 serialization.
    if (
        len(
            json.dumps(result, ensure_ascii=False, separators=(",", ":")).encode(
                "utf-8"
            )
        )
        > _MAX_BOOKMARKS_BYTES
    ):
        raise ValueError("bookmarks are too large")
    return result


def _response(stream, value):
    payload = json.dumps(value, ensure_ascii=True, separators=(",", ":")).encode(
        "ascii"
    )
    if len(payload) > _MAX_RESPONSE:
        raise ValueError("response is too large")
    stream.write(_HEADER.pack(len(payload)) + payload)
    stream.flush()


def main():
    # The declarative launcher supplies the cache root and, optionally, a fixed
    # bookmarks store file. Firefox supplies the final two arguments; the
    # manifest path is never opened or trusted. Older launchers omit the
    # bookmarks file, which leaves bookmarks unavailable.
    if (
        len(sys.argv) not in (4, 5)
        or sys.argv[-1] != _EXTENSION_ID
        or not os.path.isabs(sys.argv[1])
    ):
        return 1
    bookmarks_path = sys.argv[2] if len(sys.argv) == 5 else None
    if bookmarks_path is not None and not os.path.isabs(bookmarks_path):
        return 1
    try:
        op = _read_request(sys.stdin.buffer)
    except (ValueError, OSError, RecursionError):
        return 1
    # sendNativeMessage waits for a reply before closing stdin. Consume only
    # this one request; never wait for EOF or service a second frame.
    try:
        if op == "bookmarks":
            if bookmarks_path is None:
                raise ValueError("no bookmarks configured")
            result = {"version": 1, "bookmarks": _bookmarks(bookmarks_path)}
        else:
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
