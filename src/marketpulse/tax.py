"""Canadian capital gains engine: pooled ACB in your base currency.

Why this is separate from ledger.py
-----------------------------------
ledger.replay() tracks cost *per account*, which is what you want on screen
("what did I pay for the VFV in my Questrade margin account?"). The CRA
computes adjusted cost base differently, and the two only agree in simple
cases:

1. **ACB is pooled across all your taxable accounts.** Identical property is
   one pool no matter how many brokers hold it. If you own XEQT in two
   non-registered accounts, every sale uses the *combined* average cost.
   Registered accounts (TFSA, RRSP, FHSA, RESP, LIRA, RRIF) are outside the
   pool entirely: nothing inside them is ever reported.

2. **Each leg is converted at its own date's exchange rate.** For a US stock,
   each purchase's cost (price x quantity + commission) is converted to CAD
   at *that purchase's* FX rate, and the sale proceeds at the *sale date's*
   rate. The CAD gain therefore includes currency movement. Converting the
   USD gain at the sale-date rate (what MarketPulse 2.0 did) leaves that
   movement out.

   A transaction can record the CAD rate the broker actually charged
   (`Transaction.fx_rate`); in CAD figures that rate replaces the looked-up
   one, so they reconcile with the broker's statements and slips.

This module replays the whole ledger once, keeping one `AcbPool` per symbol,
and produces a `Disposition` for every taxable event. It is pure: FX comes in
through the `fx_on` callback, so tests can hand it fixed rates and the
Tracker can hand it historical Yahoo rates.

Scope and known simplifications (tax figures are estimates; the README says
so and `marketpulse tax` prints it):
- One pool per Yahoo symbol, unless you link symbols as identical property
  (`marketpulse tax link`): the same units listed under two symbols (a fund's
  CAD and USD lines, or a share cross-listed in Toronto and New York) then
  share one pool, and a purchase of either line counts for superficial losses.
  Linked units are treated as interchangeable one for one.
- A split recorded on different days in two holdings (accounts or linked lines) is one split
  (see `_split_events`): a disposition between those days takes its cost in post-split units.
- ACB increases from non-cash distributions and T3 adjustments are entered manually.
- Superficial losses are computed with CRA's proportional formula; see
  `_superficial_denial` for the exact rule and its approximations.
"""

from __future__ import annotations

import re
from bisect import bisect_left, bisect_right
from collections import defaultdict
from collections.abc import Callable, Iterator, Mapping, Sequence
from dataclasses import dataclass, field, replace
from datetime import date, timedelta
from functools import cached_property
from itertools import groupby

from .ledger import LedgerIssue, LedgerState, _apply, sort_key, transaction_currency
from .models import EPSILON, Account, Asset, AssetClass, AssetKind, Transaction, TxnType, recorded_rate

# (ISO date, currency) -> units of the base currency per 1 unit of `currency`
# on that date, or None if unknown. Must return 1.0 for the base currency.
FxLookup = Callable[[str, str], float | None]

# Linked symbols: {symbol: the pool symbol it shares an ACB pool with}. Symbols not in it are
# their own pool. See `pool_symbol`.
IdenticalProperty = Mapping[str, str]

# Called with (ISO date, open pools by pool symbol) once the last transaction of each ledger date
# has been applied. The pools are the engine's own: read them, never change them.
DayObserver = Callable[[str, dict[str, "AcbPool"]], None]

# CRA's superficial-loss window: 30 calendar days either side of the sale.
SUPERFICIAL_WINDOW_DAYS = 30

# Why part of a loss was denied (Disposition.denied_reason).
DENIED_SUPERFICIAL = "superficial"  # repurchased within 30 days and still held (s.54 "superficial loss")
DENIED_REGISTERED = "registered"  # moved in kind into a registered plan (s.40(2)(g)(iv)): loss is never allowed


@dataclass(frozen=True)
class MissingInput:
    """A transaction whose missing rate or transfer price affects a disposition."""

    txn_id: int | None
    date: str
    symbol: str
    kind: TxnType
    currency: str
    needs_rate: bool
    needs_price: bool


@dataclass(frozen=True, slots=True, repr=False)
class _Missing:
    """Share the pool's history across sales. Expand it for display or comparison.

    Each missing transaction creates one leaf. Combining histories links them
    without copying all prior purchases onto every partial sale. CSV needs only
    the two flags. Identity matters because a replacement cost can lead back to
    the same purchase along several paths.
    """

    needs_rate: bool = False
    needs_price: bool = False
    source: MissingInput | None = None
    parents: tuple[_Missing, ...] = ()

    def __bool__(self) -> bool:
        return self.needs_rate or self.needs_price

    def __eq__(self, other: object) -> bool:
        return self is other or (isinstance(other, _Missing) and set(self) == set(other))

    def __hash__(self) -> int:
        return hash(frozenset(self))

    def __or__(self, other: _Missing) -> _Missing:
        if not self or self is other:
            return other
        if not other:
            return self
        return _Missing(
            self.needs_rate or other.needs_rate, self.needs_price or other.needs_price, parents=(self, other)
        )

    def __iter__(self) -> Iterator[MissingInput]:
        # A long run of purchases can exceed the Python recursion limit.
        pending = [self]
        seen: set[int] = set()
        while pending:
            node = pending.pop()
            if id(node) in seen:
                continue
            seen.add(id(node))
            if node.source is not None:
                yield node.source
            pending.extend(node.parents)


_KNOWN = _Missing()


def _missing_inputs(txn: Transaction, ccy: str, fx: float | None, prior: _Missing = _KNOWN) -> _Missing:
    unpriced = txn.type is TxnType.TRANSFER and txn.price <= 0
    if fx is not None and not unpriced:
        return prior
    source = MissingInput(txn.id, txn.date, txn.symbol, txn.type, ccy, fx is None, unpriced)
    return prior | _Missing(source.needs_rate, source.needs_price, source)


