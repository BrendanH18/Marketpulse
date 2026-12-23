"""Tracker: the single facade the CLI, TUI and menu bar talk to."""

from __future__ import annotations

import hashlib
import json
import sqlite3
from bisect import bisect_right
from collections.abc import Callable, Iterable
from contextlib import suppress
from dataclasses import dataclass, field, replace
from datetime import date, datetime, timedelta
from functools import cache, cached_property
from time import monotonic, time

from . import alerts as alerts_mod
from . import fmt, tax, taxplan
from .analytics import (
    Performance,
    TaxYear,
    capital_gains,
    external_flows,
    income_forecast,
    performance,
)
from .config import Config
from .db import Snapshot, Store, transactions_from
from .ledger import (
    CashFlow,
    Holding,
    InKindContribution,
    LedgerState,
    RoomFlow,
    RoomStatus,
    contribution_room,
    new_issues,
    replay,
    replay_by_day,
    room_flows,
    room_rate,
    sort_key,
    transaction_currency,
)
from .market import CachedMarket, MarketData, MarketError, epoch_seconds, positive
from .models import (
    Account,
    AccountType,
    Alert,
    AssetClass,
    AssetKind,
    CodedError,
    FxRates,
    Quote,
    Transaction,
    TxnType,
    guess_currency,
    parse_date,
    recorded_rate,
)
from .providers import make_fallback
from .tax import TaxReport
from .themes import resolve_palette
from .valuation import PortfolioView, build_view, market_symbols

LOSS_CHECK_FX_BUDGET = 3.0  # seconds; recording a purchase shouldn't wait long for exchange rates
FX_HISTORY_TTL = 600  # Mac refreshes use a new backend process each time.
SNAPSHOT_UNSAVED = "snapshot"  # the key in `PortfolioView.errors` when today's snapshot couldn't be saved


@dataclass(frozen=True)
class LedgerRead:
    """One read of the ledger and its replay, shared by everything computed from it.

    `version` and `restore_id` were read first, so anything derived from this read can tell whether
    another process has written to the ledger, or a restore has replaced it, since."""

    version: int  # `Store.data_version`
    restore_id: str
    rows: list[tuple]  # every transaction as stored (`Store.transaction_rows`), oldest first
    accounts: dict[int, Account]
    identical: dict[str, str]  # linked symbols (`Store.identical_property`)

    @cached_property
    def transactions(self) -> list[Transaction]:
        return transactions_from(self.rows)

    @cached_property
    def digest(self) -> str:
        """Changes whenever any field of any transaction does, or one is added or removed."""
        return hashlib.sha256(json.dumps(self.rows).encode()).hexdigest()

    @cached_property
    def state(self) -> LedgerState:
        return replay(self.transactions, self.accounts)

    @cached_property
    def flows(self) -> list[tuple[str, float, str]]:
        return external_flows(self.transactions, self.accounts)


@dataclass
class StripItem:
    symbol: str
    label: str
    quote: Quote | None


@dataclass
class BackfillDiagnostics:
    skipped_days: int = 0
    missing_prices: dict[str, list[str]] = field(default_factory=dict)
    missing_fx: dict[str, list[str]] = field(default_factory=dict)
    before_first_snapshot: list[str] = field(default_factory=list)


STRIP_LABELS = {
    "^GSPC": "S&P 500",
    "^IXIC": "Nasdaq",
    "^DJI": "Dow",
    "^GSPTSE": "TSX",
    "^RUT": "Russell",
    "^VIX": "VIX",
    "^TNX": "US 10Y",
    "USDCAD=X": "USD/CAD",
    "CADUSD=X": "CAD/USD",
    "BTC-USD": "Bitcoin",
    "ETH-USD": "Ether",
    "GC=F": "Gold",
    "CL=F": "Oil",
}


def _saved_rates(raw: str | None) -> tuple[str, float, dict[str, float]] | None:
    """A saved exchange-rate history: its first day, when it was fetched, and the rates by day. None
    when there's none, or any of it is damaged: it's fetched again rather than converting at a guess."""
    try:
        saved = json.loads(raw or "null")
        start, fetched_at, rates = saved["start"], epoch_seconds(saved["fetched_at"]), saved["closes"]
    except (KeyError, TypeError, ValueError):
        return None
    if not isinstance(start, str) or fetched_at is None or not isinstance(rates, dict):
        return None
    closes = {}
    for day, value in rates.items():
        rate = positive(value)
        if rate is None:
            return None
        closes[day] = rate
    return start, fetched_at, closes


