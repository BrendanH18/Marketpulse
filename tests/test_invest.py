"""Where to put new money: `allocation --invest` and `desktop invest`, on fictional portfolios."""

import json
import random
from contextlib import closing
from itertools import product

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse.analytics import invest_plan
from marketpulse.cli import main
from marketpulse.config import config_path
from marketpulse.db import Store
from marketpulse.models import Account, AccountType, AssetClass, TxnType
from marketpulse.services import Tracker
from marketpulse.valuation import Breakdown

CLASSES = ["equity", "etf", "fixed_income", "crypto", "cash"]


def plan(values: dict, targets: dict, amount: float, **options):
    breakdown = [Breakdown(key, AssetClass(key).label, value) for key, value in values.items()]
    return invest_plan(breakdown, targets, sum(values.values()), amount, **options)


def invested(result) -> dict:
    return {row.bucket: row.invest for row in result.rows}


def cents(amount: float) -> int:
    assert amount == round(amount, 2)
    return round(amount * 100)


def distance(values: dict, targets: dict, put: dict, total: float) -> float:
    """How far a plan leaves the classes from their targets: the sum of the squared gaps, in money."""
    return sum(
        (values.get(key, 0) + put.get(key, 0) - targets.get(key, 0) / 100 * total) ** 2 for key in {*values, *targets}
    )


@pytest.mark.parametrize("seed", range(300))
def test_any_plan_adds_up_and_moves_nearer_the_targets(seed):
    rng = random.Random(seed)
    values = {key: round(rng.uniform(0, 50_000), 2) for key in rng.sample(CLASSES, rng.randint(1, 5))}
    shares = [rng.randint(1, 30) for _ in CLASSES]
    scale = rng.choice([100, 100, 80]) / sum(shares)
    targets = {key: share * scale for key, share in zip(CLASSES, shares, strict=True) if rng.random() < 0.8}
    if not targets:
        targets = {"etf": 60.0}
    from_cash = rng.random() < 0.4 and values.get("cash", 0) > 1
    amount = round(rng.uniform(0.01, values["cash"] if from_cash else 40_000), 2)
    result = plan(values, targets, amount, from_cash=from_cash)
    assert sum(cents(row.invest) for row in result.rows) + cents(result.unassigned) == cents(amount)
    assert all(row.invest >= 0 for row in result.rows) and result.unassigned >= 0
    assert result.off_target_after <= result.off_target + 1e-4
    # From cash, what's left over stays in the cash class. New money without a target is in no class.
    outside = 0 if from_cash else result.unassigned
    assert result.value_after == pytest.approx(sum(row.value_after for row in result.rows) + outside)
    assert result.value_after == pytest.approx(sum(values.values()) + (0 if from_cash else amount))
    for row in result.rows:
        put = row.value_after - (result.unassigned if from_cash and row.bucket == "cash" else 0)
        assert not row.invest or put <= row.target / 100 * result.value_after + 0.011  # never too much


@pytest.mark.parametrize("seed", range(40))
def test_no_other_way_to_divide_a_small_amount_is_better(seed):
    rng = random.Random(seed)
    keys = CLASSES[: rng.randint(2, 4)]
    values = {key: rng.randint(0, 20) for key in keys}
    weights = [rng.randint(0, 10) for _ in keys[1:]]
    targets = {keys[0]: 100.0 - sum(weights) * 2.5, **{k: w * 2.5 for k, w in zip(keys[1:], weights, strict=True)}}
    amount = rng.randint(1, 14)
    # In whole dollars there's less choice than in cents, so the plan is at least as good as the best.
    total = sum(values.values()) + amount
    best = min(
        distance(values, targets, dict(zip(keys, way, strict=True)), total)
        for way in product(range(amount + 1), repeat=len(keys))
        if sum(way) == amount
    )
    result = plan(values, targets, amount)
    assert distance(values, targets, invested(result), total) <= best + 1e-3


def test_targets_under_a_hundred_leave_money_without_one():
    result = plan({"etf": 1000}, {"etf": 50, "equity": 30}, 1000)
    assert invested(result) == {"equity": 600, "etf": 0}
    assert result.unassigned == 400


def test_a_class_without_a_target_gets_nothing():
    result = plan({"crypto": 0.5, "etf": 10}, {"etf": 100}, 5)
    assert invested(result) == {"etf": 5, "crypto": 0} and result.unassigned == 0


def test_the_largest_gaps_are_filled_down_to_a_common_level():
    # In a portfolio of 1,600, equity is short 480 and bonds 120: 400 leaves each of them short 100.
    result = plan({"etf": 1000, "fixed_income": 200}, {"etf": 50, "equity": 30, "fixed_income": 20}, 400)
    assert [(row.bucket, row.invest) for row in result.rows] == [("equity", 380), ("fixed_income", 20), ("etf", 0)]
    assert [row.label for row in result.rows] == ["Equity", "Fixed Income", "ETF"]
    assert (result.value, result.value_after) == (1200, 1600)
    equity = result.rows[0]
    assert (equity.weight, equity.weight_after, equity.drift_after) == (0, 23.75, -6.25)
    assert result.off_target == pytest.approx(100 / 3) and result.off_target_after == 12.5


