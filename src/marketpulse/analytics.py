"""Performance, allocation, income and tax analytics. Pure functions."""

from __future__ import annotations

import math
from bisect import bisect_left, bisect_right
from collections import Counter, defaultdict
from collections.abc import Callable, Iterable, Mapping, Sequence
from dataclasses import dataclass, field, replace
from datetime import date, timedelta
from itertools import accumulate, pairwise
from typing import TYPE_CHECKING, Literal

from .ledger import LedgerState, replay_by_day, replay_by_entry, transaction_currency
from .models import EPSILON, Account, AssetClass, FxRates, Transaction, TxnType, guess_currency
from .tax import DENIED_REGISTERED, Disposition, TaxReport
from .valuation import Breakdown, PortfolioView

if TYPE_CHECKING:
    from .db import Snapshot

# ── Money in / money out ──────────────────────────────────────────────────────


def external_flows(transactions: Sequence[Transaction], accounts: dict[int, Account]) -> list[tuple[str, float, str]]:
    """Money you put into (+) or took out of (-) your investments: (date, amount, currency).

    Accounts with recorded deposits/withdrawals (or cash tracking) use those.
    Otherwise the account is treated as fully invested: buys are money in,
    sell proceeds and cash distributions are money out.
    ACB increases only change book value.
    """
    cash_based = {t.account_id for t in transactions if t.type in (TxnType.DEPOSIT, TxnType.WITHDRAWAL)}
    cash_based |= {a.saved_id for a in accounts.values() if a.track_cash}
    flows = []
    for t in sorted(transactions, key=lambda t: (t.date, t.id or 0)):
        acct = accounts.get(t.account_id)
        ccy = t.currency or (
            guess_currency(t.symbol, acct.currency if acct else "CAD")
            if t.symbol
            else (acct.currency if acct else "CAD")
        )
        if t.account_id in cash_based:
            if t.type is TxnType.DEPOSIT:
                flows.append((t.date, t.amount, ccy))
            elif t.type is TxnType.WITHDRAWAL:
                flows.append((t.date, -t.amount, ccy))
        elif t.type is TxnType.BUY:
            flows.append((t.date, t.quantity * t.price + t.fees, ccy))
        elif t.type is TxnType.SELL:
            flows.append((t.date, -(t.quantity * t.price - t.fees), ccy))
        elif t.type in (TxnType.DIVIDEND, TxnType.INTEREST, TxnType.ROC):
            flows.append((t.date, -t.amount, ccy))
    return flows


def flows_by_day(
    flows: Sequence[tuple[str, float, str]], convert: Callable[[float, str], float | None]
) -> list[tuple[str, float]] | None:
    """`external_flows` added up for each day that has any, oldest first. None when one can't be
    converted: leaving it out would make the money it brought in look like a gain."""
    days: dict[str, float] = {}
    for day, amount, currency in flows:
        converted = convert(amount, currency)
        if converted is None:
            return None
        days[day] = days.get(day, 0.0) + converted
    return sorted(days.items())


# ── Returns ───────────────────────────────────────────────────────────────────


def xirr(cashflows: Sequence[tuple[str, float]]) -> float | None:
    """Annualized money-weighted return (%). Investor convention: money you
    put in is negative, money you get back (incl. terminal value) positive."""
    flows = sorted((d, a) for d, a in cashflows if abs(a) > EPSILON)
    if not any(a < 0 for _, a in flows) or not any(a > 0 for _, a in flows):
        return None
    d0 = date.fromisoformat(flows[0][0])
    times = [(date.fromisoformat(d) - d0).days / 365.0 for d, _ in flows]
    if times[-1] <= 0:
        return None

    def npv(rate: float) -> float:
        return sum(a / (1.0 + rate) ** t for (_, a), t in zip(flows, times, strict=True))

    lo, hi = -0.9999, 100.0
    f_lo, f_hi = npv(lo), npv(hi)
    if f_lo * f_hi > 0:
        return None
    mid = 0.0
    for _ in range(300):
        mid = (lo + hi) / 2
        f_mid = npv(mid)
        if abs(f_mid) < 1e-9 or hi - lo < 1e-12:
            break
        if f_lo * f_mid < 0:
            hi = mid
        else:
            lo, f_lo = mid, f_mid
    return mid * 100


def twr_index(points: Sequence[tuple[str, float, float]]) -> list[tuple[str, float]]:
    """Growth-of-1 index from (date, value, cumulative_contributions) points.

    Each period's return strips out that period's net contribution, assumed
    to arrive at the end of the period (daily snapshots make this precise).
    """
    if not points:
        return []
    index = [(points[0][0], 1.0)]
    level = 1.0
    for (_, v0, c0), (d1, v1, c1) in pairwise(points):
        if v0 > EPSILON:
            r = (v1 - (c1 - c0)) / v0 - 1.0
            if math.isfinite(r) and r > -1.0:
                level *= 1.0 + r
        index.append((d1, level))
    return index


def annualize(total_pct: float, days: int) -> float | None:
    if days < 365:
        return None
    return ((1 + total_pct / 100) ** (365.0 / days) - 1) * 100


