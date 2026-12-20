"""Planning sales before year end: what selling today would do, and when a sale settles.

Everything here is a question about the ledger, never a change to it. The figures come from
`tax.compute`, given the sales in question, so selling today and opening the tax report
gives the same answer. Like the rest of the tax figures, they are estimates.
"""

from __future__ import annotations

from collections import defaultdict
from collections.abc import Iterable, Mapping, Sequence
from dataclasses import dataclass, field
from datetime import date, timedelta
from itertools import count

from .analytics import TaxYear, capital_gains
from .models import EPSILON, Account, Asset, AssetKind, Transaction, TxnType
from .tax import (
    _PAIR,
    SUPERFICIAL_WINDOW_DAYS,
    Disposition,
    FxLookup,
    IdenticalProperty,
    TaxReport,
    compute,
    is_taxable,
    pool_symbol,
)
from .valuation import PositionView

_DAY = timedelta(days=1)


# ── Settlement ────────────────────────────────────────────────────────────────


def _closed(year: int) -> set[date]:
    """Christmas and Boxing Day as Canadian markets observe them: a weekend day moves to the next weekday."""
    closed: set[date] = set()
    for day in (date(year, 12, 25), date(year, 12, 26)):
        while day.weekday() >= 5 or day in closed:
            day += _DAY
        closed.add(day)
    return closed


def last_sale_day(year: int) -> date:
    """The last trade date whose sale settles in `year`, on Canadian markets.

    Trades settle one business day later since 2024-05-27, two from 2017-09-05, three before."""
    lag = 1 if year >= 2024 else 2 if year >= 2017 else 3
    closed = _closed(year)
    day = date(year, 12, 31)
    while True:
        if day.weekday() < 5 and day not in closed:
            if lag == 0:
                return day
            lag -= 1
        day -= _DAY


def late_sales(dispositions: Iterable[Disposition], assets: Mapping[str, Asset]) -> list[Disposition]:
    """Sales of listed securities traded too late in December to settle that year.

    They are reported, not moved: a ledger imported by settlement date already has the right year."""
    out = []
    for d in dispositions:
        asset = assets.get(d.symbol)
        listed = (asset is None or asset.kind is AssetKind.MARKET) and not _PAIR.search(d.symbol)
        if d.kind == "sale" and listed and date.fromisoformat(d.date) > last_sale_day(int(d.date[:4])):
            out.append(d)
    return out


# ── What selling today would do ───────────────────────────────────────────────


@dataclass
class PlannedSale:
    """Selling every unit of one holding in taxable accounts today, in the base currency."""

    symbol: str  # the ACB pool's symbol
    symbols: list[str]  # the listings sold, more than one when they are linked
    quantity: float
    acb: float | None  # None when an FX rate in the cost is missing
    value: float | None  # None without a price or today's FX rate
    stale: bool = False  # priced from a cached quote
    denied: float = 0.0  # part of the loss a sale today couldn't claim (>= 0)
    clear_date: str = ""  # with a denied loss: the first day a sale could claim all of it

    @property
    def gain(self) -> float | None:
        return None if self.value is None or self.acb is None else self.value - self.acb

    @property
    def allowed_gain(self) -> float | None:
        return None if self.gain is None else self.gain + self.denied


@dataclass
class TaxPlan:
    today: str
    year: int  # the tax year a sale today settles in
    last_sale_day: str  # last trade date that settles in `year`
    buy_back_date: str  # first day to buy back what's sold today without denying its loss
    base: str
    realized: TaxYear  # `year`'s dispositions so far
    sales: list[PlannedSale] = field(default_factory=list)  # largest loss first, unknown gains last


