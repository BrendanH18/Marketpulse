"""Open a packaged MarketPulse.app's window on a fictional scratch ledger, and use it.

    uv run --locked python scripts/smoke_window_app.py --app "$RUNNER_TEMP/app/x86_64/MarketPulse.app"

AppKit and SwiftUI differ between versions of macOS, and what goes wrong between a window, its toolbar and its
details panel shows only when the app runs: it once crashed at every launch on macOS 15 and on no other version. So
this launches the app itself, drives it through the Accessibility API (scripts/drive_app.swift), and checks that:

1. the window opens while the engine is still working, and then shows the portfolio;
2. it opens and says so when the engine fails;
3. it opens long after the portfolio has loaded, from the menu bar app, with the workspace's name for a title;
4. the details panel closes with the selection, however quickly that goes, and when the selected entry is deleted by
   something else or belongs to another portfolio, and an alert's selection goes with its portfolio too;
5. in a narrow window, going to another workspace, recording an entry and the palette make the details' sheet close,
   and the palette gives the keyboard back to the list;
6. Return says why an entry can't be edited, in its details;
7. VoiceOver can open a month of the Income chart;
8. an engine older than the app is named as the problem.
9. an account's Show in Holdings link clears a previous asset-class filter.

The app runs from the bundle as built, on a scratch data folder and config, with a small script in place of its
engine that runs it, delays it or fails. It drives the screen for about two minutes, and needs the Accessibility
permission for the terminal or CI runner. The app's own defaults (dev.marketpulse.app) are saved first and put back
afterwards. macOS only; CI runs it on macOS 15 and on the version the menubar job has.
"""

from __future__ import annotations

import argparse
import json
import os
import shlex
import subprocess
import sys
import tempfile
import time
from collections.abc import Callable, Iterator
from contextlib import contextmanager
from pathlib import Path

from marketpulse import __version__
from marketpulse.menubar import assemble_app, info_plist

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "dev.marketpulse.app"
OPENING, FAILED = "Opening your portfolio…", "Couldn’t load your portfolio"
OVERVIEW = "Overview – 1 account"  # the window's title and subtitle
DETAILS = "Duplicate…"  # a button that only a selected entry's details have
UNSELECTED = "Select a transaction to see its details."  # what they say without one
OLD, NEW = "$1,000.00", "$250.00"  # the amounts of two entries, which find their rows
OUTDATED = "This version of the engine is too old for this."
# An engine that doesn't have this command yet.
OLDER = """[ "$1 $2" = "desktop performance" ] && echo "Error: No such command 'performance'." >&2 && exit 2"""
# With room for the details beside the workspace on a screen of 1024 by 768, and without: there they're a sheet.
WIDE, NARROW = ("1000", "700"), ("800", "680")
Command = Callable[..., None]


def run(*args: str | Path, **kwargs) -> subprocess.CompletedProcess:
    kwargs.setdefault("check", True)
    return subprocess.run([str(a) for a in args], **kwargs)


def passed(message: str) -> None:
    print(f"PASS: {message}", flush=True)


def wait_for_backend(timeout: float = 60) -> None:
    """Quitting the app leaves its engine running, which can still write to the scratch folder."""
    deadline = time.monotonic() + timeout
    backend = ("pgrep", "-f", "MarketPulse.app/Contents/Resources/backend/bin")
    while run(*backend, check=False, capture_output=True).returncode == 0 and time.monotonic() < deadline:
        time.sleep(0.1)


class App:
    """A running copy of the app."""

    def __init__(self, driver: Path, process: subprocess.Popen):
        self.driver, self.process = driver, process

    def drive(self, *command: str) -> None:
        if run(self.driver, str(self.process.pid), *command, check=False).returncode != 0:
            raise SystemExit(f"FAIL: {' '.join(command)}. The app {self.state()}.")

    def state(self) -> str:
        code = self.process.poll()
        return "is still running" if code is None else f"has quit (exit code {code})"

    def survives_opening(self) -> None:
        """A window that can't open takes the app with it within a second or two."""
        time.sleep(5)
        if self.process.poll() is not None:
            raise SystemExit(f"FAIL: opening the window. The app {self.state()}.")


