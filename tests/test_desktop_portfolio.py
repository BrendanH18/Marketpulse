"""The snapshot's figures per security and per account: they add up to the totals beside them, say
what isn't known instead of leaving it out, and never name an archived account. All data is fictional."""

import json
from dataclasses import replace
from datetime import date, timedelta
from itertools import pairwise

import pytest
from conftest import add_txn

from marketpulse import desktop, desktop_portfolio
from marketpulse.desktop_portfolio import attention, same_day_last_year
from marketpulse.ledger import RoomStatus
from marketpulse.market import CHART_URL, MarketData
from marketpulse.models import Account, AccountType, Alert, Asset, AssetClass, AssetKind, FxRates, TxnType
from marketpulse.services import Tracker

TODAY = date.today()


def ago(days: int) -> str:
    return (TODAY - timedelta(days=days)).isoformat()


def by(rows, key="symbol"):
    return {row[key]: row for row in rows}


@pytest.fixture
def portfolio(store, fake):
    """Two currencies, one symbol in two accounts, tracked cash, a GIC, a closed symbol, and an
    archived account with entries and income of its own."""
    fake.set_quote("VFV.TO", 150.0, 149.0, "CAD", "Vanguard S&P 500 Index ETF", "ETF")
    fake.set_quote("SHOP.TO", 90.0, 91.0, "CAD", "Shopify Inc.")
    fake.set_quote("OLD.TO", 10.0, 10.0, "CAD", "Fictional Hidden Inc.")
    tfsa = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA, track_cash=True))
    margin = store.add_account(Account(name="Cedar Margin", type=AccountType.MARGIN))
    hidden = store.add_account(Account(name="Zebra Closed"))
    add_txn(store, tfsa, TxnType.DEPOSIT, ago(400), amount=10_000)
    add_txn(store, tfsa, TxnType.BUY, ago(399), "XEQT.TO", 100, 30, fees=5)
    add_txn(store, tfsa, TxnType.BUY, ago(398), "AAPL", 10, 180, ccy="USD")
    add_txn(store, tfsa, TxnType.DIVIDEND, ago(3), "XEQT.TO", amount=21)
    add_txn(store, tfsa, TxnType.INTEREST, ago(2), amount=3)
    add_txn(store, margin, TxnType.BUY, ago(200), "XEQT.TO", 50, 33)
    add_txn(store, margin, TxnType.DRIP, ago(100), "XEQT.TO", 1, 34)
    add_txn(store, margin, TxnType.BUY, ago(150), "SHOP.TO", 10, 80)
    add_txn(store, margin, TxnType.SELL, ago(20), "SHOP.TO", 10, 95)
    add_txn(store, margin, TxnType.BUY, ago(60), "GIC-1", 1, 5000)
    store.upsert_asset(
        Asset("GIC-1", AssetKind.FIXED_INCOME, "Fictional GIC", rate=4, start_date=ago(60), maturity_date=ago(-300))
    )
    add_txn(store, hidden, TxnType.BUY, ago(300), "OLD.TO", 10, 9)
    add_txn(store, hidden, TxnType.BUY, ago(300), "XEQT.TO", 5, 29)
    add_txn(store, hidden, TxnType.DIVIDEND, ago(4), "OLD.TO", amount=100)
    add_txn(store, hidden, TxnType.SELL, ago(1), "OLD.TO", 10, 12)
    add_txn(store, margin, TxnType.TRANSFER, ago(90), "XEQT.TO", 2, 33, target_account_id=hidden.saved_id)
    add_txn(store, hidden, TxnType.SELL, ago(1), "XEQT.TO", 7, 40)
    store.update_account(replace(hidden, archived=True))
    return tfsa, margin, hidden


def test_the_parts_add_up_to_the_portfolio(tracker, portfolio):
    payload = desktop.snapshot(tracker)
    status, securities, accounts = payload["status"], payload["securities"], payload["accounts"]
    cash = sum(row["value"] for row in payload["cash"])
    assert sum(row["value"] for row in securities if row["held"]) + cash == pytest.approx(status["net_worth"], abs=0.03)
    assert sum(row["value"] for row in accounts) == pytest.approx(status["net_worth"], abs=0.02)
    assert sum(row["cash"] for row in accounts) == pytest.approx(cash, abs=0.02)
    assert sum(row["weight"] for row in accounts) == pytest.approx(100, abs=0.001)
    for rows in (accounts, [row for row in securities if row["held"]], payload["positions"]):
        assert sum(row["day_change"] for row in rows) == pytest.approx(status["day_change"], abs=0.03)
        assert sum(row["gain"] for row in rows) == pytest.approx(status["unrealized"], abs=0.03)
    # An account's row says what the older one, matched by name, says of it.
    for row in accounts:
        old = by(status["accounts"], "name")[row["name"]]
        assert (row["value"], row["day_change"]) == (old["value"], old["day_change"])
        assert row["weight"] == pytest.approx(old["weight"], abs=0.005)
        assert row["holdings"] + row["cash"] == pytest.approx(row["value"], abs=0.011)


