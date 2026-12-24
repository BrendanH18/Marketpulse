"""`desktop performance`: returns only for the part of the saved history where they're right.

Each trap below is an ordinary thing to do that makes the engine's own time-weighted or money-weighted
return wrong (`Tracker.performance`, which stays as it is). The report must show the right figure or
none. Days are simulated one at a time, saving a value each day as the app does. All data is fictional."""

import json
import math
import random
from dataclasses import replace
from datetime import date, timedelta
from itertools import pairwise

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse import analytics, desktop, desktop_reports, services, valuation
from marketpulse.cli import main
from marketpulse.db import Snapshot, Store
from marketpulse.desktop_reports import performance_report
from marketpulse.models import Account, AccountType, Asset, AssetKind, Transaction, TxnType

REAL_DATE = date
START = date(2025, 3, 3)


class Calendar:
    """Moves the engine's idea of today, and saves the portfolio's value as a refresh would."""

    def __init__(self, tracker, fake, monkeypatch):
        self.tracker, self.fake, self.today = tracker, fake, START
        calendar = self

        class Today(REAL_DATE):
            @classmethod
            def today(cls):
                return cls(calendar.today.year, calendar.today.month, calendar.today.day)

        for module in (services, valuation, analytics, desktop, desktop_reports):
            monkeypatch.setattr(module, "date", Today)

    def on(self, days: int) -> str:
        return (START + timedelta(days=days)).isoformat()

    def save(self, first: int, last: int | None = None, **prices: float) -> None:
        """Open the app once a day from day `first` to day `last`, at these prices."""
        for symbol, price in prices.items():
            self.price(symbol, price)
        for day in range(first, (first if last is None else last) + 1):
            self.today = START + timedelta(days=day)
            self.tracker.market.clear_cache()
            self.tracker.valuation()

    def price(self, symbol: str, price: float) -> None:
        name = {"USDCAD": "USDCAD=X", "CADUSD": "CADUSD=X"}.get(symbol, symbol)
        currency = {"AAPL": "USD", "CADUSD": "USD"}.get(symbol, "CAD")
        self.fake.set_quote(name, price, price, currency)


@pytest.fixture
def days(tracker, fake, monkeypatch):
    calendar = Calendar(tracker, fake, monkeypatch)
    calendar.price("ETF", 40.0)
    return calendar


@pytest.fixture
def account(store):
    return store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA))


def notes(report):
    return {note["code"]: note["args"] for note in report["notes"]}


def shown(report):
    """The time-weighted total and since when, if it's shown at all."""
    result = report["time_weighted"]
    return result and (result["total_pct"], result["since"])


# ── an ordinary ledger ────────────────────────────────────────────────────────


@pytest.fixture
def ordinary(days, store, tracker):
    """Fourteen months of monthly deposits, purchases in two currencies, dividends and a sale, with a
    value saved each day. Also the growth of 1 those prices really gave, worked out without the engine."""
    fake, rng = days.fake, random.Random(7)
    account = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, track_cash=True))
    invested = store.add_account(Account(name="Cedar RRSP", type=AccountType.RRSP))
    prices, cash, units, growth, before = {"ETF": 40.0, "AAPL": 200.0, "USDCAD": 1.35}, 0.0, {}, [1.0], None
    for n in range(425):
        day = days.on(n)
        prices = {s: p * math.exp(rng.gauss(0.0004, 0.004 if s == "USDCAD" else 0.011)) for s, p in prices.items()}
        etf, share, rate = prices["ETF"], prices["AAPL"], prices["USDCAD"]
        flow = 0.0
        if n % 30 == 0:
            add_txn(store, account, TxnType.DEPOSIT, day, amount=2000)
            add_txn(store, account, TxnType.BUY, day, "ETF", 20, etf, fees=4.95)
            add_txn(store, invested, TxnType.BUY, day, "AAPL", 2, share, ccy="USD")  # counts as money in
            cash += 2000 - 20 * etf - 4.95
            units = {"ETF": units.get("ETF", 0) + 20, "AAPL": units.get("AAPL", 0) + 2}
            flow += 2000 + 2 * share * rate
        if n % 91 == 80:
            add_txn(store, account, TxnType.DIVIDEND, day, "ETF", amount=0.2 * units["ETF"])
            add_txn(store, invested, TxnType.DIVIDEND, day, "AAPL", amount=0.25 * units["AAPL"], ccy="USD")
            cash += 0.2 * units["ETF"]
            flow -= 0.25 * units["AAPL"] * rate  # paid out of an account that follows no cash
        if n == 300:
            add_txn(store, account, TxnType.SELL, day, "ETF", 15, etf)
            cash += 15 * etf
            units["ETF"] -= 15
        fake.set_quote("ETF", etf, etf, "CAD")
        fake.set_quote("AAPL", share, share, "USD")
        fake.set_quote("USDCAD=X", rate, rate, "CAD")
        days.save(n)
        value = cash + units["ETF"] * etf + units["AAPL"] * share * rate
        growth.append(growth[-1] * ((value - flow) / before if before else 1.0))
        before = value
    return growth[1:]


def test_an_ordinary_history_is_shown_in_full(tracker, store, ordinary):
    report = performance_report(tracker)
    assert report["notes"] == []
    result = report["time_weighted"]
    assert (result["since"], result["through"], result["days"]) == ("2025-03-03", "2026-05-01", 424)
    assert result["total_pct"] == pytest.approx((ordinary[-1] - 1) * 100, abs=2e-4)
    assert result["annual_pct"] == pytest.approx((ordinary[-1] ** (365 / 424) - 1) * 100, abs=2e-4)
    moves = [new / old - 1 for old, new in pairwise(ordinary)]
    mean = sum(moves) / len(moves)
    spread = math.sqrt(sum((m - mean) ** 2 for m in moves) / (len(moves) - 1) * 365) * 100
    assert result["volatility_pct"] == pytest.approx(spread, abs=1e-3)
    worst = min(level / max(ordinary[: n + 1]) - 1 for n, level in enumerate(ordinary)) * 100
    assert result["drawdown"]["max_pct"] == pytest.approx(worst, abs=2e-4)
    assert [p["index"] for p in report["points"]] == pytest.approx(ordinary, abs=2e-6)
    # The same money-weighted return as `marketpulse perf`, and contributions that end where it does.
    perf = tracker.performance(tracker.valuation(record=False))
    money = report["money_weighted"]
    assert money["annual_pct"] == pytest.approx(perf.xirr_pct, abs=1e-4)
    assert money["net_contributions"] == report["points"][-1]["contributions"] == round(perf.net_contributions, 2)
    assert money["gain"] == pytest.approx(money["value"] - money["net_contributions"], abs=0.011)
    assert report["coverage"] == {"snapshots": 425, "other_currency": 0, "missing_days": 0, "longest_gap": None}


