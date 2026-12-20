"""Records helpers for the terminal app; Textual entry points stay on the app."""

from __future__ import annotations

from dataclasses import replace
from functools import partial
from typing import TYPE_CHECKING

from textual.widgets import DataTable

from .. import fmt, render
from ..models import AssetKind, Transaction, TxnType, parse_date, today
from .background import SAVE_ERRORS, reporting
from .ledger import Ledger
from .screens import AccountForm, AssetForm, ConfirmScreen, PromptScreen, RoomForm, TransactionForm, input_number

if TYPE_CHECKING:
    from .app import MarketPulseApp


def action_new(app: MarketPulseApp) -> None:
    ws = app.workspace
    if ws == "tax":
        app.action_new_account()
    elif ws == "alerts":
        app.action_alert()
    else:
        app.action_trade("BUY")


def action_add(app: MarketPulseApp) -> None:
    ws = app.workspace
    if ws == "watchlist":
        app.action_watch_add(prompt=True)
    elif ws in ("tax", "alerts"):
        app.action_new()


def action_trade(app: MarketPulseApp, kind: str) -> None:
    form = TransactionForm(
        app.tracker,
        kind=TxnType(kind),
        symbol=app.context_symbol() if TxnType(kind).needs_symbol else "",
        account_id=app.context_account(),
        symbols=app.known_symbols(),
    )
    app.push_screen(form, app._txn_done)


def _txn_done(
    app: MarketPulseApp, txn: Transaction | None, restore_id: str | None = None, revision: str | None = None
) -> None:
    if txn is not None:
        app.save_txn(txn, restore_id, revision)


def save_txn(app: MarketPulseApp, txn: Transaction, restore_id: str | None = None, revision: str | None = None) -> None:
    tr = app.tracker
    entered = replace(txn)  # saving works out a blank currency
    try:
        if txn.id is not None:
            tr.update_transaction(txn, restore_id=restore_id, revision=revision)
            message = f"Updated transaction #{txn.id}"
        else:
            seen = restore_id if restore_id is not None else tr.store.restore_id
            acct = tr.store.get_account(txn.account_id)
            saved = tr.add_transaction(txn, restore_id=seen)
            private = app.privacy
            what = (
                f"{fmt.qty(saved.quantity, privacy=private)} {saved.symbol} @ {fmt.price(saved.price, privacy=private)}"
                if saved.quantity
                else f"{fmt.money(saved.gross_value, privacy=private)} {saved.symbol}".strip()
            )
            message = f"{saved.type.value.title()} {what} {saved.currency} → {acct.name if acct else ''}"
    except Exception as e:  # whatever went wrong, what was typed isn't lost
        reason = "Check the entry or try again." if app.privacy else str(e)
        if not app.on_ui(app._save_failed, entered, restore_id, revision, reason):
            app._unsaved.append((entered, restore_id, revision, reason))  # `tui.run` prints it
        return
    app.on_ui(app.after_change, message, reread(app))
    if txn.type in (TxnType.BUY, TxnType.DRIP):
        try:
            sales = tr.losses_cancelled(txn)
        except Exception:  # the entry is already saved, so a failed check mustn't look like a failed save
            return
        if sales:
            app.on_ui(
                app.notify, render.loss_cancelled_text(sales, privacy=app.privacy), severity="warning", timeout=10
            )


def reread(app: MarketPulseApp) -> Ledger | None:
    """In a worker that has just written: the ledger as it is now, so the UI thread needn't read or replay it."""
    try:
        return Ledger(app.tracker.read_ledger())
    except Exception:  # the write is done; whatever shows it next reads again
        return None


def save_failed(
    app: MarketPulseApp, txn: Transaction, restore_id: str | None, revision: str | None, reason: str
) -> None:
    app.notify(reason, title="Not saved", severity="error")
    if revision is not None:
        reason += " If the ledger changed, close this and edit the entry again to review its current details."
    app._unsaved.append((txn, restore_id, revision, reason))
    reopen_unsaved(app)


def reopen_unsaved(app: MarketPulseApp) -> None:
    """Bring back the form of an entry that couldn't be saved, once no other form or menu is open."""
    if not app._unsaved or len(app.screen_stack) > 1:
        return
    txn, restore_id, revision, reason = app._unsaved[0]
    try:
        form = TransactionForm(app.tracker, txn=txn, symbols=app.known_symbols(), error=reason)
    except SAVE_ERRORS:
        return  # the database still can't be read; the clock tick tries again
    del app._unsaved[0]
    app.push_screen(form, lambda edited: app._txn_done(edited, restore_id, revision))