def test_a_security_covers_every_active_account_that_holds_it(tracker, portfolio):
    payload = desktop.snapshot(tracker)
    assert [row["symbol"] for row in payload["securities"]] == ["AAPL", "GIC-1", "XEQT.TO", "SHOP.TO"]
    row = by(payload["securities"])["XEQT.TO"]
    book = 3005 + (1650 + 34) * 49 / 51  # two of the second account's 51 units went to the archived one
    assert (row["accounts"], row["quantity"], row["currency"], row["kind"]) == (2, 149.0, "CAD", "market")
    assert row["asset_class"] == "etf" and row["held"] is True and row["stale"] is False
    assert row["average_cost"] == pytest.approx(book / 149, abs=1e-6)
    assert (row["value"], row["book"]) == (149 * 40.0, round(book, 2))
    assert row["gain_pct"] == pytest.approx((5960 - book) / book * 100, abs=1e-4)
    assert (row["day_change"], row["day_change_pct"]) == (149 * -0.5, round(-0.5 / 40.5 * 100, 4))
    # 34 was paid for the second account's 50 units and the first's 100, and 21 for the 149 there are now.
    paid = 34 / 150 + 21 / 149
    assert row["income_total"] == 21 + 34
    assert row["yield_on_cost_pct"] == pytest.approx(paid * 149 / book * 100, abs=1e-4)
    assert (row["first_date"], row["last_date"]) == (ago(399), ago(3))
    assert row["realized"] == row["realized_ytd"] == 0  # the archived account's sale isn't in it
    usd = by(payload["securities"])["AAPL"]
    assert (usd["currency"], usd["price"], usd["average_cost"]) == ("USD", 200.0, 180.0)
    assert (usd["value"], usd["gain"]) == (2700.0, 270.0)
    assert usd["yield_on_cost_pct"] is None  # it paid nothing, which isn't a yield of zero


def test_the_52_week_range_comes_from_the_saved_quote(tracker, portfolio, store, fake):
    tfsa, *_ = portfolio
    fake.set_quote("CROSS.L", 20.0, 20.0, "GBP")
    add_txn(store, tfsa, TxnType.BUY, ago(30), "CROSS.L", 1, 30, ccy="CAD")
    tracker.valuation()
    asked = len(fake.calls)
    rows = by(desktop.cached_snapshot(tracker)["securities"])
    assert len(fake.calls) == asked  # no request of its own
    aapl = rows["AAPL"]
    assert (aapl["week52_low"], aapl["week52_high"]) == pytest.approx((aapl["price"] * 0.8, aapl["price"] * 1.2))
    # Unknown when the quote's currency isn't the one it cost, when nothing quotes it, and once it's sold.
    for symbol in ("CROSS.L", "GIC-1", "SHOP.TO"):
        assert (rows[symbol]["week52_low"], rows[symbol]["week52_high"]) == (None, None)


def test_a_range_that_says_nothing_is_unknown(tracker, portfolio, store):
    tracker.valuation()
    quote = store.cached_quotes(["AAPL"])["AAPL"]
    for low, high in ((None, 240.0), (160.0, None), (240.0, 160.0), (0.0, 240.0)):
        store.cache_quotes([replace(quote, week52_low=low, week52_high=high)])
        tracker.market.clear_cache()
        row = by(desktop.cached_snapshot(tracker)["securities"])["AAPL"]
        assert (row["week52_low"], row["week52_high"]) == (None, None)


def test_a_price_under_a_millionth_of_a_dollar_keeps_its_digits(tracker, portfolio, store, fake):
    tfsa, *_ = portfolio
    fake.set_quote("COIN-CAD", 0.0000001832, 0.0000001833, "CAD")
    add_txn(store, tfsa, TxnType.BUY, ago(30), "COIN-CAD", 5_000_000, 0.0000001958)
    payload = desktop.snapshot(tracker)
    row = by(payload["securities"])["COIN-CAD"]
    assert row["average_cost"] == by(payload["positions"])["COIN-CAD"]["average_cost"] == 0.0000001958
    assert (row["week52_low"], row["week52_high"]) == pytest.approx((0.00000014656, 0.00000021984))


