"""Versioned native-app bridge. The existing menu bar JSON contract stays intact."""

from __future__ import annotations

import hashlib
import json
import math
import os
import sys
import threading
from collections.abc import Iterator
from contextlib import contextmanager
from dataclasses import asdict
from datetime import date, datetime, timedelta
from itertools import accumulate, pairwise
from pathlib import Path
from time import monotonic

from . import __version__
from .analytics import DISPOSITION_NOTES, disposition_note, income_by_month, rebalance
from .automation import TRIGGER_APP, history_summary, last_report, run_cycle
from .brokers import PROFILES, skip_reasons
from .config import Config, config_path
from .db import BACKUP_DIRNAME, AutomationRun, Store, list_backups, managed_backup_error
from .desktop_portfolio import (
    NO_HOLDINGS,
    account_figures,
    alert_rows,
    archived_ids,
    attention,
    cash_rows,
    flow_rows,
    income_and_gains,
    income_other,
    late_rows,
    money,
    per_unit,
    percent,
    securities,
    with_todays,
)
from .files import open_private_text
from .ledger import LedgerIssue, sort_key, transaction_currency
from .market import MarketData, MarketError
from .models import (
    EPSILON,
    Account,
    AccountType,
    Asset,
    AssetClass,
    AssetKind,
    Quote,
    Transaction,
    TxnType,
    record_revision,
)
from .providers import PROVIDERS
from .services import LedgerRead, Tracker
from .tax import (
    T1135_NOT_REQUIRED,
    Disposition,
    ForeignPropertyYear,
    MissingInput,
    TaxReport,
    is_foreign_property,
)
from .taxplan import TaxPlan
from .valuation import PortfolioView

# Keep optional room lookups short relative to the Mac's 120-second bridge watchdog.
ROOM_FX_BUDGET_SECONDS = 5.0
# The plan uses the tax report's own rates, so it needs this only when one of those was missing;
# it then shows costs it couldn't convert as unknown.
PLAN_FX_BUDGET_SECONDS = 5.0
# The plan is optional, so it only gets what the rest of the report leaves of that watchdog:
# the report is returned without it once this many seconds have passed since the report began.
PLAN_DEADLINE_SECONDS = 100.0
PLAN_THREAD = "tax-plan"


def plan_still_running() -> bool:
    """A plan `tax_report` stopped waiting for is still running. Python waits at exit for the
    quote lookups it started, so the caller must end the process itself once its output is out."""
    return any(t.name == PLAN_THREAD and t.is_alive() for t in threading.enumerate())


def snapshot(tracker: Tracker, *, fresh: bool = False, known_revision: str = "") -> dict:
    """Everything the app shows, after a refresh: new prices, an alert check, today's snapshot
    and the daily backup. `known_revision` is the `ledger_revision` of the payload the app holds."""
    # Read before anything the app shows: a restore during the snapshot then makes its activity
    # revisions stale, so nothing shown from the replaced ledger can be edited or deleted.
    generation = tracker.store.restore_id
    cycle = run_cycle(tracker, fresh=fresh, trigger=TRIGGER_APP)
    # Read again if another process wrote anything while the cycle waited for quotes, and value that:
    # beside the old holdings, a purchase just made would look sold. What the cycle itself writes is
    # never an entry or an account.
    ledger, view = cycle.ledger, cycle.view
    if tracker.store.data_version != ledger.version:
        ledger = tracker.read_ledger()
        view = tracker.valuation(record=False, ledger=ledger)
    # Alerts were already evaluated by the cycle; report what it fired, as `status --json` does.
    return _payload(
        tracker,
        generation,
        ledger,
        view,
        cycle.report,
        fired=cycle.report["fired"],
        cached=False,
        known_revision=known_revision,
    )


def cached_snapshot(tracker: Tracker, *, known_revision: str = "") -> dict:
    """The same payload from the ledger and the prices already on this computer, so the app can
    show itself at launch, or a change it just saved, without waiting for the network.

    Reads only: it runs no automation cycle, so it records no snapshot, checks no alert, makes no
    request, and doesn't wait for a refresh that's running. `cached` is true in the payload."""
    tracker = tracker.offline()
    ledger = tracker.read_ledger()
    view = tracker.valuation(record=False, ledger=ledger)
    return _payload(
        tracker,
        ledger.restore_id,
        ledger,
        view,
        last_report(tracker),
        fired=[],
        cached=True,
        known_revision=known_revision,
    )


