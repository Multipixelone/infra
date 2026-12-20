"""Bounded HTTP client for the fixed, local Unix socket endpoint."""

import re
import socket
import time

from .errors import MAX_BODY, TransportError

DEFAULT_SOCKET = "/run/commutecompass/today.sock"
REQUEST = b"GET /v1/today HTTP/1.1\r\nHost: localhost\r\nAccept: application/json\r\nConnection: close\r\n\r\n"
TIMEOUT = 2.0
MAX_HEADERS = 16_384
MAX_LINE = 8_192
MAX_CHUNK_METADATA = 65_536
_TOKEN = rb"[!#$%&'*+\-.^_`|~0-9A-Za-z]+"
_QUOTED = rb'"(?:[\t !#-\[\]-~\x80-\xff]|\\[\t -~\x80-\xff])*"'
_STATUS = re.compile(rb"HTTP/1\.([01]) ([0-9]{3}) [\t -~\x80-\xff]*")
_FIELD = re.compile(rb"(" + _TOKEN + rb"):[\t -~\x80-\xff]*")
_DIRECTIVE = re.compile(
    rb"(" + _TOKEN + rb")(?:[ \t]*=[ \t]*(" + _TOKEN + rb"|" + _QUOTED + rb"))?[ \t]*"
)
_HEX = re.compile(rb"[0-9A-Fa-f]+")
_DECIMAL = re.compile(rb"[0-9]+")


def _remaining(deadline):
    remaining = deadline - time.monotonic()
    if remaining <= 0:
        raise TransportError("Unix HTTP request timed out")
    return remaining


class _Response:
    def __init__(self, sock, deadline):
        self.sock = sock
        self.deadline = deadline
        self.buffer = bytearray()

    def _recv(self, count):
        self.sock.settimeout(_remaining(self.deadline))
        data = self.sock.recv(count)
        _remaining(self.deadline)
        return data

    def line(self, limit=MAX_LINE):
        limit = min(MAX_LINE, limit)
        search_from = 0
        while True:
            end = self.buffer.find(b"\r\n", search_from, limit)
            if end != -1:
                line = bytes(self.buffer[:end])
                del self.buffer[: end + 2]
                return line
            if len(self.buffer) >= limit:
                raise TransportError("HTTP metadata exceeds limit")
            search_from = max(0, len(self.buffer) - 1)
            data = self._recv(min(8192, limit - len(self.buffer)))
            if not data:
                raise TransportError("incomplete HTTP metadata")
            self.buffer.extend(data)

    def exact(self, count):
        data = bytearray(self.buffer[:count])
        del self.buffer[:count]
        while len(data) < count:
            part = self._recv(min(8192, count - len(data)))
            if not part:
                raise TransportError("incomplete HTTP body")
            data.extend(part)
        return data

    def until_eof(self):
        data = self.buffer
        while len(data) <= MAX_BODY:
            part = self._recv(min(8192, MAX_BODY + 1 - len(data)))
            if not part:
                return data
            data.extend(part)
        raise TransportError("HTTP body exceeds limit")


def _field(line):
    match = _FIELD.fullmatch(line)
    if not match:
        raise TransportError("invalid HTTP header")
    name = match[1]
    return name.lower(), line[len(name) + 1 :].strip(b" \t")


def _headers(response):
    line = response.line()
    status = _STATUS.fullmatch(line)
    if not status or status[2] != b"200":
        raise TransportError("expected an HTTP 200 response")
    remaining = MAX_HEADERS - len(line) - 2
    headers = {}
    while True:
        line = response.line(remaining)
        remaining -= len(line) + 2
        if not line:
            return status[1], headers
        name, value = _field(line)
        headers.setdefault(name, []).append(value)


def _parameters(data, separator):
    """Parse an HTTP token/quoted-string list without splitting quoted values."""
    i = 0
    while i < len(data):
        while i < len(data) and data[i] in b" \t":
            i += 1
        match = _DIRECTIVE.match(data, i)
        if not match:
            raise TransportError("invalid HTTP header parameter")
        name, value = match.groups()
        yield name.lower(), value
        i = match.end()
        if i < len(data):
            if data[i] != separator or i + 1 == len(data):
                raise TransportError("invalid HTTP header parameter list")
            i += 1