def test_months_and_years_multiply_to_the_whole_return(tracker, ordinary):
    report = performance_report(tracker)
    assert [row["period"] for row in report["years"]] == ["2025", "2026"]
    assert [row["period"] for row in report["months"]][::13] == ["2025-03", "2026-04"]
    for rows in (report["years"], report["months"]):
        whole = math.prod(1 + row["return_pct"] / 100 for row in rows)
        assert (whole - 1) * 100 == pytest.approx(report["time_weighted"]["total_pct"], abs=2e-3)
        assert [row["partial"] for row in rows] == [True, *[False] * (len(rows) - 2), True]
        assert not any(row["approximate"] for row in rows)


def test_the_report_makes_no_request_and_records_nothing(tracker, store, fake, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0, 40)
    fake.calls.clear()
    days.today += timedelta(days=1)
    changes = store._conn.total_changes
    report = performance_report(tracker)
    assert report["as_of"] == days.on(41) and shown(report) == (0.0, days.on(0))
    assert report["time_weighted"]["through"] == report["points"][-1]["date"] == days.on(40)  # nothing saved today
    assert not fake.calls and store._conn.total_changes == changes


# ── F1: a split in a rebuilt history ──────────────────────────────────────────


def test_history_rebuilt_across_a_split_counts_from_the_split(tracker, store, fake, days, account):
    # Yahoo divides the closes from before the split, so 10 units were worth half as much until then.
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 80)
    add_txn(store, account, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    fake.set_history("ETF", {days.on(n): 40.0 for n in range(61)}, "CAD")
    days.today = START + timedelta(days=60)
    tracker.backfill()
    assert tracker.performance(tracker.valuation(record=False)).twr_pct == pytest.approx(100)  # nothing was gained
    report = performance_report(tracker)
    assert shown(report) == (0.0, days.on(20))
    assert report["time_weighted"]["drawdown"]["max_pct"] == 0
    assert notes(report)["time_weighted_starts_later"] == {"date": days.on(20), "reason": "split"}
    assert [p["index"] for p in report["points"][18:22]] == [None, None, 1.0, 1.0]


@pytest.mark.parametrize("late", [0, 1, 6])
def test_a_split_recorded_when_the_owner_notices_it(tracker, store, days, account, late):
    other = store.add_account(Account(name="Cedar RRSP", type=AccountType.RRSP))
    add_txn(store, other, TxnType.BUY, days.on(0), "XIU", 10, 40)
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 80)
    days.save(0, 19, ETF=80.0, XIU=40.0)
    if late:
        days.save(20, 19 + late, ETF=40.0)  # the price has halved and the units haven't doubled
    add_txn(store, account, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    days.save(20 + late, 70, ETF=40.0)
    report = performance_report(tracker)
    since = 20 + late if late else 0
    assert shown(report) == (0.0, days.on(since))
    assert report["time_weighted"]["drawdown"]["max_pct"] == 0
    assert notes(report).get("time_weighted_starts_later", {}).get("reason") == ("split" if late else None)


@pytest.mark.parametrize("ratio", [2, 0.1])
@pytest.mark.parametrize("days_late", [(0, 3), (1, 1), (2, 5), (30, 2)])
@pytest.mark.parametrize("units", [(10, 10, 0), (17, 3, 20)])
def test_a_split_recorded_one_account_at_a_time(tracker, store, days, account, ratio, days_late, units):
    """The value comes back in as many steps as there were days when it was entered."""
    other = store.add_account(Account(name="Cedar RRSP", type=AccountType.RRSP))
    held = (account, other)
    for owner, quantity in zip(held, units, strict=False):
        add_txn(store, owner, TxnType.BUY, days.on(0), "ETF", quantity, 80)
    if units[2]:
        add_txn(store, other, TxnType.BUY, days.on(0), "XIU", units[2], 40)
    days.save(0, 19, ETF=80.0, XIU=40.0)
    days.price("ETF", 80 / ratio)
    for day in range(20, 90):
        for owner, late in zip(held, days_late, strict=True):
            if day == 20 + late:
                add_txn(store, owner, TxnType.SPLIT, days.on(20), "ETF", ratio=ratio)
        days.save(day)
    report = performance_report(tracker)
    assert shown(report) == (0.0, days.on(20 + max(days_late)))
    assert report["time_weighted"]["drawdown"]["max_pct"] == 0


@pytest.mark.parametrize("fall", [38.0, 40.0])
def test_a_split_comes_back_once_for_each_entry_and_no_more(tracker, store, days, account, fall):
    """Neither a market that fell on the same day, nor both accounts' splits entered at once, is a
    reason to take a later good day for a split."""
    owners = [account] if fall < 40 else [account, store.add_account(Account(name="Cedar RRSP"))]
    for owner in owners:
        add_txn(store, owner, TxnType.BUY, days.on(0), "ETF", 10, 80)
    days.save(0, 19, ETF=80.0)
    days.save(20, 21, ETF=fall)
    for owner in owners:
        add_txn(store, owner, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    days.save(22, 40)
    days.save(41, 80, ETF=fall * 1.045)
    assert shown(performance_report(tracker)) == (4.5, days.on(22))


def test_a_split_of_something_not_held_changes_nothing(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0, 19)
    add_txn(store, account, TxnType.SPLIT, days.on(20), "XIU", ratio=2)
    days.save(20, 30, ETF=36.0)  # an ordinary fall and recovery
    days.save(31, 60, ETF=40.0)
    report = performance_report(tracker)
    assert shown(report) == (0.0, days.on(0)) and report["notes"] == []


def test_a_one_for_one_split_keeps_a_real_price_move(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 100)
    days.save(0, 19, ETF=100)
    add_txn(store, account, TxnType.SPLIT, days.on(20), "ETF", ratio=1)
    days.save(20, 60, ETF=104)
    assert shown(performance_report(tracker)) == (4.0, days.on(0))


def test_a_split_without_snapshot_metadata(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0, 19)
    store._exec("UPDATE snapshots SET detail = 'null' WHERE date = ?", (days.on(19),))
    add_txn(store, account, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    days.save(20, 60, ETF=20)
    assert shown(performance_report(tracker)) == (0.0, days.on(0))


def test_a_late_purchase_is_not_taken_for_a_split_coming_back(tracker, store, days, account):
    other = store.add_account(Account(name="Cedar RRSP", type=AccountType.RRSP))
    for owner in (account, other):
        add_txn(store, owner, TxnType.BUY, days.on(0), "ETF", 10, 80)
    days.save(0, 19, ETF=80.0)
    days.save(20, 21, ETF=40.0)
    add_txn(store, account, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    days.save(22, 29)
    add_txn(store, account, TxnType.BUY, days.on(24), "ETF", 25, 40)  # a larger jump than either split's
    days.save(30, 34)
    add_txn(store, other, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    days.save(35, 80)
    assert shown(performance_report(tracker)) == (0.0, days.on(35))


# ── F2a: entries dated before the day they're made ────────────────────────────


@pytest.mark.parametrize("entered", [21, 30])
@pytest.mark.parametrize("dated", [-400, 12, 20])
def test_a_purchase_entered_late_counts_from_the_day_it_was_entered(tracker, store, days, account, dated, entered):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, entered - 1)
    add_txn(store, account, TxnType.BUY, days.on(dated), "ETF", 50, 40)
    days.save(entered, entered + 40)
    assert tracker.performance(tracker.valuation(record=False)).twr_pct == pytest.approx(50)  # nothing was gained
    report = performance_report(tracker)
    assert shown(report) == (0.0, days.on(entered))
    assert notes(report)["time_weighted_starts_later"] == {"date": days.on(entered), "reason": "flows_differ"}
    assert report["points"][-1]["contributions"] == 6000.0 == report["money_weighted"]["net_contributions"]


@pytest.mark.parametrize("quantity", [50, 0.5])  # either way, that day's value doesn't have it
def test_a_purchase_entered_the_same_day_as_the_value_was_saved_counts_too(tracker, store, days, account, quantity):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, 10)
    add_txn(store, account, TxnType.BUY, days.on(10), "ETF", quantity, 40)  # and the app isn't opened again that day
    days.save(11, 60)
    assert shown(performance_report(tracker)) == (0.0, days.on(11))


def test_a_small_correction_never_shortens_the_history(tracker, store, days):
    account = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=4000)
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, 9)
    dividend = add_txn(store, account, TxnType.DIVIDEND, days.on(10), "ETF", amount=42)
    days.save(10, 29)
    store.update_transaction(replace(dividend, amount=24))
    days.save(30, 60)
    assert shown(performance_report(tracker)) == (0.6, days.on(0))


def test_a_late_purchase_about_as_large_as_an_earlier_dividend(tracker, store, days, account):
    """With US shares, the size of an entry is only roughly known. What it did to the value tells them apart."""
    savings = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, track_cash=True))
    add_txn(store, account, TxnType.BUY, days.on(0), "AAPL", 500, 200, ccy="USD")
    add_txn(store, savings, TxnType.DEPOSIT, days.on(0), amount=20_000)
    days.save(0, 4, AAPL=200.0, USDCAD=1.35)
    add_txn(store, savings, TxnType.DIVIDEND, days.on(5), "ETF", amount=3000)
    days.save(5, 19)
    add_txn(store, account, TxnType.BUY, days.on(-30), "ETF", 100, 40)
    days.save(20, 60)
    assert shown(performance_report(tracker)) == (0.0, days.on(20))