def max_drawdown(values: Sequence[float]) -> float:
    """Worst peak-to-trough decline, as a negative percent."""
    peak = -math.inf
    worst = 0.0
    for v in values:
        peak = max(peak, v)
        if peak > 0:
            worst = min(worst, (v - peak) / peak * 100)
    return worst


def volatility(values: Sequence[float], periods_per_year: float = 365.0) -> float | None:
    rets = [b / a - 1 for a, b in pairwise(values) if a > 0]
    if len(rets) < 10:
        return None
    mean = sum(rets) / len(rets)
    var = sum((r - mean) ** 2 for r in rets) / (len(rets) - 1)
    return math.sqrt(var) * math.sqrt(periods_per_year) * 100


def period_return(values: Sequence[float]) -> float | None:
    vals = [v for v in values if v is not None]
    if len(vals) < 2 or not vals[0]:
        return None
    return (vals[-1] / vals[0] - 1) * 100


@dataclass
class Performance:
    since: str = ""
    days: int = 0
    net_contributions: float = 0.0
    total_gain: float = 0.0  # net worth - net contributions
    xirr_pct: float | None = None
    twr_pct: float | None = None
    twr_annual_pct: float | None = None
    max_drawdown_pct: float | None = None
    volatility_pct: float | None = None
    index: list[tuple[str, float]] = field(default_factory=list)


def performance(
    view: PortfolioView,
    flows_base: Sequence[tuple[str, float]],
    snapshots: Sequence[tuple[str, float, float]],
    today: date | None = None,
) -> Performance:
    today = today or date.today()
    perf = Performance()
    if flows_base:
        perf.since = min(d for d, _ in flows_base)
        perf.days = (today - date.fromisoformat(perf.since)).days
    perf.net_contributions = sum(a for _, a in flows_base)
    # Flows include contributions to archived accounts, so value must include what they still hold.
    perf.total_gain = view.value_for_returns - perf.net_contributions
    investor = [(d, -a) for d, a in flows_base] + [(today.isoformat(), view.value_for_returns)]
    if perf.days >= 30:
        perf.xirr_pct = xirr(investor)
    idx = twr_index(snapshots)
    if len(idx) >= 2:
        perf.index = idx
        perf.twr_pct = (idx[-1][1] - 1) * 100
        span = (date.fromisoformat(idx[-1][0]) - date.fromisoformat(idx[0][0])).days
        perf.twr_annual_pct = annualize(perf.twr_pct, span)
        levels = [v for _, v in idx]
        perf.max_drawdown_pct = max_drawdown(levels)
        perf.volatility_pct = volatility(levels)
    return perf


# ── The saved history that returns hold for ───────────────────────────────────
#
# A time-weighted return compares each saved value with the one before it. Most ledgers have days
# where that comparison is wrong: an entry dated before the day it was made never reaches the saved
# contributions, a rebuilt history values the units from before a split at prices from after it, and
# so on. A saved value can't be checked against old prices, but it was saved with the contributions
# until then and the cost of what was held, and the ledger says what both were on that day. So these
# functions find where the history starts to agree with the ledger and stays in agreement.

FLOWS_DIFFER = "flows_differ"  # the contributions or costs saved aren't the ledger's
CURRENCY_CHANGED = "currency_changed"  # saved in another base currency
LARGE_FLOW = "large_flow"  # more money came in or went out than there was
SPLIT = "split"  # valued before a split at prices from after it, or the reverse

HALF_CENT = 0.005
# Values are saved without the exchange rates behind them. Only a mismatch no plausible rate explains
# counts: how far a rate may have been from today's, and how far it may move from one day to the next.
RATE_BAND = 0.25
RATE_MOVE = 0.015
NEGLIGIBLE = 0.0005  # the part of the value a change in cost can be and not matter
UNEXPLAINED = 0.01  # the part of the value an unexplained change in cost must reach to matter
SPLIT_MOVE = 0.03  # the part of the value a split entered late must move to be noticed
SPLIT_DAYS = 7  # how far the date it was recorded for may be from the day its price changed


def cost_by_currency(state: LedgerState, accounts: dict[int, Account]) -> dict[str, float]:
    """The cost of what's held, and tracked cash: what a snapshot saves as `book`, before conversion."""
    cost: dict[str, float] = defaultdict(float)
    for h in state.holdings.values():  # `open_holdings` also sorts them, and `cost_by_day` asks for each day
        if h.quantity > EPSILON:
            cost[h.currency] += h.book
    for (account_id, currency), amount in state.cash_balances().items():
        account = accounts.get(account_id)
        if account and account.track_cash:
            cost[currency] += amount
    return cost


def cost_by_day(
    transactions: Sequence[Transaction], accounts: dict[int, Account], days: Sequence[str]
) -> list[dict[str, float]]:
    """`cost_by_currency` at the end of each of `days` (oldest first), as the ledger has it now."""
    if not days:
        return []
    wanted, entered = set(days), sorted(t.date for t in transactions)
    costs: list[dict[str, float]] = []
    cost: dict[str, float] = {}
    counted = -1
    for day, state in replay_by_day(list(transactions), accounts, days[0], days[-1]):
        if day in wanted:
            entries = bisect_right(entered, day)
            if entries != counted:  # most days have no entry
                cost, counted = cost_by_currency(state, accounts), entries
            costs.append(cost)
    return costs