def test_overdrawn_cash_is_filled_first():
    result = plan({"etf": 1000, "cash": -300}, {"etf": 95, "cash": 5}, 300)
    assert invested(result) == {"cash": 300, "etf": 0}


def test_the_last_cent_is_shared_out_too():
    result = plan({}, {"etf": 33.3, "equity": 33.3, "fixed_income": 33.4}, 0.10)
    assert sorted(invested(result).values()) == [0.03, 0.03, 0.04]
    assert plan({}, {"etf": 100}, 0.01).rows[0].invest == 0.01


def test_an_empty_portfolio_starts_on_its_targets():
    result = plan({}, {"etf": 60, "fixed_income": 40}, 1000)
    assert invested(result) == {"etf": 600, "fixed_income": 400}
    assert result.off_target_after == 0


def test_cash_already_held_is_not_counted_twice():
    result = plan({"etf": 600, "cash": 400}, {"etf": 80, "equity": 10}, 400, from_cash=True)
    assert invested(result) == {"etf": 200, "equity": 100, "cash": 0}
    cash = result.rows[-1]
    assert result.unassigned == cash.value_after == 100  # what has no target stays in cash
    assert result.value_after == 1000 and cash.weight_after == 10


@pytest.mark.parametrize("amount", [0, -5, 0.004, float("nan"), float("inf"), 1e307])
def test_an_amount_that_cannot_be_invested(amount):
    with pytest.raises(ValueError, match="^Enter an amount above zero.$"):
        plan({"etf": 100}, {"etf": 100}, amount)


def test_a_portfolio_that_cannot_be_planned():
    for targets in ({}, {"etf": 0}):
        with pytest.raises(ValueError, match="^Set allocation targets first.$"):
            plan({"etf": 100}, targets, 5)
    with pytest.raises(ValueError, match="^Your portfolio's value has to be above zero.$"):
        plan({"cash": -100}, {"etf": 100}, 5)


# ── the commands ──────────────────────────────────────────────────────────────


@pytest.fixture
def portfolio(fake, market, monkeypatch):
    """A TFSA with 4,000 in an ETF and 1,000 in cash, and targets of 60% ETFs and 20% bonds."""
    with closing(Store()) as store:
        account = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA, track_cash=True))
        add_txn(store, account, TxnType.DEPOSIT, "2025-01-06", amount=5000)
        add_txn(store, account, TxnType.BUY, "2025-01-06", "XEQT.TO", 100, 40)
        store.set_targets({"etf": 60, "fixed_income": 20})
        market.store = store
        market.quotes(["XEQT.TO"])  # the price `desktop invest` reads later, without a request
    monkeypatch.setattr("marketpulse.market.CurlTransport", lambda *a, **k: fake)
    fake.calls.clear()
    return fake


def run(*args):
    return CliRunner().invoke(main, list(args))


def desktop_invest(*args):
    result = run("desktop", "invest", *args)
    assert result.exit_code == 0, result.output
    return json.loads(result.stdout)


def test_desktop_invest(portfolio):
    payload = desktop_invest("--", "1000")
    assert not portfolio.calls
    rows = {row.pop("bucket"): row for row in payload.pop("rows")}
    assert payload == {
        "version": 1,
        "demo": False,
        "base_currency": "CAD",
        "amount": 1000.0,
        "from_cash": False,
        "value": 5000.0,
        "value_after": 6000.0,
        "targets_total": 80.0,
        "unassigned": 0.0,
        "off_target_pct": 30.0,
        "off_target_after_pct": 13.3333,
        "stale": False,
        "complete": True,
    }
    assert rows["fixed_income"] == {
        "label": "Fixed Income",
        "value": 0.0,
        "weight": 0.0,
        "target": 20.0,
        "invest": 1000.0,
        "value_after": 1000.0,
        "weight_after": 16.6667,
        "drift_after": -3.3333,
    }
    assert set(rows) == {"etf", "fixed_income", "cash"}


def test_desktop_invest_from_cash(portfolio):
    payload = desktop_invest("--from-cash", "--", "1000")
    assert payload["from_cash"] is True and payload["value"] == payload["value_after"] == 5000.0
    assert {row["bucket"]: row["invest"] for row in payload["rows"]} == {
        "fixed_income": 1000.0,
        "etf": 0.0,
        "cash": 0.0,
    }
    result = run("desktop", "invest", "--from-cash", "--", "1000.01")
    assert (result.exit_code, result.stdout) == (1, "")
    assert "You have 1,000.00 CAD in cash. Enter an amount up to that." in result.stderr