def action_edit(app: MarketPulseApp) -> None:
    ws = app.workspace
    if ws == "activity":
        restore_id = app.tracker.store.restore_id
        key = app._selected_key(app.query_one("#activity-table", DataTable))
        txn = next((t for t in app.tracker.store.transactions() if str(t.id) == key), None)
        if txn:
            # Taken before the form opens: a change made elsewhere meanwhile refuses the save.
            seen = txn.revision(restore_id)
            app.push_screen(
                TransactionForm(app.tracker, txn=txn, symbols=app.known_symbols()),
                lambda edited: app._txn_done(edited, restore_id, seen),
            )
    elif ws == "tax":
        tracker = app.tracker
        restore_id = tracker.store.restore_id
        key = app._selected_key(app.query_one("#accounts-table", DataTable))
        acct = tracker.store.get_account(int(key)) if key else None
        if acct:
            save = partial(tracker.update_account, restore_id=restore_id, revision=acct.revision(restore_id))
            app.push_screen(AccountForm(tracker.base, save, acct), app._account_done)


def selected_transaction(app: MarketPulseApp) -> Transaction | None:
    """The activity row under the cursor, or None outside activity or on an empty table."""
    if app.workspace != "activity":
        return None
    key = app._selected_key(app.query_one("#activity-table", DataTable))
    return app.ledger.by_id.get(key) if key else None


def action_duplicate(app: MarketPulseApp) -> None:
    """d: a new-transaction form prefilled from the selected entry and dated today; nothing is saved until you do."""
    txn = selected_transaction(app)
    if txn is None:
        app.notify("Select a transaction in activity (5) to duplicate it", timeout=3)
        return
    acct = app.tracker.store.get_account(txn.account_id)
    if acct is None or acct.archived:
        app.notify(f"{acct.name if acct else 'That account'} is archived; unarchive it to add entries", timeout=4)
        return
    if txn.target_account_id is not None:
        # The form only offers active accounts, so an archived destination can't be prefilled.
        target = app.tracker.store.get_account(txn.target_account_id)
        if target is None or target.archived:
            name = target.name if target else "Its destination account"
            app.notify(f"{name} is archived; unarchive it to copy this transfer", timeout=4)
            return
    copy = replace(txn, id=None, date=today())
    app.push_screen(TransactionForm(app.tracker, txn=copy, symbols=app.known_symbols()), app._txn_done)


def action_delete(app: MarketPulseApp) -> None:
    ws, store = app.workspace, app.tracker.store
    if ws == "activity":
        restore_id = store.restore_id
        key = app._selected_key(app.query_one("#activity-table", DataTable))
        txn = next((t for t in store.transactions() if str(t.id) == key), None)
        if txn is None:
            return
        detail = " ".join(
            c.plain for c in render.activity_cells(txn, store.account_map(), privacy=app.privacy)[1:8] if c.plain != "—"
        )
        seen = txn.revision(restore_id)

        def done(yes: bool | None) -> None:
            if yes and app._delete_txn(txn.saved_id, restore_id, seen):
                app.after_change(f"Deleted transaction #{txn.id}")

        app.push_screen(ConfirmScreen(f"Delete transaction #{txn.id}?", detail), done)
    elif ws == "watchlist":
        sym = app.context_symbol()
        if not sym:
            return

        def unwatch(yes: bool | None) -> None:
            if yes:
                with reporting(app, "Watchlist not saved"):
                    store.remove_watch([sym])
                    app._watch_key = None
                    app.watch_symbols = [s for s in app.watch_symbols if s != sym]
                    app.render_watchlist()
                    app.notify(f"Removed {sym} from watchlist")

        app.push_screen(ConfirmScreen(f"Remove {sym} from the watchlist?"), unwatch)
    elif ws == "alerts":
        key = app._selected_key(app.query_one("#alerts-table", DataTable))
        alert = next((a for a in store.alerts() if str(a.id) == key), None)
        if alert is None:
            return

        def remove(yes: bool | None) -> None:
            if yes:
                with reporting(app, "Not deleted"):
                    store.delete_alert(alert.saved_id)
                    app.render_alerts()
                    app.notify("Alert removed")

        app.push_screen(ConfirmScreen(f"Delete alert #{alert.id}?", alert.describe()), remove)
    elif ws == "tax":
        key = app._selected_key(app.query_one("#accounts-table", DataTable))
        acct = store.get_account(int(key)) if key else None
        if acct is None:
            return
        count = len([t for t in store.transactions() if t.account_id == acct.id])

        def confirmed(yes: bool | None) -> None:
            if yes:
                with reporting(app, "Not deleted"):
                    store.delete_account(acct.saved_id)
                    app.after_change(f"Deleted {acct.name}")

        app.push_screen(
            ConfirmScreen(
                f"Delete {acct.name}?", f"This removes {count} transaction(s). Archiving (e → edit) keeps history."
            ),
            confirmed,
        )


