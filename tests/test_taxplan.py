"""Planning sales (taxplan.py): settlement days, unrealized losses and buying back after one.

Figures are worked out by hand from fictional ledgers, as in test_tax.py.
"""

import json
from datetime import date, timedelta

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse.cli import main
from marketpulse.models import Account, AccountType, Asset, AssetClass, AssetKind, Transaction, TxnType
from marketpulse.tax import compute
from marketpulse.taxplan import last_sale_day, late_sales, losses_cancelled, plan
from marketpulse.valuation import PositionView

QT, WS, TFSA, OLD = 1, 2, 3, 4
ACCOUNTS = {
    QT: Account(name="Birch Margin", id=QT),
    WS: Account(name="Cedar Margin", id=WS),
    TFSA: Account(name="Maple TFSA", id=TFSA, type=AccountType.TFSA),
    OLD: Account(name="Old Margin", id=OLD, archived=True),
}
TODAY = "2026-12-03"
_ids = iter(range(1, 10_000))


def txn(kind, day, qty, price=0.0, *, account=QT, symbol="X.TO", ccy="CAD"):
    return Transaction(account, kind, day, symbol, qty, price, currency=ccy, id=next(_ids))


def cad(day, ccy):
    return 1.0


def position(qty, price, *, account=QT, symbol="X.TO", kind=AssetKind.MARKET, ccy="CAD", fx=1.0):
    return PositionView(
        ACCOUNTS[account], symbol, symbol, kind, AssetClass.EQUITY, qty, 0, 0, ccy, "", price=price, fx_rate=fx
    )


def planned(txns, *positions, fx=cad, today=TODAY, **kw):
    return plan(txns, ACCOUNTS, positions, fx, base="CAD", today=today, **kw)


# ── Settlement ────────────────────────────────────────────────────────────────


@pytest.mark.parametrize(
    "year, expected",
    [
        (2026, "2026-12-30"),  # T+1; Boxing Day observed Monday the 28th
        (2027, "2027-12-30"),  # Christmas and Boxing Day observed on the 27th and 28th
        (2028, "2028-12-28"),  # the 31st is a Sunday, so Friday the 29th is the last settlement day
        (2023, "2023-12-27"),  # T+2
        (2016, "2016-12-23"),  # T+3, with the 26th and 27th closed
    ],
)
def test_last_sale_day(year, expected):
    assert last_sale_day(year).isoformat() == expected


def test_late_december_sales_are_flagged_for_listed_securities_only():
    txns = [txn(TxnType.BUY, "2026-01-05", 10, 10, symbol=s) for s in ("X.TO", "BTC-CAD", "ART")]
    txns += [txn(TxnType.SELL, "2026-12-30", 1, 10)]
    txns += [txn(TxnType.SELL, "2026-12-31", 1, 10, symbol=s) for s in ("X.TO", "BTC-CAD", "ART")]
    found = late_sales(compute(txns, ACCOUNTS, cad).dispositions, {"ART": Asset("ART", AssetKind.MANUAL)})
    assert [(d.date, d.symbol) for d in found] == [("2026-12-31", "X.TO")]


# ── Selling today ─────────────────────────────────────────────────────────────


def test_a_loss_with_no_recent_purchase_counts_in_full():
    # 100 @ $10 = $1,000 cost, worth $600: a $400 loss. A $50 gain was realized in March.
    txns = [
        txn(TxnType.BUY, "2026-01-05", 110, 10),
        txn(TxnType.SELL, "2026-03-02", 10, 15),
    ]
    p = planned(txns, position(100, 6))
    (s,) = p.sales
    assert (s.value, s.acb, s.gain) == pytest.approx((600, 1000, -400))
    assert s.denied == 0 and s.clear_date == "" and s.allowed_gain == pytest.approx(-400)
    assert p.realized.net_gain == pytest.approx(50)
    assert (p.year, p.last_sale_day, p.buy_back_date) == (2026, "2026-12-30", "2027-01-03")


def test_a_recent_tfsa_purchase_denies_its_share_of_the_loss():
    # S = 100 sold, P = 25 bought in the window, B = 25 still held: 25/100 of $400 is denied.
    txns = [
        txn(TxnType.BUY, "2026-01-05", 100, 10),
        txn(TxnType.BUY, "2026-11-20", 25, 7, account=TFSA),
    ]
    (s,) = planned(txns, position(100, 6), position(25, 6, account=TFSA)).sales
    assert s.quantity == 100 and s.denied == pytest.approx(100) and s.allowed_gain == pytest.approx(-300)
    # 2026-11-20 is outside the 30 days before a sale on 2026-12-21.
    assert s.clear_date == "2026-12-21"
    (later,) = planned(txns, position(100, 6), today="2026-12-21").sales
    assert later.denied == 0
    (day_before,) = planned(txns, position(100, 6), today="2026-12-20").sales
    assert day_before.denied == pytest.approx(100)


