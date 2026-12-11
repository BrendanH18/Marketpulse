"""Private permissions for financial-data exports, using a fictional ledger."""

from __future__ import annotations

import json
import os
import stat
from pathlib import Path

import pytest
from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.files import open_private_text
from marketpulse.models import Account, AccountType, Asset, Transaction, TxnType
from marketpulse.tui.actions import action_export_csv

pytestmark = pytest.mark.skipif(os.name != "posix", reason="owner-only file modes require POSIX")


@pytest.fixture
def umask_022():
    previous = os.umask(0o022)
    try:
        yield
    finally:
        os.umask(previous)


@pytest.fixture
def cli(tracker, monkeypatch):
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    monkeypatch.setattr("marketpulse.cli.base.Config.load", lambda: tracker.config)
    return lambda *args: CliRunner().invoke(main, list(args), catch_exceptions=False)


@pytest.fixture
def ledger(store):
    account = store.add_account(Account(name="Fictional Taxable", type=AccountType.NONREG))
    store.upsert_asset(Asset("FICTUS", foreign_property=True))
    for kind, day, price in (
        (TxnType.BUY, "2024-03-04", 100),
        (TxnType.SELL, "2024-09-03", 110),
    ):
        store.add_transaction(
            Transaction(
                account_id=account.saved_id,
                type=kind,
                date=day,
                symbol="FICTUS",
                quantity=10,
                price=price,
                currency="CAD",
            )
        )
    return store


def assert_private_export(path: Path, header: str) -> str:
    text = path.read_text(encoding="utf-8")
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert text.splitlines()[0].startswith(header)
    return text


def test_export_fast_path_is_private(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "activity.csv"
    result = cli("export", str(path))
    assert result.exit_code == 0, result.output
    assert_private_export(path, "date,account,type,symbol")


def test_export_jsonl_path_is_private(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "activity.jsonl"
    result = cli("export", str(path), "--jsonl")
    assert result.exit_code == 0, result.output
    text = assert_private_export(path, "{")
    assert json.loads(text.splitlines()[0])["symbol"] == "FICTUS"


def test_export_no_overwrite_creates_private_file(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "activity.csv"
    result = cli("export", str(path), "--no-overwrite")
    assert result.exit_code == 0, result.output
    assert_private_export(path, "date,account,type,symbol")


def test_tax_csv_unfiltered_route_is_private(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "gains.csv"
    result = cli("tax", "--csv", str(path))
    assert result.exit_code == 0, result.output
    assert_private_export(path, "Tax year,Date,Account")


def test_tax_csv_filtered_route_is_private(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "gains-filtered.csv"
    result = cli("tax", "--symbol", "FICTUS", "--csv", str(path))
    assert result.exit_code == 0, result.output
    assert_private_export(path, "Tax year,Date,Account")


def test_tax_foreign_csv_is_private(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "foreign.csv"
    result = cli("tax", "foreign-property", "--year", "2024", "--csv", str(path))
    assert result.exit_code == 0, result.output
    assert_private_export(path, "year,as_of,currency,status")


def test_desktop_tax_csv_is_private(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "desktop-gains.csv"
    result = cli("desktop", "tax-csv", "--", str(path))
    assert result.exit_code == 0, result.output
    assert_private_export(path, "Tax year,Date,Account")


def test_tui_export_is_private(ledger, tmp_path, umask_022):
    path = tmp_path / "tui-activity.csv"
    notifications: list[str] = []

    class StubApp:
        tracker = type("TrackerStub", (), {"store": ledger})()

        def push_screen(self, screen, callback):
            callback(str(path))

        def notify(self, message, **kwargs):
            notifications.append(message)

    action_export_csv(StubApp())
    assert_private_export(path, "date,account,type,symbol")
    assert notifications and notifications[0].startswith("Exported 2 transactions")


def test_overwritten_export_is_private_and_replaced(cli, ledger, tmp_path, umask_022):
    path = tmp_path / "activity.csv"
    path.write_text("private junk", encoding="utf-8")
    path.chmod(0o644)

    result = cli("export", str(path))

    assert result.exit_code == 0, result.output
    text = assert_private_export(path, "date,account,type,symbol")
    assert "private junk" not in text


def test_export_refuses_symlink_without_touching_target(cli, ledger, tmp_path, umask_022):
    target = tmp_path / "target.csv"
    target.write_text("untouched", encoding="utf-8")
    link = tmp_path / "activity.csv"
    link.symlink_to(target)

    result = cli("export", str(link))

    assert result.exit_code == 1
    assert link.is_symlink()
    assert target.read_text(encoding="utf-8") == "untouched"


def test_open_private_text_exclusive_and_ignores_umask(ledger, tmp_path, umask_022):
    existing = tmp_path / "existing.txt"
    existing.write_text("existing", encoding="utf-8")
    with pytest.raises(FileExistsError):
        open_private_text(existing, exclusive=True)

    private = tmp_path / "private.txt"
    previous = os.umask(0)
    try:
        with open_private_text(private) as stream:
            stream.write("fictional")
    finally:
        os.umask(previous)
    assert stat.S_IMODE(private.stat().st_mode) == 0o600
    assert private.read_text(encoding="utf-8") == "fictional"


def test_open_private_text_leaves_file_unchanged_when_chmod_fails(tmp_path, monkeypatch, umask_022):
    path = tmp_path / "not-owned.txt"
    path.write_text("old", encoding="utf-8")
    path.chmod(0o644)

    def fail_fchmod(fd, mode):
        raise PermissionError("not the owner")

    monkeypatch.setattr("marketpulse.files.os.fchmod", fail_fchmod)
    with pytest.raises(PermissionError, match="not the owner"):
        open_private_text(path)

    assert path.read_text(encoding="utf-8") == "old"
    assert stat.S_IMODE(path.stat().st_mode) == 0o644


def test_open_private_text_refuses_a_named_pipe_with_a_reader(tmp_path, umask_022):
    pipe = tmp_path / "export.csv"
    os.mkfifo(pipe, 0o666)
    reader = os.open(pipe, os.O_RDONLY | os.O_NONBLOCK)
    try:
        with pytest.raises(OSError, match="Not a regular file"):
            open_private_text(pipe)
        assert os.read(reader, 1) == b""
    finally:
        os.close(reader)
