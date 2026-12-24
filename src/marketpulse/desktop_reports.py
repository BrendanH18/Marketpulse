"""What the Mac app loads only when it's asked for: the Performance workspace and the plan for new money.

Both read the ledger, the saved history and the prices already on this computer. They make no request
and record nothing. Each payload has its own `version`, and `demo` for the fictional portfolio."""

from __future__ import annotations

from dataclasses import asdict
from datetime import date
from itertools import pairwise
from typing import Literal

from .analytics import (
    CURRENCY_CHANGED,
    FLOWS_DIFFER,
    LARGE_FLOW,
    SPLIT,
    agreed_since,
    annualize,
    cost_by_day,
    drawdown,
    flows_by_day,
    invest_plan,
    performance,
    period_returns,
    statement,
    twr_index,
    volatility,
)
from .db import Snapshot
from .desktop_portfolio import money, percent, rounded, untracked_deposits, with_todays
from .fmt import MASK
from .models import FxRates, TxnType
from .services import LedgerRead, Tracker
from .valuation import PortfolioView

RETURN_DAYS = 30  # a return over less time than this says little
VOLATILITY_RETURNS = 60
VOLATILITY_COVERAGE = 0.9  # it's worked out as if there were a value for every day

STARTS_LATER = {
    FLOWS_DIFFER: "Until then, the saved history doesn't match the ledger's contributions.",
    CURRENCY_CHANGED: "Earlier values are in another base currency.",
    LARGE_FLOW: "More money was added or taken out that day than the portfolio was worth.",
    SPLIT: "Values from before a split can't be compared with later ones.",
}


class Notes:
    """Coded messages, as in `warning_items`: the app words each from its code, or shows `text`."""

    def __init__(self) -> None:
        self.rows: list[dict] = []

    def add(self, code: str, text: str, **args: str | float) -> None:
        self.rows.append({"code": code, "args": args, "text": text})


def performance_report(tracker: Tracker, *, demo: bool = False) -> dict:
    """The portfolio's returns and the history behind them, for `marketpulse desktop performance`.

    The time-weighted figures cover only the latest part of the history that agrees with the ledger
    (`analytics.agreed_since`), and say since when. A figure that can't be worked out is None, and a
    note says why."""
    tracker = tracker.offline()
    ledger = tracker.read_ledger()
    view = tracker.valuation(record=False, ledger=ledger)
    today = date.today()
    everything = with_todays(tracker.store.snapshots(), tracker, ledger, view, today)
    saved = [s for s in everything if s.currency == view.base]
    notes = Notes()

    unrated = {c for c in tracker.currencies(ledger, view.quotes.values()) if view.fx.rate(c) is None}
    untracked = untracked_deposits(ledger)
    flows = None if untracked else flows_by_day(ledger.flows, view.fx.convert)
    for currency in sorted(unrated):
        text = f"No {currency} exchange rate is available, so returns can't be worked out."
        notes.add("flows_without_rate", text, currency=currency)
    if untracked:
        names = [a.name for i, a in ledger.accounts.items() if i in untracked and not a.archived]
        where = ", ".join(names) or "an archived account"
        notes.add(
            "untracked_deposits",
            f"Deposits in {where} count as money in, but the cash there isn't tracked. "
            "Turn on cash tracking for it, or remove the deposits.",
            accounts=", ".join(names),
            archived=len(untracked) - len(names),
        )
    count, hidden = unpriced(ledger, view, unrated)
    if count or hidden:
        where = "" if not hidden else " (counting archived accounts)" if count else " in archived accounts"
        text = f"Holdings without a price{where}: {count + hidden}. Returns can't be worked out."
        notes.add("holdings_excluded", text, count=count, archived=hidden)
    for name in view.archived_with_value:
        text = f"Daily history is paused because archived account {name} still holds investments or cash."
        notes.add("snapshots_paused", text, account=name)

    index = [] if unrated else time_weighted_index(everything, ledger, view.fx, notes, today)
    levels = dict(index)
    contributed = running_total(flows, saved)
    return {
        "version": 1,
        "demo": demo,
        "base_currency": view.base,
        "as_of": today.isoformat(),
        "stale": view.stale,
        "money_weighted": money_weighted(view, flows, today, notes),
        "time_weighted": time_weighted(index) if index else None,
        "statement": statement_row(ledger, view, notes) if flows is not None and not view.excluded else None,
        "points": [
            {
                "date": s.date,
                "value": money(s.net_worth),
                "contributions": money(contributions),
                "index": rounded(levels.get(s.date), 6),
            }
            for s, contributions in zip(saved, contributed, strict=True)
        ],
        "years": period_rows(index, "year"),
        "months": period_rows(index, "month"),
        "coverage": coverage(saved, len(everything) - len(saved)),
        "notes": notes.rows,
    }


