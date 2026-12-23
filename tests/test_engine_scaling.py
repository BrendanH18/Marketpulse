"""How much work the engine does as a ledger grows, counted in operations and never timed.

Each figure of the tax report once replayed the sold security's whole past, so twice the sales
took four times the work. These tests count replayed entries, ledger reads and lookups, and check
that the shortcuts agree with the plain replay they replace. All data is fictional."""

import io
import random
from collections import Counter
from datetime import date, timedelta

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse import csvio, desktop, ledger, tax, taxplan
from marketpulse.cli import main
from marketpulse.csvio import import_transactions
from marketpulse.ledger import new_issues, replay, sort_key
from marketpulse.models import Account, AccountType, Transaction, TxnType

A, B, TFSA = 1, 2, 3
ACCOUNTS = {
    A: Account(name="Fictional Margin", id=A),
    B: Account(name="Fictional Second Margin", id=B),
    TFSA: Account(name="Fictional TFSA", id=TFSA, type=AccountType.TFSA),
}
START = date(2020, 1, 1)


def on(n: int) -> str:
    return (START + timedelta(days=n)).isoformat()


def entry(kind, day, symbol="FICT", account=A, **kw):
    return Transaction(account_id=account, type=kind, date=on(day), symbol=symbol, currency="CAD", **kw)


def numbered(txns):
    for i, t in enumerate(txns, 1):
        t.id = i
    return txns


def losing_trades(pairs, *, splits=False):
    """One security bought every third day and partly sold at a loss the day after."""
    txns = []
    for i in range(pairs):
        txns.append(entry(TxnType.BUY, 3 * i, quantity=10, price=20))
        txns.append(entry(TxnType.SELL, 3 * i + 1, quantity=5, price=10))
        if splits and i % 40 == 20:
            txns += [entry(TxnType.SPLIT, 3 * i, ratio=2), entry(TxnType.SPLIT, 3 * i + 5, account=B, ratio=2)]
    return numbered(txns)


@pytest.fixture
def count(monkeypatch):
    """Count calls of module functions: `count(module, "name")`, then read `calls["name"]`."""
    calls = Counter()

    def watch(module, name):
        real = getattr(module, name)

        def counted(*args, **kwargs):
            calls[name] += 1
            return real(*args, **kwargs)

        monkeypatch.setattr(module, name, counted)

    watch.calls = calls
    return watch


# ── the tax engine ────────────────────────────────────────────────────────────


@pytest.mark.parametrize("splits", [False, True], ids=["no splits", "staggered splits"])
@pytest.mark.parametrize("rate", [1.0, None], ids=["known rates", "guessed gains"])
def test_the_tax_report_replays_each_entry_once_however_many_sales_need_their_window(count, splits, rate):
    count(tax, "_apply")
    count(tax, "pool_symbol")
    for pairs in (100, 400):
        count.calls.clear()
        txns = losing_trades(pairs, splits=splits)
        report = tax.compute(txns, ACCOUNTS, lambda day, ccy: rate, today="2030-01-01")
        assert len(report.dispositions) == pairs
        # Before: every sale replayed the entries up to its own window, 15,170 in all for 100 sales
        # and 183,470 for 400.
        assert count.calls["_apply"] == len(txns)
        assert count.calls["pool_symbol"] <= 3 * len(txns)


def test_a_security_without_losses_or_splits_is_never_replayed(count):
    count(tax, "_apply")
    txns = numbered(
        [entry(TxnType.BUY, 0, quantity=10, price=10)]
        + [entry(TxnType.SELL, i, quantity=1, price=20) for i in range(1, 6)]
        + [entry(TxnType.BUY, 0, "LOSS", quantity=10, price=10), entry(TxnType.SELL, 9, "LOSS", quantity=1, price=5)]
    )
    assert len(tax.compute(txns, ACCOUNTS, lambda day, ccy: 1.0, today="2030-01-01").dispositions) == 6
    assert count.calls["_apply"] == 2  # LOSS's own two entries