def _at_todays_rates(amounts: Mapping[str, float], fx: FxRates) -> tuple[float, float]:
    """`amounts` at today's rates, and the part of that (ignoring signs) that is in a foreign currency."""
    converted = {c: amount * (fx.rate(c) or 0.0) for c, amount in amounts.items()}
    return sum(converted.values()), sum(abs(v) for c, v in converted.items() if c and c != fx.base)


def _less(after: Mapping[str, float], before: Mapping[str, float]) -> dict[str, float]:
    return {c: after.get(c, 0.0) - before.get(c, 0.0) for c in {*before, *after}}


def _entered(
    old: Snapshot, new: Snapshot, before: Mapping[str, float], after: Mapping[str, float], fx: FxRates
) -> tuple[float, float]:
    """What the ledger's entries between two saved values did to the cost, from `before` to `after`, at today's
    rates, and how far from it exchange rates may have taken the cost that was saved."""
    traded, foreign = _at_todays_rates(_less(after, before), fx)
    days = (date.fromisoformat(new.date) - date.fromisoformat(old.date)).days
    moved = min(RATE_MOVE * math.sqrt(days), RATE_BAND) * _at_todays_rates(after, fx)[1]
    return traded, moved + RATE_BAND * foreign


def late_flows(
    transactions: Sequence[Transaction], accounts: dict[int, Account], saved: Sequence[Snapshot], fx: FxRates
) -> list[tuple[str, float]] | None:
    """The money that reached the saved values on another day than the ledger has it: the day and the amount,
    oldest first. None when a currency has no rate. `saved` is in `fx.base`.

    An entry made after its date is there twice: less its money on its date, whose value was saved without it,
    then its money on the day it was made. Between two saved values these come to nothing when the entry is
    dated and made between them; else the later value has money in it that the ledger counts at another time.

    Nothing says when an entry was made, but the saved costs tell. Entries are numbered as they're made, so where
    a cost moved by more than the entries of those days explain, it's by the last ones with an earlier date. When
    they don't come to it, as once one was corrected or deleted, the change counts as money itself."""
    days = [s.date for s in saved]
    costs = cost_by_day(transactions, accounts, days)
    if any(fx.rate(currency) is None for currency in set().union(*costs)):
        return None
    left, slack = _unexplained(saved, costs, fx)
    if all(abs(cost) <= most for cost, most in zip(left[1:], slack[1:], strict=True)):
        return []
    late: dict[str, float] = defaultdict(float)
    made = _cost_of_each(transactions, accounts)
    for i in range(len(saved) - 1, 0, -1):  # from the last ones made
        if abs(left[i]) <= slack[i]:
            continue
        made = [entry for entry in made if entry[0].date <= days[i - 1]]
        first = len(made) - _made_by(i, made, days, left, slack, fx)
        if first == len(made):
            late[days[i]] += left[i]
        for t, cost in made[first:]:
            on, money = bisect_left(days, t.date), _money_in(t, accounts, fx)
            left[on] += _at_todays_rates(cost, fx)[0]
            late[days[i]] += money
            if on:  # no change starts before the first value
                late[days[on]] -= money
        del made[first:]
    return [(day, amount) for day, amount in sorted(late.items()) if abs(amount) > HALF_CENT]


def _unexplained(
    saved: Sequence[Snapshot], costs: Sequence[dict[str, float]], fx: FxRates
) -> tuple[list[float], list[float]]:
    """How far each saved cost moved from the one before beyond what the ledger's entries of those days explain,
    and how much of that may be exchange rates, or too little to matter. The first is compared with the ledger's."""
    left, slack = [0.0] * len(saved), [0.0] * len(saved)
    before: Mapping[str, float] = {}
    foreign = 0.0
    for i, (new, after) in enumerate(zip(saved, costs, strict=True)):
        entered = after is not before
        if entered:
            held, foreign = _at_todays_rates(after, fx)
        change = new.book - saved[i - 1].book if i else 0.0
        little = HALF_CENT + NEGLIGIBLE * new.net_worth
        if not i:
            left[i], slack[i] = new.book - held, little + RATE_BAND * foreign
        elif entered or abs(change) > little + RATE_MOVE * foreign:  # not so on nearly every day
            traded, moved = _entered(saved[i - 1], new, before, after, fx)
            left[i], slack[i] = change - traded, little + moved
        before = after
    return left, slack


def _cost_of_each(
    transactions: Sequence[Transaction], accounts: dict[int, Account]
) -> list[tuple[Transaction, dict[str, float]]]:
    """Every entry with what it did to the cost (`cost_by_currency`), in the order they were made."""
    each: list[tuple[Transaction, dict[str, float]]] = []
    before: dict[str, float] = {}
    for t, state in replay_by_entry(transactions, accounts):
        after = cost_by_currency(state, accounts)
        each.append((t, _less(after, before)))
        before = after
    return sorted(each, key=lambda entry: entry[0].id or 0)