def test_a_closed_security_keeps_its_name_and_what_it_made(tracker, portfolio, store):
    desktop.snapshot(tracker)
    tracker.market.quotes(["SHOP.TO"])  # looked up once, while it was held
    row = by(desktop.snapshot(tracker)["securities"])["SHOP.TO"]
    assert (row["held"], row["accounts"], row["quantity"], row["name"]) == (False, 0, 0.0, "Shopify Inc.")
    assert row["realized"] == 150.0
    assert row["realized_ytd"] == (150.0 if ago(20)[:4] == str(TODAY.year) else 0.0)
    unknown = ("asset_class", "currency", "average_cost", "price", "value", "book", "gain", "gain_pct", "day_change")
    assert all(row[key] is None for key in (*unknown, "day_change_pct", "weight", "yield_on_cost_pct"))
    store.upsert_asset(Asset("SHOP.TO", name="My own name for it"))
    assert by(desktop.snapshot(tracker)["securities"])["SHOP.TO"]["name"] == "My own name for it"


def test_a_security_from_an_archived_account_begins_when_it_arrives(tracker, portfolio, store):
    _, margin, hidden = portfolio
    add_txn(store, hidden, TxnType.BUY, ago(50), "MOVED.TO", 4, 10)
    add_txn(store, hidden, TxnType.TRANSFER, ago(40), "MOVED.TO", 4, 12, target_account_id=margin.saved_id)
    row = by(desktop.snapshot(tracker)["securities"])["MOVED.TO"]
    assert (row["held"], row["quantity"]) == (True, 4.0)
    assert (row["first_date"], row["last_date"]) == (ago(40), ago(40))


def test_closed_positions_keep_their_book_currency_after_transfers(tracker, portfolio, store):
    tfsa, margin, hidden = portfolio
    add_txn(store, hidden, TxnType.BUY, ago(50), "MOVED", 4, 10, ccy="CAD")
    for source, target, age in [(hidden, margin, 40), (margin, tfsa, 30)]:
        add_txn(store, source, TxnType.TRANSFER, ago(age), "MOVED", 4, 12, ccy="USD", target_account_id=target.saved_id)
    add_txn(store, tfsa, TxnType.SELL, ago(20), "MOVED", 4, 14)
    full = desktop.snapshot(tracker)
    cached = desktop.cached_snapshot(tracker, known_revision=full["ledger_revision"])
    assert not cached["activity"]
    for payload in (full, cached):
        currencies = {a["id"]: a["closed_currencies"] for a in payload["accounts"]}
        assert currencies == {tfsa.saved_id: {"MOVED": "CAD"}, margin.saved_id: {"MOVED": "CAD", "SHOP.TO": "CAD"}}
    add_txn(store, tfsa, TxnType.BUY, ago(10), "MOVED", 4, 15)
    reopened = desktop.cached_snapshot(tracker)
    assert by(reopened["accounts"], "id")[tfsa.saved_id]["closed_currencies"] == {}
    assert by(reopened["positions"])["MOVED"]["currency"] == "CAD"


def test_editing_the_first_purchase_compares_with_the_next_acquisition(tracker, portfolio, store):
    tfsa, margin, hidden = portfolio
    add_txn(store, hidden, TxnType.BUY, ago(50), "MOVED", 4, 10, ccy="USD")
    # A same-day purchase precedes a transfer in replay, even if recorded second.
    add_txn(store, hidden, TxnType.TRANSFER, ago(40), "MOVED", 4, 12, target_account_id=margin.saved_id)
    first = add_txn(store, margin, TxnType.BUY, ago(40), "MOVED", 1, 15)
    later = add_txn(store, margin, TxnType.BUY, ago(20), "MOVED", 1, 16)
    only = add_txn(store, tfsa, TxnType.DRIP, ago(20), "MOVED", 1, 16)
    rows = by(desktop.cached_snapshot(tracker)["activity"], "id")
    assert rows[first.saved_id]["next_book_currency"] == "USD"
    assert rows[only.saved_id]["next_book_currency"] == ""
    assert "next_book_currency" not in rows[later.saved_id]
    assert all(row["account_id"] != hidden.saved_id for row in rows.values())
    # When a transfer came first, editing either purchase still uses the current book.
    store.update_transaction(replace(first, date=ago(39)))
    rows = by(desktop.cached_snapshot(tracker)["activity"], "id")
    assert "next_book_currency" not in rows[first.saved_id]


def test_the_last_twelve_months_leave_out_the_same_date_last_year(tracker, portfolio, store):
    year_ago = same_day_last_year(TODAY)
    for day, amount in ((year_ago, 1000), (year_ago + timedelta(days=1), 7)):
        add_txn(store, portfolio[0], TxnType.DIVIDEND, day.isoformat(), "AAPL", amount=amount, ccy="CAD")
    row = by(desktop.snapshot(tracker)["securities"])["AAPL"]
    assert (row["income_trailing"], row["income_total"]) == (7.0, 1007.0)