@dataclass
class Disposition:
    """One taxable event, with every amount already in the base currency."""

    date: str
    account_id: int
    symbol: str
    quantity: float
    proceeds: float  # sale proceeds net of commission, base currency
    acb: float  # adjusted cost base of the units disposed of, base currency
    currency: str  # the security's trading currency (for reference)
    fx: float | None  # base per unit of `currency` on the disposition date
    txn_id: int | None = None
    # "sale"    an ordinary sell
    # "roc"     return of capital beyond ACB: the excess is a deemed gain
    # "deemed"  in-kind transfer to a registered plan: disposed of at market value
    kind: str = "sale"
    # Incomplete rows depend on a missing rate or transfer price. They are
    # shown but left out of yearly totals.
    complete: bool = True
    denied: float = 0.0  # part of a loss that is disallowed (>= 0), base currency
    denied_reason: str = ""  # DENIED_SUPERFICIAL | DENIED_REGISTERED | ""
    # Superficial-loss working in sale-date units, kept for display (see _superficial_denial):
    acquired_in_window: float = 0.0  # units bought 30 days either side, any account
    held_after_window: float = 0.0  # units held (all accounts) at the end of day +30
    window_open: bool = False  # day +30 is still in the future: the figure can still change
    pool: str = ""  # the ACB pool the units came from: `symbol`, or the symbol it is linked to
    missing: _Missing = _KNOWN

    def __post_init__(self) -> None:
        self.pool = self.pool or self.symbol
        if self.missing:
            self.complete = False

    @property
    def gain(self) -> float:
        """Economic gain (negative for a loss), before any denial."""
        return self.proceeds - self.acb

    @property
    def allowed_gain(self) -> float:
        """Gain as reported: a denied loss is added back, so it can't reduce tax."""
        return self.gain + self.denied

    @property
    def superficial(self) -> bool:
        return self.denied_reason == DENIED_SUPERFICIAL and self.denied > EPSILON


@dataclass
class AcbPool:
    """The pooled cost base of one security across every taxable account."""

    symbol: str  # the pool symbol: the security's own, or the one its identical lines link to
    # Units held per (account, symbol). The pool is shared, but quantities stay per account
    # and listing so a SPLIT or TRANSFER of one line in one account touches the right shares.
    holdings: dict[tuple[int, str], float] = field(default_factory=lambda: defaultdict(float))
    acb: float = 0.0  # total ACB of the pool, base currency
    missing: _Missing = _KNOWN  # inputs behind the current cost base
    # A superficial loss whose replacement shares haven't been bought yet in
    # a taxable account: added to the ACB of the next taxable purchase.
    pending_denied: float = 0.0
    pending_missing: _Missing = _KNOWN

    @property
    def incomplete(self) -> bool:
        return bool(self.missing)

    @property
    def quantity(self) -> float:
        return sum(q for q in self.holdings.values() if q > EPSILON)

    @property
    def acb_per_unit(self) -> float:
        q = self.quantity
        return self.acb / q if q > EPSILON else 0.0

    def held(self, account_id: int, symbol: str) -> float:
        return self.holdings.get((account_id, symbol), 0.0)

    def remove(
        self, account_id: int, symbol: str, quantity: float, scale: Mapping[tuple[int, str], float] | None = None
    ) -> float:
        """Take `quantity` units of `symbol` out of `account_id` at the pooled
        average cost and return the ACB that leaves with them.

        `scale` puts holdings in comparable units: comparable units per recorded unit of each
        (account, symbol) not listed are 1. It is set while one split has been recorded in some
        holdings and not yet in others (see `_pending_splits`), so the average cost isn't taken
        over a mix of pre- and post-split units. The holdings themselves change by `quantity`."""
        scale = scale or {}
        total = sum(q * scale.get(h, 1.0) for h, q in self.holdings.items() if q > EPSILON)
        units = quantity * scale.get((account_id, symbol), 1.0)
        share = self.acb * (units / total) if total > EPSILON else 0.0
        self.holdings[(account_id, symbol)] -= quantity
        self.acb -= share
        if self.quantity <= EPSILON:
            # Fully sold: drop float dust and start the next pool fresh.
            self.holdings.clear()
            self.acb = 0.0
            self.missing = _KNOWN
        return share


@dataclass
class TaxReport:
    dispositions: list[Disposition] = field(default_factory=list)
    pools: dict[str, AcbPool] = field(default_factory=dict)  # open pools after the replay, by pool symbol
    issues: list[LedgerIssue] = field(default_factory=list)
    rate_unknown: bool = False  # an exchange rate it needed was missing
    fx_on: FxLookup | None = field(default=None, repr=False, compare=False)  # the rates it was computed with


def is_taxable(account: Account | None) -> bool:
    """Gains in this account are reported. Unknown accounts are skipped, not guessed."""
    return account is not None and not account.type.registered


def pool_symbol(symbol: str, identical: IdenticalProperty | None) -> str:
    """The pool a symbol's units go into: the symbol it is linked to, or its own."""
    return identical.get(symbol, symbol) if identical else symbol