def main() -> None:
    if sys.platform != "darwin":
        raise SystemExit("The packaged app smoke runs on macOS only.")
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--app", type=Path, required=True, help="The MarketPulse.app that build_app.py produced.")
    app: Path = parser.parse_args().app.resolve()
    binary = app / "Contents" / "MacOS" / "MarketPulseBar"
    cli = app / "Contents" / "Resources" / "backend" / "bin" / "marketpulse"
    if not (binary.is_file() and cli.is_file()):
        raise SystemExit(f"{app} isn't a packaged MarketPulse.app with a bundled backend.")
    if run("pgrep", "-f", "MarketPulseBar", check=False, capture_output=True).returncode == 0:
        raise SystemExit("Quit MarketPulse first: the smoke launches its own copy of the app.")

    with tempfile.TemporaryDirectory(prefix="marketpulse-window-smoke-") as tmp:
        scratch = Path(tmp)
        feed = scratch / "update-feed.json"  # the update check reads this instead of GitHub
        feed.write_text(json.dumps({"tag_name": f"v{__version__}", "prerelease": False, "draft": False}))
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": os.environ["HOME"],
            "MARKETPULSE_DATA": str(scratch / "data"),
            "MARKETPULSE_CONFIG": str(scratch / "config.toml"),
            "MARKETPULSE_UPDATE_FEED": str(feed),
            "NO_COLOR": "1",
        }

        def engine(*args: str) -> None:
            run(cli, *args, env=env, cwd="/", capture_output=True)

        # A fictional ledger in Canadian dollars, which needs no prices: entries 1, 2 and 3.
        engine("deposit", "--currency", "CAD", "--date", "-90d", "--", "1000")
        engine("deposit", "--currency", "CAD", "--date", "-60d", "--", "250")
        engine("interest", "--currency", "CAD", "--date", "-30d", "--", "4.75")

        driver = scratch / "drive_app"
        run("swiftc", "-O", ROOT / "scripts" / "drive_app.swift", "-o", driver)
        saved = scratch / "defaults.plist"
        domains = run("defaults", "domains", capture_output=True, text=True).stdout.strip().split(", ")
        had_defaults = BUNDLE_ID in domains
        if had_defaults:
            run("defaults", "export", BUNDLE_ID, saved)  # stops here, before launch, if it can't be saved

        @contextmanager
        def launched(name: str, before: str = "", program: Path = binary) -> Iterator[App]:
            """The app, with an engine that runs this shell script before each command."""
            print(f"\n{name}", flush=True)
            stub = scratch / "marketpulse"
            stub.write_text(f'#!/bin/sh\n{before}\nexec {shlex.quote(str(cli))} "$@"\n')
            stub.chmod(0o755)
            # A clean slate each time: no remembered window, and no refresh while the window is in use.
            run("defaults", "delete", BUNDLE_ID, check=False, capture_output=True)
            run("defaults", "write", BUNDLE_ID, "checkForUpdates", "-bool", "false")
            run("defaults", "write", BUNDLE_ID, "refreshSeconds", "-int", "300")
            # In English, for this process only: the driver finds controls by their labels.
            command = [str(program), "-AppleLanguages", "(en)", "-AppleLocale", "en_CA"]
            process = subprocess.Popen(command, env={**env, "MARKETPULSE_CLI": str(stub)}, cwd="/")
            try:
                yield App(driver, process)
            finally:
                process.terminate()
                try:
                    process.wait(timeout=15)
                except subprocess.TimeoutExpired:
                    process.kill()
                wait_for_backend()

        try:
            with launched("A slow engine", "sleep 10") as it:
                it.survives_opening()
                it.drive("wait-text", OPENING)
                it.drive("wait-text", OVERVIEW)
                passed("the window opened before the portfolio had loaded, and then showed it")

            with launched("A failing engine", "echo 'Error: The ledger is locked.' >&2; exit 1") as it:
                it.survives_opening()
                it.drive("wait-text", FAILED)
                passed("the window opened without a portfolio to show")

            menu_bar = scratch / "MarketPulse Bar.app"
            assemble_app(menu_bar, binary, info_plist("MarketPulse Bar", BUNDLE_ID, __version__, menubar=True))
            run("codesign", "--force", "--sign", "-", menu_bar)
            with launched("From the menu bar", program=menu_bar / "Contents" / "MacOS" / "MarketPulseBar") as it:
                time.sleep(5)  # until the portfolio has loaded, and nothing changes any more
                it.drive("menu", "Window", "Open MarketPulse")
                it.survives_opening()
                it.drive("wait-text", OVERVIEW)
                passed("the window opened with its title once the portfolio had loaded")

            with launched("A portfolio", OLDER) as it:
                it.survives_opening()
                it.drive("wait-text", OVERVIEW)
                it.drive("resize", *WIDE)
                for use in USES:
                    use(it.drive, engine)
                    passed(use.__doc__ or use.__name__)
        finally:
            if had_defaults:
                run("defaults", "import", BUNDLE_ID, saved)
            else:
                run("defaults", "delete", BUNDLE_ID, check=False, capture_output=True)


def closes_with_selection(drive: Command, engine: Command) -> None:
    """the details panel closed with the selection, also while it was still opening"""
    drive("workspace", "Activity")
    drive("select", NEW)
    drive("wait-enabled", DETAILS)
    drive("deselect", NEW)
    drive("wait-gone", DETAILS)
    drive("settle")
    drive("wait-no-text", UNSELECTED)
    drive("select-briefly", NEW)
    drive("settle")
    drive("wait-no-text", UNSELECTED)


def closes_with_entry(drive: Command, engine: Command) -> None:
    """the details panel closed when its entry was deleted by something else"""
    drive("workspace", "Activity")
    drive("select", NEW)
    drive("wait-enabled", DETAILS)
    engine("txn", "delete", "--yes", "--", "2")
    drive("menu", "View", "Refresh")
    drive("wait-gone", DETAILS)
    drive("settle")
    drive("wait-no-text", UNSELECTED)