def _payload(
    tracker: Tracker,
    generation: str,
    ledger: LedgerRead,
    view: PortfolioView,
    report: dict,
    *,
    fired: list[str],
    cached: bool,
    known_revision: str,
) -> dict:
    txns, amap, state = ledger.transactions, ledger.accounts, ledger.state
    today = date.today()
    status = tracker.status_payload(view, history_days=0, evaluate_alerts=False)
    status["fired"] = fired
    # Every day, and today as the ledger has it now: `status --json` only reads what was saved.
    every = with_todays(tracker.store.saved_values(), tracker, ledger, view, today)
    saved = [s for s in every if s.currency == view.base]
    status["history"] = [{"date": s.date, "value": money(s.net_worth)} for s in saved]
    # Archived accounts never appear in the app (valuation already leaves out their
    # holdings); their own transactions are hidden too, though the ledger keeps them.
    archived = archived_ids(ledger)
    # It covers all an activity row is made of: the entries, the names of their accounts and which of
    # those are archived, and restores. So an app that still has it needs none of the rows again.
    revision = _ledger_revision(tracker, generation, ledger)
    unchanged = known_revision == revision
    targets = tracker.store.targets()
    # What each manual asset's value rests on: the valuation pricing uses, else the latest purchase.
    valued: dict[str, str] = {}
    for t in txns:
        if t.type is TxnType.BUY and t.date > valued.get(t.symbol, ""):
            valued[t.symbol] = t.date
    valued.update({symbol: day for symbol, (day, _) in state.valuations.items()})
    warnings = warning_items(state.issues, view)
    room = [r for r, _ in tracker.room(fx_budget=ROOM_FX_BUDGET_SECONDS, state=state)]
    drifts = rebalance(view.by_class, targets, view.net_worth) if targets else []
    figures = account_figures(view)
    # A closed holding keeps its book currency. The form can't infer it from visible activity
    # when shares came through other accounts, especially an archived one.
    closed: dict[int, dict[str, str]] = {}
    for h in state.holdings.values():
        if h.quantity <= EPSILON and h.account_id not in archived:
            closed.setdefault(h.account_id, {})[h.symbol] = h.currency
    by_symbol, elsewhere = income_and_gains(ledger, archived, today)
    watchlist = tracker.store.watchlist()
    return {
        "version": 2,
        "demo": False,
        # Built from saved prices alone (`desktop snapshot --cached`); a refresh follows it.
        "cached": cached,
        "status": status,
        # Saved order includes symbols whose quotes are unavailable; status only has priced rows.
        "watchlist_symbols": watchlist,
        # Each with the revision an edit, archive or unarchive sends back (`accounts edit --revision`).
        "accounts": [
            # `registered`: tax-sheltered, so an in-kind transfer across that line needs a market price.
            {
                **asdict(a),
                "registered": a.type.registered,
                "revision": a.revision(generation),
                "closed_currencies": closed.get(a.saved_id, {}),
                **figures.get(a.saved_id, NO_HOLDINGS),
            }
            for a in amap.values()
            if not a.archived
        ],
        "archived_accounts": archived_accounts(amap, generation),
        "positions": [
            {
                "id": f"{p.account.saved_id}:{p.symbol}",
                "account_id": p.account.saved_id,
                "account": p.account.name,
                "symbol": p.symbol,
                "name": p.name,
                "asset_class": p.asset_class.label,
                "kind": p.kind.value,
                "quantity": p.quantity,
                "average_cost": per_unit(p.avg_cost),  # per unit, in `currency`
                "price": p.price,
                "currency": p.currency,
                # An alert compares the unconverted quote, even when the position is in another currency.
                "listing": {"price": p.quote.price, "currency": p.quote.currency}
                if p.kind is AssetKind.MARKET and p.quote and p.quote.currency
                else None,
                "value": money(p.value_base),
                "book": money(p.book_base),
                "gain": money(p.gain_base),
                "gain_pct": percent(p.gain_pct),
                "day_change": money(p.day_change_base),
                "day_change_pct": p.day_change_pct,
                "weight": p.weight,
                "first_date": p.first_date,  # in this account
                "held_since": p.held_since,  # in any: moving it between accounts doesn't start it over
                "stale": p.stale,
                # Who supplied the price ("" for manual and fixed-income assets) and how old it is.
                "quote_source": p.quote.source if p.quote else "",
                "quote_age_seconds": p.quote.age() if p.quote else None,
            }
            for p in view.positions
        ],
        "securities": securities(tracker.store, ledger, view, by_symbol, today),
        "income_other": income_other(elsewhere, view.fx),
        "cash": cash_rows(view),
        "flows": flow_rows(ledger, view.fx),
        "late_flows": late_rows(ledger, view.fx, saved),
        "attention": attention(tracker.store, view, room, drifts, valued, today),
        "activity": [] if unchanged else _activity_rows(ledger, archived, generation),
        "activity_unchanged": unchanged,
        "allocation": [asdict(b) for b in view.by_class],
        # Asset-class targets (`allocation --target`) and how far the portfolio is from each, as
        # `marketpulse allocation` shows them. Suggestions only: MarketPulse never trades.
        "targets": [{"bucket": k, "weight": w} for k, w in targets.items()],
        "rebalance": [{**asdict(r), "drift": r.drift} for r in drifts],
        "assets": [asset_row(a, valued) for a in tracker.store.assets().values()],
        # Listings linked into one ACB pool (`marketpulse tax link`), as `tax links --json` lists
        # them. Tax reads a linked listing's settings, such as its T1135 one, from its pool.
        "identical_property": [{"symbol": s, "pool": p} for s, p in sorted(tracker.store.identical_property().items())],
        "income_months": [{"date": d, "value": v} for d, v in income_by_month(state, view.fx.convert)],
        "room": [asdict(r) for r in room],
        "alerts": alert_rows(tracker, view, watchlist),
        "automation": report,
        # The newest recorded cycles (this one included) and totals over every kept run.
        "automation_history": automation_history(tracker.store),
        # Yahoo, then the fallback provider when one is set up, with each one's latest attempt.
        "providers": [asdict(st) for st in tracker.market.provider_status()],
        # Which engine answered: the app shows it, and release builds check it matches the tag.
        "backend": {"version": __version__, "python": sys.version.split()[0]},
        "storage": storage_info(tracker.store),
        "settings": settings_info(tracker),
        "ledger_revision": revision,
        # English text, as before; `warning_items` has the same warnings with codes for the app.
        "warnings": [w["text"] for w in warnings],
        "warning_items": warnings,
    }