def compute(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    fx_on: FxLookup,
    *,
    today: str | None = None,
    on_day: DayObserver | None = None,
    identical: IdenticalProperty | None = None,
    fx_currency: str | None = None,
) -> TaxReport:
    """Replay the ledger through pooled ACB and return every taxable event.

    `today` (ISO date) only decides whether a superficial-loss window is still
    open; it defaults to the real date and is a parameter so tests are stable.
    `on_day`, if given, sees the pools at the end of every ledger date (see
    `foreign_property`); it only observes, so the report is the same with or without it.
    `identical` links symbols listing the same units into one pool (see `pool_symbol`).
    `fx_currency` is the currency `fx_on` converts into. When it is CAD, a transaction's recorded
    `fx_rate` (CAD per unit) is used instead of `fx_on`; otherwise, or when None, it is ignored.
    """
    today = today or date.today().isoformat()
    report = TaxReport(fx_on=fx_on)
    pools = report.pools
    ordered = sorted(transactions, key=sort_key)
    claims = _Claims()  # replacement purchases already matched to a loss sale

    histories = _Histories(ordered, accounts, identical)

    def key(symbol: str) -> str:
        return pool_symbol(symbol, identical)

    def pool(symbol: str) -> AcbPool:
        k = key(symbol)
        if k not in pools:
            pools[k] = AcbPool(k)
        return pools[k]

    def rate(txn: Transaction, ccy: str) -> float | None:
        found = recorded_rate(txn, ccy, fx_currency)
        if found is None:
            found = fx_on(txn.date, ccy)
        report.rate_unknown |= found is None
        return found

    def acquire(p: AcbPool, account_id: int, txn: Transaction, cost: float, missing: _Missing) -> None:
        """Add the transaction's units to the pool at `cost` (base currency)."""
        p.holdings[(account_id, txn.symbol)] += txn.quantity
        p.acb += cost
        p.missing |= missing
        if p.pending_denied > EPSILON or p.pending_missing:
            # These are the replacement shares for an earlier superficial loss:
            # the denied loss (or the doubt about one) becomes part of their cost.
            p.acb += p.pending_denied
            p.missing |= p.pending_missing
            p.pending_denied, p.pending_missing = 0.0, _KNOWN

    def comparable(p: AcbPool, day: str) -> dict[tuple[int, str], float] | None:
        """The scale that puts `p`'s holdings in comparable units for a disposition on `day`."""
        return _pending_splits(histories.staggered(p.symbol), day)

    p: AcbPool | None  # the pool a transaction acts on (lookups may find none)
    day = ""  # the ledger date being replayed
    for txn in ordered:
        if on_day is not None and day and txn.date != day:
            on_day(day, pools)
        day = txn.date
        acct = accounts.get(txn.account_id)
        taxable = is_taxable(acct)
        t = txn.type
        ccy = transaction_currency(txn, accounts)

        if t in (TxnType.BUY, TxnType.DRIP) and taxable:
            fx = rate(txn, ccy)
            # Commission is part of the cost of acquiring the shares. A DRIP
            # has no commission, and its value was taxed as a dividend, so it
            # enters the pool at quantity x price like any purchase.
            cost_native = txn.quantity * txn.price + txn.fees
            acquire(pool(txn.symbol), txn.account_id, txn, cost_native * (fx or 0.0), _missing_inputs(txn, ccy, fx))

        elif t is TxnType.SELL and taxable:
            p = pool(txn.symbol)
            qty = min(txn.quantity, p.held(txn.account_id, txn.symbol))
            if qty <= EPSILON:
                # Selling what isn't held is already reported by ledger.replay().
                continue
            fx = rate(txn, ccy)
            missing = _missing_inputs(txn, ccy, fx, p.missing)
            acb = p.remove(txn.account_id, txn.symbol, qty, comparable(p, txn.date))
            proceeds = (qty * txn.price - txn.fees) * (fx or 0.0)
            d = Disposition(
                txn.date,
                txn.account_id,
                txn.symbol,
                qty,
                proceeds,
                acb,
                ccy,
                fx,
                txn.id,
                pool=p.symbol,
                missing=missing,
            )
            report.dispositions.append(d)
            if d.gain < -EPSILON:
                taxable_fraction, uncertain = _superficial_denial(d, histories.of(p.symbol), today, claims)
                if d.denied > EPSILON:
                    _attach_denied_loss(d, p, taxable_fraction)
                elif uncertain and taxable_fraction > EPSILON:
                    # A guessed sale's matches may have kept a denial out of the replacement cost.
                    _flag_replacement_cost(p, d.missing)
            elif not d.complete:
                _carry_guessed_gain(d, p, histories.of(p.symbol), today, claims)

        elif t is TxnType.SPLIT and taxable:
            # A split changes the unit count, never the cost: ACB per unit falls.
            p = pools.get(key(txn.symbol))
            if p and (txn.account_id, txn.symbol) in p.holdings:
                p.holdings[(txn.account_id, txn.symbol)] *= txn.ratio

        elif t is TxnType.ACB_INCREASE and taxable:
            p = pools.get(key(txn.symbol))
            if p is not None and p.held(txn.account_id, txn.symbol) > EPSILON:
                fx = rate(txn, ccy)
                p.missing = _missing_inputs(txn, ccy, fx, p.missing)
                p.acb += txn.amount * (fx or 0.0)

        elif t is TxnType.ROC and taxable:
            # Return of capital reduces ACB. If it would push ACB below zero,
            # ACB is set to zero and the excess is a capital gain that year.
            p = pools.get(key(txn.symbol))
            # Units of this listing must be held somewhere taxable: a linked line's units don't
            # make a return of capital on a line that isn't held reduce the shared cost base.
            if p is None or not any(q > EPSILON for (_, s), q in p.holdings.items() if s == txn.symbol):
                continue
            fx = rate(txn, ccy)
            # Without a rate the reduction is unknown, so everything this pool
            # reports from here on is too: flag it rather than guess.
            p.missing = _missing_inputs(txn, ccy, fx, p.missing)
            reduction = txn.amount * (fx or 0.0)
            excess = reduction - p.acb
            p.acb = max(p.acb - reduction, 0.0)
            if excess > EPSILON:
                report.dispositions.append(
                    Disposition(
                        txn.date,
                        txn.account_id,
                        txn.symbol,
                        0.0,
                        excess,
                        0.0,
                        ccy,
                        fx,
                        txn.id,
                        "roc",
                        pool=p.symbol,
                        missing=p.missing,
                    )
                )

        elif t is TxnType.TRANSFER and txn.target_account_id is not None:
            _transfer(txn, ccy, taxable, accounts, pools.get(key(txn.symbol)), pool, acquire, rate, comparable, report)

    if on_day is not None and day:
        on_day(day, pools)
    report.pools = {s: p for s, p in pools.items() if p.quantity > EPSILON}
    return report


# ── In-kind transfers ─────────────────────────────────────────────────────────


def _transfer(
    txn: Transaction,
    ccy: str,
    src_taxable: bool,
    accounts: dict[int, Account],
    p: AcbPool | None,  # the symbol's pool, if it has one yet
    pool: Callable[[str], AcbPool],
    acquire: Callable[[AcbPool, int, Transaction, float, _Missing], None],
    rate: Callable[[Transaction, str], float | None],  # the transaction's rate: recorded, else looked up
    comparable: Callable[[AcbPool, str], Mapping[tuple[int, str], float] | None],  # see `AcbPool.remove`
    report: TaxReport,
) -> None:
    """Move shares between accounts. What that means for tax depends on which
    side of the registered/taxable line each account is on:

    taxable -> taxable        Same owner, same pool: nothing happens.
    taxable -> registered     A *deemed disposition* at fair market value (a
                              "contribution in kind"). A gain is taxable; a
                              loss is denied outright and lost forever.
    registered -> taxable     The shares enter the pool at fair market value.
    registered -> registered  Outside the pool: nothing happens.

    Fair market value comes from the transfer's `price` (per unit, in the
    security's currency). Without it the tax effect can't be computed, so an
    issue is raised asking for it rather than guessing.
    """
    target = txn.target_account_id
    assert target is not None  # guaranteed by the caller
    dst_taxable = is_taxable(accounts.get(target))
    sym = txn.symbol
    if src_taxable and dst_taxable:
        if p is None:
            return
        qty = min(txn.quantity, p.held(txn.account_id, sym))
        p.holdings[(txn.account_id, sym)] -= qty
        p.holdings[(target, sym)] += qty
        return

    fx = rate(txn, ccy)
    priced = txn.price > 0
    if src_taxable and not dst_taxable:
        qty = min(txn.quantity, p.held(txn.account_id, sym)) if p else 0.0
        if p is None or qty <= EPSILON:
            return
        missing = _missing_inputs(txn, ccy, fx, p.missing)
        acb = p.remove(txn.account_id, sym, qty, comparable(p, txn.date))
        if not priced:
            report.issues.append(
                LedgerIssue(
                    txn.id,
                    txn.date,
                    f"Transfer of {txn.symbol} into a registered account is a deemed sale at market value — "
                    "add the price per unit to the transfer to include it in the tax report",
                    "transfer_to_registered_unpriced",
                    {"symbol": txn.symbol},
                )
            )
            return
        d = Disposition(
            txn.date,
            txn.account_id,
            txn.symbol,
            qty,
            qty * txn.price * (fx or 0.0),
            acb,
            ccy,
            fx,
            txn.id,
            "deemed",
            pool=p.symbol,
            missing=missing,
        )
        if d.gain < -EPSILON:
            d.denied, d.denied_reason = -d.gain, DENIED_REGISTERED
        report.dispositions.append(d)

    elif dst_taxable and not src_taxable:
        if not priced:
            report.issues.append(
                LedgerIssue(
                    txn.id,
                    txn.date,
                    f"Transfer of {txn.symbol} out of a registered account enters your cost base at market value — "
                    "add the price per unit to the transfer",
                    "transfer_from_registered_unpriced",
                    {"symbol": txn.symbol},
                )
            )
        # Unpriced: still add the units (so later sales aren't flagged as
        # oversells) but mark the pool incomplete, which keeps its sales out
        # of the yearly totals until the price is filled in.
        acquire(pool(sym), target, txn, txn.quantity * txn.price * (fx or 0.0), _missing_inputs(txn, ccy, fx))