@pytest.mark.parametrize("kind", [TxnType.DEPOSIT, TxnType.BUY])
def test_an_entry_made_since_todays_value_was_saved_hides_nothing(tracker, store, days, account, kind):
    """The app asks for this right after a save, and the refresh that follows is still under way."""
    savings = store.add_account(Account(name="Birch Savings", type=AccountType.CASH, track_cash=True))
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    add_txn(store, savings, TxnType.DEPOSIT, days.on(0), amount=1000)
    days.save(0, 39)
    days.save(40, ETF=44.0)
    before = performance_report(tracker)
    saved = store.snapshots()
    if kind is TxnType.DEPOSIT:
        add_txn(store, savings, kind, days.on(40), amount=500)
    else:
        add_txn(store, account, kind, days.on(40), "ETF", 10, 44)
    report = performance_report(tracker)
    assert shown(report) == shown(before) == (8.0, days.on(0)) and report["notes"] == []
    added = 500 if kind is TxnType.DEPOSIT else 440
    assert report["points"][-1] == {
        "date": days.on(40),
        "value": 5400.0 + added,
        "contributions": 5000.0 + added,
        "index": 1.08,
    }
    assert store.snapshots() == saved
    days.save(40)
    assert performance_report(tracker) == report  # as it is once the refresh has saved the value


@pytest.mark.parametrize("change", ["deleted", "edited"])
def test_an_old_purchase_corrected_later(tracker, store, days, account, change):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, 9)
    mistake = add_txn(store, account, TxnType.BUY, days.on(10), "ETF", 50, 40)
    days.save(10, 25)
    if change == "deleted":
        store.delete_transaction(mistake.saved_id)
    else:
        store.update_transaction(replace(mistake, quantity=5))
    days.save(26, 70)
    assert shown(performance_report(tracker)) == (0.0, days.on(26))


def test_a_late_purchase_in_a_portfolio_with_us_shares(tracker, store, days, account):
    """Foreign costs are saved at rates that aren't kept, so only a change they can't explain shows."""
    add_txn(store, account, TxnType.BUY, days.on(0), "AAPL", 20, 200, ccy="USD")
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    rng = random.Random(3)
    for n in range(80):
        if n == 25:
            add_txn(store, account, TxnType.BUY, days.on(-100), "ETF", 50, 40)
        days.save(n, AAPL=200.0, USDCAD=1.35 * (1 + 0.004 * rng.random()))
    report = performance_report(tracker)
    total, since = shown(report)
    assert since == days.on(25) and abs(total) < 0.4


QUIET = {
    "dividend": (TxnType.DIVIDEND, {"amount": 150}, 150),
    "reinvestment": (TxnType.DRIP, {"qty": 4, "price": 40}, 160),
    "sale": (TxnType.SELL, {"qty": 100, "price": 40}, 0),  # a gain of 1,000
    "fee": (TxnType.FEE, {"amount": 130}, -130),
    "cost": (TxnType.ACB_INCREASE, {"amount": 700}, 0),
}


@pytest.mark.parametrize("late", [0, 5])
@pytest.mark.parametrize("entries", [*([name] for name in QUIET), list(QUIET)], ids=" ".join)
def test_entries_that_move_no_money_never_shorten_the_history(tracker, store, days, entries, late):
    """A dividend, a sale, a reinvestment, a fee or a change in cost entered late moves a return to the
    day it was entered, along with any the market gave that day. The whole return is right all the same."""
    account = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=10_000)
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 200, 30)
    days.save(0, 19 + late)
    gained = 0
    for day, name in enumerate(entries, start=16):
        kind, values, gain = QUIET[name]
        symbol = "" if kind is TxnType.FEE else "ETF"
        add_txn(store, account, kind, days.on(day + 4 if len(entries) == 1 else day), symbol, **values)
        gained += gain
    days.save(20 + late, 60)
    report = performance_report(tracker)
    assert shown(report) == (pytest.approx(gained / 12_000 * 100, abs=1e-4), days.on(0))
    assert "time_weighted_starts_later" not in notes(report)


def test_turning_on_cash_tracking_counts_from_that_day(tracker, store, days):
    account = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=9000)
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, 20)
    store.update_account(replace(account, track_cash=True))  # 5,000 of cash appears
    days.save(21, 60)
    report = performance_report(tracker)
    assert shown(report) == (0.0, days.on(21)) and report["money_weighted"]["period_pct"] == 0


# ── F2b: the base currency ────────────────────────────────────────────────────


