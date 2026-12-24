"""The snapshot's figures per security and per account, its cash, and what needs attention.

The Mac app shows these as they are and adds nothing up. None of it needs a request: everything
comes from the ledger the snapshot read and the prices it already has. Money is in the base
currency at today's rates unless a field says otherwise, and None is a figure that isn't known,
never a zero. An archived account is never named, and its income counts only as "archived"."""

from __future__ import annotations

from collections import defaultdict
from collections.abc import Iterable, Sequence
from dataclasses import asdict
from datetime import date

from .analytics import RebalanceRow, flows_by_day, income_per_unit, late_flows
from .db import Snapshot, Store
from .ledger import RoomStatus
from .models import AssetKind, FxRates
from .services import LedgerRead, Tracker
from .valuation import PortfolioView, PositionView

MATURING_DAYS = 30  # how long before its maturity date a holding is worth a mention
VALUATION_DAYS = 365  # how old the value of a manual asset may be
DRIFT_POINTS = 5.0  # how far from its target an asset class may be
SEVERITIES = ("critical", "warning", "info")

INCOME = ("income_ytd", "income_trailing", "income_total")


def rounded(value: float | None, digits: int) -> float | None:
    """`value` as the payload carries it. (Adding zero turns -0.0 into 0.0.)"""
    return None if value is None else round(value, digits) + 0.0


def money(value: float | None) -> float | None:
    return rounded(value, 2)


def percent(value: float | None) -> float | None:
    return rounded(value, 4)


def per_unit(value: float | None) -> float | None:
    """A price or an exchange rate. One coin can cost less than a millionth of a dollar."""
    return rounded(value, 12)


def total(values: Iterable[float | None]) -> float | None:
    """The sum, or None if any part is unknown: a partial sum would look complete."""
    known = 0.0
    for value in values:
        if value is None:
            return None
        known += value
    return known


def same_day_last_year(day: date) -> date:
    leap = (day.month, day.day) == (2, 29)
    return day.replace(year=day.year - 1, day=28 if leap else day.day)


class Sums:
    """Several figures, each added up in the currencies it was recorded in."""

    def __init__(self, *figures: str) -> None:
        self.native: dict[str, dict[str, float]] = {figure: defaultdict(float) for figure in figures}

    def add(self, figure: str, amount: float, currency: str) -> None:
        self.native[figure][currency] += amount

    def in_base(self, fx: FxRates) -> dict:
        """What of each figure has a rate, in the base currency, and the currencies `unconverted` for want of one."""
        converted = {
            figure: money(sum(fx.convert(amount, c) or 0.0 for c, amount in sums.items()))
            for figure, sums in self.native.items()
        }
        return {**converted, "unconverted": self.unrated(fx, self.native)}

    def unrated(self, fx: FxRates, figures: Iterable[str]) -> list[str]:
        """The currencies without a rate that some of `figures` is in."""
        amounts = (pair for figure in figures for pair in self.native[figure].items())
        return sorted({c for c, amount in amounts if amount and fx.rate(c) is None})


def income_and_gains(ledger: LedgerRead, archived: set[int], today: date) -> tuple[dict[str, Sums], dict[str, Sums]]:
    """Income and realized gains by symbol, then the income no visible symbol has: `interest`, paid to
    an account, and `archived`. Between them they hold every payment in the portfolio's own totals."""
    year, since = str(today.year), same_day_last_year(today).isoformat()
    symbols: dict[str, Sums] = defaultdict(lambda: Sums(*INCOME, "realized", "realized_ytd"))
    other: dict[str, Sums] = defaultdict(lambda: Sums(*INCOME))
    for paid in ledger.state.income:
        if paid.account_id in archived:
            sums = other["archived"]
        else:
            sums = symbols[paid.symbol] if paid.symbol else other["interest"]
        sums.add("income_total", paid.amount, paid.currency)
        if paid.date.startswith(year):
            sums.add("income_ytd", paid.amount, paid.currency)
        if paid.date > since:
            sums.add("income_trailing", paid.amount, paid.currency)
    for sale in ledger.state.realized:
        if sale.account_id not in archived:
            symbols[sale.symbol].add("realized", sale.gain, sale.currency)
            if sale.date.startswith(year):
                symbols[sale.symbol].add("realized_ytd", sale.gain, sale.currency)
    return symbols, other