# ── Superficial losses ────────────────────────────────────────────────────────


def _superficial_denial(
    d: Disposition,
    history: _PoolHistory,
    today: str,
    claims: _Claims,
    probe: bool = False,
) -> tuple[float, bool]:
    """Set the denied loss and return the taxable fraction of replacement purchases, and whether
    guessed sales' matches could change the denial.

    CRA's rule (Income Tax Act s.54, as applied in Folio S3-F4-C1 and the
    usual worked examples): a loss is superficial if you, or someone
    affiliated with you, acquire the same property in the 61-day window from
    30 days before to 30 days after the sale, *and* still hold it at the end
    of that window. When only some shares qualify, the denied part is

        loss x min(S, P, B) / S

    where S = units sold, P = units acquired in the window, and B = units
    held at the end of the window. Purchases count in *any* of your accounts,
    registered ones included. That's the classic trap: selling at a loss in
    a non-registered account and rebuying in your TFSA.

    "The same property" is every symbol in the sale's pool, whose ledger `history` replays, so
    buying the other listing of identical units counts, one unit for one.

    A split in the window changes what a unit is, so S, P and B are compared in
    post-split units and reported in the sold holding's units on the sale date.
    Each holding (one account's units of one listing) is converted by its own
    split rows (see `_split_events`), so one split recorded on different dates
    in two accounts, or on two linked lines, counts once. A holding with no row
    for a split held none when it happened: its purchases on or after the first
    recorded date of that split are taken as already in post-split units.

    Each purchased unit can replace a unit of only one loss sale. `claims` records how much of each
    purchase earlier loss sales of the pool matched; those units are left out of P here, and the
    units this sale matches are added (a `probe` records them as only possible). Purchases are
    matched in ledger order, and only the units still unmatched limit the denial
    (`acquired_in_window` still reports every unit bought in the window). If the denial would
    differ had the guessed sales matched otherwise, it's a guess too and the sale is marked
    incomplete. The taxable fraction returned stays pro-rated over every purchase in the window
    (see `_attach_denied_loss`).

    Affiliated persons (a spouse, a corporation you control) are outside
    MarketPulse's view, so a clean result here isn't proof: the report says so.
    """
    window = timedelta(days=SUPERFICIAL_WINDOW_DAYS)
    sale_day = date.fromisoformat(d.date)
    lo, hi = (sale_day - window).isoformat(), (sale_day + window).isoformat()
    cutoff = min(hi, today)
    # B is what each holding held at the end of day +30. The window may still be open, in which
    # case today's holdings are the best estimate and the row is marked provisional.
    held = history.held_on(cutoff)
    splits = history.splits_between(lo, hi)

    def post_split(holding: tuple[int, str], day: str, before_splits: bool = False) -> float:
        """Post-split units per unit of `holding` on `day`. `before_splits`: a purchase, which
        the ledger applies before a split row of its own holding on the same day."""
        factor = 1.0
        for e in splits:
            own = e.rows.get(holding)
            if own is None:
                pending = day < e.first
            else:
                pending = day < own or (day == own and before_splits)
            if pending:
                factor *= e.ratio
        return factor

    acquired = bought = taxable = 0.0  # unmatched units, all units, and all taxable units in the window
    more = less = 0.0  # unmatched units if the guessed sales matched none, or all they might
    more_inputs = less_inputs = _KNOWN
    purchases: list[tuple[Transaction, float, float]] = []  # row, its post-split units, units still unmatched
    for t, in_taxable in history.purchases_between(lo, hi):
        quantity = t.quantity * post_split((t.account_id, t.symbol), t.date, before_splits=True)
        used = claims.taken.get(id(t), 0.0)
        free = quantity * (1.0 - used)
        released, sources = claims.released.get(id(t), (0.0, _KNOWN))
        more += quantity * min(1.0, 1.0 - used + released)
        more_inputs |= sources
        possible, sources = claims.possible.get(id(t), (0.0, _KNOWN))
        less += quantity * max(0.0, 1.0 - used - possible)
        if free > 0:
            less_inputs |= sources
        purchases.append((t, quantity, free))
        acquired += free
        bought += quantity
        if in_taxable:
            taxable += quantity
    remaining = sum(q * post_split(holding, cutoff) for holding, q in held)

    sale_units = post_split((d.account_id, d.symbol), d.date)
    d.acquired_in_window = bought / sale_units
    d.held_after_window = remaining / sale_units
    d.window_open = hi > today
    unmatched = acquired / sale_units

    def denied_part(units: float) -> float:
        return min(d.quantity, units / sale_units, d.held_after_window) / d.quantity if d.quantity > EPSILON else 0.0

    fraction = denied_part(acquired)
    uncertain = False
    if not probe:
        for units, inputs in ((more, more_inputs), (less, less_inputs)):
            if abs(denied_part(units) - fraction) > EPSILON:
                uncertain = True
                d.complete = False
                d.missing |= inputs
    if fraction > EPSILON:
        d.denied = -d.gain * fraction
        d.denied_reason = DENIED_SUPERFICIAL
        # Record the replaced units against the earliest unmatched purchases.
        need = fraction * d.quantity * sale_units
        for t, quantity, free in purchases:
            take = min(free, need)
            if take > 0:
                claims.add(id(t), take / quantity, probe, d.missing)
                need -= take
    return (taxable / bought if unmatched > EPSILON or uncertain else 0.0), uncertain


