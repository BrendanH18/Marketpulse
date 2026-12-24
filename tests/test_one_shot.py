"""`python -m marketpulse` ends a one-shot command without Python's cleanup. Only the time may show it:
the output, the exit code and the closed ledger must be those of an ordinary ending."""

import gc
import json
import os
import subprocess
import sys
from contextlib import closing
from pathlib import Path

import pytest

from marketpulse import __main__ as one_shot
from marketpulse.cli.root import MODULES
from marketpulse.config import config_path, data_dir
from marketpulse.db import Store
from marketpulse.models import Account, Transaction, TxnType

ORDINARY = "from marketpulse.cli import main; main(prog_name='marketpulse')"


@pytest.fixture
def ledger():
    """Enough entries that the snapshot is several times what a pipe holds."""
    with closing(Store.open_default()) as store:
        account = store.add_account(Account(name="Fictional")).saved_id
        for n in range(1200):
            store.add_transaction(
                Transaction(account, TxnType.BUY, "2024-01-02", "XEQT.TO", quantity=1, price=30, note=f"Entry {n}")
            )
    return data_dir() / "marketpulse.db"


def run(*args: str, how: tuple[str, ...] = ("-m", "marketpulse"), **options) -> tuple[int, str, str]:
    result = subprocess.run([sys.executable, *how, *args], capture_output=True, text=True, timeout=60, **options)
    return result.returncode, result.stdout, result.stderr


def test_every_one_shot_command_exists():
    assert {name for names in MODULES.values() for name in names} >= one_shot.ONE_SHOT


@pytest.mark.parametrize(
    ("args", "code"),
    [
        (["desktop", "transaction-status", "--help"], 0),
        (["txn", "show", "7", "--json"], 0),
        (["txn", "show", "99999"], 1),  # refused by the command
        (["buy", "XEQT.TO", "-c", "CAD", "--", "-1", "30"], 1),
        (["desktop", "snapshot", "--cached", "--demo"], 2),  # refused by Click
        (["buy"], 2),
        (["accounts", "nonsense"], 2),
        (["activity", "--json"], 0),  # not a one-shot command
    ],
)
def test_the_result_is_the_ordinary_one(ledger, args, code):
    result = run(*args)
    assert result == run(*args, how=("-c", ORDINARY))
    assert result[0] == code
    assert result[1] or result[2]


def test_a_long_payload_arrives_whole_through_a_pipe(ledger):
    code, out, err = run("desktop", "snapshot", "--cached")
    assert (code, err) == (0, "")
    assert len(out) > 300_000 and len(json.loads(out)["activity"]) == 1200


def test_a_write_is_folded_into_the_ledger_file(ledger):
    code, _, err = run("deposit", "250", "-a", "Fictional", "-d", "2024-02-01")
    assert (code, err) == (0, "")
    assert not list(ledger.parent.glob("*.db-*"))  # the write-ahead log goes when the ledger is closed
    with closing(Store.open_default()) as store:
        assert store.transactions()[-1].amount == 250


@pytest.mark.parametrize(
    ("args", "ends_at_once"),
    [(["watch", "add", "XEQT.TO"], True), (["watch"], True), (["watch", "live"], False), (["tui"], False), ([], False)],
)
def test_only_a_command_that_ends_skips_the_cleanup(monkeypatch, args, ends_at_once):
    ran = []
    monkeypatch.setattr(one_shot.sys, "argv", ["marketpulse", *args])
    monkeypatch.setattr(one_shot, "run_once", lambda: ran.append("once"))
    monkeypatch.setattr(one_shot, "main", lambda **options: ran.append("ordinary"))
    one_shot.run()
    assert (ran[0] == "once") is ends_at_once


def test_settings_that_cannot_be_used_are_reported_once():
    config_path().write_text("theme = [")
    result = run("accounts", "list")
    assert result == run("accounts", "list", how=("-c", ORDINARY))
    assert result[0] == 0 and result[2].count("invalid TOML") == 1


def test_a_problem_before_the_command_is_left_to_the_ordinary_run(monkeypatch):
    def refuse():
        raise PermissionError("settings folder")

    monkeypatch.setattr(one_shot, "App", refuse)
    try:
        one_shot.run_once()  # returns, so `run` goes on to `main`, which reports it
    finally:
        gc.enable()


@pytest.mark.skipif(os.name != "posix", reason="closes the output with a POSIX shell")
def test_a_command_whose_output_is_closed_still_saves(ledger):
    closed = 'exec "$0" -m marketpulse deposit 250 -a Fictional -d 2024-02-01 >&- 2>&-'
    result = subprocess.run(["sh", "-c", closed, sys.executable], timeout=60)
    assert result.returncode == 0
    with closing(Store.open_default()) as store:
        assert len(store.transactions()) == 1201


@pytest.mark.skipif(not Path("/dev/full").exists(), reason="needs /dev/full")
@pytest.mark.parametrize(
    ("full", "args"),
    [
        ("stdout", ["txn", "show", "7"]),
        ("stdout", ["desktop", "snapshot", "--cached"]),
        ("stderr", ["txn", "show", "99999"]),
    ],
)
def test_output_that_cannot_be_written_is_never_a_success(ledger, full, args):
    results = []
    for how in (("-m", "marketpulse"), ("-c", ORDINARY)):
        with open("/dev/full", "w") as unwritable:
            streams = {"stdout": subprocess.PIPE, "stderr": subprocess.PIPE, full: unwritable}
            result = subprocess.run([sys.executable, *how, *args], timeout=60, **streams)
        results.append((result.returncode, result.stdout, result.stderr))
    assert results[0] == results[1]
    assert results[0][0] != 0