def securities(store: Store, ledger: LedgerRead, view: PortfolioView, sums: dict[str, Sums], today: date) -> list[dict]:
    """A row for each symbol recorded in an active account, those still held first, then A to Z."""
    archived = archived_ids(ledger)
    first: dict[str, str] = {}
    last: dict[str, str] = {}
    for t in ledger.transactions:  # oldest first
        # A transfer is saved under the account it leaves, and is also an entry of the one it reaches.
        if t.symbol and (t.account_id not in archived or (t.target_account_id or t.account_id) not in archived):
            first.setdefault(t.symbol, t.date)
            last[t.symbol] = t.date
    held: dict[str, list[PositionView]] = defaultdict(list)
    for p in view.positions:
        held[p.symbol].append(p)
    paying = {s for s in held if s in sums and sums[s].native["income_trailing"]}
    entries = (t for t in ledger.transactions if t.symbol in paying)
    paid = income_per_unit(entries, ledger.accounts, same_day_last_year(today).isoformat())
    assets, names = store.assets(), store.cached_quotes([s for s in first if s not in held])
    rows = []
    for symbol in sorted(first, key=lambda s: (s not in held, s)):
        positions, asset, quote = held.get(symbol, []), assets.get(symbol), names.get(symbol)
        made = sums[symbol] if symbol in sums else Sums(*INCOME, "realized", "realized_ytd")
        closed_name = (asset.name if asset else "") or (quote.name if quote else "") or symbol
        rows.append(
            {
                "symbol": symbol,
                "name": positions[0].name if positions else closed_name,
                "kind": (asset.kind if asset else AssetKind.MARKET).value,
                "asset_class": positions[0].asset_class.value if positions else None,
                "held": bool(positions),
                "accounts": len(positions),
                **holding_figures(positions, paid.get(symbol, {})),
                **made.in_base(view.fx),
                # Without the gains: they can be in a currency nothing was paid in.
                "income_unconverted": made.unrated(view.fx, INCOME),
                "realized_unconverted": made.unrated(view.fx, ("realized",)),
                "first_date": first[symbol],
                "last_date": last[symbol],
            }
        )
    return rows


def holding_figures(positions: Sequence[PositionView], paid: dict[str, float]) -> dict:
    """What one security's `positions` come to over every active account; none when it's closed.
    `paid` is what a unit was paid in the last 12 months, by currency (`income_per_unit`)."""
    quantity = sum(p.quantity for p in positions)
    currencies = {p.currency for p in positions}
    currency = currencies.pop() if len(currencies) == 1 else None  # else no price or cost per unit is comparable
    native_book = sum(p.book for p in positions)
    unit_paid = paid[currency] if currency and native_book > 0 and set(paid) == {currency} else None
    priced = bool(positions) and all(p.priced for p in positions)
    value, book, gain, day_change = (
        total(getattr(p, figure) for p in positions) if priced else None
        for figure in ("value_base", "book_base", "gain_base", "day_change_base")
    )
    return {
        "currency": currency,
        "quantity": rounded(quantity, 8),
        "average_cost": per_unit(native_book / quantity) if currency else None,
        "price": unit_price(positions) if currency else None,
        "value": money(value),
        "book": money(book),
        "gain": money(gain),
        "gain_pct": percent(gain / book * 100) if gain is not None and book else None,
        "day_change": money(day_change),
        # The listing's own move: exchange rates aren't part of it, as in `positions`.
        "day_change_pct": percent(positions[0].day_change_pct) if priced else None,
        "weight": percent(sum(p.weight for p in positions)) if priced else None,
        "stale": any(p.stale for p in positions),
        # Per unit, over the average cost of one: units sold since took their part of the income with them.
        "yield_on_cost_pct": None if unit_paid is None else percent(unit_paid * quantity / native_book * 100),
        **year_range(positions, currency),
    }