def test_all_of_the_cash_can_be_invested():
    with closing(Store()) as store:
        account = store.add_account(Account(name="Birch Savings", type=AccountType.CASH, track_cash=True))
        for amount in (0.7, 0.1):  # 0.7999999999999999 to a computer
            add_txn(store, account, TxnType.DEPOSIT, "2025-01-06", amount=amount)
        store.set_targets({"etf": 100})
    assert desktop_invest("--from-cash", "--", "0.80")["rows"][0]["invest"] == 0.8


def test_privacy_mode_never_says_how_much_cash_there_is(portfolio):
    config_path().write_text("privacy = true\n")
    for command in (
        ["desktop", "invest", "--from-cash", "--", "1000.01"],
        ["allocation", "--invest", "1000.01", "--from-cash"],
    ):
        result = run(*command)
        assert (result.exit_code, result.stdout) == (1, "") and "1,000.00" not in result.stderr
        assert "You have •••• CAD in cash. Enter an amount up to that." in result.stderr


@pytest.mark.parametrize("amount", ["0", "-5", "nan", "inf", "1e307", "1,000", "a lot", ""])
def test_desktop_invest_refuses_what_is_not_an_amount(portfolio, amount):
    result = run("desktop", "invest", "--", amount)
    assert (result.exit_code, result.stdout) == (1, "") and "Enter an amount above zero." in result.stderr


def test_desktop_invest_without_targets():
    result = run("desktop", "invest", "--", "5")
    assert (result.exit_code, result.stdout) == (1, "") and "Set allocation targets first." in result.stderr


def test_a_holding_without_a_price_is_left_out_of_the_weights(portfolio):
    with closing(Store()) as store:
        add_txn(store, store.accounts()[0], TxnType.BUY, "2025-01-07", "GHOST", 1, 10)
    payload = desktop_invest("--", "1000")
    assert payload["complete"] is False and payload["value"] == 4990.0


def test_allocation_invest_prints_a_table(portfolio):
    result = run("allocation", "--invest", "2500")
    assert result.exit_code == 0, result.output
    assert "Investing" in result.output and "of new money" in result.output
    bonds = next(line for line in result.output.splitlines() if "Fixed Income" in line)
    assert "1,500.00" in bonds and "20.00%" in bonds
    assert "has no target: your targets add up to 80%." in result.output
    assert "Rebalanc" not in result.output
    private = run("--privacy", "allocation", "--invest", "2500").output
    assert "1,500" not in private and "2,500" not in private and "500.00" not in private


def test_allocation_invest_as_json_is_the_desktop_plan(portfolio):
    result = run("allocation", "--invest", "700", "--from-cash", "--json")
    payload = json.loads(result.stdout)
    desktop = desktop_invest("--from-cash", "--", "700")
    assert payload["invest"] == {k: v for k, v in desktop.items() if k not in ("version", "demo")}
    assert payload["rows"] and payload["rebalance"]
    assert "invest" not in json.loads(run("allocation", "--json").stdout)


@pytest.mark.parametrize(
    "options",
    [
        ["--by", "account"],
        ["--by", "currency"],
        ["--target", "etf=50"],
        ["--remove-target", "etf"],
        ["--clear-targets"],
        ["--target", "etf=50", "--dry-run"],
        ["--show-targets"],
        ["--quiet"],
        ["--jsonl"],
        ["--csv"],
        ["--count"],
        ["--drift-only"],
        ["--search", "etf"],
        ["--exclude", "etf"],
        ["--min-value", "5"],
        ["--min-weight", "5"],
        ["--limit", "1"],
        ["--offset", "1"],
        ["--sort", "value"],
        ["--reverse"],
        ["--threshold", "5"],
    ],
    ids=" ".join,
)
def test_what_invest_does_not_combine_with(portfolio, options):
    result = run("allocation", "--invest", "100", *options)
    assert result.exit_code == 2, result.output
    assert "Usage:" in result.stderr
    with closing(Store()) as store:
        assert store.targets() == {"etf": 60, "fixed_income": 20}


def test_from_cash_needs_invest(portfolio):
    result = run("allocation", "--from-cash")
    assert result.exit_code == 2 and "--from-cash needs --invest AMOUNT." in result.stderr


def test_allocation_invest_refuses_a_bad_amount(portfolio):
    result = run("allocation", "--invest", "-5")
    assert (result.exit_code, result.stdout) == (1, "") and "Enter an amount above zero." in result.stderr


def test_the_demo_plan(monkeypatch):
    monkeypatch.setattr(Tracker, "open", lambda *a, **k: pytest.fail("the demo opened the ledger"))
    payload = desktop_invest("--demo", "--", "5000")
    assert payload == desktop_invest("--demo", "--", "5000") and payload["demo"] is True
    assert payload["complete"] is True and payload["unassigned"] == 0
    assert payload["off_target_after_pct"] < payload["off_target_pct"]
    assert desktop_invest("--demo", "--from-cash", "--", "5000")["value_after"] == payload["value"]