@dataclass
class _Claims:
    """How much of each purchase row (by `id()`) loss sales have matched as replacement units."""

    taken: dict[int, float] = field(default_factory=dict)  # fraction matched to an earlier loss sale
    # Keep the missing inputs with each uncertain fraction. A later sale can
    # depend on the same purchase even when its own cost and rate are known.
    released: dict[int, tuple[float, _Missing]] = field(default_factory=dict)  # taken by a guessed loss
    possible: dict[int, tuple[float, _Missing]] = field(default_factory=dict)  # a guessed gain might match

    def add(self, purchase: int, part: float, possible: bool, missing: _Missing) -> None:
        if not possible:
            self.taken[purchase] = self.taken.get(purchase, 0.0) + part
        if missing:
            matches = self.possible if possible else self.released
            previous, sources = matches.get(purchase, (0.0, _KNOWN))
            matches[purchase] = previous + part, sources | missing


@dataclass
class _SplitEvent:
    """One split of a security, as recorded in each holding that held units when it happened."""

    ratio: float
    first: str  # the earliest date it was recorded
    rows: dict[tuple[int, str], str] = field(default_factory=dict)  # holding -> the date it was recorded there


def _split_events(applied: Sequence[Transaction]) -> list[_SplitEvent]:
    """Group split rows the ledger applied, in ledger order, into splits of the security.

    Brokers can post one split on different days, and each account (or linked line) records it
    on its own row. Rows of the same ratio on the same day in different holdings are one split,
    and repeated rows in one holding are successive splits, which compound. Each such group then
    joins the latest split of the same ratio first recorded at most 60 days earlier that none of
    its holdings has recorded yet; otherwise it starts a new split. Pairing same-day rows first
    keeps the result independent of the order of rows within a day."""
    events: list[_SplitEvent] = []
    for day, rows in groupby(applied, key=lambda t: t.date):
        same_day: list[tuple[float, set[tuple[int, str]]]] = []
        for t in rows:
            holding = (t.account_id, t.symbol)
            group = next((g for g in same_day if g[0] == t.ratio and holding not in g[1]), None)
            if group is None:
                group = (t.ratio, set())
                same_day.append(group)
            group[1].add(holding)
        earliest = (date.fromisoformat(day) - timedelta(days=2 * SUPERFICIAL_WINDOW_DAYS)).isoformat()
        for ratio, holdings in same_day:
            joinable = [e for e in events if e.ratio == ratio and e.first >= earliest and not holdings & e.rows.keys()]
            if joinable:
                event = max(joinable, key=lambda e: e.first)
            else:
                event = _SplitEvent(ratio, day)
                events.append(event)
            event.rows.update(dict.fromkeys(holdings, day))
    return events


@dataclass
class _PoolHistory:
    """One pool's own ledger, replayed once: what a disposition looks up about the days around it.

    A loss needs the purchases in its window, the units held at the end of it and the splits
    around it. Here each is a lookup by date, where replaying the pool's past for every sale made
    a long ledger's cost grow with the square of its length."""

    purchases: list[tuple[Transaction, bool]]  # in ledger order, and whether into a taxable account
    purchase_days: list[str]  # the date of each
    # By holding, sorted: the dates its units changed, and what it held at the end of each.
    units: list[tuple[tuple[int, str], list[str], list[float]]]
    splits: list[_SplitEvent]  # from the rows the ledger applied, not those where nothing was held
    staggered: list[_SplitEvent]  # see `_staggered_splits`

    def purchases_between(self, lo: str, hi: str) -> list[tuple[Transaction, bool]]:
        return self.purchases[bisect_left(self.purchase_days, lo) : bisect_right(self.purchase_days, hi)]

    def held_on(self, day: str) -> list[tuple[tuple[int, str], float]]:
        """What each holding still open at the end of `day` held then."""
        held = []
        for holding, days, units in self.units:
            i = bisect_right(days, day)
            if i and units[i - 1] > EPSILON:
                held.append((holding, units[i - 1]))
        return held

    def splits_between(self, lo: str, hi: str) -> list[_SplitEvent]:
        """Splits recorded anywhere between two dates. One can also have rows after `hi`."""
        return [e for e in self.splits if e.first <= hi and max(e.rows.values()) >= lo]


class _Histories:
    """Each pool's `_PoolHistory`, replayed the first time it's needed: a pool without a split, a
    loss or a guessed gain never is."""

    def __init__(
        self, ordered: Sequence[Transaction], accounts: dict[int, Account], identical: IdenticalProperty | None
    ) -> None:
        self._ordered, self._accounts, self._identical = ordered, accounts, identical
        self._found: dict[str, _PoolHistory] = {}
        self._split = {pool_symbol(t.symbol, identical) for t in ordered if t.type is TxnType.SPLIT}

    @cached_property
    def _rows(self) -> dict[str, list[Transaction]]:
        rows: dict[str, list[Transaction]] = defaultdict(list)
        for t in self._ordered:
            rows[pool_symbol(t.symbol, self._identical)].append(t)
        return rows

    def of(self, pool: str) -> _PoolHistory:
        if pool not in self._found:
            self._found[pool] = _pool_history(self._rows[pool], self._accounts)
        return self._found[pool]

    def staggered(self, pool: str) -> Sequence[_SplitEvent]:
        return self.of(pool).staggered if pool in self._split else ()


def _pool_history(rows: Sequence[Transaction], accounts: dict[int, Account]) -> _PoolHistory:
    """Replay one pool's rows, in ledger order."""
    state = LedgerState()
    applied: list[Transaction] = []
    # (split row in an empty holding, where its last units were acquired, the last day it held units)
    emptied: list[tuple[Transaction, tuple[str, int], str]] = []
    # Where each holding last went from none held to some: (date, same-day order), as `sort_key` orders
    # rows, since units that arrive on a split's date after the split rows are already post-split.
    opened: dict[tuple[int, str], tuple[str, int]] = {}
    last_held: dict[tuple[int, str], str] = {}
    units: dict[tuple[int, str], tuple[list[str], list[float]]] = {}

    def held(holding: tuple[int, str]) -> float:
        h = state.holdings.get(holding)
        return h.quantity if h is not None else 0.0

    for t in rows:
        holding = (t.account_id, t.symbol)
        touched = [holding] if t.target_account_id is None else [holding, (t.target_account_id, t.symbol)]
        before = [held(h) for h in touched]
        if t.type is TxnType.SPLIT:
            if before[0] > EPSILON:
                applied.append(t)
            elif holding in last_held:
                emptied.append((t, opened[holding], last_held[holding]))
        if before[0] > EPSILON:
            last_held[holding] = t.date
        _apply(state, t, accounts)
        for h, was in zip(touched, before, strict=True):
            now = held(h)
            if was <= EPSILON < now:
                opened[h] = sort_key(t)[:2]
            if now != was:
                days, quantities = units.setdefault(h, ([], []))
                if days and days[-1] == t.date:
                    quantities[-1] = now
                else:
                    days.append(t.date)
                    quantities.append(now)
    purchases = [(t, is_taxable(accounts.get(t.account_id))) for t in rows if t.type in (TxnType.BUY, TxnType.DRIP)]
    splits = _split_events(applied)
    return _PoolHistory(
        purchases,
        [t.date for t, _ in purchases],
        [(holding, *units[holding]) for holding in sorted(units)],
        splits,
        _staggered_splits(splits, emptied),
    )