def mixed_ledger(seed):
    """Random entries of one security in three accounts, crowded enough to share days and windows."""
    r = random.Random(seed)
    kinds = [TxnType.BUY] * 5 + [TxnType.SELL] * 5 + [TxnType.TRANSFER] * 2 + [TxnType.SPLIT] * 2 + [TxnType.DRIP]
    txns = []
    for _ in range(60):
        kind, day, account = r.choice(kinds), r.randint(0, 260), r.choice([A, B, TFSA])
        if kind is TxnType.SPLIT:  # each account records the same split, on its own day
            ratio = r.choice([2, 3, 0.5])
            txns += [entry(kind, day + r.choice([0, 1, 30, 59, 60, 61]), account=a, ratio=ratio) for a in (A, B, TFSA)]
            continue
        target = r.choice([a for a in (A, B, TFSA) if a != account]) if kind is TxnType.TRANSFER else None
        txns.append(entry(kind, day, account=account, quantity=r.randint(1, 30), price=10, target_account_id=target))
    return sorted(numbered(txns), key=sort_key)


@pytest.mark.parametrize("seed", range(12))
def test_a_pool_history_answers_as_a_replay_up_to_each_day_would(seed):
    rows = mixed_ledger(seed)
    history = tax._pool_history(rows, ACCOUNTS)
    month = timedelta(days=tax.SUPERFICIAL_WINDOW_DAYS)
    for n in range(0, 330, 7):
        day = START + timedelta(days=n)
        lo, hi = (day - month).isoformat(), (day + month).isoformat()
        held = replay(rows, ACCOUNTS, until=day.isoformat()).open_holdings()
        assert history.held_on(day.isoformat()) == [((h.account_id, h.symbol), h.quantity) for h in held]
        bought = [t for t in rows if t.type in (TxnType.BUY, TxnType.DRIP) and lo <= t.date <= hi]
        assert history.purchases_between(lo, hi) == [(t, t.account_id != TFSA) for t in bought]
        # A split's rows span at most 60 days, so one that began by `hi` is complete by 90 days
        # after `day`: grouping only the rows up to then finds the same splits.
        last = (day + 3 * month).isoformat()
        applied = []
        for t in rows:
            before = (
                replay([x for x in rows if sort_key(x) < sort_key(t)], ACCOUNTS) if t.type is TxnType.SPLIT else None
            )
            if before and t.date <= last and (h := before.holdings.get((t.account_id, t.symbol))) and h.quantity > 1e-9:
                applied.append(t)
        splits = [e for e in tax._split_events(applied) if e.first <= hi and max(e.rows.values()) >= lo]
        assert history.splits_between(lo, hi) == splits


@pytest.mark.parametrize(("offset", "guessed"), [(-31, False), (-30, True), (30, True), (31, False)])
def test_a_guessed_sale_makes_the_cost_a_guess_only_with_a_purchase_within_thirty_days(offset, guessed):
    # Found by a search over sorted dates: the window includes both its ends.
    sold, later = (tax.Disposition(on(n), A, "FICT", 1, 10, 5, "USD", None, complete=False) for n in (200, 300))
    bought = {"FICT": [on(390), on(200 + offset), on(0)], "OTHER": [on(200)]}
    assert tax._guessed_costs([sold, later], bought) == (({"FICT": on(200)}, {1}) if guessed else ({}, set()))


# ── one read of the ledger ────────────────────────────────────────────────────


@pytest.fixture
def foreign_holdings(store, fake):
    """A US share bought in three years and partly sold at a loss, with every rate known."""
    margin = store.add_account(Account(name="Fictional Margin"))
    days = [(date.today() - timedelta(days=n)).isoformat() for n in (800, 400, 40)]
    for day in days:
        store.add_transaction(
            Transaction(margin.saved_id, TxnType.BUY, day, "AAPL", quantity=10, price=250, currency="USD")
        )
    store.add_transaction(
        Transaction(margin.saved_id, TxnType.SELL, days[-1], "AAPL", quantity=5, price=200, currency="USD")
    )
    store.set_room("TFSA", date.today().year, 5000)
    month = [(date.today() - timedelta(days=n)).isoformat() for n in range(820)]
    for pair in ("USDCAD=X", "CADUSD=X"):
        fake.set_history(pair, dict.fromkeys(month, 1.3 if pair == "USDCAD=X" else 0.77), "CAD")
    return margin