def _made_by(
    i: int,
    made: Sequence[tuple[Transaction, dict[str, float]]],
    days: Sequence[str],
    left: Sequence[float],
    slack: Sequence[float],
    fx: FxRates,
) -> int:
    """How many of the last entries in `made` come to what's `left` to explain of value `i`, or 0."""
    count, best = 0, math.inf
    together: dict[str, float] = defaultdict(float)
    for n, (t, cost) in enumerate(reversed(made), start=1):
        on = bisect_left(days, t.date)
        # One that was there on its date was made by then, and so were all before it.
        if abs(left[on]) <= slack[on] and (count or abs(_at_todays_rates(cost, fx)[0]) > slack[on]):
            break
        for currency, amount in cost.items():
            together[currency] += amount
        total, foreign = _at_todays_rates(together, fx)
        if (gap := abs(left[i] - total)) <= slack[i] + RATE_BAND * foreign and gap < best:
            count, best = n, gap
    return count


def _money_in(t: Transaction, accounts: dict[int, Account], fx: FxRates) -> float:
    """What came into the value as money put in, or left it as money taken out, once `t` was recorded, at today's
    rates. A payment from an account whose cash isn't tracked left the value on its own date, recorded or not."""
    if t.type in (TxnType.DIVIDEND, TxnType.INTEREST, TxnType.ROC):
        return 0.0
    return sum(amount * (fx.rate(currency) or 0.0) for _, amount, currency in external_flows([t], accounts))


def agreed_since(
    saved: Sequence[Snapshot],
    flows: Sequence[tuple[str, float, str]],
    costs: Sequence[dict[str, float]],
    splits: Sequence[tuple[str, float]],
    unverified: Sequence[str],
    fx: FxRates,
) -> tuple[int, str]:
    """The index in `saved` from which every value up to the last agrees with the ledger, and the
    reason it doesn't start earlier ("" when it starts at the first). `len(saved)` when none does.

    `flows` are the ledger's (`external_flows`), `costs` its costs on each of `saved`'s days
    (`cost_by_day`), `splits` the date and ratio of each split of something held, and `unverified` the
    days, in order, of entries whose flows can't be checked. `fx` has a rate for every currency."""

    starts = {0: ""}  # the values a new history has to start from, and why
    late: dict[int, float] = {}  # money that reached a value and not its contributions, by its index
    waiting = False  # for the saved cost to be the ledger's again, once a flow was missing or extra
    quiet: list[float] = []  # what the ledger's entries since each value did to its cost without moving money
    flow_days = [day for day, _, _ in flows]
    for i, new in enumerate(saved):
        if new.currency != fx.base:
            starts[i + 1], waiting = CURRENCY_CHANGED, False
            continue
        # The first value saved in a currency counts every flow until then; each later one, those since.
        old = saved[i - 1] if i and saved[i - 1].currency == fx.base else None
        moved: dict[str, float] = defaultdict(float)
        for _, amount, currency in flows[
            bisect_right(flow_days, old.date) if old else 0 : bisect_right(flow_days, new.date)
        ]:
            moved[currency] += amount
        expected, foreign = _at_todays_rates(moved, fx)
        change = new.contributions - (old.contributions if old else 0.0)
        if abs(change - expected) > HALF_CENT + RATE_BAND * foreign:
            waiting = True
        if old:
            if abs(change) > old.net_worth:
                starts[i] = LARGE_FLOW
            if bisect_right(unverified, old.date) < bisect_right(unverified, new.date):
                starts[i] = FLOWS_DIFFER
            # An entry made or removed since the last value, but dated before it, changes the saved cost though
            # the ledger has nothing on these days to explain it.
            traded, slack = _entered(old, new, costs[i - 1], costs[i], fx)
            cost = new.book - old.book - traded
            if abs(cost) > max(HALF_CENT + slack, UNEXPLAINED * old.net_worth):
                # That's no trouble when no money moved, as in a sale or a dividend: the ledger has one of that
                # size, or several in a row, further back. Until it's entered, the saved cost lacks it.
                sizes = (expected - traded, *quiet, *accumulate(reversed(quiet)))
                known = any(abs(cost - size) <= HALF_CENT + slack for size in sizes)
                value = new.net_worth - old.net_worth - change
                if not known or (slack and value / cost >= 0.5):  # with slack, the size may be a coincidence
                    starts[i], late[i] = FLOWS_DIFFER, new.book - old.book - change
            quiet.append(traded - expected)
        if waiting:
            starts[i] = FLOWS_DIFFER
            held, foreign = _at_todays_rates(costs[i], fx)
            waiting = abs(new.book - held) > HALF_CENT + RATE_BAND * foreign
    for i in _split_steps(saved, splits, late):
        starts.setdefault(i, SPLIT)
    start = max(starts)
    return (len(saved) if waiting else start), starts[start]