def test_selling_every_unit_bought_recently_isnt_superficial():
    (s,) = planned([txn(TxnType.BUY, "2026-11-20", 100, 10)], position(100, 6)).sales
    assert s.gain == pytest.approx(-400) and s.denied == 0  # nothing is left to have "bought back"


@pytest.mark.parametrize("replacement", [TFSA, QT])
def test_two_accounts_are_one_row_that_matches_the_tax_report_after_really_selling(replacement):
    txns = [
        txn(TxnType.BUY, "2026-01-05", 100, 10),
        txn(TxnType.BUY, "2026-01-06", 100, 20, account=WS),
        txn(TxnType.BUY, "2026-01-06", 50, 20, account=TFSA),
        txn(TxnType.BUY, "2026-12-01", 30, 10, account=replacement),
    ]
    held = 130 if replacement == QT else 100
    (s,) = planned(txns, position(held, 10), position(100, 10, account=WS)).sales
    sells = [txn(TxnType.SELL, TODAY, held, 10), txn(TxnType.SELL, TODAY, 100, 10, account=WS)]
    reported = compute([*txns, *sells], ACCOUNTS, cad, today=TODAY).dispositions
    assert s.gain == pytest.approx(-1000)
    assert s.allowed_gain == pytest.approx(sum(d.allowed_gain for d in reported))
    # The 30 units make 30 of the units sold superficial, once (#262). Bought in the TFSA,
    # 30/200 of the $1,000 loss is lost. Bought taxable, it goes into the cost of units sold the same day, so
    # selling everything claims it back and nothing is denied overall.
    assert s.denied == (pytest.approx(1000 * 30 / 200) if replacement == TFSA else 0)


def test_a_sale_already_recorded_today_comes_before_the_planned_one():
    # 110 units for $1,100, with 10 bought in the window and 10 more in a TFSA. Selling 100 at $1
    # loses $900, of which 10/100 is denied and goes into the cost of the 10 left: $100 + $90.
    txns = [
        txn(TxnType.BUY, "2026-01-05", 100, 10),
        txn(TxnType.BUY, "2026-01-05", 10, 10, account=TFSA),
        txn(TxnType.BUY, "2026-11-20", 10, 10),
        txn(TxnType.SELL, TODAY, 100, 1),
    ]
    (s,) = planned(txns, position(10, 20)).sales
    assert (s.acb, s.gain, s.denied) == pytest.approx((190, 10, 0))


def test_a_sale_saved_after_the_positions_were_read_is_respected():
    txns = [txn(TxnType.BUY, "2026-01-05", 100, 10), txn(TxnType.SELL, TODAY, 50, 6)]
    (s,) = planned(txns, position(100, 6)).sales
    assert (s.quantity, s.gain, s.denied) == pytest.approx((50, -200, 0))


def test_selling_the_rest_releasing_an_earlier_denial_is_not_a_new_denial():
    # Selling the last 100 clears the provisional denial on the 100 sold on December 2.
    txns = [
        txn(TxnType.BUY, "2026-01-05", 100, 10),
        txn(TxnType.BUY, "2026-11-20", 100, 10),
        txn(TxnType.SELL, "2026-12-02", 100, 5),
    ]
    (s,) = planned(txns, position(100, 5)).sales
    assert s.denied == 0 and s.clear_date == ""


def test_crypto_stays_in_this_year_after_the_securities_cutoff():
    day = "2026-12-31"
    btc = dict(symbol="BTC-CAD")
    txns = [txn(TxnType.BUY, "2026-01-05", 1, 100, **btc), txn(TxnType.BUY, "2026-01-05", 100, 10)]
    only = planned(txns[:1], position(1, 50, **btc), today=day)
    assert only.year == 2026 and [s.symbol for s in only.sales] == ["BTC-CAD"]
    both = planned(txns, position(1, 50, **btc), position(100, 5), today=day)
    assert both.year == 2027 and [s.symbol for s in both.sales] == ["X.TO"]


def test_archived_units_share_the_cost_but_arent_offered():
    txns = [txn(TxnType.BUY, "2026-01-05", 60, 10), txn(TxnType.BUY, "2026-01-05", 40, 10, account=OLD)]
    (s,) = planned(txns, position(60, 5)).sales
    assert (s.quantity, s.acb) == pytest.approx((60, 600))


