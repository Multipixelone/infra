"""Launch pinned upstream Honcho without putting secrets in the OCI config."""

import json
import os
import re
import subprocess
import sys
import time
import urllib.error
import urllib.request
from http.client import HTTPException
from pathlib import Path

OLLAMA = "http://127.0.0.1:11434"
OMNIROUTE = "http://127.0.0.1:20128/v1"
SECRET_FILE = "/run/honcho-pilot.env"
APP = "/app/.venv/bin"


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


# A provider redirect must not forward the OmniRoute key or switch destinations.
http = urllib.request.build_opener(urllib.request.ProxyHandler({}), NoRedirect())


def get_json(url, token=None):
    headers = {"Authorization": f"Bearer {token}"} if token else {}
    request = urllib.request.Request(url, headers=headers)
    try:
        with http.open(request, timeout=2) as response:
            if response.status != 200:
                raise ValueError("unexpected response status")
            return json.loads(response.read(4 * 1024 * 1024))
    except HTTPException:
        # Protocol errors can include the raw status line or response bytes.
        # Treat them like other transport failures, without logging details.
        raise OSError("invalid or incomplete HTTP response") from None


def read_secrets(path):
    secrets = {}
    for line in Path(path).read_text(encoding="utf-8").splitlines():
        name, _, value = line.partition("=")
        if (
            name not in {"AUTH_JWT_SECRET", "HONCHO_OMNIROUTE_API_KEY"}
            or name in secrets
            or not re.fullmatch(r"[A-Za-z0-9_./+=-]+", value)
        ):
            raise ValueError("invalid pilot credential file")
        secrets[name] = value
    if len(secrets.get("AUTH_JWT_SECRET", "")) < 32 or not secrets.get(
        "HONCHO_OMNIROUTE_API_KEY"
    ):
        raise ValueError("missing pilot credential")
    return secrets


def ollama_model_matches(model, digest):
    installed = get_json(OLLAMA + "/api/tags")["models"]
    matching = [item["digest"] for item in installed if item.get("name") == model]
    return matching == [digest]


def omniroute_ready(model, key):
    url = OMNIROUTE + "/models"
    # Refuse an OmniRoute setup that accepts unauthenticated model discovery.
    try:
        get_json(url)
    except urllib.error.HTTPError as error:
        if error.code not in (401, 403):
            raise
    else:
        return False
    return any(item.get("id") == model for item in get_json(url, key)["data"])


def wait_for_providers(model, digest, route, secret_file):
    key = read_secrets(secret_file)["HONCHO_OMNIROUTE_API_KEY"]
    deadline = time.monotonic() + 60
    diagnostic = "Ollama is not reachable"
    while time.monotonic() < deadline:
        try:
            if ollama_model_matches(model, digest):
                diagnostic = "OmniRoute is not ready with authenticated Subagent access"
                try:
                    if omniroute_ready(route, key):
                        return
                except (OSError, ValueError, KeyError, TypeError, AttributeError):
                    pass
            else:
                diagnostic = "the pinned Ollama model is absent or its digest differs"
        except (OSError, ValueError, KeyError, TypeError, AttributeError):
            diagnostic = "Ollama is not reachable or returned invalid model metadata"
        time.sleep(2)
    raise SystemExit(f"Honcho startup blocked: {diagnostic}.")


def launch(mode, *args):
    os.environ.update(read_secrets(SECRET_FILE))
    if mode == "api":
        (port,) = args
        command = [
            APP + "/uvicorn",
            "src.main:app",
            "--host",
            "127.0.0.1",
            "--port",
            port,
            "--workers",
            "1",
            "--no-access-log",
            "--log-level",
            "warning",
        ]
    elif mode == "deriver":
        command = [APP + "/python", "-m", "src.deriver"]
    elif mode == "migrate":
        scripts = [
            ("provision_db.py",),
            ("configure_embeddings.py", "--yes"),
        ]
        for script, *flags in scripts:
            result = subprocess.run(
                [APP + "/python", "scripts/" + script, *flags],
                stdout=subprocess.DEVNULL,
                stderr=subprocess.DEVNULL,
                check=False,
            )
            if result.returncode != 0:
                raise SystemExit(f"Honcho {script} failed (exit {result.returncode}).")
        return
    else:
        raise ValueError("unknown launch mode")
    os.execv(command[0], command)


def main():
    mode, *args = sys.argv[1:]
    if mode == "ready":
        wait_for_providers(*args)
    elif mode == "health":
        model, digest, port = args
        if get_json(f"http://127.0.0.1:{port}/health") != {"status": "ok"}:
            raise SystemExit(1)
        if not ollama_model_matches(model, digest):
            raise SystemExit(1)
    else:
        launch(mode, *args)


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        # No request headers, response bodies, credential material or user data.
        raise SystemExit("Honcho pilot preflight or launcher failed.") from None
