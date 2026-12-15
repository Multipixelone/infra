"""Offline integration tests for the native CommuteCompass relay.

Put the locked CommuteCompass source's src directory first on PYTHONPATH,
followed by its dependencies. No HA server, real credentials, or devices.
"""

import json
import os
import sys
import time
import unittest
from pathlib import Path
from tempfile import TemporaryDirectory
from threading import Event, Thread
from unittest.mock import Mock, patch

import httpx
from commutecompass import alarm_daemon, bedroom_lighting
from commutecompass.config import AlarmConfig, Config, HomeAssistantConfig

NOW = 1_800_000_000
REQUEST_ENTITY = "input_text.bedroom_lighting_request"
REQUEST = {"id": "a" * 32, "mode": "wake", "at": NOW - 5, "end": NOW + 60}
ENV = "COMMUTECOMPASS_BEDROOM_LIGHTING"


def raw(request=REQUEST):
    return "v1:" + json.dumps(request)


class TransportTest(unittest.TestCase):
    def setUp(self):
        self.directory = Path(self.enterContext(TemporaryDirectory()))
        self.now = NOW
        self.publish = Mock(return_value=True)
        self.request_path = self.directory / "request.json"
        self.ack_path = self.directory / "ack.json"

    def transport(self, publish):
        return bedroom_lighting.BedroomLightingTransport(
            publish, directory=self.directory, clock=lambda: self.now
        )

    def put_ack(self, **changes):
        payload = {"id": REQUEST["id"], "mode": REQUEST["mode"], "observed": self.now}
        tmp = self.ack_path.with_suffix(".tmp")
        tmp.write_text(json.dumps({**payload, **changes}), encoding="utf-8")
        tmp.replace(self.ack_path)

    def manual_workers(self, publish):
        """Run each registered worker for a single poll, without sleeps."""
        stop = Mock()
        workers = {}

        def enqueue(*, name, target, daemon):
            workers[name.rsplit("-", 1)[-1]] = target
            return Mock()

        with (
            patch.object(bedroom_lighting, "Event", return_value=stop),
            patch.object(bedroom_lighting, "Thread", side_effect=enqueue),
        ):
            transport = self.transport(publish)
            transport.start()

        def poll(worker):
            stop.is_set.side_effect = None
            done = False

            def wait(_seconds):
                nonlocal done
                done = True
                return True

            stop.wait.side_effect = wait
            stop.is_set.side_effect = lambda: done
            workers[worker]()

        return transport, poll

    def test_idle_poll_to_verified_ack(self):
        with patch.object(
            sys, "path", [str(Path(__file__).resolve().parents[1]), *sys.path]
        ):
            import bedroom_controller as client
        relay, poll = self.manual_workers(self.publish)
        wake = {**REQUEST, "at": NOW, "end": NOW + 600}
        self.now += 30
        relay.observe(raw(wake))
        self.now += 1
        poll("request")
        room = {
            "id": client.ROOM,
            "segments": client.SEGMENTS,
            "active": True,
            "streaming": False,
            "effect": client.NIGHT,
            "config": {
                "mapping": "span",
                "grouping": 1,
                "center_offset": 0,
                "rotate": 0,
                "preview_only": False,
                "transition_time": 0.4,
            },
        }
        api = Mock(return_value={client.ROOM: room})
        control = client.Controller(api)
        with (
            patch.object(client, "ROOT", self.directory),
            patch.object(client, "time", side_effect=lambda: self.now),
            patch.object(client, "sample") as sample,
        ):
            self.now += 1
            control.update(client.read_request(), self.now)
            poll("ack")
            self.publish.assert_not_called()
            room["effect"] = client.DAY
            self.now += 7
            sample.return_value = ({1: b"x", 2: b"y", 3: b"z"}, {1, 2, 3})
            control.update(client.read_request(), self.now)
            self.now += 1
            poll("ack")
            self.publish.assert_called_once_with(
                {
                    "state": wake["id"],
                    "attributes": {"mode": "wake", "observed": NOW + 39},
                }
            )
            self.assertLess(self.now - NOW, 45)

    def test_bad_and_stale_samples_cannot_refresh_the_request_file(self):
        relay, poll = self.manual_workers(self.publish)
        relay.observe(raw())
        poll("request")
        expected = {**REQUEST, "observed": NOW}
        self.assertEqual(json.loads(self.request_path.read_text()), expected)
        for invalid in (
            json.dumps(REQUEST),
            'v1:{"id":',
            raw({**REQUEST, "end": True}),
            None,
        ):
            with self.subTest(invalid=invalid):
                self.now += 1
                relay.observe(invalid)
                poll("request")
                self.assertEqual(json.loads(self.request_path.read_text()), expected)
        relay.observe(raw({**REQUEST, "id": "b" * 32}))
        self.now += 91
        poll("request")
        self.assertEqual(json.loads(self.request_path.read_text()), expected)

    def test_only_a_fresh_ack_for_the_current_request_is_relayed(self):
        relay, poll = self.manual_workers(self.publish)
        relay.observe(raw())
        poll("request")
        self.now += 30
        for invalid in (
            {"id": "b" * 32},
            {"mode": "day"},
            {"observed": self.now - 16},
            {"observed": self.now + 1},
        ):
            with self.subTest(invalid=invalid):
                self.put_ack(**invalid)
                poll("ack")
                self.publish.assert_not_called()
        self.put_ack(observed=self.now - 15)
        poll("ack")
        self.publish.assert_called_once_with(
            {
                "state": REQUEST["id"],
                "attributes": {"mode": "wake", "observed": self.now - 15},
            }
        )
        self.publish.reset_mock()
        self.now = NOW + 91
        self.put_ack()
        poll("ack")
        self.publish.assert_not_called()

    def test_slow_ack_publisher_cannot_block_new_observations_or_shutdown(self):
        entered, release, done = Event(), Event(), Event()

        def publish(_payload):
            entered.set()
            release.wait(10)  # Always bounded, including a failed assertion.
            return True

        relay = self.transport(publish)
        replacement = {**REQUEST, "id": "b" * 32}

        def next_observation():
            relay.observe(raw(replacement))
            done.set()

        try:
            relay.observe(raw())
            self.put_ack()
            relay.start()
            self.assertTrue(entered.wait(4), "fresh matching ack was not offered")
            Thread(target=next_observation, daemon=True).start()
            self.assertTrue(done.wait(2), "observe waited for the ack publisher")
            deadline = time.monotonic() + 4
            while json.loads(self.request_path.read_text())["id"] != replacement["id"]:
                if time.monotonic() >= deadline:
                    self.fail("blocked ack publisher stalled the request writer")
                time.sleep(0.02)
            stopped = Event()

            def stop():
                relay.stop()
                stopped.set()

            Thread(target=stop, daemon=True).start()
            self.assertTrue(stopped.wait(2), "shutdown waited for the ack publisher")
        finally:
            release.set()
            relay.stop()