def unpriced(ledger: LedgerRead, view: PortfolioView, unrated: set[str]) -> tuple[int, int]:
    """How many holdings have no price, in active accounts and in archived ones. Without the ones only an
    exchange rate is missing for: `flows_without_rate` says so."""
    count = sum(p.price is None and p.quote is None for p in view.positions)
    missing = {
        (ledger.accounts[h.account_id].name, h.symbol)
        for h in ledger.state.open_holdings()
        if h.symbol not in view.quotes and h.currency not in unrated
    }
    hidden = [args for code, args in view.excluded_items if code == "archived_holding"]
    return count, sum((args["account"], args["symbol"]) in missing for args in hidden)


def running_total(flows: list[tuple[str, float]] | None, saved: list[Snapshot]) -> list[float | None]:
    """What had been put in, less what was taken out, by the day of each value: the ledger's flows at
    today's rates. The contributions saved then have each day's rate, and miss entries made later."""
    if flows is None:
        return [None] * len(saved)
    totals: list[float | None] = []
    total, counted = 0.0, 0
    for s in saved:
        while counted < len(flows) and flows[counted][0] <= s.date:
            total += flows[counted][1]
            counted += 1
        totals.append(total)
    return totals


def money_weighted(
    view: PortfolioView, flows: list[tuple[str, float]] | None, today: date, notes: Notes
) -> dict | None:
    """The return on the money in the portfolio while it was there (`marketpulse perf`'s XIRR)."""
    if not flows:
        return None
    result = performance(view, flows, [], today)
    if result.days < RETURN_DAYS:
        text = f"The money-weighted return appears {RETURN_DAYS} days after your first entry."
        notes.add("money_weighted_needs_days", text, days=result.days, needed=RETURN_DAYS)
    known = not view.excluded
    annual = result.xirr_pct if known else None
    return {
        "since": result.since,
        "days": result.days,
        # Over less than a year, a rate per year describes a year that hasn't happened.
        "annual_pct": percent(annual) if result.days >= 365 else None,
        "period_pct": None if annual is None else percent(((1 + annual / 100) ** (result.days / 365) - 1) * 100),
        "value": money(view.value_for_returns) if known else None,
        "net_contributions": money(result.net_contributions),
        "gain": money(result.total_gain) if known else None,
    }


def time_weighted_index(
    everything: list[Snapshot], ledger: LedgerRead, fx: FxRates, notes: Notes, today: date
) -> list[tuple[str, float]]:
    """Growth of 1 over the part of the saved history that agrees with the ledger; empty when that's
    too short to tell anything. `fx` has a rate for every currency in the ledger."""
    costs = cost_by_day(ledger.transactions, ledger.accounts, [s.date for s in everything])
    nothing_held = {issue.txn_id for issue in ledger.state.issues}
    splits = [(t.date, t.ratio) for t in ledger.transactions if t.type is TxnType.SPLIT and t.id not in nothing_held]
    untracked = untracked_deposits(ledger)
    unverified = [t.date for t in ledger.transactions if t.account_id in untracked or t.target_account_id in untracked]
    start, reason = agreed_since(everything, ledger.flows, costs, splits, unverified, fx)
    run = everything[start:]
    if len(everything) < 2:
        text = "Returns appear once your portfolio's value has been saved on two days."
        notes.add("time_weighted_needs_snapshots", text, snapshots=len(everything), needed=2)
        return []
    if start:
        since = run[0].date if run else today.isoformat()
        text = f"The time-weighted return starts on {since}. {STARTS_LATER[reason]}"
        notes.add("time_weighted_starts_later", text, date=since, reason=reason)
    days = (date.fromisoformat(run[-1].date) - date.fromisoformat(run[0].date)).days if run else 0
    if days < RETURN_DAYS:
        text = f"The time-weighted return needs {RETURN_DAYS} days of history."
        notes.add("time_weighted_needs_days", text, days=days, needed=RETURN_DAYS)
        return []
    # twr_index carries the previous level forward across a total loss. Don't show that as a flat
    # return, or use it for drawdown and period returns. A withdrawal can also take the balance to zero.
    for old, new in pairwise(run):
        if old.net_worth > 0 and new.net_worth <= new.contributions - old.contributions:
            text = f"By {new.date}, the portfolio had lost its full value or more, excluding deposits and withdrawals."
            notes.add("time_weighted_total_loss", text, date=new.date)
            return []
    return twr_index([(s.date, s.net_worth, s.contributions) for s in run])


