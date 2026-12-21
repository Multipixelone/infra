import sys

from . import TodayError, compact, detail, json_snapshot, progress, prompt, refresh

_USAGE = (
    "usage: today [--json | --compact | --prompt | --progress]"
    " | today refresh [--socket PATH]"
)


def _write_wire(raw):
    # Use UTF-8 wire bytes even when the process locale uses another encoding.
    # Text-only streams (such as an in-process CLI caller) have no byte buffer.
    output = getattr(sys.stdout, "buffer", None)
    if output is None:
        sys.stdout.write(raw.decode("utf-8"))
    else:
        output.write(raw)


def main(argv=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    try:
        if not argv:
            print(detail())
        elif argv == ["--json"]:
            _write_wire(json_snapshot())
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