def test_history_in_another_base_currency_ends_there(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "AAPL", 100, 100, ccy="USD")
    days.save(0, 9, AAPL=100.0, USDCAD=1.30, CADUSD=1 / 1.40)
    days.save(10, 19, USDCAD=1.40)
    tracker.config.base_currency = "USD"
    days.save(20)
    report = performance_report(tracker)
    assert report["time_weighted"] is None and [p["value"] for p in report["points"]] == [10_000.0]
    assert report["coverage"]["other_currency"] == 20
    assert notes(report)["time_weighted_starts_later"] == {"date": days.on(20), "reason": "currency_changed"}
    assert notes(report)["time_weighted_needs_days"] == {"days": 0, "needed": 30}
    tracker.config.base_currency = "CAD"
    days.save(21, 60)
    for day, rate in enumerate((1.41, 1.42, 1.43, 1.45, 1.47), start=61):
        days.save(day, USDCAD=rate)
    report = performance_report(tracker)
    assert shown(report) == (pytest.approx(5.0), days.on(21))
    assert report["coverage"]["snapshots"] == 65 and report["coverage"]["other_currency"] == 1


# ── F2c: an exchange rate that couldn't be had ────────────────────────────────


def test_switching_base_without_a_rate_keeps_todays_snapshot_in_its_currency(tracker, store, fake, days, account):
    del fake.quotes["USDCAD=X"]
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 30)
    add_txn(store, account, TxnType.DIVIDEND, days.on(0), "ETF", amount=10, ccy="USD")
    tracker.config.base_currency = "USD"
    days.save(0, CADUSD=0.75)
    original = store.latest_snapshot()
    assert (original.currency, original.contributions) == ("USD", 2240)

    tracker.config.base_currency = "CAD"
    days.save(0)
    assert store.latest_snapshot() == original
    assert desktop.cached_snapshot(tracker)["status"]["history"] == []
    assert performance_report(tracker)["points"] == []

    days.save(0, USDCAD=1.35)
    saved = store.latest_snapshot()
    assert (saved.currency, saved.contributions) == ("CAD", 2986.5)


def test_money_in_a_currency_without_a_rate_leaves_returns_out(tracker, store, fake, days, account):
    del fake.quotes["USDCAD=X"]
    add_txn(store, account, TxnType.BUY, days.on(-90), "AAPL", 10, 100, ccy="USD")
    add_txn(store, account, TxnType.SELL, days.on(-80), "AAPL", 10, 150, ccy="USD")
    add_txn(store, account, TxnType.BUY, days.on(-79), "ETF", 100, 30)
    days.save(0)
    assert tracker.performance(tracker.valuation(record=False)).net_contributions == 3000  # 500 USD is missing
    report = performance_report(tracker)
    assert (report["money_weighted"], report["time_weighted"], report["statement"]) == (None, None, None)
    assert report["points"] == []
    assert notes(report)["flows_without_rate"] == {"currency": "USD"}
    # The first saved day is the one with the rate. Later days carry the complete total forward.
    days.save(1, 60, USDCAD=1.35)
    report = performance_report(tracker)
    assert {s.contributions for s in store.snapshots()} == {2325.0}
    assert report["points"][-1]["contributions"] == report["money_weighted"]["net_contributions"] == 2325.0
    assert report["money_weighted"]["gain"] == 1675.0
    assert shown(report) == (0.0, days.on(1))


def test_a_holding_in_a_currency_without_a_rate_is_the_reason_given(tracker, store, fake, days):
    account = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=5000)
    add_txn(store, account, TxnType.BUY, days.on(0), "AAPL", 10, 100, ccy="USD")
    days.save(0, 40, AAPL=100.0, USDCAD=1.35)
    assert shown(performance_report(tracker)) == (0.0, days.on(0))
    del fake.quotes["USDCAD=X"]
    store._exec("DELETE FROM quote_cache WHERE symbol = 'USDCAD=X'")
    report = performance_report(tracker)
    assert report["time_weighted"] is None and notes(report)["flows_without_rate"] == {"currency": "USD"}


def test_a_gain_in_a_currency_without_a_rate_leaves_the_statement_out(tracker, store, fake, days):
    del fake.quotes["USDCAD=X"]
    account = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(-9), amount=5000)
    add_txn(store, account, TxnType.BUY, days.on(-9), "AAPL", 10, 100, ccy="USD")
    add_txn(store, account, TxnType.SELL, days.on(-8), "AAPL", 10, 101, ccy="USD")
    add_txn(store, account, TxnType.FEE, days.on(-8), amount=10, ccy="USD")  # no US cash is left
    add_txn(store, account, TxnType.BUY, days.on(-7), "ETF", 100, 40)
    days.save(0, 40)
    report = performance_report(tracker)
    assert report["statement"] is None and notes(report) == {"flows_without_rate": {"currency": "USD"}}
    assert report["money_weighted"]["value"] == 5000.0


@pytest.mark.parametrize("today", [0, 40])
def test_an_entry_made_today_in_a_currency_without_a_rate(tracker, store, fake, days, account, today):
    del fake.quotes["USDCAD=X"]
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, today)
    add_txn(store, account, TxnType.DIVIDEND, days.on(today), "ETF", amount=5, ccy="USD")
    days.save(today, ETF=41)  # A refresh with a new price must leave today's complete snapshot intact.
    assert store.latest_snapshot().net_worth == 4000
    report = performance_report(tracker)
    assert report["points"][-1]["value"] == 4000.0 and notes(report)["flows_without_rate"] == {"currency": "USD"}
    assert report["points"][-1]["contributions"] is None
    days.save(today, USDCAD=1.35)
    saved = store.latest_snapshot()
    assert (saved.net_worth, saved.contributions) == (4100, 4000 - 5 * 1.35)


# ── F3: more money in than there was ──────────────────────────────────────────


@pytest.mark.parametrize(("quantity", "since"), [(1000, 1), (10, 0)])
def test_money_larger_than_the_portfolio_starts_a_new_history(tracker, store, days, account, quantity, since):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0)
    add_txn(store, account, TxnType.BUY, days.on(1), "ETF", quantity, 39.80)  # it closed at 40
    days.save(1, 40)
    report = performance_report(tracker)
    total, start = shown(report)
    assert start == days.on(since) and total == pytest.approx(0 if since else 0.5)
    reason = notes(report).get("time_weighted_starts_later", {}).get("reason")
    assert reason == ("large_flow" if since else None)


def test_taking_everything_out_and_starting_again(tracker, store, days, account):
    cash = store.add_account(Account(name="Fictional Savings", type=AccountType.CASH, track_cash=True))
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 1, 40)
    add_txn(store, cash, TxnType.DEPOSIT, days.on(0), amount=1000)
    days.save(0, 10)
    add_txn(store, cash, TxnType.WITHDRAWAL, days.on(11), amount=1000)
    days.save(11, 20)
    add_txn(store, cash, TxnType.DEPOSIT, days.on(21), amount=5000)
    days.save(21, 60)
    report = performance_report(tracker)
    assert shown(report) == (0.0, days.on(21))
    assert notes(report)["time_weighted_starts_later"]["reason"] == "large_flow"


