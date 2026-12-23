"""`python -m marketpulse`, which is how the app's bundled backend runs the CLI."""

from __future__ import annotations

import gc
import os
import sys

from .cli import App, main

# Commands that build one answer from the ledger and end: nearly all the app runs. The TUI, `automation`
# and anything else not listed keep Python's defaults.
ONE_SHOT = frozenset(
    "accounts acb-increase alerts allocation asset buy config deposit desktop dividend drip fee interest "
    "roc sell split status transfer txn watch withdraw".split()
)


def is_one_shot(args: list[str]) -> bool:
    # `watch live` goes on until it's stopped, so what each round allocates has to be collected.
    return bool(args) and args[0] in ONE_SHOT and args[:2] != ["watch", "live"]


def run() -> None:
    if is_one_shot(sys.argv[1:]):
        run_once()
    main(prog_name="marketpulse")


def run_once() -> None:
    """Run the command, then end the process at once. Python would first free everything the command
    read, one object at a time, and unload every module, which takes longer than most commands."""
    gc.disable()  # what a command allocates lives until it ends, so there's nothing to collect
    try:
        app = App()
    except Exception:
        return  # unreadable settings: `main` meets the same problem, and reports it
    code: str | int | None = None
    try:
        main(prog_name="marketpulse", obj=app)
    except SystemExit as e:
        code = e.code
    app.close()
    try:
        for stream in (sys.stdout, sys.stderr):
            if stream is not None:  # None when the process was started with it closed
                stream.flush()
    except (OSError, ValueError):
        sys.exit(code)  # Python tries again as it ends, and reports what it can't write
    if code is None or isinstance(code, int):
        os._exit(code or 0)
    sys.exit(code)


if __name__ == "__main__":
    run()