def test_income_adds_up_with_interest_and_archived_accounts_named_only_as_such(tracker, portfolio):
    payload = desktop.snapshot(tracker)
    listed = sum(row["income_ytd"] for row in payload["securities"])
    assert [row["kind"] for row in payload["income_other"]] == ["interest", "archived"]
    assert by(payload["income_other"], "kind")["archived"]["income_total"] == 100.0
    other = sum(row["income_ytd"] for row in payload["income_other"])
    assert listed + other == pytest.approx(payload["status"]["income_ytd"], abs=0.01)
    trailing = sum(row["income_trailing"] for row in (*payload["securities"], *payload["income_other"]))
    assert trailing == 21 + 34 + 3 + 100


def test_nothing_new_names_an_archived_account_or_what_only_it_held(tracker, portfolio):
    payload = desktop.snapshot(tracker)
    hidden = portfolio[2].saved_id
    new = {k: payload[k] for k in ("accounts", "positions", "securities", "income_other", "cash", "flows", "attention")}
    text = json.dumps({**new, "activity": payload["activity"]})
    assert "Zebra" not in text and "OLD.TO" not in text
    assert hidden not in {row["id"] for row in payload["accounts"]} | {row["account_id"] for row in payload["cash"]}
    (transfer,) = [row for row in payload["activity"] if row["type"] == "TRANSFER"]
    assert transfer["target_account"] == "" and transfer["target_account_id"] == hidden


def test_an_unpriced_holding_leaves_its_sums_unknown(tracker, portfolio, store):
    tfsa = portfolio[0]
    add_txn(store, tfsa, TxnType.BUY, ago(10), "GHOST.TO", 10, 5)
    payload = desktop.snapshot(tracker)
    row = by(payload["securities"])["GHOST.TO"]
    assert (row["held"], row["quantity"], row["average_cost"]) == (True, 10.0, 5.0)
    assert all(row[key] is None for key in ("price", "value", "book", "gain", "gain_pct", "day_change", "weight"))
    account = by(payload["accounts"], "id")[tfsa.saved_id]
    assert all(account[key] is None for key in ("value", "gain", "gain_pct", "day_change", "weight"))
    assert account["cash"] is not None
    assert by(payload["positions"])["GHOST.TO"]["day_change"] is None


def test_a_missing_exchange_rate_is_said_and_never_counted_as_zero(tracker, portfolio, store):
    tfsa = portfolio[0]
    add_txn(store, tfsa, TxnType.DIVIDEND, ago(5), "XEQT.TO", amount=9, ccy="NOK")
    add_txn(store, tfsa, TxnType.DEPOSIT, ago(5), amount=50, ccy="NOK")
    payload = desktop.snapshot(tracker)
    row = by(payload["securities"])["XEQT.TO"]
    assert row["unconverted"] == ["NOK"] and row["income_total"] == 55
    assert row["realized_unconverted"] == []
    assert row["yield_on_cost_pct"] is None  # some of its income is in another currency
    account = by(payload["accounts"], "id")[tfsa.saved_id]
    assert account["cash"] is None and account["value"] is None and account["gain"] is not None
    assert account["holdings"] is not None  # what it holds is priced: only its cash isn't
    krone = by(payload["cash"], "currency")["NOK"]
    assert krone["value"] is None and krone["rate"] is None
    assert by(payload["cash"], "currency")["CAD"]["rate"] == 1.0
    assert payload["flows"] is None


def test_a_security_recorded_in_two_currencies_has_no_average_cost(tracker, portfolio, store):
    add_txn(store, portfolio[1], TxnType.BUY, ago(8), "AAPL", 5, 260)
    row = by(desktop.snapshot(tracker)["securities"])["AAPL"]
    assert row["currency"] is None and row["average_cost"] is None and row["price"] is None
    assert row["value"] == pytest.approx(15 * 200 * 1.35) and row["quantity"] == 15.0


def test_what_each_account_values_differently_has_its_average_price(tracker, portfolio, store):
    """A GIC is worth what each account paid for it, so no single account's price is the security's."""
    store.upsert_asset(Asset("COTTAGE", AssetKind.MANUAL, currency="CAD"))
    for account, quantity, price in zip(portfolio[:2], (1, 3), (8000, 7000), strict=True):
        add_txn(store, account, TxnType.BUY, ago(30), "GIC-1", quantity, price)
        add_txn(store, account, TxnType.BUY, ago(30), "COTTAGE", quantity, price)
    rows = by(desktop.snapshot(tracker)["securities"])
    assert rows["COTTAGE"]["price"] == 7250.0 and rows["COTTAGE"]["value"] == 29_000.0
    for symbol, quantity in (("GIC-1", 5), ("COTTAGE", 4), ("XEQT.TO", 149)):
        assert rows[symbol]["price"] * quantity == pytest.approx(rows[symbol]["value"], abs=0.005)
    add_txn(store, portfolio[0], TxnType.VALUATION, ago(1), "COTTAGE", price=7500)
    assert by(desktop.snapshot(tracker)["securities"])["COTTAGE"]["price"] == 7500