@pytest.mark.parametrize(
    ("kind", "amount", "deposit", "expected"),
    [
        (TxnType.FEE, 1000, 0, None),
        (TxnType.FEE, 1001, 0, None),
        (TxnType.FEE, 1000, 50, None),  # a deposit conceals the loss
        (TxnType.FEE, 999, 0, -99.9),
        (TxnType.WITHDRAWAL, 1000, 0, 0.0),
    ],
)
def test_a_total_loss_is_never_a_flat_return(tracker, store, days, kind, amount, deposit, expected):
    margin = store.add_account(Account(name="Fictional Margin", type=AccountType.MARGIN, track_cash=True))
    add_txn(store, margin, TxnType.DEPOSIT, days.on(0), amount=1000)
    add_txn(store, margin, TxnType.BUY, days.on(0), "ETF", 1, 40)
    days.save(0, 39)
    if deposit:
        add_txn(store, margin, TxnType.DEPOSIT, days.on(40), amount=deposit)
    add_txn(store, margin, kind, days.on(40), amount=amount)
    days.save(40)
    report = performance_report(tracker)
    assert report["points"][-1]["value"] == 1000 + deposit - amount
    if expected is not None:
        assert shown(report) == (expected, days.on(0))
    else:
        assert report["time_weighted"] is None
        assert notes(report)["time_weighted_total_loss"] == {"date": days.on(40)}
        assert report["months"] == report["years"] == []
        assert all(point["index"] is None for point in report["points"])


# ── F4: how often the app is opened ───────────────────────────────────────────


@pytest.mark.parametrize(
    ("values", "missing", "known"), [(60, 0, False), (61, 0, True), (100, 11, True), (100, 13, False)]
)
def test_volatility_needs_sixty_returns_and_nearly_every_day(tracker, store, values, missing, known):
    today = date.today()
    every = [n for n in range(values + missing) if n >= missing or n == 0]
    for n in every:
        day = (today - timedelta(days=values + missing - 1 - n)).isoformat()
        store.upsert_snapshot(Snapshot(day, 1000 + 7 * (n % 5), 1000, 1000, "CAD", {}))
    account = store.add_account(Account(name="Fictional", track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, (today - timedelta(days=400)).isoformat(), amount=1000)
    result = performance_report(tracker)["time_weighted"]
    assert result["days"] == values + missing - 1 and (result["volatility_pct"] is not None) is known


# ── F5: deposits where cash isn't tracked ─────────────────────────────────────


def test_a_deposit_whose_cash_is_not_tracked_counts_for_nothing(tracker, store, days, account):
    margin = store.add_account(Account(name="Cedar Margin", type=AccountType.MARGIN))
    add_txn(store, margin, TxnType.BUY, days.on(0), "ETF", 250, 40)
    days.save(0, 9)
    add_txn(store, account, TxnType.DEPOSIT, days.on(10), amount=5000)
    days.save(10, 13)
    add_txn(store, account, TxnType.BUY, days.on(14), "ETF", 125, 40)
    days.save(14, 60)
    wrong = tracker.performance(tracker.valuation(record=False))
    assert wrong.twr_pct == pytest.approx(-25) and wrong.max_drawdown_pct == pytest.approx(-50)
    report = performance_report(tracker)
    assert report["money_weighted"] is None and report["statement"] is None
    assert {p["contributions"] for p in report["points"]} == {None}
    assert notes(report)["untracked_deposits"] == {"accounts": "Birch TFSA", "archived": 0}
    assert shown(report) == (0.0, days.on(14))
    store.update_account(replace(account, archived=True, name="Zebra Closed"))
    hidden = next(n for n in performance_report(tracker)["notes"] if n["code"] == "untracked_deposits")
    assert hidden["args"] == {"accounts": "", "archived": 1} and "Zebra" not in hidden["text"]


def test_a_transfer_to_an_account_whose_deposits_cannot_be_followed(tracker, store, days, account):
    margin = store.add_account(Account(name="Cedar Margin", type=AccountType.MARGIN))
    add_txn(store, margin, TxnType.BUY, days.on(0), "ETF", 250, 40)
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=100)
    days.save(0, 9)
    add_txn(store, margin, TxnType.TRANSFER, days.on(10), "ETF", 50, 40, target_account_id=account.saved_id)
    days.save(10, 60)
    assert shown(performance_report(tracker)) == (0.0, days.on(10))


# ── what isn't known ──────────────────────────────────────────────────────────


def test_an_empty_ledger(tracker):
    report = performance_report(tracker)
    assert report["version"] == 1 and report["demo"] is False and report["base_currency"] == "CAD"
    assert (report["money_weighted"], report["time_weighted"]) == (None, None)
    assert report["points"] == report["years"] == report["months"] == []
    assert notes(report) == {"time_weighted_needs_snapshots": {"snapshots": 0, "needed": 2}}
    assert report["statement"]["value"] == 0


@pytest.mark.parametrize(
    ("last", "money", "time"), [(0, None, None), (29, None, None), (30, True, True), (364, True, True)]
)
def test_returns_need_thirty_days(tracker, store, days, account, last, money, time):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0)
    if last:
        days.save(last, ETF=44.0)
    report = performance_report(tracker)
    assert (report["money_weighted"]["period_pct"] is not None) is bool(money)
    assert (report["time_weighted"] is not None) is bool(time)
    codes = notes(report)
    assert codes.get("money_weighted_needs_days") == (None if money else {"days": last, "needed": 30})
    if time:
        assert report["money_weighted"]["period_pct"] == report["time_weighted"]["total_pct"] == 10.0
        assert report["money_weighted"]["annual_pct"] is report["time_weighted"]["annual_pct"] is None
    elif last:
        assert codes["time_weighted_needs_days"] == {"days": last, "needed": 30}
        assert {p["index"] for p in report["points"]} == {None}
    else:
        assert codes["time_weighted_needs_snapshots"] == {"snapshots": 1, "needed": 2}


def test_annual_figures_start_after_a_year(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0)
    days.save(365, ETF=44.0)
    report = performance_report(tracker)
    assert report["money_weighted"]["annual_pct"] == report["time_weighted"]["annual_pct"] == 10.0
    assert report["coverage"]["longest_gap"] == {"from": days.on(0), "to": days.on(365), "days": 364}
    assert report["coverage"]["missing_days"] == 364


def test_a_holding_without_a_price_leaves_money_weighted_unknown(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0, 35)
    add_txn(store, account, TxnType.BUY, days.on(35), "GHOST", 1, 10)
    report = performance_report(tracker)
    money = report["money_weighted"]
    assert (money["value"], money["gain"], money["annual_pct"], money["period_pct"]) == (None, None, None, None)
    assert money["net_contributions"] == 410.0 and report["statement"] is None
    assert report["time_weighted"] is None and report["points"][-1]["value"] == 400.0  # not a value without it
    assert notes(report)["holdings_excluded"] == {"count": 1, "archived": 0}