def closes_for_demo(drive: Command, engine: Command) -> None:
    """the demo, which has an entry 1 too, started with nothing selected"""
    drive("workspace", "Activity")
    drive("select", OLD)
    drive("wait-enabled", DETAILS)
    drive("menu", "Help", "Explore a Demo Portfolio")
    drive("wait-text", "Demo portfolio")
    drive("settle")
    drive("wait-gone", DETAILS)
    drive("menu", "Help", "Leave the Demo")
    drive("wait-text", OLD)


def forgets_alert_for_demo(drive: Command, engine: Command) -> None:
    """an alert selected before the demo wasn't selected after it, when its number could be another's"""
    engine("alerts", "add", "--", "FICT.TO", "above", "10")
    engine("alerts", "pause", "1")  # so no refresh asks for its price
    drive("workspace", "Watchlist")
    drive("menu", "View", "Refresh")
    drive("press-prefix", "FICT.TO")
    drive("press", "Cancel")
    drive("wait-selected", "FICT.TO")
    drive("menu", "Help", "Explore a Demo Portfolio")
    drive("wait-text", "Demo portfolio")
    drive("wait-no-text", "FICT.TO")
    drive("menu", "Help", "Leave the Demo")
    drive("wait-text", "FICT.TO")
    drive("settle")
    drive("wait-unselected", "FICT.TO")


def opens_account_holdings(drive: Command, engine: Command) -> None:
    """Show in Holdings showed the account's shares even after filtering Holdings to ETFs"""
    drive("menu", "Help", "Explore a Demo Portfolio")
    drive("wait-text", "Demo portfolio")
    drive("workspace", "Holdings")
    drive("choose", "Asset class", "ETF")
    drive("wait-no-text", "AAPL")
    drive("workspace", "Accounts")
    drive("press-prefix", "Future RRSP")
    drive("press", "Show in Holdings")
    drive("wait-text", "All classes")
    drive("wait-text", "AAPL")
    drive("wait-no-text", "XEQT.TO")
    drive("workspace", "Activity")
    drive("menu", "Help", "Leave the Demo")
    drive("wait-text", OLD)


def opens_month(drive: Command, engine: Command) -> None:
    """the Income chart opened its month's entries for VoiceOver"""
    drive("workspace", "Income")
    drive("adjust", "Monthly income chart", "down")
    drive("press", "Monthly income chart")
    drive("wait-text", "Activity –")
    drive("press", "Clear filters")


def names_older_engine(drive: Command, engine: Command) -> None:
    """an engine that's older than the app was named as the problem"""
    drive("workspace", "Performance")
    drive("wait-text", OUTDATED)
    drive("wait-gone", "Try again")


def details_sheet(drive: Command) -> None:
    drive("workspace", "Activity")
    drive("select", OLD)
    drive("key", "space")
    drive("wait-enabled", "Done")


def sheet_makes_way_for_workspace(drive: Command, engine: Command) -> None:
    """another workspace closed the details' sheet"""
    drive("resize", *NARROW)
    details_sheet(drive)
    drive("workspace", "Overview")
    drive("wait-text", "Net worth")


def sheet_makes_way_for_form(drive: Command, engine: Command) -> None:
    """a form opened in place of the details' sheet"""
    drive("resize", *NARROW)
    details_sheet(drive)
    drive("menu", "File", "Record Transaction…")
    drive("wait-enabled", "Cancel")
    drive("press", "Cancel")
    drive("wait-gone", "Cancel")


def explains_uneditable(drive: Command, engine: Command) -> None:
    """Return opened the details of an entry that can't be edited, as in the demo"""
    drive("resize", *NARROW)
    drive("menu", "Help", "Explore a Demo Portfolio")
    drive("wait-text", "Demo portfolio")
    drive("workspace", "Activity")
    drive("select", "AAPL")
    drive("key", "return")
    drive("wait-enabled", "Done")
    drive("press", "Done")
    drive("menu", "Help", "Leave the Demo")
    drive("wait-text", OLD)


def sheet_makes_way_for_palette(drive: Command, engine: Command) -> None:
    """the palette opened in place of the details' sheet, and gave the keyboard back to the list"""
    drive("resize", *NARROW)
    details_sheet(drive)
    drive("menu", "Edit", "Find Anything…")
    drive("settle")
    drive("type", "zzqq")
    drive("wait-text", "Nothing matches")
    drive("key", "escape")
    drive("wait-no-text", "Nothing matches")
    drive("settle")
    drive("key", "space")
    drive("wait-enabled", "Done")


# What the window does, in one launch. Each says what it showed.
USES = [
    closes_with_selection,
    closes_with_entry,
    closes_for_demo,
    forgets_alert_for_demo,
    opens_account_holdings,
    opens_month,
    names_older_engine,
    sheet_makes_way_for_workspace,
    sheet_makes_way_for_form,
    explains_uneditable,
    sheet_makes_way_for_palette,
]


if __name__ == "__main__":
    main()