def time_weighted(index: list[tuple[str, float]]) -> dict:
    """The return of the investments themselves, whatever was added or taken out and when."""
    (since, _), (through, last) = index[0], index[-1]
    days = (date.fromisoformat(through) - date.fromisoformat(since)).days
    total = (last - 1) * 100
    steady = len(index) > VOLATILITY_RETURNS and len(index) >= VOLATILITY_COVERAGE * (days + 1)
    fall = drawdown(index)
    return {
        "since": since,
        "through": through,
        "days": days,
        "total_pct": percent(total),
        "annual_pct": percent(annualize(total, days)),
        "volatility_pct": percent(volatility([level for _, level in index])) if steady else None,
        "drawdown": {
            "max_pct": percent(fall.max_pct),
            "peak_date": fall.peak_date,
            "trough_date": fall.trough_date,
            "recovered_date": fall.recovered_date,
            "current_pct": percent(fall.current_pct),
        },
    }


def period_rows(index: list[tuple[str, float]], unit: Literal["month", "year"]) -> list[dict]:
    return [{**asdict(r), "return_pct": percent(r.return_pct)} for r in period_returns(index, unit)] if index else []


def statement_row(ledger: LedgerRead, view: PortfolioView, notes: Notes) -> dict | None:
    value = view.value_for_returns
    parts = statement(ledger.state, ledger.transactions, ledger.accounts, ledger.flows, value, view.fx)
    if parts and (parts.fees > 0 or parts.contributed < 0):
        text = "The breakdown is hidden because rounding would show a positive fee or a negative deposit."
        notes.add("statement_rounding", text)
        return None
    return asdict(parts) if parts else None


def coverage(saved: list[Snapshot], other_currency: int) -> dict:
    """How much of the time the saved values cover, and the longest stretch without one."""
    missing = [
        ((date.fromisoformat(new.date) - date.fromisoformat(old.date)).days - 1, old.date, new.date)
        for old, new in pairwise(saved)
    ]
    longest = max(missing, key=lambda gap: gap[0], default=(0, "", ""))
    return {
        "snapshots": len(saved),
        "other_currency": other_currency,
        "missing_days": sum(days for days, _, _ in missing),
        "longest_gap": {"from": longest[1], "to": longest[2], "days": longest[0]} if longest[0] else None,
    }


def invest_report(tracker: Tracker, amount: float, *, from_cash: bool = False, demo: bool = False) -> dict:
    """How to divide `amount` over the asset classes to get nearest the targets without selling, for
    `marketpulse desktop invest`. A suggestion: MarketPulse never trades."""
    view, targets = tracker.offline().valuation(record=False), tracker.store.targets()
    plan = invest_payload(view, targets, amount, from_cash=from_cash, privacy=tracker.config.privacy)
    return {"version": 1, "demo": demo, **plan}


def invest_payload(
    view: PortfolioView, targets: dict[str, float], amount: float, *, from_cash: bool, privacy: bool
) -> dict:
    """The plan for one valuation. In `privacy` mode an error doesn't say how much cash there is."""
    if from_cash and amount > round(view.cash_total, 2):
        held = MASK if privacy else f"{max(view.cash_total, 0.0):,.2f}"
        raise ValueError(f"You have {held} {view.base} in cash. Enter an amount up to that.")
    plan = invest_plan(view.by_class, targets, view.net_worth, amount, from_cash=from_cash)
    return {
        "base_currency": view.base,
        "amount": plan.amount,
        "from_cash": from_cash,
        "value": money(plan.value),
        "value_after": money(plan.value_after),
        "targets_total": percent(sum(targets.values())),
        "unassigned": plan.unassigned,
        "off_target_pct": percent(plan.off_target),
        "off_target_after_pct": percent(plan.off_target_after),
        "stale": view.stale,
        "complete": not view.excluded,
        "rows": [
            {
                "bucket": r.bucket,
                "label": r.label,
                "value": money(r.value),
                "weight": percent(r.weight),
                "target": r.target,
                "invest": r.invest,
                "value_after": money(r.value_after),
                "weight_after": percent(r.weight_after),
                "drift_after": percent(r.drift_after),
            }
            for r in plan.rows
        ],
    }