def _split_steps(saved: Sequence[Snapshot], splits: Sequence[tuple[str, float]], late: Mapping[int, float]) -> set[int]:
    """The values that a recorded split makes incomparable with the one before.

    Yahoo divides the closes from before a split by its ratio. History rebuilt from them (`backfill`)
    multiplies them by the units held then, so it's too low until the split. A value saved on the day
    is right only if the split was recorded in time: until it is, the value drops with the price, and
    then jumps back. Each account's split is an entry of its own, so it may come back in several jumps."""
    # Each value's growth since the one before, money in and out aside, `late` included. As logarithms,
    # a fall and the rises that make up for it add up to nothing, whatever the ratio.
    moves = [0.0]
    for i, (old, new) in enumerate(pairwise(saved), start=1):
        kept = new.net_worth - (new.contributions - old.contributions) - late.get(i, 0.0)
        comparable = min(old.net_worth, kept) > EPSILON and old.currency == new.currency
        moves.append(math.log(kept / old.net_worth) if comparable else 0.0)
    dates, steps = [s.date for s in saved], set()
    drops: Counter[tuple[int, int]] = Counter()  # splits by the value that dropped, and which way
    for day, ratio in splits:
        if ratio == 1:
            continue  # neither the unit count nor historical prices change
        on = bisect_right(dates, (date.fromisoformat(day) - timedelta(days=1)).isoformat())
        detail = saved[on - 1].detail if 0 < on < len(saved) else None
        if isinstance(detail, dict) and detail.get("backfilled"):
            steps.add(on)
            continue
        first, last = ((date.fromisoformat(day) + timedelta(days=n)).isoformat() for n in (-SPLIT_DAYS, SPLIT_DAYS))
        near = range(max(bisect_right(dates, first), 1), min(bisect_right(dates, last) + 1, len(saved)))
        down = -1 if ratio > 1 else 1  # which way the value goes until the split is recorded
        dropped = max(near, key=lambda i: down * moves[i], default=0)
        if down * moves[dropped] >= SPLIT_MOVE:
            drops[dropped, down] += 1
    for (dropped, down), entries in drops.items():
        steps.add(dropped)
        missing = down * moves[dropped]
        least = min(missing / 2, SPLIT_MOVE)
        for back in sorted(range(dropped + 1, len(saved)), key=lambda i: down * moves[i])[:entries]:
            if missing < SPLIT_MOVE or -down * moves[back] < least:
                break
            steps.add(back)
            missing += down * moves[back]
    return steps


@dataclass(frozen=True)
class Drawdown:
    """The worst fall from a peak, and how far below its latest peak the index ends."""

    max_pct: float = 0.0
    peak_date: str | None = None
    trough_date: str | None = None
    recovered_date: str | None = None  # None while it hasn't
    current_pct: float = 0.0


def drawdown(index: Sequence[tuple[str, float]]) -> Drawdown:
    peak_date, peak = index[0]
    worst = Drawdown()
    for day, level in index:
        if level >= peak:
            if worst.trough_date and worst.recovered_date is None:
                worst = replace(worst, recovered_date=day)
            peak_date, peak = day, level
        elif (fall := (level / peak - 1) * 100) < worst.max_pct:
            worst = Drawdown(fall, peak_date, day)
    return replace(worst, current_pct=(index[-1][1] / peak - 1) * 100)


@dataclass(frozen=True)
class PeriodReturn:
    period: str  # 2025, or 2025-03
    return_pct: float
    partial: bool  # the history doesn't cover all of it
    approximate: bool  # no value was saved near one of its ends, so the return reaches into its neighbour


BOUNDARY_DAYS = 4  # a long weekend: how far from the end of a period its last value may be


def period_returns(index: Sequence[tuple[str, float]], unit: Literal["month", "year"]) -> list[PeriodReturn]:
    """The return of each calendar month or year with a value, from the last level before it to its own
    last, so that together they multiply to the whole return. One without a value is left out."""

    def apart(earlier: date, later: date) -> int:
        return (later - earlier).days

    levels = [(date.fromisoformat(day), level) for day, level in index]
    ends: dict[date, tuple[date, float]] = {}  # the last level of each period, by its first day
    for day, level in levels:
        ends[day.replace(day=1) if unit == "month" else day.replace(month=1, day=1)] = day, level
    first, last = levels[0][0], levels[-1][0]
    returns = []
    (previous, opening) = levels[0]
    for begins, (day, level) in ends.items():
        before = begins - timedelta(days=1)
        next_period = (begins + timedelta(days=31 if unit == "month" else 366)).replace(day=1)
        final = (next_period if unit == "month" else next_period.replace(month=1)) - timedelta(days=1)
        is_last = day == last
        if day != first:  # the period the history begins on the last value of has no return
            returns.append(
                PeriodReturn(
                    begins.isoformat()[: 7 if unit == "month" else 4],
                    (level / opening - 1) * 100,
                    first > before or (is_last and day < final),
                    (first <= before and apart(previous, before) > BOUNDARY_DAYS)
                    or (not is_last and apart(day, final) > BOUNDARY_DAYS),
                )
            )
        previous, opening = day, level
    return returns


@dataclass(frozen=True)
class Statement:
    """Where a portfolio's value came from, in the base currency at today's rates:
    contributed - withdrawn + held_gain + sold_gain + income + fees + other = value."""

    contributed: float
    withdrawn: float
    held_gain: float
    sold_gain: float
    income: float
    fees: float  # zero or less. Fees of a purchase or a sale are in its gain.
    other: float  # what no entry paid for, such as an increase in cost base
    value: float