def test_an_account_without_holdings_is_worth_a_known_zero(tracker, portfolio, store):
    empty = store.add_account(Account(name="Fictional empty"))
    row = by(desktop.snapshot(tracker)["accounts"], "id")[empty.saved_id]
    assert (row["value"], row["holdings"], row["cash"], row["gain"], row["gain_pct"]) == (0.0, 0.0, 0.0, 0.0, None)


def test_flows_are_the_ones_returns_use(tracker, portfolio, store):
    ledger = tracker.read_ledger()
    view = tracker.valuation(record=False, ledger=ledger)
    rows = desktop.snapshot(tracker)["flows"]
    assert [row["date"] for row in rows] == sorted({day for day, _, _ in ledger.flows})
    net = sum(amount for _, amount in tracker.flows_base(view.fx, ledger.flows))
    assert sum(row["value"] for row in rows) == pytest.approx(net, abs=0.05)


def test_flows_are_unknown_when_deposits_go_to_an_account_that_tracks_no_cash(tracker, portfolio, store):
    add_txn(store, portfolio[1], TxnType.DEPOSIT, ago(30), amount=500)
    assert desktop.snapshot(tracker)["flows"] is None


def test_the_new_figures_ask_for_no_history(tracker, portfolio, fake):
    chart = CHART_URL.split("{")[0]
    desktop.snapshot(tracker)
    assert not [url for url, _ in fake.calls if url.startswith(chart)]
    fake.calls.clear()
    desktop.cached_snapshot(tracker)
    assert not fake.calls


def test_a_figure_added_from_floats_is_never_a_negative_zero():
    assert str(desktop_portfolio.money(-0.001)) == "0.0" and desktop_portfolio.money(None) is None


def test_a_currency_whose_amounts_cancel_needs_no_rate():
    sums = desktop_portfolio.Sums("income_total")
    sums.add("income_total", 5, "NOK")
    assert sums.in_base(FxRates("CAD")) == {"income_total": 0.0, "unconverted": ["NOK"]}
    sums.add("income_total", -5, "NOK")
    assert sums.in_base(FxRates("CAD")) == {"income_total": 0.0, "unconverted": []}


def test_a_gain_without_a_rate_says_nothing_about_the_income(tracker, portfolio, store):
    add_txn(store, portfolio[1], TxnType.BUY, ago(50), "FJORD.OL", 5, 100, ccy="NOK")
    add_txn(store, portfolio[1], TxnType.SELL, ago(40), "FJORD.OL", 4, 120, ccy="NOK")
    rows = by(desktop.snapshot(tracker)["securities"])
    assert (rows["FJORD.OL"]["unconverted"], rows["FJORD.OL"]["income_unconverted"]) == (["NOK"], [])
    assert rows["FJORD.OL"]["held"] and rows["FJORD.OL"]["realized_unconverted"] == ["NOK"]
    add_txn(store, portfolio[1], TxnType.DIVIDEND, ago(45), "FJORD.OL", amount=7, ccy="NOK")
    assert by(desktop.snapshot(tracker)["securities"])["FJORD.OL"]["income_unconverted"] == ["NOK"]


def buy(quantity, price=10.0, day=300):
    return TxnType.BUY, day, {"qty": quantity, "price": price}


def sell(quantity, day):
    return TxnType.SELL, day, {"qty": quantity, "price": 10.0}


def paid(amount, day):
    return TxnType.DIVIDEND, day, {"amount": amount}


@pytest.mark.parametrize(
    ("entries", "expected"),
    [
        # Four payments of 0.18 on units that cost 10: a yield of 7.2%, whatever was held since.
        ([buy(100), *(paid(18, day) for day in (280, 200, 100, 10))], 7.2),
        ([buy(100), *(paid(18, day) for day in (280, 200, 100, 10)), sell(90, 5)], 7.2),  # not over the 10 units left
        ([buy(100), paid(30, 200), buy(100, day=10)], 3.0),  # not over the 100 bought since
        ([buy(100), paid(30, 200), sell(100, 100), buy(40, day=10)], 3.0),
        # Split two for one: 0.30 on a unit is 0.15 on each of its halves, which cost 5.
        ([buy(100), paid(30, 200), (TxnType.SPLIT, 100, {"ratio": 2}), paid(30, 50)], 6.0),
        ([buy(100), sell(100, 20), paid(30, 10), buy(50, day=5)], 3.0),  # paid once they were sold
        ([paid(30, 200), buy(100, day=100), paid(30, 50)], None),  # the first on units the ledger doesn't have
        ([buy(100), paid(30, 380)], None),  # over a year ago
    ],
)
def test_a_yield_on_cost_is_what_a_unit_paid_over_what_one_cost(tracker, store, entries, expected):
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA))
    for kind, day, figures in entries:
        add_txn(store, account, kind, ago(day), "XEQT.TO", **figures)
    row = by(desktop.snapshot(tracker)["securities"])["XEQT.TO"]
    assert row["yield_on_cost_pct"] == (None if expected is None else pytest.approx(expected, abs=1e-4))


