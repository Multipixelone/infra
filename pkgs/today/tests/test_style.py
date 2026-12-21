"""Exercise CLI styling with synthetic reports and controlled stdout capabilities."""

import os
import re
import unittest
from contextlib import redirect_stderr, redirect_stdout
from io import BytesIO, StringIO, TextIOWrapper
from unittest.mock import patch

import today.__main__ as cli

SGR = re.compile(r"\x1b\[[0-9;]+m")
SLEEP = "Planned wake: 2027-11-07 05:30:00-05:00\nTime until wake: 7h30"
LABEL = "Warning: 2027-11-07 01:30:00-05:00 (disabled)"
DETAIL = (
    "Today (America/New_York)\n"
    "Timeline: available\n"
    "Usable time: 4h48 · prep 16:30\n"
    "- 2026-12-21 18:00:00-05:00 to 2026-12-21 23:00:00-05:00: "
    f"{LABEL} (in_person)\n"
    "Planned alarm: scheduled\n"
    "Phone alarm: confirmed\n"
    "Playback: unknown"
)


class Output(TextIOWrapper):
    tty = True

    def isatty(self):
        return self.tty


class StyleCliTests(unittest.TestCase):
    def invoke(self, *argv, tty=True, width=100, env=None, **views):
        with BytesIO() as wire, Output(wire, encoding="utf-8") as stdout:
            stdout.tty = tty
            stderr = StringIO()
            with (
                patch.dict(
                    os.environ, {"TERM": "xterm-256color", **(env or {})}, clear=True
                ),
                patch(
                    "shutil.get_terminal_size",
                    return_value=os.terminal_size((width, 24)),
                ),
                patch.multiple(cli, **views),
                redirect_stdout(stdout),
                redirect_stderr(stderr),
            ):
                status = cli.main(argv)
            stdout.flush()
            self.assertEqual((status, stderr.getvalue()), (0, ""))
            return wire.getvalue()

    def test_tty_highlights_sleep_countdown_and_detail_evidence(self):
        sleep = self.invoke("--sleep", sleep=lambda **_: SLEEP).decode()
        self.assertRegex(sleep, r"\x1b\[[0-9;]+m7h30\x1b\[0m")
        self.assertIn("Planned wake:", SGR.sub("", sleep))

        detail = self.invoke(detail=lambda: DETAIL).decode()
        self.assertRegex(detail, r"\x1b\[[0-9;]+mavailable\x1b\[0m")
        self.assertRegex(detail, r"\x1b\[[0-9;]+mconfirmed\x1b\[0m")
        self.assertIn("4h48 · prep 16:30", SGR.sub("", detail))
        # The label looks like trusted fields but must survive verbatim, with
        # neither timestamp reformatting nor warning styling inside it.
        self.assertIn(LABEL, detail)

    def test_narrow_sleep_keeps_alarm_off_warning_dates_and_distinct_offsets(self):
        report = (
            "Wake target (alarm disabled): 2027-11-07 01:30:00-05:00\n"
            "Time until target: 2h45\n"
            "Time-in-bed goal: 1h00\n"
            "Bedtime target: 2027-11-07 01:30:00-04:00 (already past)\n"
            "Warning: Alarm skip could not be verified."
        )
        width = 24
        text = self.invoke("--sleep", width=width, sleep=lambda **_: report).decode()
        self.assertRegex(text, r"\x1b\[[0-9;]+mWarning:")
        lines = SGR.sub("", text).splitlines()
        self.assertTrue(all(len(line) <= width for line in lines), lines)
        words = " ".join(" ".join(lines).split())
        target, _, rest = words.partition("Time until target:")
        self.assertIn("Wake target (alarm disabled):", target)
        for token in ("01:30", "2027-11-07", "-05:00"):
            self.assertIn(token, target)
        self.assertTrue(rest.startswith(" 2h45"))
        bedtime, _, warning = rest.partition("Warning:")
        self.assertIn("Bedtime target:", bedtime)
        for token in ("01:30", "2027-11-07", "-04:00", "(already past)"):
            self.assertIn(token, bedtime)
        self.assertIn("Alarm skip could not be verified.", warning)

    def test_color_opt_out_and_redirect_leave_reports_unchanged(self):
        for case, tty, env in (
            ("NO_COLOR present but empty", True, {"NO_COLOR": ""}),
            ("dumb terminal", True, {"TERM": "dumb"}),
            ("redirected stdout", False, {}),
        ):
            with self.subTest(case=case):
                self.assertEqual(
                    self.invoke("--sleep", tty=tty, env=env, sleep=lambda **_: SLEEP),
                    (SLEEP + "\n").encode(),
                )
                self.assertEqual(
                    self.invoke(tty=tty, env=env, detail=lambda: DETAIL),
                    (DETAIL + "\n").encode(),
                )

    def test_machine_views_are_plain_even_on_a_color_terminal(self):
        for mode, line in (
            ("prompt", "4h48 until prep"),
            ("progress", "Sample shift █░ 30m left"),
            ("compact", "4h48 · prep 16:30"),
        ):
            with self.subTest(mode=mode):
                self.assertEqual(
                    self.invoke(f"--{mode}", **{mode: lambda line=line: line}),
                    (line + "\n").encode(),
                )
        raw = '{  "label": "Café" }'.encode()
        self.assertEqual(self.invoke("--json", json_snapshot=lambda: raw), raw)