# In CAD the report and T1135 share a replay; the plan adds one, with the planned sales in it.
@pytest.mark.parametrize(("base", "replays"), [("CAD", 2), ("USD", 3)])
def test_desktop_tax_reads_the_ledger_once(tracker, foreign_holdings, count, monkeypatch, base, replays):
    tracker.config.base_currency = base
    alone = (tracker.tax_years(), tracker.foreign_property(), tracker.tax_plan())
    reads = []
    real = tracker.store.transaction_rows
    monkeypatch.setattr(tracker.store, "transaction_rows", lambda *a, **kw: reads.append(a) or real(*a, **kw))
    count(tax, "compute")
    monkeypatch.setattr(taxplan, "compute", tax.compute)
    payload = desktop.tax_report(tracker)
    assert len(reads) == 1  # before: 5, one for each part of the report
    assert count.calls["compute"] == replays  # before: 4
    # The shared read gives what each part gives alone.
    (years, report), foreign, plan = alone
    assert [y["net_gain"] for y in payload["years"]] == [y.net_gain for y in years]
    assert payload["issues"] == [desktop.issue_row(i) for i in report.issues]
    assert payload["foreign_property"] == [desktop.foreign_property_row(y) for y in foreign]
    assert payload["plan"] == desktop.tax_plan_row(plan)


def test_every_part_of_a_tax_report_describes_the_same_ledger(tracker, foreign_holdings, monkeypatch):
    # Before: the plan read the ledger again, so it offered a holding the rest of the report lacked.
    real = tracker.room

    def saved_meanwhile(**kwargs):
        tracker.store.add_transaction(
            Transaction(foreign_holdings.saved_id, TxnType.BUY, date.today().isoformat(), "XEQT.TO", 100, 50)
        )
        return real(**kwargs)

    monkeypatch.setattr(tracker, "room", saved_meanwhile)
    assert [s["symbol"] for s in desktop.tax_report(tracker)["plan"]["sales"]] == ["AAPL"]
    monkeypatch.undo()
    assert [s["symbol"] for s in desktop.tax_report(tracker)["plan"]["sales"]] == ["AAPL", "XEQT.TO"]


def test_returns_compare_a_value_with_the_contributions_behind_it(tracker, store, monkeypatch):
    # Before: performance() read the ledger again, so a deposit saved after the portfolio was
    # valued looked like a $1,000 loss until the next refresh.
    cash = store.add_account(Account(name="Fictional Cash", type=AccountType.CASH, track_cash=True))
    store.add_transaction(Transaction(cash.saved_id, TxnType.DEPOSIT, "2024-01-02", amount=5000, currency="CAD"))
    view = tracker.valuation(record=False)
    store.add_transaction(Transaction(cash.saved_id, TxnType.DEPOSIT, "2024-02-01", amount=1000, currency="CAD"))
    monkeypatch.setattr(store, "transactions", lambda *a, **kw: pytest.fail("the valuation already read the ledger"))
    assert tracker.performance(view).total_gain == 0
    monkeypatch.undo()
    assert tracker.performance(tracker.valuation(record=False)).net_contributions == 6000


def test_rebuilding_history_lists_holdings_only_on_days_with_entries(tracker, store, fake, monkeypatch):
    margin = store.add_account(Account(name="Fictional Margin"))
    days = [(date.today() - timedelta(days=n)).isoformat() for n in (300, 200, 100)]
    for day in days:
        store.add_transaction(Transaction(margin.saved_id, TxnType.BUY, day, "XEQT.TO", 1, 30, currency="CAD"))
    closes = {(date.today() - timedelta(days=n)).isoformat(): 30.0 + n for n in range(310)}
    fake.set_history("XEQT.TO", closes, "CAD")
    listed = []
    real = ledger.LedgerState.open_holdings
    monkeypatch.setattr(
        ledger.LedgerState, "open_holdings", lambda self, *a: listed.append(len(self.holdings)) or real(self, *a)
    )
    snaps = tracker.rebuild_history(write=False)
    assert len(snaps) == 301
    assert len(listed) == 1 + len(days)  # the archived-account check, then each day with an entry
    assert [s.net_worth for s in snaps] == [closes[s.date] * sum(d <= s.date for d in days) for s in snaps]


