"""Snapshot work may be reused, but bridge rows and edit/Tax revisions must stay identical."""

import hashlib
import json
from contextlib import closing
from dataclasses import asdict, replace
from datetime import date, datetime

import pytest
from click.testing import CliRunner

from marketpulse import desktop
from marketpulse import market as market_module
from marketpulse.cli import main
from marketpulse.db import Store
from marketpulse.market import CurlTransport, MarketData
from marketpulse.models import Account, AccountType, Alert, Transaction, TxnType
from marketpulse.services import Tracker


def test_snapshot_preserves_saved_watch_order_when_quotes_are_missing(tracker):
    symbols = ["QA-UNPRICED", "AAPL", "QA-MISSING"]
    tracker.store.remove_watch(tracker.store.watchlist())
    tracker.store.add_watch(symbols)
    payload = desktop.snapshot(tracker)
    assert payload["watchlist_symbols"] == symbols
    assert "QA-UNPRICED" not in {row["symbol"] for row in payload["status"]["watchlist"]}
    tracker.store.move_watch("QA-MISSING", -2)
    assert desktop.snapshot(tracker)["watchlist_symbols"] == ["QA-MISSING", "QA-UNPRICED", "AAPL"]


def test_snapshot_and_tax_payloads_share_cad_room_estimates(tracker, store, fake):
    old = store.add_account(Account(name="Fictional old RRSP", type=AccountType.RRSP, archived=True))
    store.set_room("RRSP", 2025, 7000)
    store.add_transaction(Transaction(old.saved_id, TxnType.DEPOSIT, "2025-01-04", amount=100, currency="USD"))
    current = desktop.snapshot(tracker)
    assert current["version"] == 2 and current["status"]["version"] == 1
    (room,) = current["room"]
    assert room["remaining"] is None and room["missing_fx"] == [{"date": "2025-01-04", "currency": "USD"}]
    assert "Fictional old RRSP" not in json.dumps(room)
    assert desktop.tax_report(tracker)["room"] == current["room"]
    fake.set_history("USDCAD=X", {"2025-01-03": 1.30}, currency="CAD")
    assert desktop.snapshot(tracker)["room"][0]["remaining"] == pytest.approx(6870)
    fake.calls.clear()
    # Each Mac refresh opens a new tracker and market client.
    reopened = Tracker(store, MarketData(fake, store=store), tracker.config)
    assert desktop.snapshot(reopened)["room"][0]["remaining"] == pytest.approx(6870)
    assert desktop.tax_report(reopened)["room"][0]["remaining"] == pytest.approx(6870)
    assert not any("USDCAD" in url for url, _ in fake.calls)


def test_snapshot_room_returns_missing_rates_when_shared_fx_budget_expires(tracker, store, monkeypatch):
    account = store.add_account(Account(name="Fictional FHSA", type=AccountType.FHSA))
    store.set_room("FHSA", 2025, 8000)
    store.add_transaction(Transaction(account.saved_id, TxnType.DEPOSIT, "0001-01-01", amount=100, currency="EUR"))
    store.add_transaction(Transaction(account.saved_id, TxnType.DEPOSIT, "2025-01-04", amount=100, currency="USD"))

    times = iter([1.0, 2.0, 6.0])
    attempted = []

    def close(symbol, start, *, timeout):
        attempted.append((symbol, start, timeout))
        return {}, "CAD"

    monkeypatch.setattr("marketpulse.services.monotonic", lambda: next(times))
    monkeypatch.setattr(tracker.market, "daily_closes", close)
    (room,) = desktop.snapshot(tracker)["room"]
    assert attempted == [("EURCAD=X", "0001-01-01", 4.0)]
    assert room["remaining"] is None
    assert room["missing_fx"] == [
        {"date": "0001-01-01", "currency": "EUR"},
        {"date": "2025-01-04", "currency": "USD"},
    ]