def warning_items(issues: list[LedgerIssue], view: PortfolioView) -> list[dict]:
    """What the app lists under Needs attention, each as {code, args, text}: `text` is the
    English the `warnings` list has always carried, and `code` and `args` let the app word it in
    the user's language. A code of "" has no translation; the app shows `text`."""
    return [
        *[{"code": i.code, "args": {**i.args, "date": i.date}, "text": f"{i.date}: {i.message}"} for i in issues],
        *[
            {"code": f"excluded_{code}", "args": args, "text": f"Excluded from totals: {text}"}
            for text, (code, args) in zip(view.excluded, view.excluded_items, strict=True)
        ],
        *[
            {"code": "archived_account_value", "args": {"account": name}, "text": archived_warning(name)}
            for name in view.archived_with_value
        ],
    ]


def issue_row(issue: LedgerIssue) -> dict:
    """A tax report issue: English `message`, and `code` and `args` for the app's translation."""
    return {
        "transaction_id": issue.txn_id,
        "date": issue.date,
        "message": issue.message,
        "code": issue.code,
        "args": issue.args,
    }


def asset_row(a: Asset, valued: dict[str, str]) -> dict:
    """A symbol's saved details (`marketpulse asset list`): a GIC or bond valued by accrual, an
    asset valued by hand, or a market symbol whose asset class was overridden."""
    return {
        **asdict(a),
        "asset_class": a.asset_class.value if a.asset_class else None,
        "asset_class_label": a.asset_class.label if a.asset_class else None,
        "valued_on": valued.get(a.symbol) if a.kind is AssetKind.MANUAL else None,
    }


def ledger_revision(tracker: Tracker, generation: str = "") -> str:
    """Changes whenever anything a tax report reads does, archived accounts and their entries
    included (the snapshot leaves those out): the app reloads its Tax workspace only then.
    That includes the day: room rolls over on January 1, and superficial-loss windows close."""
    return _ledger_revision(tracker, generation, tracker.read_ledger())


def _ledger_revision(tracker: Tracker, generation: str, ledger: LedgerRead) -> str:
    store = tracker.store
    parts = [
        date.today().isoformat(),
        generation,
        ledger.digest,
        *(a.revision(generation) for a in ledger.accounts.values()),
        json.dumps(sorted(store.rooms().items())),
        tracker.base,
        repr(tracker.config.capital_gains_inclusion),
    ]
    # An asset row (its kind, class or foreign property setting) can change whether a symbol
    # counts for T1135. Only rows that change the verdict are added, so other asset edits (and
    # ledgers without any) keep the same revision.
    overrides = sorted(
        (a.symbol, verdict)
        for a in store.assets().values()
        if (verdict := is_foreign_property(a.symbol, a)) != is_foreign_property(a.symbol)
    )
    if overrides:
        parts.append(json.dumps(overrides))
    # The year-end plan lists market-priced holdings only, so a symbol's kind decides whether it's there.
    if priced_otherwise := sorted(a.symbol for a in store.assets().values() if a.kind is not AssetKind.MARKET):
        parts.append(json.dumps(priced_otherwise))
    # Linked symbols share an ACB pool, so linking or unlinking changes the tax figures.
    if ledger.identical:
        parts.append(json.dumps(sorted(ledger.identical.items())))
    return hashlib.sha256("\n".join(parts).encode()).hexdigest()[:16]


def write_tax_csv(tracker: Tracker, path: Path, year: int | None = None) -> dict:
    """Write the dispositions (one year's, or all) for an accountant; `marketpulse tax --csv`
    and the app's Export CSV. Returns how many were written, and the ledger issues that may
    have left sales out of the file (e.g. a transfer into a TFSA with no price)."""
    from .csvio import export_capital_gains

    years, report = tracker.tax_years()
    if year is not None and not any(y.year == year for y in years):
        raise ValueError(f"No capital gains or losses in {year}.")
    try:
        with open_private_text(path) as f:
            n = export_capital_gains(years, tracker.store.account_map(), tracker.base, f, year=year)
    except OSError as e:
        raise ValueError(f"Couldn't write {path}: {e.strerror or e}") from e
    return {"exported": n, "issues": [issue_row(i) for i in report.issues]}


