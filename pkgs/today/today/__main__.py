import sys

from . import TodayError, compact, refresh


def main(argv=None):
    argv = sys.argv[1:] if argv is None else list(argv)
    if argv == ["--compact"]:
        text = compact()
        if text:
            print(text)
        return 0
    if argv == ["refresh"] or (
        len(argv) == 3 and argv[:2] == ["refresh", "--socket"] and argv[2]
    ):
        try:
            refresh(socket_path=argv[2] if len(argv) == 3 else None)
        except TodayError as error:
            print(f"today: {error}", file=sys.stderr)
            return 1
        return 0
    print("usage: today --compact | today refresh [--socket PATH]", file=sys.stderr)
    return 2


if __name__ == "__main__":
    sys.exit(main())
