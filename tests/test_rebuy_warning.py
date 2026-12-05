"""Recording a purchase that cancels a recent tax loss warns about it (CLI and terminal app)."""

import asyncio
import json
from dataclasses import replace
from datetime import date, timedelta
from uuid import uuid4

import pytest
from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.models import Account, Transaction, TxnType
from marketpulse.tui.app import MarketPulseApp


def ago(days):
    return (date.today() - timedelta(days)).isoformat()


WARNING = f"This may cancel a tax loss from selling XEQT.TO on {ago(10)}, because you bought within 30 days of selling."
PRIVATE = "This may cancel a tax loss, because you bought within 30 days of selling."


@pytest.fixture
def cli(tracker, monkeypatch):
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    monkeypatch.setattr("marketpulse.cli.base.Config.load", lambda: tracker.config)
    monkeypatch.setenv("COLUMNS", "300")
    return lambda *args: CliRunner().invoke(main, list(args), catch_exceptions=False)


@pytest.fixture
def sold(store):
    """100 XEQT.TO bought at $50, half of them sold at $40 ten days ago: a $500 loss."""
    account = store.add_account(Account(name="Birch Margin")).saved_id
    store.add_transaction(Transaction(account, TxnType.BUY, ago(200), "XEQT.TO", 100, 50, currency="CAD"))
    store.add_transaction(Transaction(account, TxnType.SELL, ago(10), "XEQT.TO", 50, 40, currency="CAD"))
    return account


@pytest.mark.parametrize("command", ["buy", "drip"])
@pytest.mark.parametrize("extra", [[], ["--dry-run"], ["--quiet"], ["--strict"], ["--request-id", str(uuid4())]])
def test_cli_warns_and_still_saves(cli, sold, store, command, extra):
    # A weekday, so --strict has no other reason to refuse the entry.
    day = next(d for d in map(ago, range(3)) if date.fromisoformat(d).weekday() < 5)
    r = cli(command, "xeqt.to", "20", "40", "-d", day, *extra)
    assert r.exit_code == 0, r.output
    assert r.output.count(WARNING) == 1
    assert len(store.transactions()) == (2 if extra == ["--dry-run"] else 3)
    if extra == ["--quiet"]:
        assert r.stdout.strip() == "3"


def test_cli_json_carries_the_warning(cli, sold):
    r = cli("buy", "XEQT.TO", "20", "40", "--json")
    assert json.loads(r.stdout)["notes"] == [WARNING]


def test_several_sales_share_one_warning(cli, sold, store):
    store.add_transaction(Transaction(sold, TxnType.SELL, ago(5), "XEQT.TO", 10, 40, currency="CAD"))
    # 60 units replace the 50 sold ten days ago and the 10 sold five days ago.
    r = cli("buy", "XEQT.TO", "60", "40")
    assert f"selling XEQT.TO on {ago(10)} and XEQT.TO on {ago(5)}, because" in r.output
    assert r.output.count("This may cancel") == 1


def test_one_purchase_cancels_each_loss_only_once(cli, sold, store):
    # 20 units replace 20 of the 50 sold first, so the later sale's loss stands (#262).
    store.add_transaction(Transaction(sold, TxnType.SELL, ago(5), "XEQT.TO", 10, 40, currency="CAD"))
    r = cli("buy", "XEQT.TO", "20", "40")
    assert WARNING in r.output
    assert ago(5) not in r.output


def test_no_warning_without_a_cancelled_loss(cli, sold):
    for args in (("buy", "AAPL", "1", "200"), ("buy", "XEQT.TO", "1", "40", "-d", ago(100)), ("sell", "XEQT.TO", "1")):
        r = cli(*args)
        assert r.exit_code == 0 and "This may cancel" not in r.output


def test_a_failed_check_never_looks_like_a_failed_save(cli, sold, store, tracker, monkeypatch):
    def broken(purchase):
        raise RuntimeError("Fictional failure")

    monkeypatch.setattr(tracker, "losses_cancelled", broken)
    r = cli("buy", "XEQT.TO", "20", "40")
    assert r.exit_code == 0 and "Bought 20 XEQT.TO" in r.output and "Fictional" not in r.output
    assert len(store.transactions()) == 3
    sent = save_in_tui(tracker, Transaction(sold, TxnType.BUY, ago(0), "XEQT.TO", 1, 40, currency="CAD"))
    assert len(store.transactions()) == 4 and [severity for _, severity in sent] == ["information"]


def save_in_tui(tracker, txn):
    """Save `txn` in the terminal app; the notifications it showed, as (message, severity)."""

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await app.workers.wait_for_complete()
            app.clear_notifications()
            await app.save_txn(txn).wait()
            await pilot.pause()
            return [(n.message, n.severity) for n in app._notifications]

    return asyncio.run(scenario())


@pytest.mark.parametrize("kind", [TxnType.BUY, TxnType.DRIP])
@pytest.mark.parametrize("private, expected", [(False, WARNING), (True, PRIVATE)])
def test_tui_warns_for_a_new_purchase(tracker, sold, kind, private, expected):
    tracker.config.privacy = private
    sent = save_in_tui(tracker, Transaction(sold, kind, ago(0), "XEQT.TO", 20, 40, currency="CAD"))
    assert (expected, "warning") in sent


def test_tui_warns_when_an_edit_moves_a_purchase_near_the_sale(tracker, sold, store):
    old = store.add_transaction(Transaction(sold, TxnType.BUY, ago(100), "XEQT.TO", 20, 40, currency="CAD"))
    assert (WARNING, "warning") in save_in_tui(tracker, replace(old, date=ago(0)))