def archived_accounts(accounts: dict[int, Account], generation: str = "") -> list[dict]:
    """Only so Settings can offer to unarchive them; nothing else in the app shows these."""
    return [
        {"id": a.saved_id, "name": a.name, "type": a.type.value, "revision": a.revision(generation)}
        for a in accounts.values()
        if a.archived
    ]


def storage_info(store: Store) -> dict:
    """Where the ledger lives, whether it's brand new, and the backups the app can restore."""
    return {
        "data_dir": str(store.path.parent),
        # A brand-new ledger, so the app offers its welcome. Archived accounts count: their
        # owner has used MarketPulse before. Every transaction belongs to an account.
        "empty": not store.accounts(include_archived=True),
        "backup_dir": str(store.backup_dir),
        "backups": [row for p in store.backups() if (row := backup_row(store, p)) is not None],
        # These user-managed tables are restored too, but do not affect the Tax/ledger revision.
        # Read saved watchlist membership even when no quote could be fetched for a symbol.
        "restore_revision": hashlib.sha256(
            json.dumps(
                {
                    "assets": {symbol: asdict(asset) for symbol, asset in store.assets().items()},
                    "watchlist": store.watchlist(),
                    "alerts": [asdict(alert) for alert in store.alerts()],
                    "targets": store.targets(),
                },
                sort_keys=True,
            ).encode()
        ).hexdigest(),
    }


def settings_info(tracker: Tracker) -> dict:
    """The configuration the app's Settings window edits with `config set`."""
    config = tracker.config
    try:
        account = tracker.store.get_account(config.default_account) if config.default_account else None
    except (OverflowError, ValueError):  # an id too large for SQLite, or digits like "²" int() rejects
        account = None
    return {
        "base_currency": tracker.base,
        "privacy": config.privacy,
        # As written in the config (a name, id or account type), and the active account it picks.
        "default_account": config.default_account,
        "default_account_id": account.saved_id if account and not account.archived else None,
        "menubar_display": config.menubar_display,
        "menubar_symbol": config.menubar_symbol,
        "config_path": str(config_path()),
        # The fallback quote provider. Only whether a key is set leaves the engine, never the key.
        "quote_provider": config.quote_provider,
        "quote_provider_key_set": bool(config.quote_api_key),
        "quote_providers_available": [
            {"name": info.name, "label": info.label, "signup_url": info.signup_url} for info in PROVIDERS.values()
        ],
    }


# How many recorded automation runs the snapshot lists; the summary covers all that are kept.
AUTOMATION_HISTORY_ROWS = 20


def automation_run_row(run: AutomationRun) -> dict:
    """One recorded cycle as the app lists it. `trigger` and `backup_taken` are None for runs
    recorded before they were reported."""
    report = run.report
    return {
        "id": run.id,
        "ran_at": run.ran_at,
        "failed": run.failed,
        "trigger": report.get("trigger"),
        "backup_taken": report.get("backup_taken"),
        "fired": list(report.get("fired") or []),
        "errors": list(report.get("errors") or []),
        "quote_error_count": len(report.get("quote_errors") or []),
        "stale_count": report.get("stale_count"),
    }


def automation_history(store: Store) -> dict:
    """Recent automation cycles, newest first, with `automation history --summary`'s totals."""
    rows = [automation_run_row(run) for run in store.automation_runs()]
    return {"runs": rows[:AUTOMATION_HISTORY_ROWS], "summary": history_summary(rows)}


def verify_backups(ledger: Path) -> dict:
    """`backup verify --all` for the app: every backup in `ledger`'s backups folder, newest
    first, checked with the restore preflight on a temporary copy. Opens neither the ledger
    nor a backup for writing, so nothing is changed. `ok` is False when any backup fails."""
    directory = ledger.parent / BACKUP_DIRNAME
    try:
        os.scandir(directory).close()  # a folder that can't be read raises, rather than listing nothing
    except FileNotFoundError:
        if directory.is_symlink():
            raise  # a link to a folder that isn't there (an unmounted disk) isn't "no backups"
    rows = []
    for path in list_backups(directory):
        try:
            size: int | None = path.stat().st_size
        except OSError:
            size = None
        taken = Store.backup_time(path)
        error = managed_backup_error(path, ledger)
        rows.append(
            {
                "name": path.name,
                "path": str(path.absolute()),
                "reason": Store.backup_reason(path),
                "taken_at": taken.isoformat() if taken else None,
                "size": size,
                "ok": error is None,
                "error": error,
            }
        )
    return {
        "version": 1,
        "checked_at": datetime.now().isoformat(timespec="seconds"),
        "backup_dir": str(directory),
        "ok": all(row["ok"] for row in rows),
        "backups": rows,
    }


def backup_row(store: Store, path: Path) -> dict | None:
    """A backup the app can offer to restore, newest first like `backup list`. None if it's
    gone since the folder was listed (another process may prune automatic backups)."""
    try:
        size = path.stat().st_size
    except FileNotFoundError:
        return None
    taken = store.backup_time(path)
    return {
        "name": path.name,
        "reason": store.backup_reason(path),
        "taken_at": taken.isoformat() if taken else None,
        "size": size,
    }