def year_range(positions: Sequence[PositionView], currency: str | None) -> dict:
    """The listing's lowest and highest price in 52 weeks, as its saved quote has them. None unless the
    quote is in the currency the holding is recorded in: only then do they compare with its cost."""
    quote = positions[0].quote if positions and positions[0].kind is AssetKind.MARKET else None
    low, high = (quote.week52_low, quote.week52_high) if quote and quote.currency == currency else (None, None)
    known = low is not None and high is not None and 0 < low <= high
    return {"week52_low": per_unit(low) if known else None, "week52_high": per_unit(high) if known else None}


def unit_price(positions: Sequence[PositionView]) -> float | None:
    """What a unit is worth in the currency all of `positions` are in. A listing has one price, but a GIC,
    or something never valued since it was bought, is worth what each account paid for it, so then it's
    their average: price times quantity is the value."""
    prices = {p.price for p in positions}
    if len(prices) == 1:
        return prices.pop()
    value = total(p.market_value for p in positions)
    return None if value is None else value / sum(p.quantity for p in positions)


def income_other(sums: dict[str, Sums], fx: FxRates) -> list[dict]:
    """Income that belongs to no visible security, so that the lists add up to the portfolio's total."""
    return [{"kind": kind, **sums[kind].in_base(fx)} for kind in ("interest", "archived") if kind in sums]


def cash_rows(view: PortfolioView) -> list[dict]:
    """The cash of each account that tracks it. `amount` is in `currency`, and negative when overdrawn;
    `rate` is what one unit of it is worth in the base currency."""
    return [
        {
            "account_id": c.account.saved_id,
            "currency": c.currency,
            "amount": money(c.amount),
            "value": money(c.amount_base),
            "rate": per_unit(view.fx.rate(c.currency)),
        }
        for c in view.cash
    ]


def account_figures(view: PortfolioView) -> dict[int, dict]:
    """What each active account holding something comes to, by its id. (`NO_HOLDINGS` for the others.)"""
    positions: dict[int, list[PositionView]] = defaultdict(list)
    balances: dict[int, list[float | None]] = defaultdict(list)
    for p in view.positions:
        positions[p.account.saved_id].append(p)
    for c in view.cash:
        balances[c.account.saved_id].append(c.amount_base)
    figures = {}
    for account_id in {*positions, *balances}:
        held, cash = positions[account_id], total(balances[account_id])
        priced = all(p.priced for p in held)
        holdings, book, gain, day_change = (
            total(getattr(p, figure) for p in held) if priced else None
            for figure in ("value_base", "book_base", "gain_base", "day_change_base")
        )
        value = total([holdings, cash])
        figures[account_id] = {
            "value": money(value),
            "day_change": money(day_change),
            "gain": money(gain),
            "gain_pct": percent(gain / book * 100) if gain is not None and book else None,
            "cash": money(cash),
            "holdings": money(holdings),
            "weight": percent(value / view.net_worth * 100) if value is not None and view.net_worth else None,
        }
    return figures


NO_HOLDINGS = {
    "value": 0.0,
    "day_change": 0.0,
    "gain": 0.0,
    "gain_pct": None,
    "cash": 0.0,
    "holdings": 0.0,
    "weight": 0.0,
}


def archived_ids(ledger: LedgerRead) -> set[int]:
    return {account_id for account_id, account in ledger.accounts.items() if account.archived}


def untracked_deposits(ledger: LedgerRead) -> set[int]:
    """Accounts with deposits or withdrawals whose cash isn't tracked. What's deposited there counts as
    money in, though its value shows only once it's invested, so no return can be worked out."""
    tracked = {account_id for account_id, account in ledger.accounts.items() if account.track_cash}
    return {f.account_id for f in ledger.state.flows} - tracked


def flow_rows(ledger: LedgerRead, fx: FxRates) -> list[dict] | None:
    """Money put in (+) or taken out (-) on each day it was, or None when that can't be told."""
    if untracked_deposits(ledger):
        return None
    days = flows_by_day(ledger.flows, fx.convert)
    return None if days is None else [{"date": day, "value": money(amount)} for day, amount in days]


def with_todays(
    saved: list[Snapshot], tracker: Tracker, ledger: LedgerRead, view: PortfolioView, today: date
) -> list[Snapshot]:
    """`saved`, every daily value, with today's worked out again (and not saved): one from before an entry
    made since would disagree with the ledger until the next refresh saves another."""
    if saved and saved[-1].date == today.isoformat() and not view.excluded and not view.archived_with_value:
        saved[-1] = tracker.todays_snapshot(view, view.fx, ledger.flows) or saved[-1]
    return saved


