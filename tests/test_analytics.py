from datetime import date

import pytest

from marketpulse.analytics import (
    Drawdown,
    PeriodReturn,
    drawdown,
    external_flows,
    income_by_month,
    max_drawdown,
    period_return,
    period_returns,
    rebalance,
    statement,
    twr_index,
    volatility,
    xirr,
)
from marketpulse.ledger import replay
from marketpulse.models import Account, FxRates, Transaction, TxnType
from marketpulse.valuation import Breakdown


def test_xirr_one_year_ten_percent():
    assert xirr([("2023-01-01", -1000), ("2024-01-01", 1100)]) == pytest.approx(10.0, abs=0.05)


def test_xirr_requires_in_and_out():
    assert xirr([("2023-01-01", -1000)]) is None
    assert xirr([("2023-01-01", -1000), ("2023-01-01", 1000)]) is None


def test_twr_strips_out_contributions():
    idx = twr_index([("d1", 100, 100), ("d2", 110, 100), ("d3", 220, 200)])
    assert idx[-1][1] == pytest.approx(1.1 * (120 / 110))


def test_drawdown_volatility_and_period_return():
    assert max_drawdown([100, 120, 90, 130]) == pytest.approx(-25)
    assert volatility([100, 101]) is None
    assert volatility([100 + (i % 2) for i in range(30)]) > 0
    assert period_return([50, 75]) == pytest.approx(50)
    assert period_return([5]) is None


def test_external_flows_by_account_style():
    accounts = {1: Account(name="Invested", id=1), 2: Account(name="Cash", id=2)}
    txns = [
        Transaction(
            account_id=1, type=TxnType.BUY, date="2024-01-01", symbol="A", quantity=10, price=10, fees=1, currency="CAD"
        ),
        Transaction(
            account_id=1, type=TxnType.SELL, date="2024-02-01", symbol="A", quantity=5, price=12, fees=1, currency="CAD"
        ),
        Transaction(account_id=1, type=TxnType.DIVIDEND, date="2024-03-01", symbol="A", amount=3, currency="CAD"),
        Transaction(account_id=2, type=TxnType.DEPOSIT, date="2024-01-01", amount=500, currency="CAD"),
        Transaction(
            account_id=2, type=TxnType.BUY, date="2024-01-02", symbol="B", quantity=1, price=100, currency="CAD"
        ),
    ]
    assert [a for _, a, _ in external_flows(txns, accounts)] == [101, 500, -59, -3]


@pytest.mark.parametrize(
    ("levels", "expected"),
    [
        ([1, 1, 2, 3], Drawdown()),
        ([1, 2, 1, 2, 3], Drawdown(-50, "d2", "d3", "d4", 0)),
        ([1, 2, 1, 1.5], Drawdown(-50, "d2", "d3", None, -25)),
        ([4, 2, 4, 2, 5], Drawdown(-50, "d1", "d2", "d3", 0)),  # two equal lows: the first
        ([4, 2, 4, 1, 3], Drawdown(-75, "d3", "d4", None, -25)),  # a worse one, after recovering
        ([4, 3, 4, 1, 4, 3], Drawdown(-75, "d3", "d4", "d5", -25)),
        ([4, 4, 2], Drawdown(-50, "d2", "d3", None, -50)),  # from the last day at the peak
    ],
)
def test_drawdown_dates(levels, expected):
    index = [(f"d{n}", level) for n, level in enumerate(levels, 1)]
    assert drawdown(index) == expected
    assert drawdown(index).max_pct == max_drawdown(levels)


def test_returns_by_month_and_year():
    index = [
        ("2024-11-29", 1.0),  # the last value of a month the history begins in: no return for it
        ("2024-12-15", 1.1),
        ("2024-12-31", 1.2),
        ("2025-01-20", 1.5),  # too long before the month's end
        ("2025-03-28", 1.8),  # nothing in February, so March reaches back to January
        ("2025-04-27", 0.9),  # three days before the end: near enough
        ("2025-05-05", 1.8),
    ]
    months = [
        PeriodReturn("2024-12", pytest.approx(20), partial=False, approximate=False),
        PeriodReturn("2025-01", pytest.approx(25), partial=False, approximate=True),
        PeriodReturn("2025-03", pytest.approx(20), partial=False, approximate=True),
        PeriodReturn("2025-04", pytest.approx(-50), partial=False, approximate=False),
        PeriodReturn("2025-05", pytest.approx(100), partial=True, approximate=False),
    ]
    assert period_returns(index, "month") == months
    years = [
        PeriodReturn("2024", pytest.approx(20), partial=True, approximate=False),
        PeriodReturn("2025", pytest.approx(50), partial=True, approximate=False),
    ]
    assert period_returns(index, "year") == years


@pytest.mark.parametrize("year", [2023, 2024])
def test_a_whole_year_is_neither_partial_nor_approximate(year):
    index = [(f"{year - 1}-12-31", 1.0), (f"{year}-12-31", 1.1), (f"{year + 1}-01-02", 1.1)]
    assert period_returns(index, "year")[0] == PeriodReturn(str(year), pytest.approx(10), False, False)


def test_what_rounding_leaves_is_no_other_change():
    accounts = {1: Account("Fictional", track_cash=True, id=1)}
    entries = [(TxnType.DEPOSIT, 70.43), (TxnType.INTEREST, 75.74), (TxnType.FEE, 20.78), (TxnType.WITHDRAWAL, 6.86)]
    txns = [
        Transaction(1, kind, f"2025-01-0{n}", amount=amount, currency="USD", id=n)
        for n, (kind, amount) in enumerate(entries, start=1)
    ]
    value = (70.43 + 75.74 - 20.78 - 6.86) * 1.3333
    fx = FxRates("CAD", {"USD": 1.3333})
    result = statement(replay(txns, accounts), txns, accounts, external_flows(txns, accounts), value, fx)
    # Rounded one by one to 93.90, 9.15, 100.98 and -27.71, they're 2 cents short of the value. The two that rounding
    # took the most from (93.9043 and 100.9841) get them, and not the gain on what's held: nothing is.
    assert (result.contributed, result.withdrawn, result.income, result.fees) == (93.91, 9.15, 100.99, -27.71)
    assert result.value == 158.04 and (result.held_gain, result.other) == (0.0, 0.0)


def test_rebalance_suggests_trades():
    rows = rebalance([Breakdown("etf", "ETF", 80), Breakdown("cash", "Cash", 20)], {"etf": 60, "fixed_income": 40}, 100)
    deltas = {r.bucket: round(r.delta) for r in rows}
    assert deltas == {"etf": -20, "fixed_income": 40, "cash": -20}
    assert rows[0].bucket == "fixed_income"


def test_income_by_month_buckets():
    accounts = {1: Account(name="A", id=1)}
    txns = [Transaction(account_id=1, type=TxnType.DIVIDEND, date="2026-03-15", symbol="X", amount=12, currency="CAD")]
    months = income_by_month(replay(txns, accounts), lambda a, c: a, today=date(2026, 9, 14))
    assert len(months) == 12
    assert dict(months)["2026-03"] == 12
    assert months[-1][0] == "2026-09"