class Tracker:
    def __init__(self, store: Store, market: MarketData, config: Config):
        self.store = store
        self.market = market
        self.config = config

    @classmethod
    def open(cls, config: Config | None = None, *, backup: bool = True) -> Tracker:
        config = config or Config.load()
        store = Store.open_default(backup=backup)
        return cls(store, MarketData(store=store, fallback=make_fallback(config)), config)

    def offline(self) -> Tracker:
        """This tracker on the prices already saved, so that nothing it does waits for the network."""
        if self.market.offline:
            return self
        return Tracker(self.store, CachedMarket(store=self.store, fallback=self.market.fallback), self.config)

    @property
    def base(self) -> str:
        return self.config.base_currency.upper()

    # ── symbols & currencies ──────────────────────────────────────────────────

    def resolve_currency(self, symbol: str, account: Account) -> tuple[str, Quote | None]:
        """Currency for a new trade: asset override, live listing, then a suffix guess."""
        if not symbol:
            return account.currency, None
        asset = self.store.assets().get(symbol.upper())
        if asset and asset.currency:
            return asset.currency, None
        if asset and asset.kind is not AssetKind.MARKET:
            return account.currency, None
        try:
            q = self.market.quote(symbol)
            return q.currency, q
        except MarketError:
            return guess_currency(symbol, account.currency), None

    def transaction_currency(self, txn: Transaction) -> str:
        if txn.currency:
            return txn.currency
        acct = self.store.get_account(txn.account_id)
        if acct is None:
            raise ValueError("Unknown account.")
        if txn.type is TxnType.ACB_INCREASE:
            key = sort_key(txn)
            earlier = [t for t in self.store.transactions(symbol=txn.symbol) if sort_key(t) < key]
            holding = replay(earlier, self.store.account_map()).holdings.get((txn.account_id, txn.symbol))
            if holding is not None:
                return holding.currency
            return transaction_currency(txn, {acct.saved_id: acct})
        return self.resolve_currency(txn.symbol, acct)[0]

    def add_transaction(self, txn: Transaction, *, restore_id: str | None = None) -> Transaction:
        """Record `txn`. A caller that looked up its account or holdings first passes the
        `store.restore_id` it read before doing so, so a restore since then refuses the save."""
        if restore_id is None:
            restore_id = self.store.restore_id
        # Replay sorts by the date text, so the checks below need the stored ISO form.
        txn.date = parse_date(txn.date)
        # May fetch a quote, so it stays outside the write lock below.
        txn.currency = self.transaction_currency(txn)
        txn.validate()
        txn.check_fx_rate()
        # The checks and the write hold the write lock together: no restore (or sale in another
        # window) can land between them.
        with self.store.atomic():
            self._refuse_if_restored(restore_id)
            # Holdings, and whether an entry adds up, depend only on the entries for its own symbol.
            history = self.store.transactions(symbol=txn.symbol) if txn.symbol else []
            if txn.type in (TxnType.SELL, TxnType.TRANSFER, TxnType.SPLIT, TxnType.ACB_INCREASE) or (
                txn.type in (TxnType.BUY, TxnType.DRIP)
                and any(t.type is TxnType.ACB_INCREASE and t.date >= txn.date for t in history)
            ):
                # Replay checks holdings at the entry's own date and reports any later entry
                # that would stop adding up. Give the probe the same relative order as the saved row.
                probe_id = max((t.id or 0 for t in history), default=0) + 1
                self._refuse_new_issues(history, [*history, replace(txn, id=probe_id)], probe_id, "recorded")
            if txn.type in (TxnType.DRIP, TxnType.ROC):
                # Both change the cost base, which is kept in the holding's own currency.
                h = replay(history, self.store.account_map()).holdings.get((txn.account_id, txn.symbol))
                if h and h.currency and h.currency != txn.currency:
                    raise ValueError(
                        f"{txn.symbol} is held in {h.currency} in this account, so enter this "
                        f"{'DRIP' if txn.type is TxnType.DRIP else 'return of capital'} in {h.currency}."
                    )
            return self.store.add_transaction(txn)

    def update_transaction(
        self,
        txn: Transaction,
        *,
        restore_id: str | None = None,
        revision: str | None = None,
        fx_rate_given: bool = False,
    ) -> Transaction:
        """Replace the stored transaction `txn.id` with `txn`. A blank currency is resolved as for
        a new entry. Refused if the ledger would then have an entry it can't apply (a sale of more
        than was held at the time) that it could apply before; problems already there don't block it.
        `restore_id` works as for `add_transaction`: read it before looking the transaction up.
        `revision`, the stored entry's `Transaction.revision` as the caller saw it, refuses the
        change if the entry has changed, or the ledger was restored, since. A recorded FX rate can't
        stay on an entry whose currency changes unless `fx_rate_given` says the caller entered it
        for the new currency (equal to the stored one by chance)."""
        if restore_id is None:
            restore_id = self.store.restore_id
        txn_id = txn.saved_id
        # Replay sorts by the date text, so it must already be in the stored ISO form.
        txn.date = parse_date(txn.date)
        txn.currency = self.transaction_currency(txn)
        txn.validate()
        txn.check_fx_rate()
        with self.store.atomic():
            self._refuse_if_restored(restore_id, retry="try again")
            if self.store.get_account(txn.account_id) is None:
                raise ValueError("Unknown account.")
            before = self._stored(txn_id, revision, txn.symbol)
            stored = next(t for t in before if t.id == txn_id)
            carried = stored.fx_rate is not None and txn.fx_rate == stored.fx_rate and not fx_rate_given
            if carried and txn.currency != stored.currency:
                # A recorded rate is per unit of the entry's currency, so it can't follow it to another one.
                raise CodedError(
                    f"Transaction #{txn_id} has an FX rate for {stored.currency}, and this edit changes its "
                    f"currency to {txn.currency}. Enter a new rate, or remove it.",
                    "fx_rate_currency_changed",
                    {"from": stored.currency, "to": txn.currency},
                )
            self._refuse_new_issues(before, [txn if t.id == txn_id else t for t in before], txn_id, "saved")
            self.store.update_transaction(txn)
        return txn

    def update_account(self, account: Account, *, restore_id: str | None = None, revision: str | None = None) -> None:
        """Save `account` over the stored row with its id. `restore_id` and `revision` (the stored
        account's `Account.revision` as the caller saw it) work as for `update_transaction`, so an
        account changed elsewhere, or replaced by a restore, is never overwritten."""
        if restore_id is None:
            restore_id = self.store.restore_id
        with self.store.atomic():
            self._refuse_if_restored(restore_id, retry="try again")
            stored = self.store.get_account(account.saved_id)
            if stored is None:
                raise ValueError(f"No account #{account.saved_id}. It may have been deleted in another window.")
            if revision is not None and stored.revision(self.store.restore_id) != revision:
                raise ValueError(
                    f"{stored.name} has changed since it was loaded, perhaps in another window. "
                    "Nothing was changed. Check it and try again."
                )
            self.store.update_account(account)

    def delete_transaction(self, txn_id: int, *, restore_id: str | None = None, revision: str | None = None) -> None:
        """Delete a transaction, unless that leaves a later entry the ledger can't apply (a sale of
        shares the deleted purchase provided). `restore_id` and `revision` work as for
        `update_transaction`."""
        if restore_id is None:
            restore_id = self.store.restore_id
        with self.store.atomic():
            self._refuse_if_restored(restore_id, "deleted", "try again")
            before = self._stored(txn_id, revision)
            self._refuse_new_issues(before, [t for t in before if t.id != txn_id], txn_id, "deleted")
            self.store.delete_transaction(txn_id)

    def _refuse_if_restored(self, restore_id: str, done: str = "saved", retry: str = "enter it again") -> None:
        if self.store.restored_since(restore_id):
            # Anything looked up before the restore may now be a different row, or gone.
            raise ValueError(
                f"The portfolio was restored from a backup while this was being {done}, so it wasn't "
                f"{done}. Check the portfolio and {retry}."
            )

    def _stored(self, txn_id: int, revision: str | None, *symbols: str) -> list[Transaction]:
        """The entries that decide whether a change to `txn_id` adds up, after checking it's saved and
        still at `revision`: those for its own symbol and for `symbols`, such as the one an edit gives it.
        No entry spans two symbols, and `new_issues` replays each symbol on its own."""
        stored = self.store.get_transaction(txn_id)
        if stored is None:
            raise ValueError(f"No transaction #{txn_id}. It may have been deleted in another window.")
        if revision is not None and stored.revision(self.store.restore_id) != revision:
            raise ValueError(
                f"Transaction #{txn_id} has changed since it was loaded, perhaps in another window. "
                "Nothing was changed. Check it and try again."
            )
        found = [] if stored.symbol else [stored]  # cash entries can't break one another
        for symbol in sorted({stored.symbol, *symbols} - {""}):
            found += self.store.transactions(symbol=symbol)
        return found

    def _refuse_new_issues(
        self, before: list[Transaction], after: list[Transaction], changed_id: int, verb: str
    ) -> None:
        # Replay judges every entry at its own date, so this also catches a backdated change that
        # breaks a later sale, which a check against today's holdings would miss.
        new = new_issues(before, after, self.store.account_map())
        if not new:
            return
        issue = new[0]
        if issue.txn_id == changed_id and verb == "recorded" and issue.code == "sell_exceeds_held":
            held = float(issue.args["held"])
            raise ValueError(
                f"Cannot sell {fmt.qty(float(issue.args['quantity']))} {issue.args['symbol']} — "
                f"only {fmt.qty(held)} held in this account on {issue.date}."
            )
        if issue.txn_id == changed_id:
            message = issue.message
            if not message[:2].isupper():  # "ACB increase…" keeps its capitals
                message = message[0].lower() + message[1:]
            raise ValueError(f"Not {verb}: on {issue.date}, {message}.")
        raise ValueError(
            f"Not {verb}: transaction #{issue.txn_id} on {issue.date} would no longer add up "
            f"({issue.message}). Change or delete that one first."
        )

    # ── valuation ─────────────────────────────────────────────────────────────

    def read_ledger(self) -> LedgerRead:
        store = self.store  # arguments are read in this order
        return LedgerRead(
            store.data_version,
            store.restore_id,
            store.transaction_rows(),
            store.account_map(),
            store.identical_property(),
        )

    @staticmethod
    def currencies(ledger: LedgerRead, quotes: Iterable[Quote] = ()) -> set[str]:
        """Every currency a valuation converts."""
        state = ledger.state
        currencies = {h.currency for h in state.open_holdings()} | {q.currency for q in quotes}
        currencies |= {ccy for (_, ccy) in state.cash_balances()} | {r.currency for r in state.realized}
        currencies |= {i.currency for i in state.income}
        return currencies | {c for _, _, c in ledger.flows}

    def refresh_symbols(self, ledger: LedgerRead) -> list[str]:
        """What a refresh asks the quote provider for, holdings first: market-priced holdings,
        exchange rates, the watchlist and active alerts. A listing in a currency the ledger doesn't
        use adds its exchange rate once the listing's quote is in."""
        base = self.base
        currencies = sorted({c.upper() for c in self.currencies(ledger) if c and c.upper() != base})
        return [
            *market_symbols(ledger.state.symbols(), self.store.assets()),
            *(f"{c}{base}=X" for c in currencies),
            *self.store.watchlist(),
            *sorted({a.symbol for a in self.store.alerts(active_only=True)}),
        ]

    def valuation(
        self,
        *,
        use_cache: bool = True,
        record: bool = True,
        account_id: int | None = None,
        ledger: LedgerRead | None = None,
    ) -> PortfolioView:
        """Today's portfolio. `ledger` reuses a read the caller already made. A snapshot that can't
        be saved (a full disk, or another process holding the ledger) is an error on the view, which
        is worth showing all the same."""
        ledger = ledger or self.read_ledger()
        state, accounts = ledger.state, ledger.accounts
        assets = self.store.assets()
        symbols = market_symbols(state.symbols(), assets)
        quotes, errors = self.market.quotes(symbols, use_cache=use_cache) if symbols else ({}, {})
        currencies = self.currencies(ledger, quotes.values())
        fx, fx_errors = self.market.fx_rates(currencies, self.base)
        errors.update({f"FX {k}": v for k, v in fx_errors.items()})
        view = build_view(state, accounts, assets, quotes, fx, errors=errors, account_id=account_id)
        view.flows = ledger.flows
        # Leaving out an archived account's holdings would record a fake drop in value.
        complete = not view.stale and not view.excluded and not view.archived_with_value
        if record and account_id is None and view.positions and complete:
            try:
                with self.store.optional(), self.store.transaction():
                    # A restore while quotes loaded replaced the ledger this view describes; recording
                    # it would also carry its contributions into later snapshots.
                    if not self.store.restored_since(ledger.restore_id):
                        self.record_snapshot(view, fx, ledger.flows)
            except sqlite3.Error as e:
                view.errors[SNAPSHOT_UNSAVED] = f"Today's snapshot wasn't saved: {e}"
        return view

    def flows_base(self, fx: FxRates, flows: list[tuple[str, float, str]] | None = None) -> list[tuple[str, float]]:
        """External flows converted at today's spot rate (a constant-FX view, used for XIRR).

        Snapshot `contributions` convert each flow at the rate on its own date instead,
        so `Performance.net_contributions` can differ slightly from the latest snapshot.
        `flows` reuses the ones the caller already has.
        """
        if flows is None:
            flows = external_flows(self.store.transactions(), self.store.account_map())
        out = []
        for d, amount, ccy in flows:
            v = fx.convert(amount, ccy)
            if v is not None:
                out.append((d, v))
        return out

    def record_snapshot(
        self, view: PortfolioView, fx: FxRates, flows: list[tuple[str, float, str]] | None = None
    ) -> None:
        """Upsert today's snapshot, unless a rate it needs is missing."""
        if snapshot := self.todays_snapshot(view, fx, flows):
            self.store.upsert_snapshot(snapshot)

    def todays_snapshot(
        self, view: PortfolioView, fx: FxRates, flows: list[tuple[str, float, str]] | None = None
    ) -> Snapshot | None:
        """What `record_snapshot` saves for `view`.

        `contributions` is cumulative money in, each flow converted at the FX rate of
        its own day, so consecutive snapshots differ only by that day's real flows
        (which is what time-weighted returns strip out). We extend the most recent
        earlier snapshot with the flows since then at today's spot; only the very first
        snapshot converts the whole history at spot. Back-dated entries before that
        snapshot are picked up by `backfill`.
        """
        today = date.today().isoformat()
        if flows is None:
            flows = external_flows(self.store.transactions(), self.store.account_map())
        prev = self.store.latest_snapshot(before=today)
        if prev is not None and prev.currency == view.base:
            newer = [(a, c) for d, a, c in flows if d > prev.date]
            converted = [fx.convert(a, c) for a, c in newer]
            if any(v is None for v in converted):
                return None  # a rate is missing: don't write a snapshot we know is wrong
            # (the `is not None` filter is a no-op after the check above; it tells the type checker)
            contributions = prev.contributions + sum(v for v in converted if v is not None)
        else:
            contributions = sum(a for _, a in self.flows_base(fx, flows))
        detail = {
            "accounts": {b.label: round(b.value, 2) for b in view.by_account},
            "classes": {b.key: round(b.value, 2) for b in view.by_class},
        }
        return Snapshot(today, view.net_worth, view.invested + view.cash_total, contributions, view.base, detail)

    def performance(self, view: PortfolioView) -> Performance:
        snaps = [(s.date, s.net_worth, s.contributions) for s in self.store.snapshots() if s.currency == view.base]
        return performance(view, self.flows_base(view.fx, view.flows), snaps)

    # ── quotes for watchlist & market strip ───────────────────────────────────

    def watchlist_quotes(self, *, use_cache: bool = True) -> tuple[list[str], dict[str, Quote], dict[str, str]]:
        symbols = self.store.watchlist()
        quotes, errors = self.market.quotes(symbols, use_cache=use_cache) if symbols else ({}, {})
        return symbols, quotes, errors

    def market_strip(self, *, use_cache: bool = True) -> list[StripItem]:
        symbols = self.config.market_strip
        quotes, _ = self.market.quotes(symbols, use_cache=use_cache) if symbols else ({}, {})
        return [StripItem(s, STRIP_LABELS.get(s.upper(), s.upper()), quotes.get(s.upper())) for s in symbols]

    # ── alerts ────────────────────────────────────────────────────────────────

    def split_alert_quotes(self, quotes: dict[str, Quote]) -> tuple[dict[str, Quote], list[str]]:
        """Prices already available for active alerts, and the symbols still to fetch."""
        symbols = {a.symbol for a in self.store.alerts(active_only=True)}
        return {s: quotes[s] for s in symbols if s in quotes}, sorted(symbols - quotes.keys())

    def check_alerts(
        self, quotes: dict[str, Quote] | None = None, *, notify: bool = True, fetch_missing: bool = True
    ) -> list[Alert]:
        """With fetch_missing=False, evaluate only the supplied quotes, even if a lookup failed."""
        if fetch_missing:
            quotes, missing = self.split_alert_quotes(quotes or {})
            if missing:
                fetched, _ = self.market.quotes(missing)
                quotes.update(fetched)
        if not quotes:
            return []
        # A pause/edit may land while prices are fetched. Evaluate current rows
        # under the write lock so a stale copy cannot reactivate or overwrite it.
        with self.store.optional(), self.store.atomic():
            active = self.store.alerts(active_only=True)
            fired, changed = alerts_mod.evaluate(active, quotes)
            for a in changed:
                self.store.update_alert(a)
        if notify:
            for a in fired:
                q = quotes[a.symbol]
                alerts_mod.notify(
                    "MarketPulse alert",
                    f"{q.symbol} {fmt.price(q.price)} {q.currency}  {fmt.arrow(q.change)} {fmt.pct(q.change_pct)}",
                    subtitle=a.note or a.describe(),
                )
        return fired

    # ── history backfill ──────────────────────────────────────────────────────

    def backfill(self, progress: Callable[[str], None] | None = None) -> int:
        """Rebuild daily net-worth snapshots from the ledger and historical closes."""
        return len(self.rebuild_history(progress))

    def rebuild_history(
        self,
        progress: Callable[[str], None] | None = None,
        *,
        write: bool = True,
        diagnostics: BackfillDiagnostics | None = None,
    ) -> list[Snapshot]:
        """Return the rebuilt snapshots in date order, optionally without saving them."""
        restore_id = self.store.restore_id
        txns = self.store.transactions()
        if not txns:
            return []
        say = progress or (lambda _msg: None)
        accounts = self.store.account_map()
        assets = self.store.assets()
        base = self.base
        start = min(t.date for t in txns)
        full = replay(txns, accounts)
        # Past days include accounts archived since (they were part of net worth then), so an
        # archived account that still holds something would make the rebuilt series disagree
        # with today's totals, which leave it out. Same rule as live snapshots: pause until resolved.
        archived = {i for i, a in accounts.items() if a.archived}
        holding = {accounts[h.account_id].name for h in full.open_holdings() if h.account_id in archived}
        holding |= {accounts[a].name for (a, _) in full.cash_balances() if a in archived and accounts[a].track_cash}
        if holding:
            raise ValueError(
                f"Archived account {', '.join(sorted(holding))} still holds investments or cash. "
                "Move or sell them, or unarchive the account, then rebuild history."
            )

        market_syms = market_symbols((t.symbol for t in txns), assets)
        closes: dict[str, dict[str, float]] = {}
        listing_ccy: dict[str, str] = {}
        for i, sym in enumerate(market_syms, 1):
            say(f"prices {i}/{len(market_syms)}  {sym}")
            try:
                closes[sym], listing_ccy[sym] = self.market.daily_closes(sym, start)
            except MarketError:
                closes[sym] = {}

        flows = external_flows(txns, accounts)  # sorted by date
        ccys = {h.currency for h in full.holdings.values()} | set(listing_ccy.values())
        ccys |= {ccy for (_, ccy) in full.cash} | {c for _, _, c in flows}
        fx_hist: dict[str, dict[str, float]] = {}
        for ccy in sorted(c for c in ccys if c and c != base):
            say(f"fx {ccy}/{base}")
            try:
                fx_hist[ccy], _ = self.market.daily_closes(f"{ccy}{base}=X", start)
            except MarketError:
                fx_hist[ccy] = {}

        first_flow: dict[str, str] = {}
        if diagnostics is not None:
            for day, _, ccy in flows:
                first_flow.setdefault(ccy, day)
        last_px: dict[str, float] = {}
        last_fx: dict[str, float] = {base: 1.0}
        snaps: list[Snapshot] = []
        contributions = 0.0
        pending = 0  # index of the first flow not yet converted
        entry_days = sorted(t.date for t in txns)
        entered = 0  # how many entries the day being rebuilt already includes
        holdings: list[Holding] = []
        balances: dict[tuple[int, str], float] = {}
        say("replaying ledger")
        for iso, state in replay_by_day(txns, accounts, start, date.today().isoformat()):
            if entered < len(entry_days) and entry_days[entered] <= iso:
                # What's held only changes on a day with entries; most days have none.
                entered = bisect_right(entry_days, iso, lo=entered)
                holdings, balances = state.open_holdings(), state.cash_balances()
            for sym, series in closes.items():
                if iso in series:
                    last_px[sym] = series[iso]
            for ccy, series in fx_hist.items():
                if iso in series:
                    last_fx[ccy] = series[iso]
            value = book = 0.0
            complete = True
            missing_prices: set[str] | None = set() if diagnostics is not None else None
            missing_fx: set[str] | None = set() if diagnostics is not None else None
            # Each flow converts at the rate in force on its own day; if that rate isn't
            # known yet the day is incomplete and the flow waits for the next rate.
            while pending < len(flows) and flows[pending][0] <= iso:
                _, amount, ccy = flows[pending]
                rate = last_fx.get(ccy)
                if rate is None:
                    complete = False
                    if missing_fx is not None:
                        # The first blocked flow stops calculation. Report every due currency with no rate.
                        missing_fx.update(c for c, day in first_flow.items() if day <= iso and c not in last_fx)
                    break
                contributions += amount * rate
                pending += 1
            for h in holdings:
                rate = last_fx.get(h.currency)
                asset = assets.get(h.symbol)
                kind = asset.kind if asset else AssetKind.MARKET
                if kind is AssetKind.MARKET:
                    px = last_px.get(h.symbol)
                    if missing_prices is not None and px is None:
                        missing_prices.add(h.symbol)
                    lc = listing_ccy.get(h.symbol, h.currency)
                    if lc != h.currency:
                        lr = last_fx.get(lc)
                        if missing_fx is not None and lr is None:
                            missing_fx.add(lc)
                        if px is not None:
                            if missing_fx is not None and rate == 0:
                                missing_fx.add(h.currency)
                            px = px * lr / rate if lr is not None and rate else None
                elif kind is AssetKind.FIXED_INCOME:
                    assert asset is not None  # only an Asset can make the kind FIXED_INCOME
                    purchase = asset.accrual_factor(h.first_date) if h.first_date else 1.0
                    px = h.avg_cost / purchase * asset.accrual_factor(iso) if purchase else h.avg_cost
                elif kind is AssetKind.MANUAL:
                    marked = state.valuations.get(h.symbol)
                    px = marked[1] if marked else h.avg_cost
                else:
                    px = 1.0
                if missing_fx is not None and rate is None:
                    missing_fx.add(h.currency)
                if px is None or rate is None:
                    complete = False
                    continue
                value += h.quantity * px * rate
                book += h.book * rate
            for (acct_id, ccy), amount in balances.items():
                acct = accounts.get(acct_id)
                if not acct or not acct.track_cash:
                    continue
                rate = last_fx.get(ccy)
                if rate is None:
                    complete = False
                    if missing_fx is not None:
                        missing_fx.add(ccy)
                    continue
                value += amount * rate
                book += amount * rate
            if complete and (value > 0 or snaps):
                snaps.append(Snapshot(iso, value, book, contributions, base, {"backfilled": True}))
            elif diagnostics is not None:
                diagnostics.skipped_days += 1
                if complete:
                    diagnostics.before_first_snapshot.append(iso)
                for sym in sorted(missing_prices or ()):
                    diagnostics.missing_prices.setdefault(sym, []).append(iso)
                for ccy in sorted(missing_fx or ()):
                    diagnostics.missing_fx.setdefault(f"{ccy}/{base}", []).append(iso)
        if write:
            with self.store.transaction():
                if self.store.restored_since(restore_id):
                    return []  # rebuilt from a ledger a restore has since replaced
                self.store.upsert_snapshots(snaps)
        return snaps

    # ── income, tax, room ─────────────────────────────────────────────────────

    def trailing_dividends(self, symbols: list[str]) -> dict[str, float]:
        out = {}
        for sym in symbols:
            try:
                out[sym] = sum(a for _, a in self.market.dividends(sym, "1y"))
            except MarketError:
                continue
        return out

    def income_forecast(self, view: PortfolioView):
        syms = sorted(
            {
                p.symbol
                for p in view.positions
                if p.kind is AssetKind.MARKET and p.asset_class in (AssetClass.EQUITY, AssetClass.ETF, AssetClass.FUND)
            }
        )
        return income_forecast(view, self.trailing_dividends(syms))

    def tax_years(self, *, ledger: LedgerRead | None = None) -> tuple[list[TaxYear], TaxReport]:
        """Capital gains by year, plus the full report (issues, open pools). `ledger` reuses a
        read the caller already made, here and in the reports below."""
        ledger = ledger or self.read_ledger()
        txns, accounts = ledger.transactions, ledger.accounts
        fx = self._tax_fx(txns, accounts, self.base)
        report = tax.compute(txns, accounts, fx, identical=ledger.identical, fx_currency=self.base)
        return self._by_year(report), report

    def _by_year(self, report: TaxReport) -> list[TaxYear]:
        return capital_gains(report, inclusion_rate=self.config.capital_gains_inclusion)

    def tax_years_and_foreign_property(
        self, ledger: LedgerRead
    ) -> tuple[list[TaxYear], TaxReport, list[tax.ForeignPropertyYear]]:
        """`tax_years` and every year of `foreign_property`. With a CAD base currency both are in
        CAD, so one look at the exchange rates and one replay give them together."""
        if self.base != "CAD":
            return *self.tax_years(ledger=ledger), self.foreign_property(ledger=ledger)
        txns, accounts = ledger.transactions, ledger.accounts
        fx = self._tax_fx(txns, accounts, "CAD")
        report, foreign = tax.compute_with_foreign_property(
            txns, accounts, self.store.assets(), fx, identical=ledger.identical
        )
        return self._by_year(report), report, foreign

    def foreign_property(
        self, year: int | None = None, *, ledger: LedgerRead | None = None
    ) -> list[tax.ForeignPropertyYear]:
        """Specified foreign property cost for form T1135: `year`'s, or every year's, newest first.

        Always in CAD, whatever the base currency, because the T1135 thresholds are.
        """
        ledger = ledger or self.read_ledger()
        txns, accounts, identical = ledger.transactions, ledger.accounts, ledger.identical
        fx = self._tax_fx(txns, accounts, "CAD")
        assets = self.store.assets()
        if year is not None:
            return [tax.foreign_property(txns, accounts, assets, fx, year, identical=identical)]
        return tax.foreign_property_years(txns, accounts, assets, fx, identical=identical)

    def tax_plan(
        self, *, fx_budget: float | None = None, ledger: LedgerRead | None = None, report: TaxReport | None = None
    ) -> taxplan.TaxPlan:
        """What selling each taxable holding today would do to this year's gains. Records nothing.

        `fx_budget` caps the seconds spent fetching historical rates; a cost whose rate it
        didn't reach is unknown. `report` is `tax_years`' own on `ledger`, if the caller has it."""
        ledger = ledger or self.read_ledger()
        view = self.valuation(record=False, ledger=ledger)
        txns, accounts = ledger.transactions, ledger.accounts
        # A report that knew every rate lends its own. Looked up again, one could be missing now (the
        # saved ones expire), and the plan would set a report with rates against one without.
        known = report.fx_on if report is not None and not report.rate_unknown else None
        return taxplan.plan(
            txns,
            accounts,
            view.positions,
            known or self._tax_fx(txns, accounts, self.base, budget=fx_budget),
            base=self.base,
            today=date.today().isoformat(),
            identical=ledger.identical,
            known=report,
        )

    def losses_cancelled(self, purchase: Transaction) -> list[tax.Disposition]:
        """Recent losses the saved `purchase` makes superficial."""
        accounts, identical = self.store.account_map(), self.store.identical_property()
        pool = tax.pool_symbol(purchase.symbol, identical)
        symbols = {purchase.symbol, pool, *(symbol for symbol, linked in identical.items() if linked == pool)}
        same = [t for symbol in symbols for t in self.store.transactions(symbol=symbol)]
        rates = cache(lambda: self._tax_fx(same, accounts, self.base, budget=LOSS_CHECK_FX_BUDGET))
        return taxplan.losses_cancelled(
            same,
            accounts,
            purchase,
            lambda day, currency: rates()(day, currency),
            today=date.today().isoformat(),
            identical=identical,
            fx_currency=self.base,
        )

    def _tax_fx(
        self, txns: list[Transaction], accounts: dict[int, Account], base: str, *, budget: float | None = None
    ) -> tax.FxLookup:
        """Trade-date FX into `base` for the tax engine.

        Every foreign-currency transaction that touches a taxable account needs its own day's
        rate (purchases as well as sales), so a daily series is fetched for each such currency
        from a week before the earliest one. The extra week covers a first trade on a Monday or
        just after a holiday, which takes the previous close. A transaction with a recorded rate
        that converts into `base` needs no lookup.
        """
        relevant = [
            t
            for t in txns
            if t.symbol
            and recorded_rate(t, transaction_currency(t, accounts), base) is None
            and (
                tax.is_taxable(accounts.get(t.account_id))
                or (t.target_account_id is not None and tax.is_taxable(accounts.get(t.target_account_id)))
            )
        ]
        dated = ((t.date, transaction_currency(t, accounts)) for t in relevant)
        return self._historical_fx(dated, base, budget=budget)

    def _historical_fx(
        self, dated_currencies: Iterable[tuple[str, str]], base: str, *, budget: float | None = None
    ) -> tax.FxLookup:
        first_seen: dict[str, str] = {}
        last_seen: dict[str, str] = {}
        for day, currency in dated_currencies:
            ccy = currency.upper()
            last_seen[ccy] = max(day, last_seen.get(ccy, day))
            if ccy != base and (ccy not in first_seen or day < first_seen[ccy]):
                first_seen[ccy] = day
        series: dict[str, dict[str, float]] = {}
        deadline = monotonic() + budget if budget is not None else None
        for ccy, first in sorted(first_seen.items()):
            start = date.fromordinal(max(date.min.toordinal(), date.fromisoformat(first).toordinal() - 7)).isoformat()
            symbol = f"{ccy}{base}=X"
            cache_key = f"fx_history:{symbol}"
            if saved := _saved_rates(self.store.get_meta(cache_key)):
                saved_from, fetched_at, rates = saved
                current = 0 <= time() - fetched_at < FX_HISTORY_TTL
                if self.market.offline:
                    # Any age will do for the days it was fetched for; a later one would get an older rate.
                    current = last_seen[ccy] <= date.fromtimestamp(fetched_at).isoformat()
                if saved_from <= start and current:
                    series[ccy] = rates
                    continue
            timeout = None if deadline is None else deadline - monotonic()
            if timeout is not None and timeout < 0.001:
                continue  # the remaining pairs may have a cached series
            try:
                if timeout is None:
                    closes, _ = self.market.daily_closes(symbol, start)
                else:
                    closes, _ = self.market.daily_closes(symbol, start, timeout=timeout)
            except MarketError:
                # Offline or unknown pair: affected rows are marked incomplete
                # and kept out of totals rather than computed with a guess.
                series[ccy] = {}
                continue
            series[ccy] = closes
            if closes:
                # The rates are in hand; saving them only spares the next report the request.
                with suppress(sqlite3.Error), self.store.optional():
                    self.store.set_meta(cache_key, json.dumps({"start": start, "fetched_at": time(), "closes": closes}))
        return tax.fx_lookup(series, base)

    def room(
        self,
        *,
        offline: bool = False,
        fx_budget: float | None = None,
        details: dict[str, list[RoomFlow]] | None = None,
        state: LedgerState | None = None,
    ) -> list[tuple[RoomStatus, list[Account]]]:
        """CAD room estimates. Offline reports flag estimates that need foreign rates as unavailable.
        `state` reuses a replay the caller already made."""
        baselines = self.store.rooms()
        if not baselines:
            return []
        # CRA counts every contribution, so an archived account's deposits still use up room;
        # only active accounts are listed with it, since archived ones are hidden everywhere.
        accounts = self.store.accounts(include_archived=True)
        ledger = state or self.store.ledger()
        flows: list[CashFlow | InKindContribution] = [*ledger.flows, *ledger.in_kind_contributions]
        flows.sort(key=lambda flow: flow.date)
        current_year = date.today().year
        plans = []
        for acct_type, (year, amount) in sorted(baselines.items()):
            members = [a for a in accounts if a.type.value == acct_type]
            ids = {a.saved_id for a in members}
            relevant = room_flows(acct_type, year, flows, ids, current_year)
            plans.append((acct_type, year, amount, members, ids, relevant))
        fx = None
        if not offline:
            # A flow with a recorded rate needs no lookup.
            dated_currencies = (
                (flow.date, flow.currency)
                for *_, relevant in plans
                for flow in relevant
                if flow.amount is not None and room_rate(flow, None) is None
            )
            fx = self._historical_fx(dated_currencies, "CAD", budget=fx_budget)
        out = []
        for acct_type, year, amount, members, ids, relevant in plans:
            breakdown: list[RoomFlow] | None = None
            if details is not None:
                breakdown = details[acct_type] = []
            status = contribution_room(
                acct_type,
                year,
                amount,
                relevant,
                ids,
                current_year=current_year,
                fx=fx,
                details=breakdown,
            )
            out.append((status, [a for a in members if not a.archived]))
        return out

    # ── menu bar / scripting payload ──────────────────────────────────────────

    def status_payload(
        self, view: PortfolioView | None = None, *, history_days: int | None = 30, evaluate_alerts: bool = True
    ) -> dict:
        view = view or self.valuation()
        privacy = self.config.privacy
        watch_syms, wq, _ = self.watchlist_quotes()
        active_alerts = self.store.alerts()
        fired = self.check_alerts(view.quotes_with_watchlist(wq), notify=True) if evaluate_alerts else []
        palette = resolve_palette(self.config.theme)

        display = self.config.menubar_display
        if display == "symbol" and self.config.menubar_symbol:
            sym = self.config.menubar_symbol.upper()
            q = wq.get(sym) or view.quotes.get(sym)
            if q is None:
                try:
                    q = self.market.quote(sym)
                except MarketError:
                    q = None
            title = f"{sym} {fmt.price(q.price)} {fmt.arrow(q.change)}{abs(q.change_pct):.2f}%" if q else sym
        elif display == "net_worth":
            title = fmt.compact(view.net_worth, view.base, privacy=privacy)
        elif display == "day_change":
            amount = fmt.money(view.day_change, view.base, privacy=privacy, sign=True, decimals=0)
            title = f"{fmt.arrow(view.day_change)} {amount}"
        else:
            title = f"{fmt.arrow(view.day_change)} {fmt.pct(view.day_change_pct)}"

        since = (date.today() - timedelta(days=history_days)).isoformat() if history_days is not None else None
        history = [{"date": d, "value": round(v, 2)} for d, v in self.store.net_worth_history(view.base, since)]

        def money(v: float | None) -> float | None:
            return None if v is None else round(v, 2)

        amap = self.store.account_map()
        return {
            "version": 1,
            "generated_at": datetime.now().isoformat(timespec="seconds"),
            "title": title,
            "base": view.base,
            "privacy": privacy,
            "stale": view.stale,
            "market_state": view.market_state,
            "net_worth": money(view.net_worth),
            "day_change": money(view.day_change),
            "day_change_pct": round(view.day_change_pct, 4),
            "unrealized": money(view.unrealized),
            "unrealized_pct": round(view.unrealized_pct, 4),
            "income_ytd": money(view.income_ytd),
            "accounts": [
                {
                    "name": b.label,
                    "type": (a.type.value if (a := amap.get(int(b.key))) else AccountType.OTHER.value),
                    "value": money(b.value),
                    "day_change": money(b.day_change),
                    "day_change_pct": round(b.day_change_pct, 4),
                    "weight": round(b.weight, 2),
                }
                for b in view.by_account
            ],
            "movers": [
                {
                    "symbol": p.symbol,
                    "name": p.name,
                    "price": p.price,
                    "change_pct": round(p.day_change_pct or 0.0, 4),
                    "currency": p.currency,
                }
                for p in view.movers(5)
            ],
            "watchlist": [
                {
                    "symbol": s,
                    "name": wq[s].name,
                    "price": wq[s].price,
                    "change_pct": round(wq[s].change_pct, 4),
                    "currency": wq[s].currency,
                    "spark": [round(v, 4) for v in wq[s].intraday[-48:]],
                }
                for s in watch_syms
                if s in wq
            ],
            "history": history,
            "alerts": [
                {"symbol": a.symbol, "description": a.describe(), "triggered": bool(a.triggered_at)}
                for a in active_alerts
                if a.active
            ],
            "fired": [a.describe() for a in fired],
            "theme": {
                "name": palette.name,
                "dark": palette.dark,
                "accent": palette.accent,
                "up": palette.up,
                "down": palette.down,
                "background": palette.background,
                "foreground": palette.foreground,
                "muted": palette.muted,
            },
            "errors": sorted(set(view.errors.values()))[:5],
        }