def _staggered_splits(
    splits: Sequence[_SplitEvent], emptied: Sequence[tuple[Transaction, tuple[str, int], str]]
) -> list[_SplitEvent]:
    """The pool's splits recorded on more than one date: the only ones a disposition can fall between.

    The ledger ignores a split row in a holding with nothing held. One exception counts here: a
    holding that already held units when another holding recorded the split, and sold or moved
    them all before recording the split itself, held pre-split units when it disposed of them.
    That row (in `emptied`, see `_pool_history`) joins the split it belongs to, so the disposition
    is costed in comparable units."""
    events = [replace(e, rows=dict(e.rows)) for e in splits]  # `splits` keeps only the rows applied
    window = timedelta(days=2 * SUPERFICIAL_WINDOW_DAYS)
    for t, opened_on, held_on in emptied:
        holding = (t.account_id, t.symbol)
        earliest = (date.fromisoformat(t.date) - window).isoformat()
        joinable = [
            e
            for e in events
            if e.ratio == t.ratio
            and earliest <= e.first <= held_on
            and opened_on < (e.first, sort_key(t)[1])  # held units before the first posting applied
            and holding not in e.rows
        ]
        if joinable:
            max(joinable, key=lambda e: e.first).rows[holding] = t.date
    return [e for e in events if len(set(e.rows.values())) > 1]


def _pending_splits(events: Sequence[_SplitEvent], day: str) -> dict[tuple[int, str], float] | None:
    """Comparable (post-split) units per recorded unit of each holding still waiting on a split
    that another holding has already recorded, for a disposition on `day`.

    The ledger applies a split row before a sale or transfer on the same day, so a holding whose
    row is dated `day` is already in post-split units. A holding with no row for a split held none
    when it happened (as in `_superficial_denial`), so its units are post-split already."""
    scale: dict[tuple[int, str], float] = {}
    for e in events:
        if e.first > day:
            continue
        for holding, own in e.rows.items():
            if own > day:
                scale[holding] = scale.get(holding, 1.0) * e.ratio
    return scale or None


def _attach_denied_loss(d: Disposition, p: AcbPool, taxable_fraction: float) -> None:
    """Add a denied superficial loss to the cost of the replacement shares.

    The denied loss isn't gone: it goes into the ACB of the substituted
    property, so you get it back when those shares are sold. Two refinements:

    - If some of the replacement shares were bought in a registered account,
      that share of the denied loss is lost for good (a registered plan has no
      ACB to add it to). Taxable and registered purchases in the window are
      pro-rated by quantity. That's an approximation: CRA ties the denial to
      specific substituted shares, which a pooled model can't identify.
    - If the pool still holds shares after the sale (the replacement was
      bought *before* it), the amount is added now. Otherwise it waits in
      `pending_denied` and is added to the next taxable purchase.
    """
    carried = d.denied * taxable_fraction
    if carried <= EPSILON:
        return
    if p.quantity > EPSILON:
        p.acb += carried
    else:
        p.pending_denied += carried
    _flag_replacement_cost(p, d.missing)


def _carry_guessed_gain(
    d: Disposition,
    p: AcbPool,
    history: _PoolHistory,
    today: str,
    claims: _Claims,
) -> None:
    """Flag the replacement shares' cost when a sale's gain is only a guess.

    A sale missing an FX rate (on it, or on a purchase in its pool) may be a loss at the real
    rates even though the estimate shows none. If replacement units bought in a taxable account
    in the window would make that loss superficial, the denied part would go into their cost, so
    their cost, and the gain on selling them, are guesses too. A sale with no such replacement
    keeps its own `complete=False`. Either way, the units it may have matched are recorded as
    possible claims, which make a later loss that depends on them a guess too.
    """
    probe = replace(d)  # check the window without changing the row as reported
    taxable_fraction, _ = _superficial_denial(probe, history, today, claims, probe=True)
    if taxable_fraction <= EPSILON or min(probe.acquired_in_window, probe.held_after_window) <= EPSILON:
        return
    _flag_replacement_cost(p, d.missing)


def _flag_replacement_cost(p: AcbPool, missing: _Missing) -> None:
    """Mark the cost of replacement units a guess: the pool's if it holds any, else the next purchase's."""
    if p.quantity > EPSILON:
        p.missing |= missing
    else:
        p.pending_missing |= missing


# ── FX lookup from a daily series ─────────────────────────────────────────────


def fx_lookup(series: dict[str, dict[str, float]], base: str) -> FxLookup:
    """Build an FxLookup from daily closes: {currency: {iso_date: rate}}.

    Uses the most recent close on or before the requested day, so weekends
    and holidays take Friday's rate, the usual practice when no rate was
    published that day. (CRA prefers the Bank of Canada daily rate; Yahoo's
    close is typically within a few hundredths of a percent of it.)
    """
    base = base.upper()
    # Pre-sort each series once so every lookup is a binary search, not a scan.
    sorted_days = {ccy: sorted(closes) for ccy, closes in series.items()}

    def lookup(day: str, currency: str) -> float | None:
        if not currency or currency.upper() == base:
            return 1.0
        days = sorted_days.get(currency.upper())
        if not days:
            return None
        i = bisect_right(days, day)
        return series[currency.upper()][days[i - 1]] if i else None

    return lookup


# ── Specified foreign property (form T1135) ───────────────────────────────────
#
# A Canadian resident files form T1135 for any year in which the total *cost amount* of their
# specified foreign property was over $100,000 at any time. Under $250,000 all year, the
# simplified method is enough; at $250,000 or more at any point, the detailed one is needed.
# For shares and fund units the cost amount is the adjusted cost base, so the pools above
# already hold it: `foreign_property` watches them at the end of every ledger date.
#
# What counts is decided per symbol (`is_foreign_property`). Registered accounts never count;
# they are outside the pools to begin with. The thresholds are in Canadian dollars, so the
# Tracker hands `foreign_property` CAD rates whatever the base currency is.

T1135_THRESHOLD = 100_000.0  # file when the cost amount is over this at any time in the year
T1135_DETAILED_THRESHOLD = 250_000.0  # at or over this at any time: the detailed method