TAX_NOTES = [
    "Estimates only, not tax advice. Check these figures against your T5008, T3 and T5 slips before you file.",
    "Purchases by a spouse or a corporation you control can also make a loss superficial; MarketPulse can't see those.",
]

# How the app names each backup reason (`BackupInfo.reasonLabel`); a reason starting "pre-v"
# is a schema upgrade. scripts/check_native_bridge.py checks the app uses these.
BACKUP_REASON_LABELS = {
    "daily": "Daily backup",
    "import": "Before an import",
    "manual": "Backed up by you",
    "pre-restore": "Before a restore",
    "pre-v": "Before an upgrade",
}

# Every fixed English string the bridge sends that the app shows, which it translates with
# `Loc.backend` from fr.lproj/Backend.strings (tests/test_localization.py checks they're all
# there). Messages with values in them are sent with a code instead: `warning_items`, tax
# `issues` and import `issues`.
BACKEND_STRINGS: tuple[str, ...] = (
    *TAX_NOTES,
    *DISPOSITION_NOTES,
    *(c.label for c in AssetClass),
    *BACKUP_REASON_LABELS.values(),
    # The broker profile that read an import (`profile_label`).
    *(p.label for p in PROFILES),
    # Why an import skipped a row a broker's export lists (code "not_imported").
    *skip_reasons(),
)


def disposition_row(r: Disposition, accounts: dict[int, Account]) -> dict:
    """One disposition for the Tax workspace and `marketpulse tax --json`. A row missing an FX
    rate has no amounts (they aren't known); an archived account is named only as archived."""

    def amount(value: float) -> float | None:
        return value if r.complete else None

    acct = accounts.get(r.account_id)
    return {
        "date": r.date,
        "account_id": r.account_id,
        "account": acct.name if acct and not acct.archived else None,
        "account_type": acct.type.value if acct else None,
        "archived": bool(acct and acct.archived),
        "symbol": r.symbol,
        "quantity": r.quantity,
        "currency": r.currency,
        "fx": r.fx,
        "kind": r.kind,
        "complete": r.complete,
        "proceeds": amount(r.proceeds),
        "acb": amount(r.acb),
        "gain": amount(r.gain),
        "denied": amount(r.denied),
        "allowed_gain": amount(r.allowed_gain),
        "denied_reason": r.denied_reason,
        "superficial": r.superficial,
        "acquired_in_window": r.acquired_in_window,
        "held_after_window": r.held_after_window,
        "window_open": r.window_open,
        "note": disposition_note(r),
        "transaction_id": r.txn_id,
        # Why an incomplete row has no amounts: a missing exchange rate, a missing transfer price, or
        # both, and the transactions to fix, oldest first as `marketpulse tax --incomplete` lists them.
        "missing_rate": r.missing.needs_rate,
        "missing_price": r.missing.needs_price,
        "missing_sources": [missing_source_row(m) for m in sorted(r.missing, key=lambda m: (m.date, m.txn_id or 0))],
    }


def missing_source_row(m: MissingInput) -> dict:
    """A transaction whose missing exchange rate or transfer price leaves a disposition incomplete."""
    return {
        "transaction_id": m.txn_id,
        "date": m.date,
        "symbol": m.symbol,
        "type": m.kind.value,
        "currency": m.currency,
        "needs_rate": m.needs_rate,
        "needs_price": m.needs_price,
    }


def _missing_counts(rows: list[Disposition]) -> dict[str, int]:
    """How many incomplete rows need an exchange rate, and how many a transfer price; a row
    needing both counts in both."""
    return {
        "missing_rate": sum(1 for r in rows if not r.complete and r.missing.needs_rate),
        "missing_price": sum(1 for r in rows if not r.complete and r.missing.needs_price),
    }


def foreign_property_row(y: ForeignPropertyYear) -> dict:
    """One year of specified foreign property for `marketpulse tax foreign-property --json` and
    the app's Tax workspace. Amounts are cost amounts (ACB) in `currency`, which is CAD."""
    return {
        "year": y.year,
        "as_of": y.as_of,
        "currency": y.currency,
        "status": y.status,
        "required": y.status != T1135_NOT_REQUIRED,
        # `status` from the known cost; "undetermined" instead of not_required when a rate is missing.
        "assessment": y.assessment,
        "max_cost": y.max_cost,
        "max_cost_date": y.max_cost_date or None,
        "year_end_cost": y.year_end_cost,
        "gain": y.gain,
        "incomplete": y.incomplete,
        "holdings": [
            {
                "symbol": h.symbol,
                "max_cost": h.max_cost,
                "max_cost_date": h.max_cost_date or None,
                "year_end_cost": h.year_end_cost,
                "gain": h.gain,
                "dispositions": h.dispositions,
                "incomplete": h.incomplete,
            }
            for h in y.holdings
        ],
    }


