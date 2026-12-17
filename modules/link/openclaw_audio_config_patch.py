"""Narrow startup migration of mutable OpenClaw JSON; never read by Nix eval."""

import copy
import json
import os
import stat
import sys
import tempfile
from pathlib import Path

MCP_NAME = "websearch"
MCP_ENDPOINT = "https://mcp.parallel.ai/mcp"
MCP_TRANSPORT = "streamable-http"
MCP_AUTHORIZATION = "Bearer ${PARALLEL_API_KEY}"
MCP_CONFIG_HEADER = "x-parallel-mcp-config"
# Keys that would make an existing entry stdio, or shadow managed auth/tools.
MCP_CONFLICT_KEYS = (
    "command",
    "args",
    "env",
    "cwd",
    "workingDirectory",
    "auth",
    "oauth",
    "toolFilter",
)


class McpServerConflict(ValueError):
    """An unmanaged server already uses the managed name; never overwrite it."""


def validate_mcp_server(spec):
    # Nonsecret Nix-rendered definition: the credential is only a placeholder.
    if not isinstance(spec, dict) or set(spec) != {"name", "server"}:
        raise ValueError("mcp spec must contain exactly name and server")
    server = spec["server"]
    if spec["name"] != MCP_NAME:
        raise ValueError("mcp server name must be websearch")
    if not isinstance(server, dict) or set(server) != {"url", "transport", "headers"}:
        raise ValueError("mcp server must contain exactly url, transport, headers")
    if not isinstance(server["url"], str) or not server["url"].startswith(
        MCP_ENDPOINT + "?"
    ):
        raise ValueError("mcp server url must be the Parallel endpoint")
    if server["transport"] != MCP_TRANSPORT:
        raise ValueError("mcp server transport must be streamable-http")
    headers = server["headers"]
    if not isinstance(headers, dict) or not all(
        isinstance(value, str) for value in headers.values()
    ):
        raise TypeError("mcp server headers must map strings to strings")
    if headers.get("Authorization") != MCP_AUTHORIZATION:
        raise ValueError("mcp authorization header must be the placeholder")
    if MCP_CONFIG_HEADER not in headers:
        raise ValueError("mcp config header is required")
    return server


def patch_mcp(result, spec):
    managed = validate_mcp_server(spec)
    mcp = result.setdefault("mcp", {})
    if not isinstance(mcp, dict):
        raise TypeError("mcp must be an object")
    servers = mcp.setdefault("servers", {})
    if not isinstance(servers, dict):
        raise TypeError("mcp servers must be an object")
    existing = servers.get(MCP_NAME, {})
    if not isinstance(existing, dict):  # includes an explicit null entry
        raise McpServerConflict("mcp server entry must be an object")
    url = existing.get("url", managed["url"])
    if (
        any(key in existing for key in MCP_CONFLICT_KEYS)
        or not isinstance(url, str)
        or not (url == MCP_ENDPOINT or url.startswith(MCP_ENDPOINT + "?"))
        or existing.get("transport", MCP_TRANSPORT) != MCP_TRANSPORT
    ):
        raise McpServerConflict("existing mcp server conflicts with managed one")
    old_headers = existing.get("headers", {})
    if not isinstance(old_headers, dict):
        raise TypeError("existing mcp server headers must be an object")
    # Managed header names replace case-insensitively; unrelated headers and
    # other per-server settings (timeouts, ...) are preserved.
    managed_keys = {key.lower() for key in managed["headers"]}
    headers = {
        key: value
        for key, value in old_headers.items()
        if key.lower() not in managed_keys
    }
    headers.update(managed["headers"])
    existing.update(url=managed["url"], transport=MCP_TRANSPORT, headers=headers)
    if "enabled" in existing:
        existing["enabled"] = True
    servers[MCP_NAME] = existing

    # The MCP server provides search/fetch; disable native duplicates while
    # preserving every other web setting.
    web = result["tools"].setdefault("web", {})
    if not isinstance(web, dict):
        raise TypeError("tools.web must be an object")
    for key in ("search", "fetch"):
        section = web.setdefault(key, {})
        if not isinstance(section, dict):
            raise TypeError("tools.web entries must be objects")
        section["enabled"] = False
    # Obsolete native Parallel provider: rejected without its plugin even
    # when disabled. Other providers are left untouched.
    if web["search"].get("provider") == "parallel":
        del web["search"]["provider"]


def load_mcp_spec(filename):
    return json.loads(
        Path(filename).read_bytes(),
        object_pairs_hook=reject_duplicates,
        parse_constant=lambda _: (_ for _ in ()).throw(ValueError("nonfinite JSON")),
    )