T1135_NOT_REQUIRED = "not_required"
T1135_SIMPLIFIED = "simplified"
T1135_DETAILED = "detailed"
T1135_UNDETERMINED = "undetermined"  # under the threshold, but an FX rate is missing
T1135_STATUS_LABELS = {
    T1135_NOT_REQUIRED: "T1135 not required (cost stayed at or under $100,000)",
    T1135_SIMPLIFIED: "T1135 likely required: simplified method (over $100,000, under $250,000 all year)",
    T1135_DETAILED: "T1135 likely required: detailed method (cost reached $250,000)",
    T1135_UNDETERMINED: "T1135 undetermined: an FX rate is missing, so the cost may be over $100,000",
}

# Yahoo suffixes of Canadian listings: TSX, TSX Venture, Cboe Canada (NEO) and the CSE.
CANADIAN_SUFFIXES = frozenset({"TO", "V", "NE", "CN"})
# Crypto and currency pairs (BTC-USD, ETH-CAD): not specified foreign property.
_PAIR = re.compile(r"-[A-Z]{3}$")
# Asset classes left out by default: crypto, and cash-like holdings such as money market funds.
_EXCLUDED_CLASSES = frozenset({AssetClass.CRYPTO, AssetClass.CASH})

FOREIGN_PROPERTY_NOTES = [
    "Estimate only, not tax advice: confirm with CRA's T1135 guide or a tax professional.",
    "Cost amount is your adjusted cost base in CAD, in non-registered accounts only.",
    "Foreign means listed outside Canada; `marketpulse asset foreign SYMBOL yes|no` corrects a symbol.",
]


def is_foreign_property(symbol: str, asset: Asset | None = None) -> bool:
    """Whether a symbol is specified foreign property, by where it is listed.

    An asset's `foreign_property` setting wins. Otherwise only market-priced symbols can be
    foreign: no Yahoo suffix (a US listing) or a non-Canadian one (.L, .DE, ...) is foreign,
    while .TO, .V, .NE and .CN listings are Canadian. That is why a Canadian-listed ETF holding
    US stocks doesn't count. Crypto, currency pairs, indices, cash-like, accrual-priced fixed-income and
    manually valued assets don't count unless set to.

    The listing is only a proxy for the issuer's residence: a US company's shares bought on
    the TSX are foreign property, and a Canadian company's bought in New York aren't. The
    per-asset setting is for those.
    """
    if asset is not None and asset.foreign_property is not None:
        return asset.foreign_property
    if asset is not None and (asset.kind is not AssetKind.MARKET or asset.asset_class in _EXCLUDED_CLASSES):
        return False
    sym = symbol.strip().upper()
    if not sym or sym.startswith("^") or "=" in sym or _PAIR.search(sym):
        return False
    _, dot, suffix = sym.rpartition(".")
    return not dot or suffix not in CANADIAN_SUFFIXES


@dataclass
class ForeignHolding:
    """One specified foreign property in one year. Amounts are cost amounts (ACB)."""

    symbol: str
    max_cost: float = 0.0  # the highest end-of-day cost during the year
    max_cost_date: str = ""  # the day it was first reached ("" if never held)
    year_end_cost: float = 0.0  # cost at the end of the year (or at `as_of` for the current year)
    gain: float = 0.0  # gain (loss) on the year's dispositions, as reported (complete ones only)
    dispositions: int = 0
    incomplete: bool = False  # an FX rate behind its cost or a disposition was missing


@dataclass
class ForeignPropertyYear:
    """Specified foreign property held in taxable accounts during one calendar year."""

    year: int
    as_of: str  # December 31, or today for a year still in progress
    currency: str = "CAD"  # the currency the amounts are in (the fx_on callback's)
    max_cost: float = 0.0  # the highest total end-of-day cost during the year
    max_cost_date: str = ""  # the day it was first reached ("" if nothing was held)
    year_end_cost: float = 0.0
    # True when an FX rate was missing: some cost is then left out, so totals may be too low.
    incomplete: bool = False
    holdings: list[ForeignHolding] = field(default_factory=list)

    @property
    def status(self) -> str:
        """Whether form T1135 looks required, and which method: one of the T1135_* values."""
        cost = round(self.max_cost, 2)  # to the cent, so float dust can't cross a threshold
        if cost >= T1135_DETAILED_THRESHOLD:
            return T1135_DETAILED
        if cost > T1135_THRESHOLD:
            return T1135_SIMPLIFIED
        return T1135_NOT_REQUIRED

    @property
    def label(self) -> str:
        """The assessment in words."""
        return T1135_STATUS_LABELS[self.assessment]

    @property
    def assessment(self) -> str:
        """`status`, or "undetermined" when it says not required but an FX rate is missing."""
        return T1135_UNDETERMINED if self.incomplete and self.status == T1135_NOT_REQUIRED else self.status

    @property
    def gain(self) -> float:
        return sum((h.gain for h in self.holdings), 0.0)


# End of one ledger date: {pool symbol: (cost, incomplete)} for every foreign pool still held.
_ForeignDay = tuple[str, dict[str, tuple[float, bool]]]


@dataclass
class _ForeignLedger:
    """One replay's worth of what `_foreign_year` needs for any year."""

    report: TaxReport
    days: list[_ForeignDay]  # oldest first
    dispositions: list[Disposition]  # of foreign property, in replay order
    guessed: dict[str, str]  # pool symbol -> the date its cost became a guess (see `_guessed_costs`)
    unknown_gain: set[int]  # dispositions (by position) whose gain rests on a guess


def _foreign_replay(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    assets: dict[str, Asset],
    fx_on: FxLookup,
    today: str,
    identical: IdenticalProperty | None = None,
    currency: str = "CAD",
) -> _ForeignLedger:
    """Replay the ledger once, recording the foreign pools at the end of every ledger date.

    Identical lines share a pool, so they are one holding, named and judged by the pool symbol."""
    verdicts: dict[str, bool] = {}

    def foreign(symbol: str) -> bool:
        if symbol not in verdicts:
            verdicts[symbol] = is_foreign_property(symbol, assets.get(symbol.upper()))
        return verdicts[symbol]

    # A pool changes only on the dates of its own entries; on others its last figures still hold.
    active: dict[str, set[str]] = defaultdict(set)
    for t in transactions:
        active[t.date].add(pool_symbol(t.symbol, identical))
    days: list[_ForeignDay] = []
    held: dict[str, tuple[float, bool]] = {}

    def observe(day: str, pools: dict[str, AcbPool]) -> None:
        nonlocal held
        changed = {s for s in active[day] if s in pools and foreign(s)}
        if changed:
            previous, held = held, {}
            for s, p in pools.items():  # in this order, so the totals add up the same way every day
                if s in changed:
                    if p.quantity > EPSILON:
                        held[s] = (p.acb, p.incomplete)
                elif s in previous:
                    held[s] = previous[s]
        days.append((day, held))

    report = compute(
        transactions, accounts, fx_on, today=today, on_day=observe, identical=identical, fx_currency=currency
    )
    dispositions = [d for d in report.dispositions if foreign(d.pool)]
    bought: dict[str, list[str]] = defaultdict(list)
    for t in transactions:
        if t.type in (TxnType.BUY, TxnType.DRIP) and is_taxable(accounts.get(t.account_id)):
            bought[pool_symbol(t.symbol, identical)].append(t.date)
    return _ForeignLedger(report, days, dispositions, *_guessed_costs(dispositions, bought))