def test_unpriced_in_kind_contribution_is_unavailable_in_both_desktop_payloads(tracker, store):
    source = store.add_account(Account(name="Taxable"))
    tfsa = store.add_account(Account(name="Fictional TFSA", type=AccountType.TFSA))
    store.set_room("TFSA", 2025, 7000)
    store.add_transaction(Transaction(source.saved_id, TxnType.BUY, "2025-01-02", "XEQT.TO", quantity=10, price=40))
    transfer = store.add_transaction(
        Transaction(
            source.saved_id, TxnType.TRANSFER, "2025-01-03", "XEQT.TO", quantity=3, target_account_id=tfsa.saved_id
        )
    )
    (room,) = desktop.snapshot(tracker)["room"]
    assert room["remaining"] is None and room["missing_transfer_values"] == 1 and not room["missing_fx"]
    assert desktop.tax_report(tracker)["room"] == [room]
    store.update_transaction(replace(transfer, price=42))
    (priced,) = desktop.tax_report(tracker)["room"]
    assert priced["contributions"] == 126 and priced["missing_transfer_values"] == 0


def watched_usd_ledger(store):
    """A holding, its exchange rate, a watched symbol and an alert that would fire."""
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA))
    store.set_room("TFSA", 2025, 7000)
    store.add_transaction(Transaction(account.saved_id, TxnType.DEPOSIT, "2025-01-04", amount=100, currency="USD"))
    store.add_transaction(Transaction(account.saved_id, TxnType.BUY, "2025-01-04", "AAPL", quantity=2, price=40))
    store.add_watch(["XEQT.TO"])
    store.add_alert(Alert("AAPL", "above", 100))


# What a refresh records or stamps with the time, and an untouched ledger otherwise repeats.
PER_REFRESH = ("cached", "automation", "automation_history")


def comparable(payload):
    shown = {key: value for key, value in payload.items() if key not in PER_REFRESH}
    shown["status"] = {k: v for k, v in payload["status"].items() if k not in ("generated_at", "fired", "alerts")}
    shown["positions"] = [{k: v for k, v in p.items() if k != "quote_age_seconds"} for p in payload["positions"]]
    return shown


def test_cached_snapshot_matches_the_refresh_before_it_without_a_request(tracker, store, fake, notifications):
    watched_usd_ledger(store)
    fake.set_history("USDCAD=X", {"2025-01-03": 1.30}, currency="CAD")
    live = desktop.snapshot(tracker, fresh=True)
    assert live["cached"] is False and len(notifications) == 1
    runs, snapshots, backups = store.automation_runs(), store.snapshots(), store.backups()
    fake.calls.clear()
    saved = desktop.cached_snapshot(tracker)
    assert saved["cached"] is True and saved["status"]["stale"] is False
    assert comparable(saved) == comparable(live)
    assert saved["room"][0]["remaining"] is not None  # from the saved rate history
    assert saved["automation"] == live["automation"]
    # It reads only: no request, alert, snapshot, backup or recorded run.
    assert not fake.calls and len(notifications) == 1
    assert (store.automation_runs(), store.snapshots(), store.backups()) == (runs, snapshots, backups)


def test_cached_snapshot_shows_a_change_made_since_the_refresh(tracker, store, fake):
    watched_usd_ledger(store)
    before = desktop.snapshot(tracker, fresh=True)
    (holding,) = before["positions"]
    txn = next(t for t in store.transactions() if t.type is TxnType.BUY)
    store.update_transaction(replace(txn, quantity=3))
    after = desktop.cached_snapshot(tracker)
    assert after["positions"][0]["value"] == pytest.approx(holding["value"] * 1.5)
    assert after["ledger_revision"] != before["ledger_revision"]
    assert after["ledger_revision"] == desktop.snapshot(tracker, fresh=True)["ledger_revision"]


def test_cached_snapshot_marks_old_prices_stale_and_records_nothing(tracker, store, fake, notifications, monkeypatch):
    watched_usd_ledger(store)
    tracker.valuation(record=False)
    old = market_module.time.time() + market_module.SAVED_PRICE_CURRENT + 1
    monkeypatch.setattr(market_module.time, "time", lambda: old)
    saved = desktop.cached_snapshot(tracker)
    assert saved["status"]["stale"] is True and saved["status"]["market_state"] == ""
    assert saved["positions"][0]["stale"] is True
    assert not notifications and store.snapshots() == []