def statement(
    state: LedgerState,
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    flows: Sequence[tuple[str, float, str]],
    value: float,
    fx: FxRates,
) -> Statement | None:
    """The `Statement` of a ledger worth `value`, to the cent. None when a currency has no rate."""
    fees = [
        (-t.amount, transaction_currency(t, accounts))
        for t in transactions
        # Elsewhere a fee comes out of money the ledger doesn't follow, so no value is lost to it.
        if t.type is TxnType.FEE and (account := accounts.get(t.account_id)) and account.track_cash
    ]
    parts = [
        [(amount, currency) for _, amount, currency in flows if amount > 0],
        [(-amount, currency) for _, amount, currency in flows if amount < 0],
        [(sale.gain, sale.currency) for sale in state.realized],
        [(paid.amount, paid.currency) for paid in state.income],
        fees,
        [(amount, currency) for currency, amount in cost_by_currency(state, accounts).items()],
    ]
    if any(amount and fx.rate(currency) is None for part in parts for amount, currency in part):
        return None
    contributed, withdrawn, sold, income, paid_fees, cost = (
        sum(fx.convert(amount, currency) or 0.0 for amount, currency in part) for part in parts
    )
    put_in = contributed - withdrawn
    exact = {
        "put_in": put_in,
        "held_gain": value - cost,
        "sold_gain": sold,
        "income": income,
        "fees": paid_fees,
        "other": cost - (put_in + sold + income + paid_fees),
    }
    shown = {name: round(amount, 2) for name, amount in exact.items()}
    worth = round(value, 2)

    def spare(name: str) -> bool:
        """It's on no other page, and rounding changed it."""
        return name in ("sold_gain", "fees") and abs(exact[name] - round(exact[name], 2)) > 1e-6

    # Rounded one by one, they can come to a few cents more or less than the value. Those cents go to a spare figure
    # if there's one, and otherwise to the one whose own rounding is furthest off, so an amount that was exact stays
    # so. Never to the gain on what's held, which is on every other page too.
    cents = round((worth - sum(shown.values())) * 100)
    step = math.copysign(0.01, cents)
    for _ in range(abs(cents)):
        name = max(exact.keys() - {"held_gain", "other"}, key=lambda n: (spare(n), (exact[n] - shown[n]) * step, n))
        shown[name] = round(shown[name] + step, 2)
    taken = round(withdrawn, 2)
    shown |= {"contributed": round(shown.pop("put_in") + taken, 2), "withdrawn": taken}
    return Statement(**{name: amount + 0.0 for name, amount in shown.items()}, value=worth + 0.0)


# ── Allocation ────────────────────────────────────────────────────────────────


@dataclass
class RebalanceRow:
    bucket: str
    label: str
    value: float
    weight: float
    target: float
    delta: float  # + buy / - sell, base currency

    @property
    def drift(self) -> float:
        return self.weight - self.target


def rebalance(breakdown: Sequence[Breakdown], targets: dict[str, float], total: float) -> list[RebalanceRow]:
    rows = {b.key: b for b in breakdown}
    keys = list(dict.fromkeys([*targets, *rows]))
    out = []
    for key in keys:
        b = rows.get(key)
        value = b.value if b else 0.0
        target = targets.get(key, 0.0)
        out.append(
            RebalanceRow(
                bucket=key,
                label=b.label if b else key.replace("_", " ").title(),
                value=value,
                weight=value / total * 100 if total else 0.0,
                target=target,
                delta=target / 100 * total - value,
            )
        )
    return sorted(out, key=lambda r: abs(r.delta), reverse=True)


@dataclass(frozen=True)
class InvestRow:
    """What one asset class gets of new money, and where that leaves it."""

    bucket: str
    label: str
    value: float
    weight: float
    target: float
    invest: float
    value_after: float
    weight_after: float

    @property
    def drift_after(self) -> float:
        return self.weight_after - self.target


@dataclass(frozen=True)
class InvestPlan:
    rows: list[InvestRow]
    amount: float
    unassigned: float  # what no target asks for
    value: float
    value_after: float

    @property
    def off_target(self) -> float:
        """How many points of the portfolio are in the wrong class."""
        return sum(abs(r.weight - r.target) for r in self.rows) / 2

    @property
    def off_target_after(self) -> float:
        return sum(abs(r.drift_after) for r in self.rows) / 2


