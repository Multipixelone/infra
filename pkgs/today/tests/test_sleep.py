"""Explicit sleep estimates and offline terminal wake cues."""

import json
from datetime import timedelta
from functools import partial
from unittest.mock import patch

import today
import today.__main__ as cli
from today_test_support import WORK, IsolatedCacheCase, read_fixture

NIGHT = "2026-12-22T03:00:00Z"  # 22:00 in the snapshot's America/New_York.
WAKE = "2026-12-22T10:30:00Z"


class SleepCliTests(IsolatedCacheCase):
    def setUp(self):
        super().setUp()
        self.enterContext(
            patch("socket.socket", side_effect=AssertionError("read opened a socket"))
        )

    def run_sleep(self, *args):
        with patch.object(cli, "sleep", partial(today.sleep, clock=self.clock)):
            return self.invoke("--sleep", *args)

    def run_prompt(self):
        with patch.object(cli, "prompt", partial(today.prompt, clock=self.clock)):
            status, stdout, stderr = self.invoke("--prompt")
        self.assertEqual((status, stderr), (0, ""))
        return stdout

    def run_progress(self):
        with patch.object(cli, "progress", partial(today.progress, clock=self.clock)):
            status, stdout, stderr = self.invoke("--progress")
        self.assertEqual((status, stderr), (0, ""))
        return stdout

    def night(self, now=NIGHT, *, wake=WAKE, day=None):
        """A fresh, quiet evening with a scheduled wake and no phone evidence."""
        self.clock.set(now)
        expiry = self.clock() + timedelta(minutes=3)
        expires = expiry.isoformat().replace("+00:00", "Z")
        payload = json.loads(read_fixture("valid/empty.json"))
        payload.update(observed_at=now, expires_at=expires)
        if day is not None:
            payload["waking_day"] = {"start": day[0], "end": day[1]}
        payload["timeline"].update(observed_at=now, expires_at=expires)
        payload["alarm"]["planned"].update(
            state="scheduled",
            kind="wake",
            wake_at=wake,
            observed_at=now,
            expires_at=expires,
        )
        return payload

    def disabled_target(self, *, skip_verified=True):
        payload = self.night()
        alarm = payload["alarm"]
        alarm["planned"].update(state="disabled", kind=None, wake_at=None)
        alarm["wake_target"] = {
            "observed_at": NIGHT,
            "expires_at": "2026-12-22T03:03:00Z",
            "wake_at": WAKE,
            "deadline_at": None,
            "skip_verified": skip_verified,
        }
        return payload

    def seed_night(self, payload):
        raw = json.dumps(payload).encode()
        self.seed_cache(raw)
        return raw

    def assert_sleep_view(self, *args):
        status, stdout, stderr = self.run_sleep(*args)
        self.assertEqual((status, stderr), (0, ""))
        return stdout

    def test_goal_and_countdown_use_elapsed_time_across_dst(self):
        # 22:30 EST Saturday to 07:00 EDT Sunday is 7h30 elapsed, not 8h30.
        payload = self.night(
            "2027-03-14T03:30:00Z",
            wake="2027-03-14T11:00:00Z",
            day=("2027-03-13T09:00:00Z", "2027-03-14T08:00:00Z"),
        )
        payload["alarm"]["planned"]["deadline_at"] = "2027-03-14T11:30:00Z"
        raw = self.seed_night(payload)
        before = self.cache_file.stat()

        text = self.assert_sleep_view()
        self.assertRegex(text, r"(?m)^Planned wake:.*2027-03-14[ T]07:00")
        self.assertRegex(text, r"(?m)^Final deadline:.*2027-03-14[ T]07:30")
        self.assertRegex(text, r"(?m)^Time until wake: 7h30$")
        self.assertNotIn("Bedtime target:", text)
        self.assertNotIn("Time-in-bed goal:", text)

        text = self.assert_sleep_view("--goal-minutes", "480")
        self.assertRegex(text, r"(?m)^Time until wake: 7h30$")
        self.assertIn("Time-in-bed goal:", text)
        self.assertRegex(
            text, r"(?m)^Bedtime target:.*2027-03-13[ T]22:00(?::00)?\s*(?:UTC)?-05:00"
        )
        self.assertRegex(text, r"(?i)\b(?:past|ago)\b")
        self.assertNotRegex(
            text, r"(?im)^(?:guaranteed sleep|medication|sleep stages?|REM):"
        )

        self.assertEqual(self.run_prompt(), "7h30 until planned wake\n")
        # Local clock shows 07:00 after the DST jump, not the 07:30 deadline.
        self.assertEqual(self.run_progress(), "Wake 07:00 · 7h30 left · 7h00 in 30m\n")
        self.assertEqual(self.cache_file.read_bytes(), raw)
        after = self.cache_file.stat()
        self.assertEqual(
            (before.st_ino, before.st_mtime_ns), (after.st_ino, after.st_mtime_ns)
        )
        self.assertEqual(list(self.cache_dir.iterdir()), [self.cache_file])

    def test_autumn_goal_distinguishes_the_two_occurrences_of_0130(self):
        self.seed_night(
            self.night(
                "2027-11-07T03:45:00Z",
                wake="2027-11-07T06:30:00Z",
                day=("2027-11-06T08:00:00Z", "2027-11-07T09:00:00Z"),
            )
        )
        # Wake is the second 01:30; one elapsed hour earlier is the first.
        # Three elapsed hours earlier is on the previous local date.
        for goal, target in (
            ("60", r"2027-11-07[ T]01:30"),
            ("180", r"2027-11-06[ T]23:30"),
        ):
            with self.subTest(goal=goal):
                text = self.assert_sleep_view("--goal-minutes", goal)
                self.assertRegex(
                    text,
                    r"(?m)^Planned wake:.*2027-11-07[ T]01:30(?::00)?\s*(?:UTC)?-05:00",
                )
                self.assertRegex(
                    text, rf"(?m)^Bedtime target:.*{target}(?::00)?\s*(?:UTC)?-04:00"
                )
                self.assertRegex(text, r"(?m)^Time until wake: 2h45$")

    def test_last_second_keeps_countdown_until_exact_wake(self):
        wake = "2026-12-22T03:01:00Z"
        self.seed_night(self.night(wake=wake))
        self.clock.set("2026-12-22T03:00:59Z")
        self.assertRegex(self.assert_sleep_view(), r"(?m)^Time until wake: 0m$")
        self.assertEqual(self.run_prompt(), "0m until planned wake\n")
        self.assertEqual(self.run_progress(), "Wake 22:01 · 0m left\n")

        self.clock.set(wake)
        self.assertNotIn("Time until wake:", self.assert_sleep_view())
        self.assertEqual(self.run_prompt(), "")
        self.assertEqual(self.run_progress(), "")

    def test_fresh_phone_mismatch_warns_but_does_not_replace_wake(self):
        payload = self.night()
        payload["alarm"]["phone"].update(
            state="mismatch",
            observed_at=NIGHT,
            expires_at="2026-12-22T03:00:30Z",
            wake_at="2026-12-22T10:00:00Z",
        )
        self.seed_night(payload)
        warning = (
            r"(?i)\b(?:mismatch|differs?|does not match|doesn't match|disagrees?)\b"
        )
        text = self.assert_sleep_view()
        self.assertIn("phone", text.lower())
        self.assertRegex(text, warning)
        self.assertRegex(text, r"(?m)^Time until wake: 7h30$")

        self.clock.set("2026-12-22T03:00:30Z")
        text = self.assert_sleep_view()
        self.assertNotRegex(text, warning)
        self.assertIn("Time until wake:", text)

    def test_no_countdown_without_a_fresh_strictly_future_wake(self):
        for case, changes, explanation in (
            ("disabled", {"state": "disabled"}, r"disabled"),
            ("none", {"state": "none"}, r"\bnone\b|no (?:planned |scheduled )?wake"),
            ("unknown", {"state": "unknown"}, r"unknown|unavailable"),
            (
                "stale plan",
                {"observed_at": "2026-12-22T02:59:00Z", "expires_at": NIGHT},
                r"stale|expired",
            ),
            ("nap", {"kind": "nap"}, r"\bnap\b"),
            ("at target", {"wake_at": NIGHT}, r"past|reached|passed|not .{0,12}future"),
            (
                "past target",
                {"wake_at": "2026-12-22T02:59:59Z"},
                r"past|reached|passed|not .{0,12}future",
            ),
        ):
            with self.subTest(case=case):
                payload = self.night()
                planned = payload["alarm"]["planned"]
                planned.update(changes)
                if planned["state"] != "scheduled":
                    planned.update(kind=None, wake_at=None)
                if planned["state"] == "unknown":
                    planned.update(observed_at=None, expires_at=None)
                self.seed_night(payload)
                text = self.assert_sleep_view("--goal-minutes", "480")
                self.assertRegex(text.lower(), explanation)
                self.assertNotIn("Time until wake:", text)
                self.assertNotIn("Bedtime target:", text)
                self.assertEqual(self.run_prompt(), "")
                self.assertEqual(self.run_progress(), "")

    def test_disabled_target_is_labeled_and_skip_controls_prompt(self):
        for verified in (True, False):
            with self.subTest(skip_verified=verified):
                payload = self.disabled_target(skip_verified=verified)
                # Partial coverage is sufficient for a labeled target, not for
                # a claim of usable time or a promise that an alarm will ring.
                payload["timeline"]["availability"] = "partial"
                target = payload["alarm"].pop("wake_target")
                self.seed_night(payload)
                ordinary_detail = self.invoke()
                payload["alarm"]["wake_target"] = target
                raw = self.seed_night(payload)
                self.assertEqual(self.invoke(), ordinary_detail)
                self.assertEqual(
                    self.invoke("--json", binary_stdout=True), (0, raw, "")
                )
                text = self.assert_sleep_view()
                self.assertRegex(
                    text, r"(?m)^Wake target \(alarm disabled\):.*2026-12-22[ T]05:30"
                )
                self.assertRegex(text, r"(?m)^Time until target: 7h30$")
                self.assertNotIn("Planned wake:", text)
                self.assertNotIn("Time until wake:", text)
                self.assertNotIn("Final deadline:", text)
                self.assertNotIn("Bedtime target:", text)
                with_goal = self.assert_sleep_view("--goal-minutes", "480")
                self.assertRegex(
                    with_goal, r"(?m)^Bedtime target:.*2026-12-21[ T]21:30"
                )
                if not verified:
                    self.assertRegex(text, r"(?im)^warning:.*(?:skip|unverified)")
                expected = "7h30 until target (alarm off)\n" if verified else ""
                self.assertEqual(self.run_prompt(), expected)
                cue = "Target 05:30 (alarm off) · 7h30 left\n" if verified else ""
                self.assertEqual(self.run_progress(), cue)
                self.assertEqual(self.invoke("--compact"), (0, "", ""))

    def test_enabled_wake_wins_over_a_valid_but_different_target(self):
        payload = self.disabled_target()
        payload["alarm"]["planned"].update(
            state="scheduled", kind="wake", wake_at="2026-12-22T11:00:00Z"
        )
        self.seed_night(payload)
        text = self.assert_sleep_view()
        self.assertRegex(text, r"(?m)^Time until wake: 8h00$")
        self.assertNotIn("Time until target:", text)
        self.assertEqual(self.run_prompt(), "8h00 until planned wake\n")

    def test_target_cannot_substitute_for_stale_disabled_or_unscheduled_plan(self):
        for case in ("stale disabled", "none", "unknown", "nap"):
            with self.subTest(plan=case):
                payload = self.disabled_target()
                plan = payload["alarm"]["planned"]
                if case == "stale disabled":
                    plan.update(observed_at="2026-12-22T02:59:00Z", expires_at=NIGHT)
                elif case == "unknown":
                    plan.update(state=case, observed_at=None, expires_at=None)
                elif case == "nap":
                    plan.update(state="scheduled", kind="nap", wake_at=WAKE)
                else:
                    plan["state"] = case
                self.seed_night(payload)
                self.assertNotIn("Time until target:", self.assert_sleep_view())
                self.assertEqual(self.run_prompt(), "")

    def test_invalid_target_does_not_invalidate_ordinary_snapshot(self):
        for case, invalid in (
            ("wrong shape", [WAKE]),
            ("missing skip flag", {}),
            ("nonboolean skip flag", {"skip_verified": 1}),
            ("invalid deadline type", {"deadline_at": 1}),
            ("invalid timestamp", {"wake_at": "2026-02-30T10:30:00Z"}),
            ("future observation", {"observed_at": "2026-12-22T03:00:01Z"}),
            ("overlong lifetime", {"expires_at": "2026-12-22T03:03:01Z"}),
            (
                "expired at read",
                {"observed_at": "2026-12-22T02:59:00Z", "expires_at": NIGHT},
            ),
            ("wake already reached", {"wake_at": NIGHT}),
        ):
            with self.subTest(target=case):
                payload = self.disabled_target()
                alarm = payload["alarm"]
                if case == "missing skip flag":
                    del alarm["wake_target"]["skip_verified"]
                elif isinstance(invalid, dict):
                    alarm["wake_target"].update(invalid)
                else:
                    alarm["wake_target"] = invalid
                raw = self.seed_night(payload)
                self.assertNotIn("Time until target:", self.assert_sleep_view())
                self.assertEqual(self.run_prompt(), "")
                status, detail, stderr = self.invoke()
                self.assertEqual((status, stderr), (0, ""))
                self.assertIn("Planned alarm: disabled", detail)
                self.assertNotIn("Wake target", detail)
                self.assertEqual(
                    self.invoke("--json", binary_stdout=True), (0, raw, "")
                )

    def test_missing_and_expired_root_are_errors_only_for_explicit_view(self):
        for case in ("missing", "stale"):
            with self.subTest(case=case):
                if case == "stale":
                    payload = self.night()
                    # Only the root is stale; the wake and timeline are fresh.
                    payload["expires_at"] = "2026-12-22T03:01:00Z"
                    self.seed_night(payload)
                    self.clock.set(payload["expires_at"])
                status, stdout, stderr = self.run_sleep()
                self.assertNotIn(status, (0, 2))
                self.assertEqual(stdout, "")
                self.assertIn(case, stderr.lower())
                self.assertNotIn(str(self.cache_home), stderr)
                self.assertEqual(self.run_prompt(), "")
                if case == "missing":
                    self.assertFalse(self.cache_home.exists())

    def test_goal_minutes_accepts_endpoints_and_rejects_invalid_arguments(self):
        self.seed_night(self.night())
        for goal, local_target in (
            ("1", r"2026-12-22[ T]05:29"),
            ("1440", r"2026-12-21[ T]05:30"),
        ):
            with self.subTest(goal=goal):
                text = self.assert_sleep_view("--goal-minutes", goal)
                self.assertRegex(text, rf"(?m)^Bedtime target:.*{local_target}")
        for case, args in (
            ("zero", ("0",)),
            ("above maximum", ("1441",)),
            ("negative", ("-1",)),
            ("not an integer", ("not-a-number",)),
            ("overlong integer", ("9" * 5000,)),
            ("missing value", ()),
        ):
            with self.subTest(case=case):
                status, stdout, stderr = self.run_sleep("--goal-minutes", *args)
                self.assertEqual((status, stdout), (2, ""))
                self.assertTrue(stderr.strip())

    def test_terminal_cues_enforce_snapshot_local_hours_and_elapsed_horizon(self):
        for now, wake, day, prompt, progress in (
            ("2026-12-22T02:59:59Z", WAKE, None, "", ""),  # 21:59:59 local.
            (
                NIGHT,
                WAKE,
                None,
                "7h30 until planned wake\n",
                "Wake 05:30 · 7h30 left · 7h00 in 30m\n",
            ),  # 22:00 local.
            (
                "2026-12-22T08:59:59Z",
                WAKE,
                None,
                "1h30 until planned wake\n",
                "Wake 05:30 · 1h30 left · 1h00 in 30m\n",
            ),
            (
                "2026-12-22T09:00:00Z",
                WAKE,
                ("2026-12-22T09:00:00Z", "2026-12-23T09:00:00Z"),
                "",
                "",  # 04:00 local with a fresh new waking-day envelope.
            ),
            (
                NIGHT,
                "2026-12-22T15:00:00Z",
                None,
                "12h00 until planned wake\n",
                "Wake 10:00 · 12h00 left · 11h30 in 30m\n",
            ),
            (NIGHT, "2026-12-22T15:00:01Z", None, "", ""),  # Don't floor before gating.
        ):
            with self.subTest(now=now, wake=wake):
                payload = self.night(now, wake=wake, day=day)
                # Cap the old envelope at 04:00 without changing branch expiry.
                payload["expires_at"] = min(
                    payload["expires_at"], payload["waking_day"]["end"]
                )
                self.seed_night(payload)
                self.assertEqual(self.run_prompt(), prompt)
                self.assertEqual(self.run_progress(), progress)

    def test_progress_shows_thirty_minute_comparison_only_with_a_minute_left(self):
        for wake, expected in (
            ("2026-12-22T03:30:59Z", "Wake 22:30 · 30m left\n"),
            ("2026-12-22T03:31:00Z", "Wake 22:31 · 31m left · 1m in 30m\n"),
        ):
            with self.subTest(wake=wake):
                self.seed_night(self.night(wake=wake))
                self.assertEqual(self.run_progress(), expected)

    def test_progress_does_not_substitute_future_deadline_at_wake(self):
        payload = self.night(wake=NIGHT)
        payload["alarm"]["planned"]["deadline_at"] = WAKE
        self.seed_night(payload)
        self.assertEqual(self.run_progress(), "")

    def test_terminal_cues_allow_partial_but_not_unavailable_or_stale(self):
        for case, expected in (
            ("partial", "7h30 until planned wake\n"),
            ("unavailable", ""),
            ("stale", ""),
        ):
            with self.subTest(case=case):
                payload = self.night()
                timeline = payload["timeline"]
                if case == "stale":
                    self.clock.set("2026-12-22T03:01:00Z")
                    timeline["expires_at"] = "2026-12-22T03:01:00Z"
                elif case == "unavailable":
                    timeline.update(
                        availability=case, observed_at=None, expires_at=None
                    )
                else:
                    timeline["availability"] = case
                self.seed_night(payload)
                self.assertIn("Time until wake:", self.assert_sleep_view())
                self.assertEqual(self.run_prompt(), expected)
                cue = (
                    "Wake 05:30 · 7h30 left · 7h00 in 30m\n"
                    if case == "partial"
                    else ""
                )
                self.assertEqual(self.run_progress(), cue)

    def test_terminal_cues_preserve_schedule_priority_until_exact_shift_end(self):
        for now, prompt, progress in (
            (NIGHT, "15m until prep\n", ""),
            ("2026-12-22T03:15:00Z", "15m until leave\n", "Getting ready"),
            ("2026-12-22T03:30:00Z", "15m until start\n", "Commute"),
            ("2026-12-22T03:45:00Z", "", "Sample shift"),
            (
                "2026-12-22T05:00:00Z",
                "5h30 until planned wake\n",
                "Wake 05:30 · 5h30 left · 5h00 in 30m\n",
            ),
        ):
            with self.subTest(now=now):
                payload = self.night(now)
                payload["timeline"]["availability"] = "partial"
                shift = json.loads(WORK)["timeline"]["commitments"][0]
                shift.update(
                    prep_at="2026-12-22T03:15:00Z",
                    leave_at="2026-12-22T03:30:00Z",
                    start_at="2026-12-22T03:45:00Z",
                    end_at="2026-12-22T05:00:00Z",
                )
                payload["timeline"]["commitments"] = [shift]
                self.seed_night(payload)
                self.assertEqual(self.run_prompt(), prompt)
                line = self.run_progress()
                if progress in ("Getting ready", "Commute", "Sample shift"):
                    self.assertTrue(line.startswith(f"{progress} "), line)
                    remaining = "1h15" if progress == "Sample shift" else "15m"
                    self.assertTrue(line.endswith(f" {remaining} left\n"), line)
                    self.assertIn("░", line)
                else:
                    self.assertEqual(line, progress)

    def test_progress_waits_for_future_commitment_with_unknown_prep(self):
        payload = self.night()
        unknown = json.loads(read_fixture("valid/partial.json"))["timeline"][
            "commitments"
        ][0]
        unknown.update(start_at="2026-12-22T04:00:00Z", end_at="2026-12-22T04:30:00Z")
        payload["timeline"].update(availability="partial", commitments=[unknown])
        self.seed_night(payload)
        self.assertEqual(self.run_prompt(), "7h30 until planned wake\n")
        self.assertEqual(self.run_progress(), "")