def test_a_missing_rate_is_not_a_missing_price(tracker, store, fake, days):
    """Each figure that's missing has a reason, and only the right one."""
    del fake.quotes["USDCAD=X"]
    account = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, track_cash=True))
    old = store.add_account(Account(name="Fictional old"))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=5000)
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    add_txn(store, account, TxnType.BUY, days.on(0), "AAPL", 10, 100, ccy="USD")  # its price is known
    add_txn(store, old, TxnType.BUY, days.on(0), "AAPL", 1, 100, ccy="USD")
    store.update_account(replace(old, archived=True))
    days.save(0, 1, AAPL=100.0)
    unrated = {"flows_without_rate": {"currency": "USD"}, "snapshots_paused": {"account": "Fictional old"}}
    assert notes(performance_report(tracker)) == unrated
    add_txn(store, account, TxnType.BUY, days.on(1), "GHOST", 1, 10)
    report = performance_report(tracker)
    assert notes(report) == {**unrated, "holdings_excluded": {"count": 1, "archived": 0}}


@pytest.mark.parametrize("archived", [False, True])
def test_a_listing_without_a_rate_is_not_a_missing_price(tracker, store, fake, days, account, archived):
    """A holding recorded in CAD that's listed in USD: only its price needs the rate."""
    del fake.quotes["USDCAD=X"]
    old = store.add_account(Account(name="Fictional old"))
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    add_txn(store, old if archived else account, TxnType.BUY, days.on(0), "AAPL", 10, 140)
    if archived:
        store.update_account(replace(old, archived=True))
    days.save(0, 35, AAPL=100.0)
    report = performance_report(tracker)
    assert report["money_weighted"]["value"] is None and report["time_weighted"] is None
    paused = {"snapshots_paused": {"account": "Fictional old"}} if archived else {}
    assert notes(report) == {"flows_without_rate": {"currency": "USD"}, **paused}


def test_cash_without_a_rate_is_not_a_holding_without_a_price(tracker, store, fake, days):
    account = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=100, ccy="NOK")
    days.save(0)
    assert notes(performance_report(tracker))["flows_without_rate"] == {"currency": "NOK"}
    assert "holdings_excluded" not in notes(performance_report(tracker))


@pytest.mark.parametrize("shown_too", [False, True])
def test_a_holding_without_a_price_in_an_archived_account(tracker, store, days, account, shown_too):
    old = store.add_account(Account(name="Fictional old"))
    add_txn(store, account, TxnType.BUY, days.on(0), "GHOST" if shown_too else "ETF", 10, 40)
    add_txn(store, old, TxnType.BUY, days.on(0), "PHANTOM", 5, 40)
    store.update_account(replace(old, archived=True))
    days.save(0)
    report = performance_report(tracker)
    assert report["money_weighted"]["value"] is None  # so something has to say why
    assert notes(report)["holdings_excluded"] == {"count": int(shown_too), "archived": 1}
    (text,) = [note["text"] for note in report["notes"] if note["code"] == "holdings_excluded"]
    assert "archived" in text and "PHANTOM" not in text and "Fictional old" not in text


def test_a_price_lost_since_todays_value_was_saved(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    add_txn(store, account, TxnType.BUY, days.on(0), "XIU", 10, 40)
    days.save(0, 35, XIU=40.0)
    store._exec("DELETE FROM quote_cache WHERE symbol = 'XIU'")
    report = performance_report(tracker)
    assert notes(report) == {"holdings_excluded": {"count": 1, "archived": 0}}
    assert shown(report) == (0.0, days.on(0)) and report["points"][-1]["value"] == 800.0


def test_an_archived_account_that_still_holds_something(tracker, store, days, account):
    old = store.add_account(Account(name="Fictional old"))
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    add_txn(store, old, TxnType.BUY, days.on(0), "ETF", 5, 40)
    days.save(0, 35)
    store.update_account(replace(old, archived=True))
    report = performance_report(tracker)
    assert notes(report) == {"snapshots_paused": {"account": "Fictional old"}}
    assert shown(report) == (0.0, days.on(0)) and report["points"][-1]["value"] == 600.0  # saved before
    assert report["money_weighted"]["value"] == 600.0 and report["money_weighted"]["gain"] == 0.0
    assert report["statement"]["value"] == 600.0


# ── what the chart can say was added ──────────────────────────────────────────


def late(tracker) -> dict[str, float]:
    """`late_flows`: what reached a saved value on another day than the ledger has it."""
    return {row["date"]: row["value"] for row in desktop.cached_snapshot(tracker)["late_flows"]}


def test_an_account_imported_later_is_no_gain(tracker, store, days, account):
    """The chart's change since day 0 is 50,000, and the ledger has none of it as added since."""
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 250, 40)
    days.save(0, 2)
    older = store.add_account(Account(name="Cedar RRSP", type=AccountType.RRSP))
    add_txn(store, older, TxnType.BUY, days.on(-700), "ETF", 1250, 30)
    days.save(3, 40)
    payload = desktop.cached_snapshot(tracker)
    history = {row["date"]: row["value"] for row in payload["status"]["history"]}
    assert history[days.on(3)] - history[days.on(2)] == 50_000.0
    assert [row for row in payload["flows"] if row["date"] > days.on(0)] == []
    assert payload["late_flows"] == [{"date": days.on(3), "value": 37_500.0}]  # what was paid for it


def test_an_entry_a_day_late_cancels_out_once_the_range_has_both_days(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 250, 40)
    days.save(0, 10)
    add_txn(store, account, TxnType.BUY, days.on(10), "ETF", 25, 40)  # made after day 10's value was saved
    days.save(11, 20)
    assert late(tracker) == {days.on(10): -1000.0, days.on(11): 1000.0}


@pytest.mark.parametrize("dated", [-300, 4])
def test_a_late_correction_of_the_cost_is_no_money(tracker, store, days, account, dated):
    """As the box 42 of a T3 slip, entered in March for the year before."""
    add_txn(store, account, TxnType.BUY, days.on(-700), "ETF", 250, 40)
    days.save(0, 9)
    add_txn(store, account, TxnType.ACB_INCREASE, days.on(dated), "ETF", amount=2_000)
    days.save(10, 12)
    assert late(tracker) == {}


@pytest.mark.parametrize(
    "entry",
    [
        dict(type=TxnType.SELL, symbol="ETF", quantity=100, price=70),
        dict(type=TxnType.BUY, symbol="ETF", quantity=100, price=20),
        dict(type=TxnType.DIVIDEND, symbol="ETF", amount=900),
        dict(type=TxnType.ROC, symbol="ETF", amount=900),
        dict(type=TxnType.FEE, amount=900),
    ],
    ids=lambda entry: entry["type"].value,
)
def test_what_stays_in_an_account_that_tracks_its_cash_is_no_money_added(tracker, store, days, entry):
    account = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(-1), amount=20_000)
    add_txn(store, account, TxnType.BUY, days.on(-1), "ETF", 250, 40)
    days.save(0, 9)
    store.add_transaction(Transaction(account_id=account.saved_id, date=days.on(4), currency="CAD", **entry))
    days.save(10, 12)
    assert late(tracker) == {}