def invest_plan(
    breakdown: Sequence[Breakdown],
    targets: Mapping[str, float],
    total: float,
    amount: float,
    *,
    from_cash: bool = False,
) -> InvestPlan:
    """Divide `amount` of new money, or of the cash already held, so that each class ends as near its
    target as it can without selling: the classes furthest short of theirs, in money, are filled first,
    down to a level they share. `invest` and `unassigned` add up to `amount` to the cent."""
    amount = round(amount, 2) if math.isfinite(amount * 100) else 0.0  # it's shared out in cents
    if amount <= 0:
        raise ValueError("Enter an amount above zero.")
    if not any(weight > 0 for weight in targets.values()):
        raise ValueError("Set allocation targets first.")
    after = total if from_cash else total + amount
    if after <= 0:
        raise ValueError("Your portfolio's value has to be above zero.")
    current = {b.key: b for b in breakdown}
    values = {key: current[key].value if key in current else 0.0 for key in dict.fromkeys([*targets, *current])}
    kept = dict(values)  # what each class holds before the money is invested
    if from_cash:
        kept[AssetClass.CASH] = kept.get(AssetClass.CASH, 0.0) - amount
    invest = _fill({k: weight / 100 * after - kept[k] for k, weight in targets.items() if weight > 0}, amount)
    unassigned = round(amount - sum(invest.values()), 2) + 0.0
    if from_cash:
        kept[AssetClass.CASH] += unassigned
    rows = []
    for key, value in values.items():
        put = invest.get(key, 0.0)
        ends = kept[key] + put
        rows.append(
            InvestRow(
                bucket=key,
                label=current[key].label if key in current else _class_label(key),
                value=value,
                weight=value / total * 100 if total > 0 else 0.0,
                target=targets.get(key, 0.0),
                invest=put,
                value_after=ends,
                weight_after=ends / after * 100,
            )
        )
    rows.sort(key=lambda r: (-r.invest, -r.target, r.label))
    return InvestPlan(rows, amount, unassigned, total, after)


def _class_label(key: str) -> str:
    return AssetClass(key).label if key in set(AssetClass) else key.replace("_", " ").title()


def _fill(short: dict[str, float], amount: float) -> dict[str, float]:
    """Share out `amount`, in whole cents, over what each class is short of. When it isn't enough, the
    largest gaps get it all, down to a common level, which leaves the least squared distance in total."""
    gaps = sorted((gap for gap in short.values() if gap > 0), reverse=True)
    needed = sum(gaps)
    level = 0.0
    if needed > amount:
        for n, _ in enumerate(gaps, 1):
            level = (sum(gaps[:n]) - amount) / n
            if n == len(gaps) or level >= gaps[n]:
                break
    exact = {key: max(gap - level, 0.0) * 100 for key, gap in short.items()}
    cents = {key: math.floor(share) for key, share in exact.items()}
    left = round(min(needed, amount) * 100) - sum(cents.values())
    for key in sorted(exact, key=lambda k: (cents[k] - exact[k], k))[: max(left, 0)]:  # the largest remainders
        cents[key] += 1
    return {key: count / 100 for key, count in cents.items()}


# ── Income ────────────────────────────────────────────────────────────────────


def income_by_month(
    state: LedgerState, convert: Callable[[float, str], float | None], months: int = 12, today: date | None = None
) -> list[tuple[str, float]]:
    today = today or date.today()
    labels = []
    y, m = today.year, today.month
    for _ in range(months):
        labels.append(f"{y:04d}-{m:02d}")
        y, m = (y, m - 1) if m > 1 else (y - 1, 12)
    labels.reverse()
    totals: dict[str, float] = defaultdict(float)
    for inc in state.income:
        key = inc.date[:7]
        if key in totals or key in labels:
            totals[key] += convert(inc.amount, inc.currency) or 0.0
    return [(label, totals.get(label, 0.0)) for label in labels]


def income_by_symbol(
    state: LedgerState, convert: Callable[[float, str], float | None], year: int | None = None
) -> list[tuple[str, float]]:
    totals: dict[str, float] = defaultdict(float)
    for inc in state.income:
        if year is None or inc.date.startswith(str(year)):
            totals[inc.symbol or "Interest"] += convert(inc.amount, inc.currency) or 0.0
    return sorted(totals.items(), key=lambda kv: kv[1], reverse=True)


def income_per_unit(
    transactions: Iterable[Transaction], accounts: dict[int, Account], since: str
) -> dict[str, dict[str, float]]:
    """What a unit of each symbol was paid after `since`, by currency, over the active accounts.

    Each payment is divided by the units held when it was paid: what was bought or sold since had no part
    in it. The units are today's, so a split since divides it too. A payment entered after the last units
    were sold is theirs, and a symbol paid before any was held is left out: the ledger can't say."""
    active = [account_id for account_id, account in accounts.items() if not account.archived]
    units: dict[str, float] = {}  # held in `active`, or until the last were sold
    paid: dict[str, dict[str, float]] = {}
    unknown = set()
    for t, state in replay_by_entry((t for t in transactions if t.symbol), accounts):
        before = units.get(t.symbol, 0.0)
        if t.type in (TxnType.DIVIDEND, TxnType.INTEREST, TxnType.DRIP) and t.date > since and t.account_id in active:
            if before:
                payment, sums = state.income[-1], paid.setdefault(t.symbol, defaultdict(float))
                sums[payment.currency] += payment.amount / before
            else:
                unknown.add(t.symbol)
        if t.type.uses_quantity or t.type is TxnType.SPLIT:
            now = sum(h.quantity for a in active if (h := state.holdings.get((a, t.symbol))))
            if now > EPSILON:
                if t.type is TxnType.SPLIT and t.symbol in paid:
                    paid[t.symbol] = {c: amount * before / now for c, amount in paid[t.symbol].items()}
                units[t.symbol] = now
    return {symbol: sums for symbol, sums in paid.items() if symbol not in unknown}