def tax_plan_row(plan: TaxPlan) -> dict:
    """The year-end tax-loss plan (`marketpulse tax plan`) for the Tax workspace, in the base
    currency: what selling each taxable holding today would do. Unknown amounts are None."""
    missing = _missing_counts(plan.realized.rows)
    return {
        "today": plan.today,
        "year": plan.year,
        "last_sale_day": plan.last_sale_day,
        "buy_back_date": plan.buy_back_date,
        "base": plan.base,
        # `year`'s dispositions so far; ones missing an FX rate or transfer price are left out and counted.
        "realized_net_gain": plan.realized.net_gain,
        "realized_missing_fx": len(plan.realized.missing_fx),
        "realized_missing_rate": missing["missing_rate"],
        "realized_missing_price": missing["missing_price"],
        # Largest loss first, unknown gains last.
        "sales": [
            {
                "symbol": s.symbol,
                "symbols": s.symbols,
                "quantity": s.quantity,
                "acb": s.acb,
                "value": s.value,
                "gain": s.gain,
                "allowed_gain": s.allowed_gain,
                "denied": s.denied,
                "clear_date": s.clear_date or None,
                "stale": s.stale,
            }
            for s in plan.sales
        ],
    }


def _tax_plan(tracker: Tracker, started: float, ledger: LedgerRead, report: TaxReport) -> dict | None:
    """The plan, or None when it can't be built in time. It needs today's quotes, unlike the
    rest of the report, so a failure or a slow provider must not cost the user their capital gains.

    It runs on a daemon thread so the deadline holds whatever its requests do; a plan still
    running then is abandoned and ends with the process. The store is safe to share across threads."""
    remaining = PLAN_DEADLINE_SECONDS - (monotonic() - started)
    if remaining <= 0:
        return None
    result: list[dict] = []

    def build() -> None:
        try:
            plan = tracker.tax_plan(fx_budget=PLAN_FX_BUDGET_SECONDS, ledger=ledger, report=report)
            result.append(tax_plan_row(plan))
        except Exception:  # offline with nothing cached, a provider's error, an unexpected ledger
            pass

    worker = threading.Thread(target=build, name=PLAN_THREAD, daemon=True)
    worker.start()
    worker.join(remaining)
    return result[0] if result else None


def tax_report(tracker: Tracker) -> dict:
    """Capital gains for every year, as `marketpulse tax` computes them, for the app's Tax workspace.

    Amounts are in the base currency. A row missing an FX rate has no amounts (they aren't
    known) and is left out of every total, as in `marketpulse tax`. Every account counts,
    archived ones included, because CRA does; archived accounts are named only as archived.
    """
    started = monotonic()
    # Every part comes from this one read, so they agree with each other whatever is saved meanwhile.
    ledger = tracker.read_ledger()
    years, report, foreign = tracker.tax_years_and_foreign_property(ledger)
    accounts = ledger.accounts
    payload: dict = {
        "version": 2,
        "demo": False,
        "base_currency": tracker.base,
        "inclusion_rate": tracker.config.capital_gains_inclusion,
        "years": [
            {
                "year": y.year,
                "proceeds": y.proceeds,
                "acb": y.cost,
                "denied": y.denied,
                "net_gain": y.net_gain,
                "taxable": y.taxable,
                "inclusion_rate": y.inclusion_rate,
                "dispositions": len(y.rows),
                "missing_fx": len(y.missing_fx),
                **_missing_counts(y.rows),
                "superficial": sum(1 for r in y.rows if r.superficial),
                "securities": [
                    {
                        "symbol": s.symbol,
                        "dispositions": len(s.rows),
                        "quantity": s.quantity,
                        "proceeds": s.proceeds,
                        "acb": s.cost,
                        "denied": s.denied,
                        "net_gain": s.net_gain,
                        "missing_fx": s.missing_fx,
                        **_missing_counts(s.rows),
                    }
                    for s in y.by_symbol()
                ],
                "rows": [
                    {"id": f"{r.date}:{r.txn_id}:{i}", **disposition_row(r, accounts)} for i, r in enumerate(y.rows)
                ],
            }
            for y in years
        ],
        "issues": [issue_row(i) for i in report.issues],
        "room": [asdict(r) for r, _ in tracker.room(fx_budget=ROOM_FX_BUDGET_SECONDS, state=ledger.state)],
        "notes": TAX_NOTES,
        # Specified foreign property cost (form T1135), newest year first, always in CAD.
        "foreign_property": [foreign_property_row(y) for y in foreign],
    }
    # Selling before year end: built last, from today's quotes (a cached quote is marked stale).
    plan = _tax_plan(tracker, started, ledger, report)
    payload["plan"] = plan
    # True when `plan` failed, so the app can say so; an older engine sends neither field.
    payload["plan_unavailable"] = plan is None
    return payload


def archived_warning(name: str) -> str:
    return (
        f"Archived account {name} still holds investments or cash. They're left out of your totals, "
        "and daily snapshots are paused. Move or sell them, or unarchive the account."
    )