def _guessed_costs(
    dispositions: Sequence[Disposition], bought: Mapping[str, list[str]]
) -> tuple[dict[str, str], set[int]]:
    """Which pools' costs became a guess and when, and the dispositions whose gain rests on one.
    `bought` has the dates of each pool's taxable purchases (and DRIPs).

    A sale with an FX rate missing (on it, or on a purchase behind it) has a guessed gain, so
    whether part of a loss was denied, and how much, is a guess too. A denied loss moves into
    the replacement shares' cost: when the sale's loss was denied, or it could have been (a
    taxable purchase within 30 days either side: what is still held at day 30 counts across
    every account, so a taxable lot sold before then can still take part of it), the symbol's
    cost and the gain on any later sale (in replay order) are incomplete from then on.
    Conservatively, this lasts even if the pool is later sold out and reopened. A loss denied
    on a move into a registered plan never enters taxable cost, so transfers don't count."""
    purchase_days = {pool: sorted(days) for pool, days in bought.items()}
    window = timedelta(days=SUPERFICIAL_WINDOW_DAYS)

    def could_be_superficial(d: Disposition) -> bool:
        days = purchase_days.get(d.pool, [])
        sold = date.fromisoformat(d.date)
        i = bisect_left(days, (sold - window).isoformat())
        return i < len(days) and days[i] <= (sold + window).isoformat()

    guessed: dict[str, str] = {}
    unknown_gain: set[int] = set()
    for i, d in enumerate(dispositions):
        if d.pool in guessed:
            unknown_gain.add(i)
        elif not d.complete and (d.superficial or (d.kind == "sale" and could_be_superficial(d))):
            guessed[d.pool] = d.date
    return guessed, unknown_gain


def _foreign_year(year: int, ledger: _ForeignLedger, today: str, currency: str) -> ForeignPropertyYear:
    days, guessed = ledger.days, ledger.guessed
    start, as_of = f"{year}-01-01", min(f"{year}-12-31", today)
    result = ForeignPropertyYear(year, as_of, currency)
    if start > as_of:
        return result  # a year that hasn't started: nothing has been held in it yet
    # What was held on January 1 is whatever the last earlier ledger date left behind.
    first = bisect_left(days, start, key=lambda d: d[0])
    timeline = [(start, days[first - 1][1])] if first else []
    timeline += days[first : bisect_right(days, as_of, key=lambda d: d[0])]

    holdings: dict[str, ForeignHolding] = {}
    for day, held in timeline:
        total = sum((cost for cost, _ in held.values()), 0.0)
        if total > result.max_cost + EPSILON:
            result.max_cost, result.max_cost_date = total, day
        for symbol, (cost, incomplete) in held.items():
            h = holdings.setdefault(symbol, ForeignHolding(symbol))
            if cost > h.max_cost + EPSILON or not h.max_cost_date:
                h.max_cost, h.max_cost_date = max(cost, h.max_cost), day
            h.incomplete |= incomplete or (symbol in guessed and guessed[symbol] <= day)
    final = timeline[-1][1] if timeline else {}
    for symbol, (cost, _) in final.items():
        holdings[symbol].year_end_cost = cost
    result.year_end_cost = sum((cost for cost, _ in final.values()), 0.0)
    for i, d in enumerate(ledger.dispositions):
        if start <= d.date <= as_of:
            h = holdings.setdefault(d.pool, ForeignHolding(d.pool))
            h.dispositions += 1
            if d.complete and i not in ledger.unknown_gain:
                h.gain += d.allowed_gain
            else:
                h.incomplete = True
    result.holdings = sorted(holdings.values(), key=lambda h: (-h.max_cost, h.symbol))
    result.incomplete = any(h.incomplete for h in result.holdings)
    return result


def foreign_property(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    assets: dict[str, Asset],
    fx_on: FxLookup,
    year: int,
    *,
    today: str | None = None,
    currency: str = "CAD",
    identical: IdenticalProperty | None = None,
) -> ForeignPropertyYear:
    """The cost of specified foreign property held during `year`, for form T1135.

    Replays the ledger through the same pooled ACB as `compute` (so registered accounts are
    left out and every purchase is converted at its own date's rate) and totals the foreign
    pools at the end of every day. `fx_on` must give rates in `currency`, which should be CAD
    because the T1135 thresholds are, and then recorded broker rates are used. A year still in
    progress runs to `today`.
    """
    today = today or date.today().isoformat()
    ledger = _foreign_replay(transactions, accounts, assets, fx_on, today, identical, currency)
    return _foreign_year(year, ledger, today, currency)


def foreign_property_years(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    assets: dict[str, Asset],
    fx_on: FxLookup,
    *,
    today: str | None = None,
    currency: str = "CAD",
    identical: IdenticalProperty | None = None,
) -> list[ForeignPropertyYear]:
    """`foreign_property` for every year in which foreign property was held or sold, newest
    first, from a single replay. Years holding none are left out."""
    today = today or date.today().isoformat()
    return _foreign_years(
        _foreign_replay(transactions, accounts, assets, fx_on, today, identical, currency), today, currency
    )


def compute_with_foreign_property(
    transactions: Sequence[Transaction],
    accounts: dict[int, Account],
    assets: dict[str, Asset],
    fx_on: FxLookup,
    *,
    today: str | None = None,
    identical: IdenticalProperty | None = None,
) -> tuple[TaxReport, list[ForeignPropertyYear]]:
    """`compute` and `foreign_property_years`, both in CAD, from a single replay."""
    today = today or date.today().isoformat()
    ledger = _foreign_replay(transactions, accounts, assets, fx_on, today, identical)
    return ledger.report, _foreign_years(ledger, today, "CAD")


def _foreign_years(ledger: _ForeignLedger, today: str, currency: str) -> list[ForeignPropertyYear]:
    days, dispositions = ledger.days, ledger.dispositions
    seen = [day for day, held in days if held and day <= today] + [d.date for d in dispositions if d.date <= today]
    if not seen:
        return []
    first, last = int(min(seen)[:4]), int(today[:4])
    found = (_foreign_year(y, ledger, today, currency) for y in range(last, first - 1, -1))
    return [y for y in found if y.holdings]