def test_a_yield_on_cost_over_two_accounts_with_a_split_in_each(tracker, store):
    first, second = (store.add_account(Account(name=name, type=AccountType.TFSA)) for name in ("Birch", "Cedar"))
    for account, units in ((first, 100), (second, 50)):
        add_txn(store, account, TxnType.BUY, ago(300), "XEQT.TO", units, 10)
        add_txn(store, account, TxnType.DIVIDEND, ago(200), "XEQT.TO", amount=units * 0.3)
        add_txn(store, account, TxnType.SPLIT, ago(100), "XEQT.TO", ratio=2)
    add_txn(store, first, TxnType.TRANSFER, ago(50), "XEQT.TO", 80, 5, target_account_id=second.saved_id)
    assert by(desktop.snapshot(tracker)["securities"])["XEQT.TO"]["yield_on_cost_pct"] == pytest.approx(3, abs=1e-4)


def test_a_yield_on_cost_leaves_out_an_archived_account(tracker, store):
    active, old = (store.add_account(Account(name=name, type=AccountType.TFSA)) for name in ("Birch", "Cedar"))
    for account, amount in ((active, 30), (old, 60)):
        add_txn(store, account, TxnType.BUY, ago(300), "XEQT.TO", 100, 10)
        add_txn(store, account, TxnType.DIVIDEND, ago(200), "XEQT.TO", amount=amount)
    store.update_account(replace(old, archived=True))
    assert by(desktop.snapshot(tracker)["securities"])["XEQT.TO"]["yield_on_cost_pct"] == pytest.approx(3, abs=1e-4)


def test_a_position_worth_what_it_cost_gained_nothing(tracker, store, fake):
    fake.set_quote("XEQT.TO", 200.0, 200.0, "CAD")
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA))
    for quantity, price in ((0.1, 199.9999), (0.2, 200.0001)):
        add_txn(store, account, TxnType.BUY, ago(10), "XEQT.TO", quantity, price)
    (row,) = desktop.snapshot(tracker)["positions"]
    # As exact floats, the gain was under a hundredth of a cent, and shown as "+$0.00".
    assert (row["value"], row["book"], row["gain"], row["gain_pct"]) == (60.0, 60.0, 0.0, 0.0)


def test_moving_a_holding_between_accounts_keeps_the_day_it_was_bought(tracker, store):
    first, second = (store.add_account(Account(name=name, type=AccountType.TFSA)) for name in ("Birch", "Cedar"))
    add_txn(store, first, TxnType.BUY, ago(700), "XEQT.TO", 100, 10)
    add_txn(store, first, TxnType.TRANSFER, ago(30), "XEQT.TO", 100, 40, target_account_id=second.saved_id)
    (row,) = desktop.snapshot(tracker)["positions"]
    assert (row["account"], row["first_date"], row["held_since"]) == ("Cedar", ago(30), ago(700))


def test_an_alert_has_the_price_it_is_checked_against(tracker, store, fake):
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA))
    add_txn(store, account, TxnType.BUY, ago(10), "AAPL", 1, 260)  # recorded in CAD: worth 270 there
    store.upsert_asset(Asset("COTTAGE", AssetKind.MANUAL, currency="CAD"))
    add_txn(store, account, TxnType.BUY, ago(10), "COTTAGE", 1, 654_321)
    fake.set_quote("SHOP.TO", 90.0, 91.0, "CAD")
    fake.set_quote("VFV.TO", 150.0, 149.0, "CAD")
    for symbol, level in (("AAPL", 210), ("COTTAGE", 700_000), ("SHOP.TO", 95)):
        store.add_alert(Alert(symbol, "above", level))
    paused = store.add_alert(Alert("VFV.TO", "above", 160))
    prices = {row["symbol"]: (row["price"], row["currency"]) for row in desktop.snapshot(tracker)["alerts"]}
    assert prices == {
        "AAPL": (200.0, "USD"),  # the listing's, as the threshold is: not what the holding is worth in CAD
        "COTTAGE": (None, None),  # valued by hand, so its alert is never checked
        "SHOP.TO": (90.0, "CAD"),
        "VFV.TO": (150.0, "CAD"),
    }
    # No refresh asks about a paused alert's symbol, unless it's held or watched: its price would only get older.
    store.update_alert(replace(paused, active=False))
    fake.calls.clear()
    saved = by(desktop.cached_snapshot(tracker)["alerts"])
    assert not fake.calls and saved["VFV.TO"]["price"] is None and saved["AAPL"]["price"] == 200.0
    store.add_watch(["VFV.TO"])
    assert by(desktop.cached_snapshot(tracker)["alerts"])["VFV.TO"]["price"] == 150.0