def test_a_payment_from_an_account_without_cash_left_on_its_own_day(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 250, 40)
    days.save(0, 9)
    add_txn(store, account, TxnType.ROC, days.on(4), "ETF", amount=900)  # its cost comes down once it's entered
    days.save(10, 12)
    assert late(tracker) == {}


def test_a_late_sale_counts_for_what_it_brought_in(tracker, store, days, account):
    """Its shares left the value at their price, 38,000 with their cost at 100."""
    add_txn(store, account, TxnType.BUY, days.on(-700), "XIU", 100, 1)
    add_txn(store, account, TxnType.BUY, days.on(-700), "ETF", 250, 40)
    days.save(0, 9, XIU=380.0)
    add_txn(store, account, TxnType.SELL, days.on(4), "XIU", 100, 380)
    days.save(10, 12)
    assert late(tracker) == {days.on(4): 38_000.0, days.on(10): -38_000.0}


def test_entries_made_late_together_each_count_for_their_money(tracker, store, days, account):
    """As from a file imported once a month: what was entered on its day before it isn't among them."""
    add_txn(store, account, TxnType.BUY, days.on(-700), "ETF", 250, 40)
    days.save(0, 3)
    add_txn(store, account, TxnType.BUY, days.on(4), "ETF", 10, 40)
    days.save(4, 9)
    add_txn(store, account, TxnType.BUY, days.on(2), "XIU", 50, 40)
    add_txn(store, account, TxnType.SELL, days.on(6), "ETF", 26, 50)
    add_txn(store, account, TxnType.DIVIDEND, days.on(6), "ETF", amount=75)
    days.save(10, 12, XIU=40.0)
    assert late(tracker) == {days.on(2): -2_000.0, days.on(6): 1_300.0, days.on(10): 700.0}


def test_an_entry_deleted_later_was_in_the_values_until_then(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 250, 40)
    days.save(0, 4)
    mistake = add_txn(store, account, TxnType.BUY, days.on(5), "ETF", 25, 40)
    days.save(5, 9)
    store.delete_transaction(mistake.id)
    days.save(10, 12)
    assert late(tracker) == {days.on(5): 1000.0, days.on(10): -1000.0}


def test_money_entered_on_its_day_is_never_late(tracker, store, days, account):
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 10, 40)
    days.save(0, 9)
    add_txn(store, account, TxnType.BUY, days.on(10), "ETF", 1000, 40)  # more than there was
    days.save(10, 19)
    add_txn(store, account, TxnType.SPLIT, days.on(20), "ETF", ratio=2)
    days.save(20, 29, ETF=20.0)
    add_txn(store, account, TxnType.SELL, days.on(30), "ETF", 1500, 20)
    days.save(30, 31)
    assert late(tracker) == {}


def test_exchange_rates_are_not_taken_for_late_entries(tracker, ordinary):
    assert late(tracker) == {}  # fourteen months with US shares, at a rate that moves each day


def test_late_entries_are_unknown_without_a_rate(tracker, store, fake, days, account):
    del fake.quotes["USDCAD=X"]
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, 2)
    add_txn(store, account, TxnType.BUY, days.on(2), "AAPL", 1, 100, ccy="USD")
    assert desktop.cached_snapshot(tracker)["late_flows"] is None


def test_todays_value_has_what_was_entered_since_it_was_saved(tracker, store, days):
    account = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, days.on(0), amount=20_000)
    add_txn(store, account, TxnType.BUY, days.on(0), "ETF", 100, 40)
    days.save(0, 5)
    add_txn(store, account, TxnType.DEPOSIT, days.on(5), amount=500)
    payload = desktop.cached_snapshot(tracker)  # before a refresh, which offline may be days away
    status = payload["status"]
    assert status["net_worth"] == 20_500.0
    assert [row["value"] for row in status["history"][-2:]] == [20_000.0, 20_500.0]
    assert payload["flows"][-1] == {"date": days.on(5), "value": 500.0} and payload["late_flows"] == []
    # Nothing is saved, and `status --json` still reads what was.
    assert store.snapshots()[-1].net_worth == 20_000.0
    view = tracker.valuation(record=False)
    assert tracker.status_payload(view, evaluate_alerts=False)["history"][-1]["value"] == 20_000.0


# ── the statement ─────────────────────────────────────────────────────────────


@pytest.fixture
def everything(store, fake, account):
    """Every kind of entry, in two currencies, in accounts that track cash and in one that doesn't."""
    fake.set_quote("ETF", 40.0, 40.0, "CAD")
    fake.set_quote("USDCAD=X", 1.40, 1.40, "CAD")
    tracked = store.add_account(Account(name="Cedar Margin", type=AccountType.MARGIN, track_cash=True))
    old = store.add_account(Account(name="Fictional old", type=AccountType.MARGIN, track_cash=True))
    day = iter(f"2025-0{month}-{n:02d}" for month in range(1, 10) for n in range(1, 28))
    for target, currency, symbol in ((tracked, "CAD", "ETF"), (tracked, "USD", "AAPL"), (old, "USD", "AAPL")):
        add_txn(store, target, TxnType.DEPOSIT, next(day), amount=10_000, ccy=currency)
        add_txn(store, target, TxnType.WITHDRAWAL, next(day), amount=250.10, ccy=currency)
        add_txn(store, target, TxnType.INTEREST, next(day), amount=3.33, ccy=currency)
        add_txn(store, target, TxnType.FEE, next(day), amount=12.34, ccy=currency)
        add_txn(store, target, TxnType.BUY, next(day), symbol, 30, 33.33, fees=4.95, ccy=currency)
        add_txn(store, target, TxnType.SELL, next(day), symbol, 7, 37.77, fees=4.95, ccy=currency)
    for target, currency, symbol in ((tracked, "CAD", "ETF"), (account, "CAD", "ETF"), (account, "USD", "AAPL")):
        if target is account:
            add_txn(store, target, TxnType.BUY, next(day), symbol, 40, 31.11, fees=1.23, ccy=currency)
            add_txn(store, target, TxnType.SELL, next(day), symbol, 9, 35.55, fees=1.23, ccy=currency)
            add_txn(store, target, TxnType.FEE, next(day), amount=5, ccy=currency)  # paid from elsewhere
            add_txn(store, target, TxnType.INTEREST, next(day), amount=1.11, ccy=currency)
        add_txn(store, target, TxnType.DIVIDEND, next(day), symbol, amount=17.77, ccy=currency)
        add_txn(store, target, TxnType.DRIP, next(day), symbol, 0.5, 36.36, ccy=currency)
        add_txn(store, target, TxnType.ROC, next(day), symbol, amount=8.88, ccy=currency)
        add_txn(store, target, TxnType.SPLIT, next(day), symbol, ratio=2, ccy=currency)
    add_txn(store, account, TxnType.TRANSFER, next(day), "ETF", 11, 20, target_account_id=tracked.saved_id)
    add_txn(store, tracked, TxnType.TRANSFER, next(day), "AAPL", 3, 20, ccy="USD", target_account_id=account.saved_id)
    add_txn(store, account, TxnType.BUY, next(day), "COTTAGE", 1, 500)
    store.upsert_asset(Asset("COTTAGE", AssetKind.MANUAL, currency="CAD"))
    add_txn(store, account, TxnType.VALUATION, next(day), "COTTAGE", 0, 612.34)
    store.update_account(replace(old, archived=True))
    return tracked