class NativeRelayTest(unittest.TestCase):
    def test_daemon_gate_preserves_alarm_poll_and_routes_ack_to_own_entity(self):
        directory = Path(self.enterContext(TemporaryDirectory()))
        cfg = AlarmConfig(
            cache_path=str(directory / "cache.json"),
            sound="unused.wav",
            stop_on_activity=False,
        )
        config = Config.model_construct(
            alarm=cfg,
            home_assistant=HomeAssistantConfig(
                enabled=True, base_url="http://ha.invalid"
            ),
            home_assistant_token="synthetic-test-token",
        )
        posts = []

        def ha(request):
            if request.method == "GET" and request.url.path == "/api/states":
                return httpx.Response(
                    200,
                    json=[
                        {"entity_id": cfg.enabled_entity, "state": "on"},
                        {"entity_id": REQUEST_ENTITY, "state": raw()},
                    ],
                )
            posts.append(
                (request.method, request.url.path, json.loads(request.content))
            )
            return httpx.Response(200)

        client = httpx.Client
        relay_factory = Mock()
        with (
            patch.object(
                alarm_daemon.httpx,
                "Client",
                side_effect=lambda **kw: client(
                    transport=httpx.MockTransport(ha), **kw
                ),
            ),
            patch.object(alarm_daemon.shutil, "which", return_value="/fake/tool"),
            patch.object(bedroom_lighting, "BedroomLightingTransport", relay_factory),
            patch.dict(os.environ),
        ):
            for value in (None, "0", "true"):
                with self.subTest(value=value):
                    if value is None:
                        os.environ.pop(ENV, None)
                    else:
                        os.environ[ENV] = value
                    disabled = alarm_daemon.build_daemon(config)
                    self.assertIsNone(disabled.lighting)
                    self.assertTrue(disabled.reader().enabled)
                    relay_factory.assert_not_called()
                    self.assertEqual(posts, [])

            os.environ[ENV] = "1"
            enabled = alarm_daemon.build_daemon(config)
            self.assertIs(enabled.lighting, relay_factory.return_value)
            self.assertTrue(enabled.reader().enabled)
            relay_factory.return_value.observe.assert_called_once_with(raw())
            callback = relay_factory.call_args.args[0]
            ack = {
                "state": REQUEST["id"],
                "attributes": {"mode": "wake", "observed": NOW},
            }
            self.assertTrue(callback(ack))
            self.assertEqual(
                posts, [("POST", "/api/states/sensor.bedroom_lighting_ack", ack)]
            )


if __name__ == "__main__":
    unittest.main()