# ── saving and importing ──────────────────────────────────────────────────────


def test_a_change_is_checked_against_its_own_symbols_entries(count):
    txns = numbered(
        [entry(TxnType.BUY, i, f"OTHER{i % 9}", quantity=5, price=10) for i in range(500)]
        + [entry(TxnType.BUY, 0, quantity=5, price=10), entry(TxnType.SELL, 9, quantity=5, price=10)]
        + [entry(TxnType.SELL, 0, "SHORT", quantity=5, price=10)]  # a problem it already had
    )
    count(ledger, "_apply")
    without = [t for t in txns if not (t.symbol == "FICT" and t.type is TxnType.BUY)]
    assert [(i.txn_id, i.code) for i in new_issues(txns, without, ACCOUNTS)] == [(502, "sell_exceeds_held")]
    assert count.calls["_apply"] == 3  # FICT's two entries before the change and one after, not 1,005


def test_recording_a_sale_replays_only_its_symbol(tracker, store, count):
    margin = store.add_account(Account(name="Fictional Margin"))
    store.add_transactions(
        [
            Transaction(margin.saved_id, TxnType.BUY, on(i), symbol, 5, 10, currency="CAD")
            for i in range(200)
            for symbol in ("XEQT.TO", "OTHER.TO")[i % 50 != 0 :]
        ]
    )
    count(ledger, "_apply")
    tracker.add_transaction(Transaction(margin.saved_id, TxnType.SELL, on(250), "XEQT.TO", 20, 10, currency="CAD"))
    assert count.calls["_apply"] == 4 + 5  # its four purchases without the sale, then with it
    with pytest.raises(ValueError, match="only 0 held"):
        tracker.add_transaction(Transaction(margin.saved_id, TxnType.SELL, on(260), "XEQT.TO", 1, 10, currency="CAD"))


def csv_of(rows):
    return io.StringIO("\n".join(["date,type,symbol,quantity,price,amount,currency,account", *rows]))


def test_an_import_of_many_short_sales_replays_the_file_a_fixed_number_of_times(store, monkeypatch):
    # An export that starts after the shares were bought: every sale falls short.
    calls = []
    real = ledger._apply
    for module in (ledger, csvio):
        monkeypatch.setattr(module, "_apply", lambda *args: calls.append(args) or real(*args))
    store.add_account(Account(name="Fictional Margin"))
    for sales in (50, 200):
        calls.clear()
        rows = [f"{on(i)},SELL,FICT,1,10,,CAD,Fictional Margin" for i in range(sales)]
        rows += [f"{on(i)},DIVIDEND,FICT,,,5,CAD,Fictional Margin" for i in range(sales)]
        result = import_transactions(store, csv_of(rows), dry_run=True)
        assert result.added == sales and len(result.issues) == sales
        assert {i.code for i in result.issues} == {"sell_exceeds_held"}
        assert len(calls) <= 3 * len(rows)  # before: 6,375 for the first file, 100,500 for the second


def test_an_import_looks_up_each_account_once(store, monkeypatch):
    store.add_account(Account(name="Fictional Margin"))
    looked_up = Counter()
    real = type(store).get_account
    monkeypatch.setattr(type(store), "get_account", lambda self, ref: looked_up.update([ref]) or real(self, ref))
    rows = [f"{on(i)},BUY,FICT,1,10,,CAD,Fictional Margin" for i in range(50)]
    assert import_transactions(store, csv_of(rows)).added == 50
    assert looked_up["Fictional Margin"] == 1  # before: once for every row