def patch_config(config, command, browser_command=None, mcp_spec=None):
    result = copy.deepcopy(config)
    try:
        models = result["tools"]["media"]["models"]
    except (KeyError, TypeError):
        raise ValueError("expected tools.media.models") from None
    if not isinstance(models, list):
        raise TypeError("tools.media.models must be a list")
    retained = []
    for entry in models:
        if not isinstance(entry, dict):
            raise TypeError("media model must be an object")
        caps = entry.get("capabilities")
        if (
            not isinstance(caps, list)
            or not caps
            or not all(
                isinstance(cap, str) and cap in ("audio", "image", "video")
                for cap in caps
            )
        ):
            raise ValueError("media model requires explicit known capabilities")
        local = (
            entry.get("type") == "cli"
            and Path(entry.get("command", "")).name == "openclaw-whisper"
        )
        failing_openai = (
            entry.get("provider") == "openai" and entry.get("model") == "gpt-transcribe"
        )
        if "audio" in caps and (local or failing_openai):
            # A combined entry must retain its non-audio capabilities/settings.
            remaining = [cap for cap in caps if cap != "audio"]
            if remaining:
                entry["capabilities"] = remaining
                retained.append(entry)
        else:
            retained.append(entry)
    result["tools"]["media"]["models"] = [
        {
            "type": "cli",
            "command": command,
            "args": ["{{AttachmentPath}}"],
            "timeoutSeconds": 300,
            "capabilities": ["audio"],
        }
    ] + retained
    if browser_command is not None:
        if not isinstance(browser_command, str) or not browser_command:
            raise ValueError("browser command must be a nonempty string")
        browser = result.setdefault("browser", {})
        if not isinstance(browser, dict):
            raise TypeError("browser must be an object")
        for key in ("enabled", "headless"):
            if key in browser and not isinstance(browser[key], bool):
                raise TypeError("browser flags must be booleans")
        if "executablePath" in browser and not isinstance(
            browser["executablePath"], str
        ):
            raise TypeError("browser executablePath must be a string")
        profiles = browser.get("profiles", {})
        if not isinstance(profiles, dict):
            raise TypeError("browser profiles must be an object")
        overrides = 0
        for profile in profiles.values():
            if not isinstance(profile, dict):
                raise TypeError("browser profile must be an object")
            if "executablePath" in profile:
                if not isinstance(profile["executablePath"], str):
                    raise TypeError("browser profile executablePath must be a string")
                if (
                    profile["executablePath"]
                    and profile["executablePath"] != browser_command
                ):
                    overrides += 1
        if overrides:
            # No profile names, paths or config contents in startup diagnostics.
            print(
                "openclaw browser config: preserved profile executable overrides "
                "may shadow the managed global executablePath",
                file=sys.stderr,
            )
        browser.update(enabled=True, headless=True, executablePath=browser_command)
    if mcp_spec is not None:
        patch_mcp(result, mcp_spec)
    return result


def reject_duplicates(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("duplicate JSON key")
        result[key] = value
    return result


def identity(metadata):
    # Reading can update atime under relatime; that is not a concurrent edit.
    return (
        metadata.st_dev,
        metadata.st_ino,
        metadata.st_mode,
        metadata.st_uid,
        metadata.st_gid,
        metadata.st_size,
        metadata.st_mtime_ns,
        metadata.st_ctime_ns,
    )


def patch_file(filename, command, browser_command=None, mcp_spec=None):
    path = Path(filename)
    original_stat = path.lstat()
    if not stat.S_ISREG(original_stat.st_mode) or original_stat.st_uid != os.getuid():
        raise ValueError("config must be an owned regular file (not a symlink)")
    mode = stat.S_IMODE(original_stat.st_mode)
    if mode & 0o077:
        raise ValueError("config must have owner-only permissions")
    original = path.read_bytes()
    config = json.loads(
        original,
        object_pairs_hook=reject_duplicates,
        parse_constant=lambda _: (_ for _ in ()).throw(ValueError("nonfinite JSON")),
    )
    updated = patch_config(config, command, browser_command, mcp_spec)
    if updated == config:
        return False
    replacement = (json.dumps(updated, ensure_ascii=False, indent=2) + "\n").encode()
    # Both files are created privately in the same directory. Backup is unique,
    # contains exact original bytes, and is only created on an actual change.
    backup_fd, backup_name = tempfile.mkstemp(
        prefix=path.name + ".pre-whisper-", dir=path.parent
    )
    with os.fdopen(backup_fd, "wb") as backup:
        backup.write(original)
        backup.flush()
        os.fsync(backup.fileno())
    fd, temporary = tempfile.mkstemp(prefix=path.name + ".whisper-", dir=path.parent)
    try:
        with os.fdopen(fd, "wb") as target:
            os.fchmod(target.fileno(), mode)
            target.write(replacement)
            target.flush()
            os.fsync(target.fileno())
        # Refuse to overwrite a concurrent edit; startup is normally serialized.
        if (
            identity(path.lstat()) != identity(original_stat)
            or path.read_bytes() != original
        ):
            raise ValueError("config changed during patch")
        os.replace(temporary, path)
        directory_fd = os.open(path.parent, os.O_RDONLY | os.O_DIRECTORY)
        try:
            os.fsync(directory_fd)
        finally:
            os.close(directory_fd)
    finally:
        if os.path.exists(temporary):
            os.unlink(temporary)
    print(
        f"openclaw audio config patched; protected backup: {backup_name}",
        file=sys.stderr,
    )
    return True


def main():
    args = sys.argv[1:]
    mcp_file = None
    # Optional leading flag keeps the positional convention unchanged.
    if len(args) >= 2 and args[0] == "--mcp-server":
        mcp_file, args = args[1], args[2:]
    if len(args) not in (2, 3):
        print(
            "usage: openclaw-audio-config-patch [--mcp-server SPEC_JSON] "
            "CONFIG COMMAND [BROWSER_COMMAND]",
            file=sys.stderr,
        )
        return 2
    try:
        mcp_spec = load_mcp_spec(mcp_file) if mcp_file is not None else None
        patch_file(args[0], args[1], args[2] if len(args) == 3 else None, mcp_spec)
    except (OSError, ValueError, TypeError) as error:
        # Do not print JSON contents (which can contain credentials).
        print(
            f"openclaw audio config patch refused: {type(error).__name__}",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