def action_undo(app: MarketPulseApp) -> None:
    store = app.tracker.store
    restore_id = store.restore_id
    txns = store.transactions()
    if not txns:
        app.notify("Nothing to undo.")
        return
    last = max(txns, key=lambda t: t.id or 0)
    detail = " ".join(
        c.plain for c in render.activity_cells(last, store.account_map(), privacy=app.privacy)[1:8] if c.plain != "—"
    )

    def done(yes: bool | None) -> None:
        if yes and app._delete_txn(last.saved_id, restore_id, last.revision(restore_id)):
            app.after_change(f"Undid transaction #{last.id}")

    app.push_screen(ConfirmScreen("Undo the last transaction?", detail), done)


def _delete_txn(app: MarketPulseApp, txn_id: int, restore_id: str, revision: str) -> bool:
    try:
        app.tracker.delete_transaction(txn_id, restore_id=restore_id, revision=revision)
    except SAVE_ERRORS as e:
        app.notify(str(e), title="Not deleted", severity="error")
        return False
    return True


def action_new_account(app: MarketPulseApp) -> None:
    tracker = app.tracker
    app.push_screen(AccountForm(tracker.base, tracker.store.add_account), app._account_done)


def action_add_asset(app: MarketPulseApp) -> None:
    store = app.tracker.store
    accounts = store.accounts() or [store.ensure_default_account(app.tracker.base)]

    def save(result) -> None:
        asset, txn = result
        existed = asset.symbol in store.assets()
        store.upsert_asset(asset)
        try:
            app.tracker.add_transaction(txn)
        except Exception:
            if not existed:
                store.delete_asset(asset.symbol)  # don't leave an asset row with no holding
            raise

    def done(result) -> None:
        if result is not None:
            app.after_change(f"Added {result[0].name}")

    app.push_screen(AssetForm(accounts, save=save), done)


def action_value_asset(app: MarketPulseApp) -> None:
    manual = [a.symbol for a in app.tracker.store.assets().values() if a.kind is AssetKind.MANUAL]
    if not manual:
        app.notify("No manual assets yet — ctrl+p → Add GIC or manual asset.")
        return

    def done(value: str | None) -> None:
        if not value:
            return
        parts = value.split()
        try:
            sym, amount = parts[0].upper(), input_number(parts[1])
            when = parse_date(parts[2] if len(parts) > 2 else None)
            if amount <= 0:
                raise ValueError
        except (IndexError, ValueError):
            app.notify("Use: SYMBOL VALUE [DATE] (value must be positive)", severity="error")
            return
        if sym not in manual:
            app.notify(f"{sym} is not a manual asset.", severity="error")
            return
        holders = [h for h in app.ledger.state.open_holdings() if h.symbol == sym]
        if not holders:
            app.notify(f"No holding of {sym}.", severity="error")
            return
        try:
            app.tracker.add_transaction(
                Transaction(
                    account_id=holders[0].account_id,
                    type=TxnType.VALUATION,
                    date=when,
                    symbol=sym,
                    price=amount,
                    currency=holders[0].currency,
                )
            )
        except ValueError as e:
            app.notify(str(e), severity="error")
            return
        except SAVE_ERRORS as e:
            app.notify(str(e), title="Not saved", severity="error")
            ask(value)
            return
        app.after_change(f"{sym} valued at {fmt.money(amount, privacy=app.privacy)}")

    def ask(value: str) -> None:
        hint = f"Manual assets: {', '.join(manual)}"
        app.push_screen(PromptScreen("Update manual asset value", "SYMBOL VALUE [DATE]", value, hint=hint), done)

    ctx_sym = app.context_symbol()
    ask((ctx_sym if ctx_sym in manual else manual[0]) + " ")


def action_room(app: MarketPulseApp) -> None:
    def done(result) -> None:
        if result:
            app.after_change(f"{result[0]} room saved")

    app.push_screen(RoomForm(save=lambda room: app.tracker.store.set_room(*room)), done)