def _check_cache_control(values):
    no_store = False
    for value in values:
        for name, argument in _parameters(value, ord(",")):
            if name == b"no-store":
                if argument is not None:
                    raise TransportError("invalid HTTP no-store directive")
                no_store = True
            if name in (
                b"public",
                b"must-understand",
                b"immutable",
                b"stale-while-revalidate",
                b"stale-if-error",
            ):
                raise TransportError("conflicting HTTP cache permission")
            if name in (b"max-age", b"s-maxage"):
                if argument and argument.startswith(b'"'):
                    argument = argument[1:-1]
                if (
                    not argument
                    or not _DECIMAL.fullmatch(argument)
                    or argument.strip(b"0")
                ):
                    raise TransportError("conflicting HTTP cache permission")
    if not no_store:
        raise TransportError("HTTP response must specify no-store")


def _check_content_type(values):
    if len(values) != 1:
        raise TransportError("expected one HTTP content type")
    mime, separator, params = values[0].partition(b";")
    if mime.rstrip(b" \t").lower() != b"application/json" or (separator and not params):
        raise TransportError("expected an HTTP application/json body")
    charset = False
    for name, value in _parameters(params, ord(";")):
        if value is None:
            raise TransportError("invalid HTTP content type parameter")
        if name == b"charset":
            if charset or value.lower() not in (b"utf-8", b'"utf-8"'):
                raise TransportError("expected UTF-8 HTTP content")
            charset = True


def _bounded_size(digits, base, limit):
    significant = digits.lstrip(b"0")
    if len(significant) > 5:
        raise TransportError("HTTP body exceeds limit")
    size = int(significant or b"0", base)
    if size > limit:
        raise TransportError("HTTP body exceeds limit")
    return size


def _read_chunked(response):
    data = bytearray()
    remaining_metadata = MAX_CHUNK_METADATA
    while True:
        line = response.line(remaining_metadata)
        remaining_metadata -= len(line) + 2
        digits, sep, extensions = line.partition(b";")
        if sep:
            digits = digits.rstrip(b" \t")
            if not extensions:
                raise TransportError("invalid HTTP chunk framing")
            for _ in _parameters(extensions, ord(";")):
                pass
        if not _HEX.fullmatch(digits):
            raise TransportError("invalid HTTP chunk framing")
        size = _bounded_size(digits, 16, MAX_BODY - len(data))
        if size == 0:
            break
        data.extend(response.exact(size))
        remaining_metadata -= 2
        if remaining_metadata < 0 or response.exact(2) != b"\r\n":
            raise TransportError("invalid HTTP chunk terminator")
    remaining_metadata = min(remaining_metadata, MAX_HEADERS)
    while True:
        line = response.line(remaining_metadata)
        remaining_metadata -= len(line) + 2
        if not line:
            return data
        name, _ = _field(line)
        if name in (
            b"content-length",
            b"transfer-encoding",
            b"content-encoding",
            b"content-type",
            b"cache-control",
        ):
            raise TransportError("invalid HTTP trailer field")


def fetch(socket_path=DEFAULT_SOCKET):
    """Fetch the unmodified body over a Unix socket, or raise TransportError."""
    deadline = time.monotonic() + TIMEOUT
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
            sock.settimeout(_remaining(deadline))
            sock.connect(socket_path)
            sock.settimeout(_remaining(deadline))
            sock.sendall(REQUEST)
            response = _Response(sock, deadline)
            minor_version, headers = _headers(response)
            _check_content_type(headers.get(b"content-type", []))
            _check_cache_control(headers.get(b"cache-control", []))
            if [
                value.lower() for value in headers.get(b"content-encoding", [])
            ] not in ([], [b"identity"]):
                raise TransportError("unsupported HTTP content encoding")
            length = headers.get(b"content-length", [])
            encoding = headers.get(b"transfer-encoding", [])
            if encoding:
                if (
                    length
                    or minor_version != b"1"
                    or [value.lower() for value in encoding] != [b"chunked"]
                ):
                    raise TransportError("unsupported or ambiguous HTTP body framing")
                data = _read_chunked(response)
            elif length:
                if len(length) != 1 or not _DECIMAL.fullmatch(length[0]):
                    raise TransportError("invalid HTTP content length")
                data = response.exact(_bounded_size(length[0], 10, MAX_BODY))
            else:
                data = response.until_eof()
            if (length or encoding) and response.buffer:
                raise TransportError("unexpected bytes past the HTTP body")
            _remaining(deadline)
            return bytes(data)
    except TimeoutError:
        raise TransportError("Unix HTTP request timed out") from None
    except (OSError, ValueError):
        raise TransportError("Unix HTTP request failed") from None