def test_linked_listings_are_one_row():
    txns = [
        txn(TxnType.BUY, "2026-01-05", 10, 10, symbol="F.TO"),
        txn(TxnType.BUY, "2026-01-05", 10, 20, symbol="F-U.TO"),
    ]
    (s,) = planned(
        txns, position(10, 9, symbol="F.TO"), position(10, 9, symbol="F-U.TO"), identical={"F-U.TO": "F.TO"}
    ).sales
    assert s.symbol == "F.TO" and s.symbols == ["F-U.TO", "F.TO"] and s.gain == pytest.approx(-120)


def test_unknown_figures_stay_unknown_and_sort_last():
    txns = [txn(TxnType.BUY, "2026-01-05", 10, 10, symbol=s) for s in ("A.TO", "UP.TO", "DOWN.TO", "GIC")]
    txns.append(txn(TxnType.BUY, "2026-01-05", 10, 10, symbol="AAPL", ccy="USD"))
    p = planned(
        txns,
        position(10, None, symbol="A.TO"),
        position(10, 12, symbol="UP.TO"),
        position(10, 8, symbol="DOWN.TO"),
        position(10, 8, symbol="GIC", kind=AssetKind.FIXED_INCOME),
        position(10, 8, symbol="AAPL", ccy="USD", fx=1.4),
        fx=lambda day, ccy: 1.0 if ccy == "CAD" else None,
    )
    assert [s.symbol for s in p.sales] == ["DOWN.TO", "UP.TO", "A.TO", "AAPL"]
    assert [s.gain for s in p.sales[2:]] == [None, None] == [s.allowed_gain for s in p.sales[2:]]


def test_a_sale_after_the_last_day_counts_toward_next_year():
    p = planned([txn(TxnType.BUY, "2026-01-05", 1, 1)], today="2026-12-31")
    assert (p.year, p.last_sale_day, p.realized.net_gain, p.sales) == (2027, "2027-12-30", 0, [])


def test_a_report_already_made_is_reused_only_when_it_knew_every_rate():
    txns = [
        txn(TxnType.BUY, "2026-01-05", 10, 100, symbol="X", ccy="USD"),
        txn(TxnType.BUY, TODAY, 10, 80, symbol="X", ccy="USD"),
    ]
    held = position(20, 50, symbol="X", ccy="USD", fx=1.5)

    def rates(today_rate):
        return lambda day, ccy: 1.0 if ccy == "CAD" else today_rate if day == TODAY else 1.3

    # No rate yet for today's purchase: the report doesn't know its cost, and the plan takes it at
    # today's spot rate, 10 × 80 × 1.5, with the earlier 10 × 100 × 1.3.
    report = compute(txns, ACCOUNTS, rates(None), today=TODAY, fx_currency="CAD")
    assert report.rate_unknown and report.pools["X"].incomplete
    found = planned(txns, held, fx=rates(None), known=report)
    assert found.sales[0].acb == pytest.approx(2500) and found == planned(txns, held, fx=rates(None))
    # With every rate known, the report is the one the plan would have made.
    report = compute(txns, ACCOUNTS, rates(1.4), today=TODAY, fx_currency="CAD")
    assert not report.rate_unknown
    found = planned(txns, held, fx=rates(1.4), known=report)
    assert found.sales[0].acb == pytest.approx(2420) and found == planned(txns, held, fx=rates(1.4))


# ── Buying back after a loss ──────────────────────────────────────────────────


def cancelled(txns, purchase, fx=cad, **kw):
    return losses_cancelled([*txns, purchase], ACCOUNTS, purchase, fx, today=TODAY, fx_currency="CAD", **kw)


@pytest.mark.parametrize("account", [QT, TFSA])
@pytest.mark.parametrize("day, warned", [("2026-12-01", True), ("2026-12-02", False)])
def test_buying_back_within_30_days_cancels_the_loss(account, day, warned):
    txns = [txn(TxnType.BUY, "2026-01-05", 100, 10), txn(TxnType.SELL, "2026-11-01", 100, 6)]
    found = cancelled(txns, txn(TxnType.BUY, day, 50, 6, account=account))
    assert [d.denied for d in found] == ([pytest.approx(200)] if warned else [])  # 50/100 of $400


def test_only_a_loss_this_purchase_cancels_is_reported():
    bought = txn(TxnType.BUY, "2026-01-05", 100, 10)
    back = txn(TxnType.BUY, "2026-11-10", 100, 6)
    assert cancelled([bought, txn(TxnType.SELL, "2026-11-01", 100, 16)], back) == []  # a gain
    assert cancelled([bought], back) == []  # no sale
    assert cancelled([bought, txn(TxnType.SELL, "2026-11-01", 100, 6, account=TFSA)], back) == []
    # The whole loss was already denied by an earlier purchase.
    earlier = txn(TxnType.BUY, "2026-11-05", 100, 6)
    assert cancelled([bought, txn(TxnType.SELL, "2026-11-01", 100, 6), earlier], back) == []