def _activity_rows(ledger: LedgerRead, archived: set[int], generation: str) -> list[dict]:
    """When correcting a first purchase, compare it with the next acquisition, never with itself.

    A transfer brings its source's book currency, even from an archived account. Only the currency
    reaches the receiving account's purchase row. Display order stays newest first by date and id.
    """
    first: dict[tuple[int, str], int | None] = {}
    following: dict[int, str] = {}
    skipped = {i.txn_id for i in ledger.state.issues if i.code == "transfer_nothing_held"}
    for t in sorted(ledger.transactions, key=sort_key):
        transfer = t.type is TxnType.TRANSFER
        if not transfer and t.type not in (TxnType.BUY, TxnType.DRIP):
            continue
        account = t.target_account_id if transfer else t.account_id
        if account is None or account in archived or t.id in skipped:
            continue
        key = (account, t.symbol)
        if key not in first:
            first[key] = None if transfer else t.saved_id
            if not transfer:
                following[t.saved_id] = ""  # no other purchase to compare with yet
        elif (purchase := first[key]) is not None and not following[purchase]:
            following[purchase] = (
                ledger.state.holdings[t.account_id, t.symbol].currency
                if transfer
                else transaction_currency(t, ledger.accounts)
            )

    rows = [
        activity_row(t, ledger.accounts, generation)
        for t in reversed(ledger.transactions)
        if t.account_id not in archived
    ]
    for row in rows:
        if row["id"] in following:
            row["next_book_currency"] = following[row["id"]]
    return rows


def activity_row(t: Transaction, accounts: dict[int, Account], generation: str = "") -> dict:
    """A ledger entry for the app; `value` is unsigned and `direction` gives its sign."""
    target = accounts.get(t.target_account_id) if t.target_account_id is not None else None
    values = t.fields()
    return {
        **values,
        "value": t.gross_value,
        "direction": t.cash_direction,
        # Empty for an archived account too: nothing names one but Settings.
        "target_account": target.name if target and not target.archived else "",
        # Sent back with an edit or delete (`txn edit --revision`), which is refused if the entry changed.
        "revision": record_revision(values, generation),
    }


class DemoMarket(MarketData):
    """Fictional, offline quotes. Only used by the explicit read-only demo."""

    offline = True

    def quotes(self, symbols, *, use_cache=True):
        data = {
            # price, previous close, 52-week low and high
            "XEQT.TO": (34.82, 34.58, 28.15, 35.02, "CAD", "iShares Core Equity ETF Portfolio", "ETF"),
            "VFV.TO": (143.26, 142.20, 117.40, 145.10, "CAD", "Vanguard S&P 500 Index ETF", "ETF"),
            "AAPL": (228.40, 226.80, 169.20, 237.50, "USD", "Apple Inc.", "EQUITY"),
            "MSFT": (428.75, 425.60, 366.50, 468.35, "USD", "Microsoft Corporation", "EQUITY"),
            "NVDA": (138.20, 140.10, 98.60, 152.90, "USD", "NVIDIA Corporation", "EQUITY"),
            "USDCAD=X": (1.36, 1.36, None, None, "CAD", "USD/CAD", "CURRENCY"),
        }
        out = {}
        for sym in symbols:
            if sym in data:
                price, prev, low, high, ccy, name, kind = data[sym]
                out[sym] = Quote(
                    symbol=sym,
                    price=price,
                    prev_close=prev,
                    week52_low=low,
                    week52_high=high,
                    currency=ccy,
                    name=name,
                    instrument_type=kind,
                    intraday=[prev, prev * 1.003, prev * 0.998, price],
                    market_state="CLOSED",
                )
        return out, {s: "No demo quote" for s in symbols if s not in out}

    def daily_closes(self, symbol: str, start: str, *, timeout: float | None = None) -> tuple[dict[str, float], str]:
        """Fictional closes since `start`, the same on every run: for USD/CAD a gently rising rate, so the
        demo's tax report has trade-date FX, and for the demo's holdings a walk that passes through the
        prices they were traded at and ends on the quotes above."""
        import random

        first, today = date.fromisoformat(start), date.today()
        days = max((today - first).days, 1)
        if symbol == "USDCAD=X":
            return {
                (first + timedelta(days=i)).isoformat(): round(1.34 + 0.03 * i / days, 4) for i in range(days + 1)
            }, "CAD"
        quote = self.quotes([symbol])[0].get(symbol)
        if quote is None:
            raise MarketError(f"No demo history for {symbol}")
        trades = self.store.transactions(symbol=symbol) if self.store else []
        traded = {(date.fromisoformat(t.date) - first).days: t.price for t in trades if t.price}
        pins = {0: quote.prev_close, **traded, days - 1: quote.prev_close, days: quote.price}
        walk = random.Random(symbol)
        closes = {}
        for (a, begins), (b, ends) in pairwise(sorted(pins.items())):
            steps = list(accumulate(walk.gauss(0, 0.009) for _ in range(b - a)))
            for i, wandered in enumerate([0.0, *steps]):
                along = i / (b - a)
                close = begins * (ends / begins) ** along * math.exp(wandered - along * steps[-1])
                closes[(first + timedelta(days=a + i)).isoformat()] = round(close, 4)
        return closes, quote.currency