def plan(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    positions: Iterable[PositionView],
    fx_on: FxLookup,
    *,
    base: str,
    today: str,
    identical: IdenticalProperty | None = None,
    known: TaxReport | None = None,
) -> TaxPlan:
    """What selling each market-priced holding in an active taxable account today would report.

    `known` is the caller's report on the same transactions, rates and `today`, if it has one."""
    day = date.fromisoformat(today)
    window = timedelta(days=SUPERFICIAL_WINDOW_DAYS)
    lots = [p for p in positions if p.kind is AssetKind.MARKET and is_taxable(p.account)]
    # The settlement cutoff covers listed securities only. After it, a plan with any of them is
    # for next year and leaves out crypto, which still settles in this year; crypto alone stays in this one.
    late = day > last_sale_day(day.year)
    listed = [p for p in lots if not _PAIR.search(p.symbol)]
    if late and listed:
        lots = listed
    year = day.year + 1 if late and (listed or not lots) else day.year
    spot = {p.currency: p.fx_rate for p in lots}

    def fx(on: str, currency: str) -> float | None:
        rate = fx_on(on, currency)
        return spot.get(currency) if rate is None and on == today else rate

    def report_for(txns: Sequence[Transaction]) -> TaxReport:
        return compute(txns, accounts, fx, today=today, identical=identical, fx_currency=base)

    # Today's spot rates only stand in for unknown ones, so without any the report is the same.
    report = known if known is not None and not known.rate_unknown else report_for(transactions)
    sales: dict[str, PlannedSale] = {}
    sells: list[Transaction] = []
    # IDs after every saved one, so these sales come last today, after any already recorded.
    ids = count(max((t.id or 0 for t in transactions), default=0) + 1)
    for p in lots:
        pool = report.pools.get(pool_symbol(p.symbol, identical))
        # `positions` were read earlier: an entry saved since can have changed what's held.
        quantity = pool.held(p.account.saved_id, p.symbol) if pool else 0.0
        if pool is None or quantity <= EPSILON:
            continue
        sale = sales.setdefault(pool.symbol, PlannedSale(pool.symbol, [], 0.0, None if pool.incomplete else 0.0, 0.0))
        sale.symbols = sorted({*sale.symbols, p.symbol})
        sale.quantity += quantity
        sale.stale |= p.stale
        rate = fx(today, p.currency)
        if p.price is None or rate is None:
            sale.value = None
        elif sale.value is not None:
            sale.value += quantity * p.price * rate
        if sale.acb is not None:
            # An archived account's units share the cost but aren't offered for sale.
            sale.acb += pool.acb * quantity / pool.quantity
        sells.append(
            Transaction(
                p.account.saved_id,
                TxnType.SELL,
                today,
                p.symbol,
                quantity,
                p.price or 0.0,
                currency=p.currency,
                id=next(ids),
            )
        )

    # Sell it all in the tax engine, so a denied loss is the one the tax report would show.
    planned = {t.id for t in sells}
    allowed: dict[str, float] = defaultdict(float)
    released: dict[str, float] = defaultdict(float)  # earlier sales' denied losses that selling releases
    for d in report.dispositions:
        released[d.pool] += d.denied
    for d in report_for([*transactions, *sells]).dispositions if sells else ():
        if d.txn_id in planned:
            allowed[d.pool] += d.allowed_gain
        else:
            released[d.pool] -= d.denied
    for sale in sales.values():
        # Releasing an earlier denial also lowers the cost of these units, so it isn't a new denial.
        denied = allowed[sale.symbol] - (sale.gain or 0.0) - max(released[sale.symbol], 0.0)
        if sale.gain is None or denied < 0.005:
            continue
        sale.denied = denied
        bought = max(
            (
                t.date
                for t in transactions
                if t.type in (TxnType.BUY, TxnType.DRIP) and pool_symbol(t.symbol, identical) == sale.symbol
            ),
            default=None,
        )
        if bought:
            sale.clear_date = (date.fromisoformat(bought) + window + _DAY).isoformat()
    ordered = sorted(sales.values(), key=lambda s: (s.gain is None, s.gain or 0.0, s.symbol))
    realized = next((y for y in capital_gains(report) if y.year == year), TaxYear(year))
    return TaxPlan(
        today, year, last_sale_day(year).isoformat(), (day + window + _DAY).isoformat(), base, realized, ordered
    )


# ── Buying back after a loss ──────────────────────────────────────────────────


def losses_cancelled(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    purchase: Transaction,
    fx_on: FxLookup,
    *,
    today: str,
    identical: IdenticalProperty | None = None,
    fx_currency: str | None = None,
) -> list[Disposition]:
    """The losses the saved `purchase` denies, in full or in part: taxable sales within 30 days of
    it whose denied amount is higher with the purchase than without.

    When `fx_on` lacks a rate, gains are judged in the trading currency instead, so the check
    works offline. `fx_on` is called only when there is such a sale."""
    pool = pool_symbol(purchase.symbol, identical)
    bought = date.fromisoformat(purchase.date)
    window = timedelta(days=SUPERFICIAL_WINDOW_DAYS)
    lo, hi = (bought - window).isoformat(), (bought + window).isoformat()
    txns = [t for t in transactions if pool_symbol(t.symbol, identical) == pool]
    if purchase.type not in (TxnType.BUY, TxnType.DRIP) or not any(
        t.type is TxnType.SELL and lo <= t.date <= hi and is_taxable(accounts.get(t.account_id)) for t in txns
    ):
        return []

    def sales(found: Sequence[Transaction], fx: FxLookup, currency: str | None) -> list[Disposition]:
        report = compute(found, accounts, fx, today=today, identical=identical, fx_currency=currency)
        return [d for d in report.dispositions if d.kind == "sale" and lo <= d.date <= hi]

    fx, currency = fx_on, fx_currency
    after = sales(txns, fx, currency)
    if not all(d.complete for d in after):
        fx, currency = (lambda day, ccy: 1.0), None
        after = sales(txns, fx, currency)
    before = {d.txn_id: d.denied for d in sales([t for t in txns if t.id != purchase.id], fx, currency)}
    return [d for d in after if d.superficial and d.denied > before.get(d.txn_id, 0.0) + 0.005]