def test_cached_snapshot_before_any_refresh(tracker, store, fake):
    watched_usd_ledger(store)
    saved = desktop.cached_snapshot(tracker)
    assert not fake.calls
    assert saved["positions"][0]["value"] is None and saved["status"]["watchlist"] == []
    assert saved["watchlist_symbols"] == ["XEQT.TO"]
    # The room's historical rate isn't here yet, so the estimate says so rather than guessing.
    assert saved["room"][0]["remaining"] is None
    report = saved["automation"]
    assert report["last_run"] == "" and report["stale"] is False
    assert report["fired"] == report["errors"] == report["quote_errors"] == []
    assert saved["automation_history"]["runs"] == []
    json.dumps(saved, allow_nan=False)


def test_cached_room_never_uses_a_rate_from_before_the_contribution(tracker, store, fake):
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA))
    store.set_room("TFSA", 2025, 7000)
    store.add_transaction(Transaction(account.saved_id, TxnType.DEPOSIT, "2025-01-04", amount=100, currency="USD"))
    fake.set_history("USDCAD=X", {"2025-01-03": 1.30, "2025-01-10": 1.40}, currency="CAD")
    live = desktop.snapshot(tracker)["room"]
    key = "fx_history:USDCAD=X"
    saved = json.loads(store.get_meta(key))
    store.set_meta(key, json.dumps({**saved, "fetched_at": datetime(2025, 1, 11, 12).timestamp()}))
    # Old, but it covers the contribution (a Saturday, which takes Friday's rate).
    assert desktop.cached_snapshot(tracker)["room"] == live and live[0]["remaining"] is not None
    store.add_transaction(Transaction(account.saved_id, TxnType.DEPOSIT, "2025-02-03", amount=100, currency="USD"))
    (room,) = desktop.cached_snapshot(tracker)["room"]
    assert room["remaining"] is None and {"date": "2025-02-03", "currency": "USD"} in room["missing_fx"]


def test_cached_snapshot_does_not_wait_for_a_running_refresh(tracker, store):
    watched_usd_ledger(store)
    with store.automation_lock():
        assert desktop.cached_snapshot(tracker)["cached"] is True


def test_cached_snapshot_command(store, monkeypatch):
    def unexpected(*args, **kwargs):
        pytest.fail("A cached snapshot makes no request")

    monkeypatch.setattr(CurlTransport, "get_json", unexpected)
    result = CliRunner().invoke(main, ["desktop", "snapshot", "--cached"])
    assert result.exit_code == 0, result.output
    payload = json.loads(result.output)
    assert payload["cached"] is True and payload["version"] == 2 and payload["storage"]["empty"] is True
    for other in ("--fresh", "--demo"):
        assert CliRunner().invoke(main, ["desktop", "snapshot", "--cached", other]).exit_code == 2


def test_cached_snapshot_command_leaves_a_due_backup_to_the_next_command():
    with closing(Store()) as store:  # the ledger the CLI opens
        watched_usd_ledger(store)
        result = CliRunner().invoke(main, ["desktop", "snapshot", "--cached"])
        assert len(json.loads(result.output)["activity"]) == 2
        assert store.backups() == []
        assert CliRunner().invoke(main, ["accounts", "list"]).exit_code == 0
        assert [store.backup_reason(path) for path in store.backups()] == ["daily"]


def test_a_restore_after_the_ledger_was_read_records_no_snapshot(tracker, store):
    watched_usd_ledger(store)
    backup = store.backup(reason="manual")
    ledger = tracker.read_ledger()
    store.restore(backup)
    tracker.valuation(ledger=ledger)
    assert store.snapshots() == []
    tracker.valuation()
    assert len(store.snapshots()) == 1


def legacy_revision(record, generation):
    fields = json.dumps({**asdict(record), "generation": generation}, sort_keys=True, default=str)
    return hashlib.sha256(fields.encode()).hexdigest()[:16]


