"""Exercise the Honcho launcher's CLI with synthetic credentials and offline HTTP."""

import io
import json
import runpy
import sys
import tempfile
import traceback
import unittest
from contextlib import redirect_stderr, redirect_stdout
from http.client import BadStatusLine
from itertools import chain, repeat
from pathlib import Path
from unittest.mock import Mock, patch
from urllib.error import HTTPError

TAGS = "http://127.0.0.1:11434/api/tags"
MODELS = "http://127.0.0.1:20128/v1/models"
HEALTH = "http://127.0.0.1:9482/health"
MODEL = "qwen3-embedding:4b"
DIGEST = "a" * 64
OTHER_DIGEST = "b" * 64
ROUTE = "Subagent"
KEY = "fixture-route-key"
JWT = "fixture-not-a-real-signing-secret"
CREDENTIALS = f"AUTH_JWT_SECRET={JWT}\nHONCHO_OMNIROUTE_API_KEY={KEY}\n"


class JsonResponse(io.BytesIO):
    status = 200


class LauncherTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.secret = Path(self.directory.name) / "pilot.env"
        self.secret.write_text(CREDENTIALS, encoding="utf-8")
        self.tags = {"models": [{"name": MODEL, "digest": DIGEST}]}
        self.routes = {"data": [{"id": ROUTE}]}

    def invoke(self, args, replies, *, attempts=1):
        def open_fixture(_opener, request, **_kwargs):
            target = (request.full_url, request.get_header("Authorization"))
            self.assertIn(target, replies, "unexpected HTTP request")
            response = replies[target]
            if callable(response):
                response = response()
            if isinstance(response, int):
                error = HTTPError(request.full_url, response, "fixture error", {}, None)
                self.addCleanup(error.close)
                raise error
            return JsonResponse(json.dumps(response).encode())

        with (
            patch.object(sys, "argv", [launcher, *args]),
            patch("urllib.request.OpenerDirector.open", new=open_fixture),
            # Allow the fixture's probe attempts, then expire the retry window.
            patch(
                "time.monotonic",
                side_effect=chain(repeat(0, attempts + 1), repeat(3600)),
            ),
            patch("time.sleep"),
        ):
            runpy.run_path(launcher, run_name="__main__")

    def ready(self, replies, *, attempts=1):
        self.invoke(
            ["ready", MODEL, DIGEST, ROUTE, str(self.secret)],
            replies,
            attempts=attempts,
        )

    def provider_replies(self):
        return {
            (TAGS, None): self.tags,
            (MODELS, None): 401,
            (MODELS, f"Bearer {KEY}"): self.routes,
        }

    def assert_blocked(self, invoke, replies):
        with self.assertRaises(SystemExit) as blocked:
            invoke(replies)
        self.assertNotIn(blocked.exception.code, (None, 0))
        self.assertNotIn(KEY, str(blocked.exception.code))
        self.assertNotIn(JWT, str(blocked.exception.code))

    def test_ready_requires_the_pinned_model_and_authenticated_route(self):
        good = self.provider_replies()
        self.ready(good)

        # The model name and correct digest must belong to the same entry.
        wrong_pair = {
            "models": [
                {"name": MODEL, "digest": OTHER_DIGEST},
                {"name": "different-model:latest", "digest": DIGEST},
            ]
        }
        for defect, replies in {
            "digest belongs to another model": good | {(TAGS, None): wrong_pair},
            "anonymous discovery enabled": good | {(MODELS, None): self.routes},
            "wrong authenticated combo": good
            | {(MODELS, f"Bearer {KEY}"): {"data": [{"id": "OtherCombo"}]}},
        }.items():
            with self.subTest(defect=defect):
                self.assert_blocked(self.ready, replies)

    def test_ready_retries_malformed_http_without_exposing_the_status_line(self):
        canary = "fixture-private-status-line"
        malformed = Mock(side_effect=BadStatusLine(canary))
        replies = self.provider_replies() | {(MODELS, f"Bearer {KEY}"): malformed}
        stdout = io.StringIO()
        stderr = io.StringIO()
        with (
            redirect_stdout(stdout),
            redirect_stderr(stderr),
            self.assertRaises(SystemExit) as blocked,
        ):
            self.ready(replies, attempts=2)

        self.assertEqual(malformed.call_count, 2)
        self.assertNotIn(blocked.exception.code, (None, 0))
        rendered = "".join(traceback.format_exception(blocked.exception))
        self.assertNotIn(canary, rendered + stdout.getvalue() + stderr.getvalue())

    def test_healthy_api_still_fails_after_ollama_tag_drifts(self):
        def health(replies):
            self.invoke(["health", MODEL, DIGEST, "9482"], replies)

        good = {(HEALTH, None): {"status": "ok"}, (TAGS, None): self.tags}
        health(good)
        drifts = {"models": [{"name": MODEL, "digest": OTHER_DIGEST}]}
        self.assert_blocked(health, good | {(TAGS, None): drifts})

    def test_malformed_credentials_block_preflight_before_http(self):
        for defect, credentials in {
            "missing separator": CREDENTIALS.replace("API_KEY=", "API_KEY "),
            "duplicate key": CREDENTIALS + f"HONCHO_OMNIROUTE_API_KEY={KEY}\n",
            "extra environment setting": CREDENTIALS + "AUTH_USE_AUTH=false\n",
            "short signing secret": CREDENTIALS.replace(JWT, "too-short"),
        }.items():
            with self.subTest(defect=defect):
                self.secret.write_text(credentials, encoding="utf-8")
                self.assert_blocked(self.ready, {})


if __name__ == "__main__":
    launcher = sys.argv[1]
    unittest.main(argv=[sys.argv[0]])