def test_new_alert_uses_the_listing_before_a_symbol_is_watched(tracker, store, fake):
    account = store.add_account(Account(name="Fictional"))
    store.remove_watch(["AAPL"])
    add_txn(store, account, TxnType.BUY, ago(10), "AAPL", 1, 260, ccy="CAD")
    assert desktop.cached_snapshot(tracker)["positions"][0]["listing"] is None
    live = desktop.snapshot(tracker)
    fake.calls.clear()
    for payload in (live, desktop.cached_snapshot(tracker)):
        assert "AAPL" not in payload["watchlist_symbols"] and not payload["alerts"]
        (held,) = payload["positions"]
        assert (held["price"], held["currency"]) == (270.0, "CAD")
        assert held["listing"] == {"price": 200.0, "currency": "USD"}
    assert not fake.calls


def test_the_price_beside_an_alert_is_never_asked_for(tracker, store, fake):
    store.add_alert(Alert("GONE.TO", "above", 10))  # not listed, so there's no price to find in memory
    desktop.snapshot(tracker)
    asked = [params["symbols"] for _, params in fake.calls if "GONE.TO" in params.get("symbols", "")]
    assert len(asked) == 1  # by the refresh, which checks the alert


def test_the_last_twelve_months_start_after_the_same_date_last_year():
    assert same_day_last_year(date(2025, 3, 1)) == date(2024, 3, 1)
    assert same_day_last_year(date(2024, 2, 29)) == date(2023, 2, 28)


# ── what needs attention ──────────────────────────────────────────────────────


def codes(items):
    return [(item["code"], item["severity"]) for item in items]


@pytest.fixture
def needs(tracker, store):
    """`attention` for the ledger as it is, with a contribution room's `remaining` and values' dates."""

    def items(*remaining, valued=None, drifts=()):
        view = Tracker(store, MarketData(tracker.market.transport, store=store), tracker.config).valuation(record=False)
        room = [RoomStatus("TFSA", 2025, 0, 0, 0, 0, left) for left in remaining]
        return attention(store, view, room, drifts, valued or {}, TODAY)

    return items


def test_nothing_needs_attention_in_an_empty_portfolio(needs):
    assert needs() == []


@pytest.mark.parametrize(("remaining", "over"), [(0.0, None), (-0.004, None), (-0.01, 0.01), (-1250.5, 1250.5)])
def test_room_is_exceeded_from_the_first_cent(needs, remaining, over):
    items = needs(None, remaining)
    assert [item["args"]["amount"] for item in items] == ([] if over is None else [over])
    if over:
        assert codes(items) == [("room_exceeded", "critical")] and items[0]["args"]["account_type"] == "TFSA"