def test_without_fx_rates_a_loss_is_judged_in_the_trading_currency():
    txns = [
        txn(TxnType.BUY, "2026-01-05", 100, 10, symbol="AAPL", ccy="USD"),
        txn(TxnType.SELL, "2026-11-01", 100, 6, symbol="AAPL", ccy="USD"),
    ]
    back = txn(TxnType.BUY, "2026-11-10", 100, 6, symbol="AAPL", ccy="USD")
    assert len(cancelled(txns, back, fx=lambda day, ccy: None)) == 1


def test_a_cad_loss_counts_even_when_the_trade_gained_in_usd(tracker, store, fake):
    # US$100 at 1.40 is $140; US$105 at 1.25 is $131.25: a CAD loss.
    account = store.add_account(Account(name="Birch Margin")).saved_id
    days = [(date.today() - timedelta(n)).isoformat() for n in (100, 10, 0)]
    fake.set_history("USDCAD=X", dict(zip(days, (1.4, 1.25, 1.25), strict=True)), currency="CAD")

    def add(kind, day, price):
        return store.add_transaction(Transaction(account, kind, day, "AAPL", 1, price, currency="USD"))

    first = add(TxnType.BUY, days[0], 100)
    assert tracker.losses_cancelled(first) == [] and fake.calls == []  # no sale nearby, so no lookup
    add(TxnType.SELL, days[1], 105)
    assert [d.date for d in tracker.losses_cancelled(add(TxnType.BUY, days[2], 105))] == [days[1]]


# ── Tracker and CLI ───────────────────────────────────────────────────────────


@pytest.fixture
def cli(tracker, monkeypatch):
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    monkeypatch.setattr("marketpulse.cli.base.Config.load", lambda: tracker.config)
    monkeypatch.setenv("COLUMNS", "160")
    return lambda *args: CliRunner().invoke(main, list(args), catch_exceptions=False)


@pytest.fixture
def margin(store):
    """XEQT.TO bought at $50 and worth $40, with 25 more bought in a TFSA five days ago."""
    margin = store.add_account(Account(name="Birch Margin"))
    tfsa = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    for account, days, qty in ((margin, 200, 100), (tfsa, 5, 25)):
        day = (date.today() - timedelta(days)).isoformat()
        store.add_transaction(Transaction(account.saved_id, TxnType.BUY, day, "XEQT.TO", qty, 50, currency="CAD"))
    return margin


def test_cli_plan(cli, margin, store):
    r = cli("tax", "plan", "--json")
    assert r.exit_code == 0, r.output
    data = json.loads(r.output)
    (sale,) = data["sales"]
    assert (sale["gain"], sale["denied"], sale["allowed_gain"]) == pytest.approx((-1000, 250, -750))
    assert sale["clear_date"] == (date.today() + timedelta(26)).isoformat()
    assert len(store.transactions()) == 2 and store.snapshots() == []  # planning records nothing
    text = cli("tax", "plan").output
    assert "XEQT.TO" in text and "Last day to sell for" in text and sale["clear_date"] in text


def test_plan_keeps_the_reports_rates_when_they_cannot_be_fetched_again(tracker, store, fake):
    """Saved rates expire. If that happens between the report and the plan while offline, the plan
    must not compare a report with rates against one without: that invents a denied loss."""
    today = date.today()
    acct = store.add_account(Account(name="Margin", type=AccountType.NONREG, currency="USD"))
    start = (today - timedelta(days=400)).isoformat()
    fake.set_history("USDCAD=X", {(today - timedelta(days=d)).isoformat(): 1.30 for d in range(420)}, "CAD")
    fake.set_quote("AAPL", 80.0, 80.0, "USD")
    add_txn(store, acct, "BUY", start, "AAPL", 10, 100.0, ccy="USD")
    ledger = tracker.read_ledger()
    _, report = tracker.tax_years(ledger=ledger)
    expected = tracker.tax_plan(ledger=ledger, report=report)
    assert [(s.symbol, s.acb, s.denied) for s in expected.sales] == [("AAPL", pytest.approx(1300.0), 0.0)]

    store.set_meta("fx_history:USDCAD=X", json.dumps({"start": start, "fetched_at": 0, "closes": {}}))
    fake.history.clear()
    assert tracker.tax_plan(ledger=ledger, report=report).sales == expected.sales