@pytest.mark.parametrize("kind", list(TxnType))
@pytest.mark.parametrize("generation", ["", "restored-fictional-ledger"])
def test_activity_and_transaction_revisions_preserve_the_original_fields(kind, generation):
    txn = Transaction(
        account_id=1,
        id=42,
        type=kind,
        date="2025-01-02",
        symbol="XEQT.TO",
        quantity=1.25,
        price=32.5,
        amount=7.5,
        fees=0.25,
        currency="CAD",
        note="Fictional épargne 🪴",
        ratio=2.0,
        target_account_id=2,
    )
    accounts = {2: Account(name="Fictional destination", id=2)}
    expected = {
        **asdict(txn),
        "value": txn.gross_value,
        "direction": txn.cash_direction,
        "target_account": accounts[2].name,
        "revision": legacy_revision(txn, generation),
    }
    assert desktop.activity_row(txn, accounts, generation) == expected
    assert txn.revision(generation) == expected["revision"]


def test_snapshot_reuses_rows_and_keeps_archived_transactions_in_ledger_revision(tracker, monkeypatch):
    store = tracker.store
    active = store.add_account(Account(name="Fictional active"))
    old = store.add_account(Account(name="Fictional archived", archived=True))
    for account in (active, old):
        store.add_transaction(Transaction(account_id=account.saved_id, type=TxnType.FEE, date="2025-01-02", amount=5))
    generation = store.restore_id
    txns = store.transactions()
    parts = [
        date.today().isoformat(),
        generation,
        hashlib.sha256(json.dumps(store.transaction_rows()).encode()).hexdigest(),
        *(legacy_revision(a, generation) for a in store.accounts(include_archived=True)),
        json.dumps(sorted(store.rooms().items())),
        tracker.base,
        repr(tracker.config.capital_gains_inclusion),
    ]
    expected = hashlib.sha256("\n".join(parts).encode()).hexdigest()[:16]
    reads = []
    serializations = []
    transactions = store.transaction_rows
    original_fields = Transaction.fields
    run_cycle = desktop.run_cycle

    def read_transactions(*args, **kwargs):
        reads.append(True)
        return transactions(*args, **kwargs)

    def serialize(txn):
        serializations.append(txn.saved_id)
        return original_fields(txn)

    def cycle_then_count(*args, **kwargs):
        cycle = run_cycle(*args, **kwargs)
        monkeypatch.setattr(store, "transaction_rows", read_transactions)
        return cycle

    monkeypatch.setattr(desktop, "run_cycle", cycle_then_count)
    monkeypatch.setattr(Transaction, "fields", serialize)
    payload = desktop.snapshot(tracker)
    assert payload["ledger_revision"] == expected
    assert [t["id"] for t in payload["activity"]] == [txns[0].saved_id]
    assert payload["activity"][0]["revision"] == legacy_revision(txns[0], generation)
    # The cycle's own read serves the rows and the replay. No contribution-room baseline means no extra read.
    assert len(reads) == 0
    assert serializations == [txns[0].saved_id]

    # A second refresh must not reuse an old row or hash, even for hidden transactions.
    store.update_transaction(replace(txns[1], amount=6))
    assert desktop.snapshot(tracker)["ledger_revision"] != expected


# ── the ledger the app already has ────────────────────────────────────────────


def without_activity(payload):
    return {key: value for key, value in payload.items() if key not in ("activity", "activity_unchanged")}


def test_a_known_revision_leaves_out_only_the_activity(tracker, store, notifications, monkeypatch):
    # The two live refreshes can straddle a second. Compare the whole provider status at a fixed time.
    monkeypatch.setattr(market_module, "_now_iso", lambda: "2025-01-06T12:00:00")
    watched_usd_ledger(store)
    full = desktop.snapshot(tracker, fresh=True)
    revision = full["ledger_revision"]
    assert full["activity_unchanged"] is False and len(full["activity"]) == 2
    for read in (desktop.cached_snapshot, lambda *a, **kw: desktop.snapshot(*a, fresh=True, **kw)):
        whole, known = read(tracker), read(tracker, known_revision=revision)
        assert known["activity"] == [] and known["activity_unchanged"] is True
        assert comparable(without_activity(known)) == comparable(without_activity(whole))
        for other in ("", "0" * 16):
            sent = read(tracker, known_revision=other)
            assert sent["activity"] == full["activity"] and sent["activity_unchanged"] is False


