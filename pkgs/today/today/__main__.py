import os
import sys

from . import (
    TodayError,
    briefing,
    compact,
    detail,
    json_snapshot,
    progress,
    prompt,
    refresh,
    sleep,
)

_USAGE = (
    "usage: today [--json | --compact | --prompt | --progress]"
    " | today --briefing [--speak]"
    " | today --sleep [--goal-minutes N] | today refresh [--socket PATH]"
)


def _write_wire(raw):
    # Use UTF-8 wire bytes even when the process locale uses another encoding.
    # Text-only streams (such as an in-process CLI caller) have no byte buffer.
    output = getattr(sys.stdout, "buffer", None)
    if output is None:
        sys.stdout.write(raw.decode("utf-8"))
    else:
        output.write(raw)


def _print_view(text):
    if (
        sys.stdout.isatty()
        and "NO_COLOR" not in os.environ
        and os.environ.get("TERM") != "dumb"
    ):
        import shutil

        from .style import terminal_view

        text = terminal_view(text, shutil.get_terminal_size().columns)
    print(text)


def _sleep_goal(args):
    if not args:
        return None
    if len(args) == 2 and args[0] == "--goal-minutes":
        token = args[1]
        if token.isascii() and token.isdecimal():
            digits = token.lstrip("0")
            if 1 <= len(digits) <= 4 and 1 <= (minutes := int(digits)) <= 1440:
                return minutes
    raise ValueError("--goal-minutes requires a whole number from 1 to 1440")


def main(argv=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    try:
        if not argv:
            _print_view(detail())
        elif argv == ["--json"]:
            _write_wire(json_snapshot())
        elif argv in (["--briefing"], ["--briefing", "--speak"]):
            text = briefing()
            if "--speak" in argv:
                from .speech import speak

                speak(text)
            elif text:
                print(text)
        elif argv[0] == "--sleep":
            try:
                goal = _sleep_goal(argv[1:])
            except ValueError as error:
                print(f"today: {error}", file=sys.stderr)
                return 2
            _print_view(sleep(goal_minutes=goal))
        elif len(argv) == 1 and argv[0] in ("--compact", "--prompt", "--progress"):
            views = {"--compact": compact, "--prompt": prompt, "--progress": progress}
            text = views[argv[0]]()
            if text:
                print(text)
        elif argv == ["refresh"] or (
            len(argv) == 3 and argv[:2] == ["refresh", "--socket"] and argv[2]
        ):
            refresh(socket_path=argv[2] if len(argv) == 3 else None)
        elif argv in (["--help"], ["-h"]):
            print(_USAGE)
        else:
            print(_USAGE, file=sys.stderr)
            return 2
    except TodayError as error:
        print(f"today: {error}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