def test_an_account_an_import_creates_changes_what_later_rows_find(store):
    # "tfsa" means the only TFSA account, until a row creates another one.
    store.add_account(Account(name="Fictional Savings", type=AccountType.TFSA))
    rows = [f"{on(i)},BUY,FICT,{i + 1},10,,CAD,{name}" for i, name in enumerate(("tfsa", "Second TFSA", "tfsa"))]
    result = import_transactions(store, csv_of(rows))
    assert result.accounts_created == ["Second TFSA", "tfsa"]
    names = {a.saved_id: a.name for a in store.accounts()}
    assert [names[t.account_id] for t in store.transactions()] == ["Fictional Savings", "Second TFSA", "tfsa"]


# ── writes ────────────────────────────────────────────────────────────────────


@pytest.fixture
def read_symbols(tracker, store, fake, monkeypatch):
    """Run a command, and get the symbols of the entries it read."""
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    margin = store.add_account(Account(name="Fictional Margin"))
    for symbol in ("AAA", "BBB", "CCC", "DDD"):
        fake.set_quote(symbol, 20, currency="CAD")
        for n in range(3):
            add_txn(store, margin, TxnType.BUY, on(n), symbol, 10, 20)
    add_txn(store, margin, TxnType.DEPOSIT, on(1), amount=50)
    seen: set[str] = set()
    rows = store.transaction_rows

    def recorded(*args, **kwargs):
        found = rows(*args, **kwargs)
        seen.update(row[3] for row in found)
        return found

    monkeypatch.setattr(store, "transaction_rows", recorded)

    def command(*args):
        seen.clear()
        result = CliRunner().invoke(main, [str(a) for a in args], catch_exceptions=False)
        assert result.exit_code == 0, result.output
        return set(seen)

    return command


def test_a_write_reads_only_the_entries_it_can_affect(read_symbols, store):
    ids = {t.symbol: t.saved_id for t in store.transactions()}
    assert read_symbols("buy", "AAA", 1, 20, "-d", on(5)) == {"AAA"}
    assert read_symbols("sell", "BBB", 1, 25, "-d", on(5)) == {"BBB"}
    assert read_symbols("txn", "edit", ids["CCC"], "--quantity", 11) == {"CCC"}
    assert read_symbols("txn", "edit", ids["CCC"], "--symbol", "DDD") == {"CCC", "DDD"}
    assert read_symbols("txn", "edit", ids["AAA"], "--quantity", 9, "--dry-run") == {"AAA"}
    assert read_symbols("txn", "delete", ids[""], "--yes") == {""}
    assert read_symbols("txn", "delete", ids["AAA"], ids["BBB"], "--yes") == {"AAA", "BBB"}


def test_a_purchase_reads_the_symbols_linked_to_it(read_symbols, store):
    store.link_identical("AAA", "CCC")
    assert read_symbols("buy", "AAA", 1, 20) == {"AAA", "CCC"}


def test_a_write_still_refuses_what_would_not_add_up_in_either_symbol(read_symbols, store):
    add_txn(store, store.accounts()[0], TxnType.SELL, on(9), "AAA", 30, 25)
    first = next(t for t in store.transactions(symbol="AAA"))
    # Moving a purchase to another symbol leaves the later sale of all 30 without 10 of its shares.
    with pytest.raises(AssertionError, match="AAA"):
        read_symbols("txn", "edit", first.saved_id, "--symbol", "BBB")
    with pytest.raises(AssertionError, match="AAA"):
        read_symbols("txn", "delete", next(t.saved_id for t in store.transactions(symbol="BBB")), first.saved_id, "-y")
    assert store.get_transaction(first.saved_id) == first


def test_a_symbol_edited_by_hand_to_lower_case_is_still_the_same_one(read_symbols, store):
    first, second, _ = store.transactions(symbol="AAA")
    store._exec("UPDATE transactions SET symbol = 'aaa' WHERE id IN (?, ?)", (first.saved_id, second.saved_id))
    add_txn(store, store.accounts()[0], TxnType.SELL, on(9), "AAA", 30, 25)
    read_symbols("txn", "edit", first.saved_id, "--quantity", 11)
    with pytest.raises(AssertionError, match="AAA"):
        read_symbols("txn", "delete", second.saved_id, "--yes")
    assert store.get_transaction(first.saved_id).quantity == 11 and store.get_transaction(second.saved_id)