@pytest.mark.parametrize(("amount", "listed"), [(99.99, False), (100, False), (100.01, True)])
def test_cash_is_overdrawn_from_the_first_cent(needs, store, amount, listed):
    account = store.add_account(Account(name="Birch Cash", track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, ago(5), amount=100)
    add_txn(store, account, TxnType.FEE, ago(4), amount=amount)
    items = needs()
    assert codes(items) == ([("cash_overdrawn", "warning")] if listed else [])
    if listed:
        args = {"account": "Birch Cash", "account_id": account.saved_id, "amount": -0.01, "currency": "CAD"}
        assert items[0]["args"] == args and items[0]["text"] == "Birch Cash has -0.01 CAD in cash."


@pytest.mark.parametrize(
    ("left", "expected"),
    [
        (31, None),
        (30, ("maturing_soon", "info", 30)),
        (1, ("maturing_soon", "info", 1)),
        (0, ("matured", "warning", 0)),
        (-9, ("matured", "warning", 9)),
    ],
)
def test_a_deposit_near_its_maturity(needs, store, left, expected):
    account = store.add_account(Account(name="Fictional"))
    add_txn(store, account, TxnType.BUY, ago(300), "GIC-1", 1, 5000)
    store.upsert_asset(Asset("GIC-1", AssetKind.FIXED_INCOME, rate=4, start_date=ago(300), maturity_date=ago(-left)))
    items = needs()
    assert [(i["code"], i["severity"], i["args"]["days"]) for i in items] == ([expected] if expected else [])


def test_a_matured_deposit_comes_before_one_about_to(needs, store):
    account = store.add_account(Account(name="Fictional"))
    for symbol, left in (("GIC-1", 5), ("GIC-2", -5)):
        add_txn(store, account, TxnType.BUY, ago(300), symbol, 1, 5000)
        store.upsert_asset(Asset(symbol, AssetKind.FIXED_INCOME, rate=4, start_date=ago(300), maturity_date=ago(-left)))
    assert [(i["code"], i["args"]["symbol"]) for i in needs()] == [("matured", "GIC-2"), ("maturing_soon", "GIC-1")]


@pytest.mark.parametrize(("age", "listed"), [(365, False), (366, True)])
def test_an_old_value_of_a_manual_asset(needs, store, age, listed):
    account = store.add_account(Account(name="Fictional"))
    add_txn(store, account, TxnType.BUY, ago(900), "COTTAGE", 1, 200_000)
    store.upsert_asset(Asset("COTTAGE", AssetKind.MANUAL))
    items = needs(valued={"COTTAGE": ago(age)})
    assert codes(items) == ([("valuation_old", "info")] if listed else [])
    if listed:
        assert items[0]["args"] == {"symbol": "COTTAGE", "date": ago(age), "days": age}


@pytest.mark.parametrize(("etf", "listed"), [(95.01, False), (95.0, True), (40.0, True)])
def test_off_target_is_one_item_for_the_largest_drift(tracker, store, etf, listed):
    account = store.add_account(Account(name="Fictional"))
    add_txn(store, account, TxnType.BUY, ago(9), "XEQT.TO", 100, 30)
    store.set_targets({"etf": etf, "cash": 100 - etf})
    items = desktop.snapshot(tracker)["attention"]
    assert codes(items) == ([("off_target", "info")] if listed else [])
    if listed:
        drift = round(100 - etf, 4)
        assert items[0]["args"] == {"bucket": "etf", "drift": drift, "classes": 2}
        assert items[0]["text"] == f"ETF is {drift:.1f} points above its target."


def test_the_worst_comes_first_and_an_alert_stays_until_it_is_reset(tracker, store, notifications):
    account = store.add_account(Account(name="Fictional", type=AccountType.TFSA, track_cash=True))
    add_txn(store, account, TxnType.DEPOSIT, f"{TODAY.year}-01-02", amount=5000)
    add_txn(store, account, TxnType.BUY, f"{TODAY.year}-01-02", "XEQT.TO", 200, 30)
    store.set_room("TFSA", TODAY.year, 1000)
    store.set_targets({AssetClass.EQUITY.value: 100})
    alert = store.add_alert(Alert("XEQT.TO", "above", 35))
    items = desktop.snapshot(tracker)["attention"]
    assert codes(items) == [
        ("room_exceeded", "critical"),
        ("alert_triggered", "warning"),
        ("cash_overdrawn", "warning"),
        ("off_target", "info"),
    ]
    assert items[0]["args"] == {"account_type": "TFSA", "amount": 4000.0}
    args = items[1]["args"]
    assert (args["symbol"], args["alert_id"]) == ("XEQT.TO", alert.saved_id) and args["triggered_at"]
    assert desktop.cached_snapshot(tracker)["attention"] == items
    # Paused, it isn't checked, so nothing can say whether its price is still there.
    (reached,) = store.alerts()
    store.update_alert(replace(reached, active=False))
    assert codes(desktop.cached_snapshot(tracker)["attention"]) == [*codes(items)[:1], *codes(items)[2:]]


# ── the demo ──────────────────────────────────────────────────────────────────


def test_the_demo_values_each_day_at_prices_that_fit_its_entries(monkeypatch):
    def refuse(*args, **kwargs):
        pytest.fail("the demo made a request")

    monkeypatch.setattr("marketpulse.market.CurlTransport.get_json", refuse)
    with desktop.demo_tracker() as tracker:
        for t in tracker.store.transactions():
            if t.quantity and t.symbol != "GIC-DEMO":
                closes, _ = tracker.market.daily_closes(t.symbol, ago(180))
                assert closes[t.date] == pytest.approx(t.price, rel=0.01), t.symbol
                assert closes[ago(0)] == tracker.market.quotes([t.symbol])[0][t.symbol].price
        tracker.backfill()
        saved = [s for s in tracker.store.snapshots() if s.date < ago(0)]
    # A value for each day until today, and none moves by more than a market does, whatever was put in.
    assert [s.date for s in saved] == [ago(n) for n in range(180, 0, -1)]
    for old, new in pairwise(saved):
        assert abs(new.net_worth - old.net_worth - (new.contributions - old.contributions)) < 0.04 * old.net_worth
    payload = desktop.demo_snapshot()
    history = payload["status"]["history"]
    assert [row["value"] for row in history[:-1]] == pytest.approx([s.net_worth for s in saved], abs=0.01)
    assert history[-1] == {"date": ago(0), "value": payload["status"]["net_worth"]}
    assert payload["status"]["history"] == desktop.demo_snapshot()["status"]["history"]
    assert [item["code"] for item in payload["attention"]] == ["off_target"]
    assert all(row["day_change"] is not None for row in payload["securities"])