def edit_entry(store):
    store.update_transaction(replace(store.transactions()[0], note="Fictional change"))


def rename_account(store):
    store.update_account(replace(store.accounts()[0], name="Fictional renamed"))


def archive_account(store):
    store.update_account(replace(store.accounts()[0], archived=True))


def restore_backup(store):
    store.restore(store.backup(reason="manual"))


@pytest.mark.parametrize("change", [edit_entry, rename_account, archive_account, restore_backup])
def test_a_known_revision_from_before_a_change_gets_the_rows_again(tracker, store, change):
    watched_usd_ledger(store)
    before = desktop.cached_snapshot(tracker)
    change(store)
    after = desktop.cached_snapshot(tracker, known_revision=before["ledger_revision"])
    assert after["activity_unchanged"] is False
    assert after["activity"] == desktop.cached_snapshot(tracker)["activity"]


def test_an_entry_saved_by_another_window_during_the_refresh_is_shown(tracker, store, fake, monkeypatch):
    watched_usd_ledger(store)
    fake.set_quote("SHOP.TO", 90.0, 91.0, "CAD", "Shopify Inc.")
    known = desktop.snapshot(tracker)["ledger_revision"]
    check, reads = tracker.check_alerts, []
    rows = store.transaction_rows
    monkeypatch.setattr(store, "transaction_rows", lambda *a: reads.append(a) or rows(*a))

    def checked_while_another_window_saves(*args, **kwargs):
        with closing(Store(store.path)) as other:
            other.add_transaction(
                Transaction(store.accounts()[0].saved_id, TxnType.BUY, "2025-02-01", "SHOP.TO", quantity=2, price=80)
            )
        return check(*args, **kwargs)

    with monkeypatch.context() as during:
        during.setattr(tracker, "check_alerts", checked_while_another_window_saves)
        payload = desktop.snapshot(tracker, known_revision=known)
    assert payload["activity"][0]["symbol"] == "SHOP.TO" and len(reads) == 2
    # Everything is about the same ledger: a purchase beside the holdings from before it would look sold.
    (bought,) = [s for s in payload["securities"] if s["symbol"] == "SHOP.TO"]
    assert (bought["held"], bought["quantity"], bought["value"]) == (True, 2.0, 180.0)
    assert "SHOP.TO" in {p["symbol"] for p in payload["positions"]}
    assert payload["ledger_revision"] == desktop.cached_snapshot(tracker)["ledger_revision"] != known
    # With nobody else writing, what the refresh itself records isn't a reason to read the ledger again.
    reads.clear()
    assert desktop.snapshot(tracker, known_revision=payload["ledger_revision"])["activity_unchanged"] is True
    assert len(reads) == 1


@pytest.mark.parametrize("mode", ["--cached", "--fresh"])
def test_the_known_revision_option(mode, tracker, monkeypatch):
    answer = tracker.market.transport.get_json
    monkeypatch.setattr(CurlTransport, "get_json", lambda self, url, params, **timeout: answer(url, params))
    with closing(Store()) as store:  # the ledger the CLI opens
        watched_usd_ledger(store)

    def read(*args):
        result = CliRunner().invoke(main, ["desktop", "snapshot", mode, *args])
        assert result.exit_code == 0, result.output
        return json.loads(result.stdout)

    first = read()
    again = read("--known-revision", first["ledger_revision"])
    assert (len(first["activity"]), first["activity_unchanged"]) == (2, False)
    assert (again["activity"], again["activity_unchanged"]) == ([], True)
    assert again["ledger_revision"] == first["ledger_revision"]


def test_the_demo_ignores_a_known_revision():
    def read(*args):
        return json.loads(CliRunner().invoke(main, ["desktop", "snapshot", "--demo", *args]).stdout)

    first = read()
    again = read("--known-revision", first["ledger_revision"])
    assert again["activity"] and again["activity_unchanged"] is False
