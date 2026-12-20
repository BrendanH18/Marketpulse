"""Problems outside the program end a command with one clear line and exit code 1, not a traceback."""

import errno
import os
import sqlite3
import subprocess
import sys
from pathlib import Path

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse.cli import main
from marketpulse.cli.base import explain
from marketpulse.config import data_dir
from marketpulse.db import SchemaError, Store, latest_version
from marketpulse.models import Account, AccountType
from marketpulse.themes import DEFAULT_THEME, omarchy_active, palette_from_colors, resolve_palette


def cli(*args: str, **kwargs):
    result = CliRunner().invoke(main, args, **kwargs)
    assert result.exception is None or isinstance(result.exception, SystemExit), result.exception
    return result


@pytest.fixture
def ledger() -> Path:
    """A saved ledger with a backup, and no connection to it left open in this process."""
    store = Store.open_default()
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA))
    add_txn(store, account, "DEPOSIT", "2026-01-02", amount=100)
    store.backup()
    store.close()
    return data_dir() / "marketpulse.db"


@pytest.mark.parametrize("args", [["activity"], ["activity", "--json"], ["doctor", "--offline"], ["backup", "now"], []])
def test_a_damaged_ledger_is_reported_and_left_alone(ledger, args):
    ledger.write_bytes(b"not a database " * 100)
    result = cli(*args)
    assert result.exit_code == 1
    assert result.stderr.startswith("Error: ") and result.stderr.count("\n") == 1
    assert str(ledger) in result.stderr and "damaged" in result.stderr
    assert result.stdout == ""
    assert ledger.read_bytes() == b"not a database " * 100


def test_the_advice_for_a_damaged_ledger_brings_the_backup_back(ledger, tmp_path):
    ledger.write_bytes(b"not a database " * 100)
    advice = cli("activity").stderr
    assert "`marketpulse backup restore --latest`" in advice
    for file in ledger.parent.glob("marketpulse.db*"):
        file.rename(tmp_path / file.name)
    assert cli("backup", "restore", "--latest", "--yes").exit_code == 0
    assert cli("activity", "--count").stdout == "1\n"


def test_a_ledger_from_a_newer_version_says_to_upgrade(ledger):
    connection = sqlite3.connect(ledger)
    connection.execute(f"PRAGMA user_version = {latest_version() + 1}")
    connection.close()
    result = cli("activity")
    assert result.exit_code == 1
    assert "Upgrade MarketPulse to open it." in result.stderr


def test_a_data_folder_that_cannot_be_used_is_named(tmp_path, monkeypatch):
    path = tmp_path / "a file"
    path.touch()
    monkeypatch.setenv("MARKETPULSE_DATA", str(path))
    result = cli("activity")
    assert (result.exit_code, result.stderr) == (1, f"Error: {path}: File exists.\n")


def test_a_locked_ledger_says_to_try_again(ledger):
    holder = sqlite3.connect(ledger, isolation_level=None)
    holder.execute("BEGIN EXCLUSIVE")
    blocked = sqlite3.connect(ledger, timeout=0)
    with pytest.raises(sqlite3.OperationalError) as locked:
        blocked.execute("INSERT INTO meta VALUES ('a', 'b')")
    blocked.close()
    holder.close()
    assert explain(locked.value) == (
        f"{ledger} is busy in another MarketPulse window (database is locked). Try again in a moment."
    )


@pytest.mark.parametrize(
    "bug", [ValueError("x"), KeyError("x"), sqlite3.IntegrityError("x"), sqlite3.OperationalError("no such table: x")]
)
def test_a_bug_keeps_its_traceback(bug, monkeypatch):
    def broken(self):
        raise bug

    assert explain(bug) is None
    monkeypatch.setattr(Store, "transactions", broken)
    assert CliRunner().invoke(main, ["txn", "show", "1"]).exception is bug


def test_a_closed_pipe_is_not_a_problem_to_explain():
    assert explain(BrokenPipeError(errno.EPIPE, "Broken pipe")) is None


@pytest.mark.parametrize("kind", [OSError, SchemaError])
def test_a_message_written_for_the_user_is_shown_unchanged(kind, monkeypatch):
    def refuse(*args, **kwargs):
        raise kind("The ledger can't be opened. Do this.")

    monkeypatch.setattr(Store, "open_default", refuse)
    for args in (["activity"], ["desktop", "snapshot"], []):
        result = cli(*args)
        assert (result.exit_code, result.output) == (1, "Error: The ledger can't be opened. Do this.\n")


def run(*args: str, stdout) -> tuple[int, str]:
    result = subprocess.run([sys.executable, "-m", "marketpulse", *args], stdout=stdout, stderr=subprocess.PIPE)
    return result.returncode, result.stderr.decode()


@pytest.mark.parametrize(
    "args", [["activity"], ["activity", "--json"], ["desktop", "snapshot", "--cached"], ["desktop", "tax"]]
)
def test_a_reader_that_stops_early_ends_the_command_quietly(ledger, args):
    reader, writer = os.pipe()
    os.close(reader)
    assert run(*args, stdout=writer) == (1, "")
    os.close(writer)


@pytest.mark.skipif(not Path("/dev/full").exists(), reason="needs /dev/full")
@pytest.mark.parametrize("args", [["activity"], ["activity", "--json"]])
def test_output_to_a_full_disk_is_one_error(ledger, args):
    with open("/dev/full", "w") as full:
        assert run(*args, stdout=full) == (1, "Error: No space left on device.\n")


@pytest.mark.skipif(os.name != "posix", reason="closes the output with a POSIX shell")
def test_an_error_is_still_reported_when_output_is_closed(tmp_path, monkeypatch):
    path = tmp_path / "a file"
    path.touch()
    monkeypatch.setenv("MARKETPULSE_DATA", str(path))
    command = ["sh", "-c", 'exec "$0" -m marketpulse activity >&-', sys.executable]
    result = subprocess.run(command, stderr=subprocess.PIPE, text=True)
    assert (result.returncode, result.stderr) == (1, f"Error: {path}: File exists.\n")


def test_an_unreadable_omarchy_theme_is_skipped(tmp_path):
    for name, colors, theme in (
        ("not-utf8", b'accent = "\xff"', b"broken"),
        ("not-toml", b"accent =", b"broken"),
        ("name-not-utf8", b'accent = "#112233"', b"\xff"),
        ("good", b'accent = "#112233"', b"good"),
    ):
        (tmp_path / name / "theme").mkdir(parents=True)
        (tmp_path / name / "theme" / "colors.toml").write_bytes(colors)
        (tmp_path / name / "theme.name").write_bytes(theme)
    folders = tuple(tmp_path / name for name in ("missing", "not-utf8", "not-toml", "name-not-utf8", "good"))
    assert omarchy_active(folders) == ("good", {"accent": "#112233"})
    assert omarchy_active(folders[:-1]) is None


def test_colors_that_are_not_hex_fall_back():
    broken = {"accent": "#zzzzzz", "green": "#12", "red": "red", "yellow": "#gggggg", "cyan": "#12345678"}
    palette = palette_from_colors("broken", broken)
    default = resolve_palette(DEFAULT_THEME)
    for color in (palette.accent, palette.up, palette.down, palette.warn, palette.info, *palette.series):
        assert len(color) == len(default.accent) and int(color[1:], 16) >= 0