def balances(statement):
    total = statement["contributed"] - statement["withdrawn"] + statement["held_gain"] + statement["sold_gain"]
    return round(total + statement["income"] + statement["fees"] + statement["other"], 2) == statement["value"]


def test_the_statement_adds_up_over_every_kind_of_entry(tracker, store, everything):
    assert {t.type for t in store.transactions()} == set(TxnType) - {TxnType.ACB_INCREASE}
    view = tracker.valuation(record=False)
    report = performance_report(tracker)["statement"]
    assert balances(report)
    assert report["value"] == round(view.net_worth + view.archived_value, 2)
    assert report["other"] == 0.0
    assert report["contributed"] - report["withdrawn"] == pytest.approx(
        tracker.performance(view).net_contributions, abs=0.02
    )
    assert report["income"] == pytest.approx(view.income_total, abs=0.01)
    assert report["sold_gain"] == pytest.approx(view.realized_total, abs=0.01)
    assert report["fees"] == pytest.approx(-(12.34 + 2 * 12.34 * 1.40), abs=0.01)
    # `view` leaves the archived account out of its totals, but not out of what the ledger is worth.
    cash = 10_000 - 250.10 + 3.33 - 12.34 - 30 * 33.33 - 4.95 + 7 * 37.77 - 4.95
    archived_gain = view.archived_value - (23 * (30 * 33.33 + 4.95) / 30 + cash) * 1.40
    assert report["held_gain"] == pytest.approx(view.unrealized + archived_gain, abs=0.03)


def test_what_the_statement_shares_with_other_pages_is_the_same_to_the_cent(tracker, store, fake):
    """The cents that rounding leaves used to go to the gain on what's held, so Performance could be a cent off
    Overview. They go to the gain on past sales, which is on no other page."""
    account = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN, currency="USD", track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, "2025-01-02", amount=1000.10, ccy="USD")
    add_txn(store, account, TxnType.FEE, "2025-01-02", amount=10, ccy="CAD")
    add_txn(store, account, TxnType.BUY, "2025-01-03", "AAPL", 3, 100.11, ccy="USD")
    add_txn(store, account, TxnType.SELL, "2025-01-04", "AAPL", 1, 101.37, ccy="USD")
    add_txn(store, account, TxnType.INTEREST, "2025-01-05", amount=3.33, ccy="USD")
    fake.set_quote("AAPL", 100.72, 100.0, "USD")
    off = 0
    for rate in (1.3701, 1.3703, 1.3712, 1.3734, 1.3755, 1.3767, 1.3789, 1.3791):
        fake.set_quote("USDCAD=X", rate, rate, "CAD")
        tracker.market.clear_cache()
        view = tracker.valuation(record=False)
        performance = performance_report(tracker)
        report = performance["statement"]
        assert balances(report) and report["held_gain"] == round(view.unrealized, 2)
        assert report["income"] == round(view.income_total, 2)
        put_in = round(report["contributed"] - report["withdrawn"], 2)
        assert put_in == performance["money_weighted"]["net_contributions"]  # what the page's headline says
        assert report["fees"] == -10.0  # an amount that was exact stays so
        others = sum(round(usd * rate, 2) for usd in (1000.10, 101.37 - 100.11, 3.33)) - 10
        off += round(report["value"] - others, 2) != report["held_gain"]  # what it used to be
    assert off


def test_an_increase_in_cost_that_nobody_paid_is_other(tracker, store, everything):
    tracker.valuation(record=False)  # saves the prices
    before = performance_report(tracker)["statement"]
    add_txn(store, everything, TxnType.ACB_INCREASE, "2025-11-01", "ETF", amount=95.5)
    after = performance_report(tracker)["statement"]
    assert balances(after) and after["other"] == 95.5
    assert after["held_gain"] == pytest.approx(before["held_gain"] - 95.5, abs=0.011)
    assert after["value"] == before["value"]


@pytest.mark.parametrize(
    ("rate", "entries", "worth"),
    [
        (0.2, [(TxnType.DEPOSIT, 100.02), (TxnType.INTEREST, 10.02), (TxnType.FEE, 0.01)], 22.01),
        (0.24, [(TxnType.INTEREST, 200.03), (TxnType.WITHDRAWAL, 100.02)], 24.0),
    ],
)
def test_statement_never_shows_positive_fees_or_negative_deposits(tracker, store, fake, rate, entries, worth):
    account = store.add_account(Account(name="Birch Margin", track_cash=True))
    for kind, amount in entries:
        add_txn(store, account, kind, "2025-01-02", amount=amount, ccy="CNY")
    fake.set_quote("CNYCAD=X", rate, rate, "CAD")
    tracker.valuation(record=False)
    report = performance_report(tracker)
    assert report["money_weighted"]["value"] == worth
    assert report["statement"] is None and "statement_rounding" in notes(report)


# ── the command ───────────────────────────────────────────────────────────────


def test_the_command_prints_the_report_and_leaves_the_daily_backup():
    from contextlib import closing

    result = CliRunner().invoke(main, ["desktop", "performance"])
    assert result.exit_code == 0, result.output
    assert json.loads(result.stdout)["points"] == []
    with closing(Store()) as store:
        assert store.backups() == [] and store.snapshots() == []


def test_the_demo_has_a_history_worth_showing():
    def read(*args):
        result = CliRunner().invoke(main, ["desktop", *args])
        assert result.exit_code == 0, result.output
        return json.loads(result.stdout)

    report = read("performance", "--demo")
    assert report == read("performance", "--demo") and report["demo"] is True
    assert report["notes"] == [] and report["stale"] is False
    assert report["time_weighted"]["days"] == report["money_weighted"]["days"] == 180
    # Both returns describe the same gain, so in a demo that added money once they're close.
    assert abs(report["time_weighted"]["total_pct"] - report["money_weighted"]["period_pct"]) < 2
    assert report["time_weighted"]["volatility_pct"] > 1 and report["time_weighted"]["drawdown"]["max_pct"] < -1
    assert balances(report["statement"]) and len(report["points"]) == 181
    snapshot = read("snapshot", "--demo")
    assert [p["value"] for p in report["points"]] == [p["value"] for p in snapshot["status"]["history"]]
    assert snapshot["status"]["net_worth"] == report["money_weighted"]["value"]