@dataclass
class IncomeForecast:
    symbol: str
    name: str
    quantity: float
    per_share_ttm: float
    currency: str
    annual: float  # native
    annual_base: float | None
    yield_pct: float | None
    yield_on_cost_pct: float | None


def income_forecast(view: PortfolioView, per_share_ttm: dict[str, float]) -> list[IncomeForecast]:
    """Forward 12-month income assuming trailing distributions repeat."""
    grouped: dict[str, list] = defaultdict(list)
    for p in view.positions:
        if per_share_ttm.get(p.symbol):
            grouped[p.symbol].append(p)
    rows = []
    for sym, positions in grouped.items():
        qty = sum(p.quantity for p in positions)
        book = sum(p.book for p in positions)
        dps = per_share_ttm[sym]
        first = positions[0]
        annual = qty * dps
        rows.append(
            IncomeForecast(
                symbol=sym,
                name=first.name,
                quantity=qty,
                per_share_ttm=dps,
                currency=first.currency,
                annual=annual,
                annual_base=view.fx.convert(annual, first.currency),
                yield_pct=dps / first.price * 100 if first.price else None,
                yield_on_cost_pct=annual / book * 100 if book else None,
            )
        )
    return sorted(rows, key=lambda r: r.annual_base or 0.0, reverse=True)


# ── Canadian capital gains ────────────────────────────────────────────────────
#
# The heavy lifting (pooled ACB, trade-date FX, superficial losses, deemed
# dispositions) is in tax.py. This layer only groups its dispositions into
# calendar tax years and totals them.


@dataclass
class TaxYear:
    year: int
    rows: list[Disposition] = field(default_factory=list)
    inclusion_rate: float = 0.5

    @property
    def counted(self) -> list[Disposition]:
        """Rows whose figures are fully known (every FX rate available)."""
        return [r for r in self.rows if r.complete]

    @property
    def proceeds(self) -> float:
        return sum(r.proceeds for r in self.counted)

    @property
    def cost(self) -> float:
        return sum(r.acb for r in self.counted)

    @property
    def denied(self) -> float:
        """Losses disallowed this year (superficial, or moved into a registered plan)."""
        return sum(r.denied for r in self.counted)

    @property
    def net_gain(self) -> float:
        """Net capital gain as reported: gains minus *allowed* losses."""
        return sum(r.allowed_gain for r in self.counted)

    @property
    def taxable(self) -> float:
        # A net loss isn't taxable this year; it becomes a net capital loss to
        # carry back 3 years or forward indefinitely (not tracked here).
        return max(self.net_gain, 0.0) * self.inclusion_rate

    @property
    def missing_fx(self) -> list[Disposition]:
        return [r for r in self.rows if not r.complete]

    def by_symbol(self) -> list[SecurityGains]:
        """This year's totals per security, alphabetically. Like the year's own totals, only
        complete rows are summed; `missing_fx` counts the ones left out."""
        out: dict[str, SecurityGains] = {}
        for r in self.rows:
            s = out.setdefault(r.symbol, SecurityGains(r.symbol))
            s.rows.append(r)
        return [out[k] for k in sorted(out)]


@dataclass
class SecurityGains:
    """One security's dispositions in one tax year."""

    symbol: str
    rows: list[Disposition] = field(default_factory=list)

    @property
    def counted(self) -> list[Disposition]:
        return [r for r in self.rows if r.complete]

    @property
    def quantity(self) -> float:
        return sum(r.quantity for r in self.counted)

    @property
    def proceeds(self) -> float:
        return sum(r.proceeds for r in self.counted)

    @property
    def cost(self) -> float:
        return sum(r.acb for r in self.counted)

    @property
    def denied(self) -> float:
        return sum(r.denied for r in self.counted)

    @property
    def net_gain(self) -> float:
        return sum(r.allowed_gain for r in self.counted)

    @property
    def missing_fx(self) -> int:
        return len(self.rows) - len(self.counted)


# Every tag `disposition_note` returns (the Mac app translates them as fixed text).
DISPOSITION_NOTES = (
    "FX missing",
    "→ registered, loss denied",
    "superficial",
    "superficial (window open)",
    "ROC > ACB",
    "→ registered",
)


def disposition_note(r: Disposition) -> str:
    """Short tag explaining anything unusual about a disposition row ("" for an ordinary sale)."""
    fx_missing, registered_denied, superficial, superficial_open, roc, registered = DISPOSITION_NOTES
    if not r.complete:
        return fx_missing
    if r.denied_reason == DENIED_REGISTERED:
        return registered_denied
    if r.superficial:
        return superficial_open if r.window_open else superficial
    if r.kind == "roc":
        return roc
    if r.kind == "deemed":
        return registered
    return ""


def capital_gains(report: TaxReport, *, inclusion_rate: float = 0.5) -> list[TaxYear]:
    """Group a tax report's dispositions by calendar year, newest year first."""
    years: dict[int, TaxYear] = {}
    for d in report.dispositions:
        y = int(d.date[:4])
        years.setdefault(y, TaxYear(year=y, inclusion_rate=inclusion_rate)).rows.append(d)
    return [years[y] for y in sorted(years, reverse=True)]