@contextmanager
def demo_tracker() -> Iterator[Tracker]:
    """A fictional portfolio in a temporary folder. Never opens the user's ledger, fetches
    quotes, or sends notifications; the folder is deleted afterwards."""
    from tempfile import TemporaryDirectory

    with TemporaryDirectory(prefix="marketpulse-demo-") as tmp:
        store = Store(Path(tmp) / "demo.db")
        try:
            tracker = Tracker(store, DemoMarket(store=store), Config(theme="tokyo-night", market_strip=[]))
            tfsa = store.add_account(Account(name="Everyday TFSA", type=AccountType.TFSA, institution="Wealthsimple"))
            rrsp = store.add_account(Account(name="Future RRSP", type=AccountType.RRSP, institution="Questrade"))
            taxable = store.add_account(Account(name="Personal investing", institution="Wealthsimple", track_cash=True))
            start = (date.today() - timedelta(days=180)).isoformat()
            for acct, sym, qty, price, ccy in [
                (tfsa, "XEQT.TO", 950, 29.10, "CAD"),
                (tfsa, "VFV.TO", 140, 124.30, "CAD"),
                (rrsp, "AAPL", 90, 196.20, "USD"),
                (rrsp, "MSFT", 55, 388.60, "USD"),
                (taxable, "NVDA", 65, 114.50, "USD"),
            ]:
                store.add_transaction(
                    Transaction(
                        account_id=acct.saved_id,
                        type=TxnType.BUY,
                        date=start,
                        symbol=sym,
                        quantity=qty,
                        price=price,
                        currency=ccy,
                    )
                )
            store.add_transaction(
                Transaction(account_id=taxable.saved_id, type=TxnType.DEPOSIT, amount=14000, currency="USD", date=start)
            )
            # Taxable sales for the Tax workspace: a loss bought back within 30 days (superficial),
            # then a gain whose cost base carries the denied loss.
            for days, kind, qty, price in [
                (130, TxnType.SELL, 15, 104.80),
                (118, TxnType.BUY, 15, 107.40),
                (60, TxnType.SELL, 20, 131.40),
            ]:
                store.add_transaction(
                    Transaction(
                        account_id=taxable.saved_id,
                        type=kind,
                        date=(date.today() - timedelta(days=days)).isoformat(),
                        symbol="NVDA",
                        quantity=qty,
                        price=price,
                        fees=4.95,
                        currency="USD",
                    )
                )
            for days, amount in [(75, 92.40), (45, 103.15), (15, 112.80)]:
                store.add_transaction(
                    Transaction(
                        account_id=tfsa.saved_id,
                        type=TxnType.DIVIDEND,
                        date=(date.today() - timedelta(days=days)).isoformat(),
                        symbol="XEQT.TO",
                        amount=amount,
                        currency="CAD",
                    )
                )
            # A GIC valued by accrual, and targets for the Allocation workspace.
            store.upsert_asset(
                Asset(
                    symbol="GIC-DEMO",
                    kind=AssetKind.FIXED_INCOME,
                    name="Fictional 2-year GIC",
                    asset_class=AssetClass.FIXED_INCOME,
                    currency="CAD",
                    rate=4.1,
                    start_date=start,
                    maturity_date=(date.fromisoformat(start) + timedelta(days=730)).isoformat(),
                )
            )
            store.add_transaction(
                Transaction(
                    account_id=rrsp.saved_id,
                    type=TxnType.BUY,
                    date=start,
                    symbol="GIC-DEMO",
                    quantity=1,
                    price=8000,
                    currency="CAD",
                )
            )
            store.set_targets({"etf": 55, "equity": 35, "fixed_income": 10})
            store.add_watch(["AAPL", "MSFT", "NVDA", "XEQT.TO"])
            store.set_room("TFSA", date.today().year, 18000)
            yield tracker
        finally:
            store.close()


def demo_snapshot() -> dict:
    """Never open the user's ledger, fetch quotes, or send notifications."""
    with demo_tracker() as tracker:
        tracker.backfill()
        # Same serializer, with notifications suppressed by having no demo alerts.
        payload = snapshot(tracker)
        payload["demo"] = True
        payload["automation"]["backup"] = None
        payload["automation"]["backup_taken"] = None
        for run in payload["automation_history"]["runs"]:
            run["backup_taken"] = None
        # The demo's folder is temporary; the app must never show it as the user's.
        payload["storage"] = {"data_dir": None, "empty": False, "backup_dir": None, "backups": []}
        payload["settings"]["config_path"] = None
        return payload


def demo_tax() -> dict:
    """The demo portfolio's tax report, from the same fictional ledger as `demo_snapshot`."""
    with demo_tracker() as tracker:
        return {**tax_report(tracker), "demo": True}


def demo_performance() -> dict:
    """The demo portfolio's returns; the same fictional ledger and history as `demo_snapshot`."""
    from .desktop_reports import performance_report

    with demo_tracker() as tracker:
        tracker.backfill()
        tracker.valuation()  # today's value, as `demo_snapshot` records it
        return performance_report(tracker, demo=True)


def demo_invest(amount: float, *, from_cash: bool = False) -> dict:
    """A plan for new money in the demo portfolio, against its own targets."""
    from .desktop_reports import invest_report

    with demo_tracker() as tracker:
        return invest_report(tracker, amount, from_cash=from_cash, demo=True)