def late_rows(ledger: LedgerRead, fx: FxRates, saved: Sequence[Snapshot]) -> list[dict] | None:
    """What reached the values in `saved` on another day than the ledger has it (`late_flows`), or None when
    that can't be told. Over a time these don't cancel out in, `flow_rows` don't explain the change."""
    late = late_flows(ledger.transactions, ledger.accounts, saved, fx)
    return None if late is None else [{"date": day, "value": money(amount)} for day, amount in late]


def alert_rows(tracker: Tracker, view: PortfolioView, watched: Sequence[str]) -> list[dict]:
    """Each alert, with the price its listing was last at and the currency of that and of the threshold.
    None for a symbol no refresh asks about: a price saved long ago says nothing."""
    alerts = tracker.store.alerts()
    refreshed = {*view.quotes, *watched, *(a.symbol for a in alerts if a.active)}
    quotes, _ = tracker.offline().market.quotes([a.symbol for a in alerts if a.symbol in refreshed])
    return [
        {
            **asdict(a),
            "description": a.describe(),
            "price": q.price if (q := quotes.get(a.symbol)) else None,
            "currency": q.currency if q else None,
        }
        for a in alerts
    ]


def attention(
    store: Store,
    view: PortfolioView,
    room: Sequence[RoomStatus],
    drifts: Sequence[RebalanceRow],
    valued: dict[str, str],
    today: date,
) -> list[dict]:
    """What the owner may want to act on, worst first: {code, severity, args, text}. The app words each
    from its code and masks the amounts in `args`; `text` is the English for a code it doesn't know.
    `valued` is the date each manual asset's value rests on."""
    items: list[dict] = []

    def add(code: str, severity: str, text: str, **args: str | float | int | None) -> None:
        items.append({"code": code, "severity": severity, "args": args, "text": text})

    for r in room:
        if (over := -(money(r.remaining) or 0.0)) > 0:
            text = f"{r.account_type} contributions are {over:,.2f} CAD over your room."
            add("room_exceeded", "critical", text, account_type=r.account_type, amount=over)
    for a in store.alerts():
        if a.active and a.triggered_at:
            text = f"Alert reached: {a.describe()}."
            add("alert_triggered", "warning", text, symbol=a.symbol, alert_id=a.saved_id, triggered_at=a.triggered_at)
    for c in view.cash:
        if c.amount < 0:
            add(
                "cash_overdrawn",
                "warning",
                f"{c.account.name} has {c.amount:,.2f} {c.currency} in cash.",
                account=c.account.name,
                account_id=c.account.saved_id,
                amount=money(c.amount),
                currency=c.currency,
            )
    assets = store.assets()
    for symbol in sorted({p.symbol for p in view.positions}):
        asset = assets.get(symbol)
        if asset is None:
            continue
        if asset.kind is AssetKind.FIXED_INCOME and asset.maturity_date:
            matures = asset.maturity_date
            left = (date.fromisoformat(matures) - today).days
            if left <= 0:
                add("matured", "warning", f"{symbol} matured on {matures}.", symbol=symbol, date=matures, days=-left)
            elif left <= MATURING_DAYS:
                add("maturing_soon", "info", f"{symbol} matures on {matures}.", symbol=symbol, date=matures, days=left)
        elif asset.kind is AssetKind.MANUAL and (day := valued.get(symbol)):
            age = (today - date.fromisoformat(day)).days
            if age > VALUATION_DAYS:
                text = f"{symbol} was last valued on {day}."
                add("valuation_old", "info", text, symbol=symbol, date=day, days=age)
    off = [r for r in drifts if abs(r.drift) >= DRIFT_POINTS]
    if off:
        worst = max(off, key=lambda r: (rounded(abs(r.drift), 4), r.drift))  # of two as far off, the one above
        text = f"{worst.label} is {abs(worst.drift):.1f} points {'above' if worst.drift > 0 else 'below'} its target."
        add("off_target", "info", text, bucket=worst.bucket, drift=percent(worst.drift), classes=len(off))
    return sorted(items, key=lambda item: SEVERITIES.index(item["severity"]))
