"""The terminal app under a slow or failing network, database or worker: nothing stale, stuck or lost.

Ordering is controlled with events; the ten-second waits only bound a failing test.
"""

import asyncio
import os
import sqlite3
import subprocess
import sys
import threading
from concurrent.futures import ThreadPoolExecutor
from threading import Event
from unittest.mock import call, patch

import pytest
from conftest import add_txn
from textual.widgets import DataTable, Input, Select, Static

from marketpulse.db import Store
from marketpulse.market import MarketData, MarketError
from marketpulse.models import Account, Alert, Quote, Transaction, TxnType, today
from marketpulse.tui.app import MarketPulseApp
from marketpulse.tui.screens import AccountForm, AlertForm, RoomForm, SearchScreen, TransactionForm
from marketpulse.tui.widgets import ChartView, TopBar

LOCKED = sqlite3.OperationalError("database is locked")


def run(coro):
    return asyncio.run(coro)


async def idle(app, pilot):
    await app.workers.wait_for_complete()
    await pilot.pause()


async def waited(wait, *args) -> None:
    """Wait for a worker thread without borrowing one of the app's, while the app keeps running."""
    with ThreadPoolExecutor(1) as waiter:
        assert await asyncio.get_running_loop().run_in_executor(waiter, wait, *args), "it never got there"


async def arrived(event: Event) -> None:
    await waited(event.wait, 10)


async def threads_done(app, pilot) -> None:
    """Also the threads of cancelled workers, which `idle` doesn't wait for."""
    await waited(app.threads.wait_until_free, 10)
    await pilot.pause()


async def until(pilot, condition) -> None:
    """For a form's own lookup, which starts after a delay: starting another here would cancel it."""
    async with asyncio.timeout(10):
        while not condition():
            await pilot.pause(0.01)


def messages(app) -> list[str]:
    return [n.message for n in app._notifications]


def keys(table: DataTable) -> list[str]:
    return [str(k.value) for k in table.rows]


def table(app, selector: str) -> DataTable:
    return app.query_one(selector, DataTable)


class Gate:
    """Wraps a function so its calls, or only the first one, wait until `release` is set."""

    def __init__(self, function, *, only_first: bool = False):
        self.function, self.only_first = function, only_first
        self.started, self.release = Event(), Event()

    def __call__(self, *args, **kwargs):
        first = not self.started.is_set()
        self.started.set()
        if first or not self.only_first:
            assert self.release.wait(10)
        return self.function(*args, **kwargs)


@pytest.fixture
def main(store) -> Account:
    acct = store.add_account(Account(name="Main"))
    add_txn(store, acct, "BUY", "2024-01-02", "XEQT.TO", 10, 30)
    add_txn(store, acct, "BUY", "2024-01-03", "AAPL", 2, 100, ccy="USD")
    return acct


# ── startup with a slow network ───────────────────────────────────────────────


def test_saved_prices_show_before_the_network_answers_and_have_no_side_effects(
    tracker, store, fake, main, notifications
):
    tracker.valuation(record=False)  # saves the prices, as an earlier session would
    store.add_watch(["AAPL"])
    store.add_alert(Alert(symbol="AAPL", condition="above", threshold=150))
    app_tracker = type(tracker)(store, MarketData(transport=fake, store=store), tracker.config)
    gate = Gate(fake.get_json)

    async def scenario():
        with patch.object(fake, "get_json", gate):
            app = MarketPulseApp(tracker.config, tracker=app_tracker)
            async with app.run_test(size=(170, 50)) as pilot:
                try:
                    await arrived(gate.started)
                    await pilot.press("2")
                    await pilot.pause()
                    assert app.view is not None and app.view.net_worth == pytest.approx(10 * 40 + 2 * 200 * 1.35)
                    assert len(keys(table(app, "#holdings-table"))) == 2
                    assert app.watch_quotes["AAPL"].price == 200
                    assert app.query_one(TopBar).loading, "the refresh is still running"
                    assert app.refreshed_at is None, "saved prices aren't a refresh"
                    assert store.snapshots() == []
                    assert not store.alerts()[0].triggered_at
                    assert notifications == [] and messages(app) == []
                finally:
                    gate.release.set()
                await idle(app, pilot)
                assert len(store.snapshots()) == 1
                assert store.alerts()[0].triggered_at and len(notifications) == 1
                assert app.flash == {}, "replacing saved prices isn't a price move"
                assert not app.query_one(TopBar).loading

    run(scenario())


def test_a_saved_transaction_shows_in_holdings_before_the_network_answers(tracker, store, fake, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            tracker.market.clear_cache()
            gate = Gate(fake.get_json)
            with patch.object(fake, "get_json", gate):
                try:
                    app.save_txn(
                        Transaction(main.saved_id, TxnType.BUY, "2024-02-01", "XEQT.TO", 5, 31, currency="CAD")
                    )
                    await arrived(gate.started)
                    await pilot.pause()
                    held = next(p for p in app.view.positions if p.symbol == "XEQT.TO")
                    assert held.quantity == 15
                finally:
                    gate.release.set()
                await idle(app, pilot)

    run(scenario())


def test_a_portfolio_with_no_saved_price_waits_instead_of_showing_zero(tracker, fake, main):
    gate = Gate(fake.get_json)

    async def scenario():
        with patch.object(fake, "get_json", gate):
            app = MarketPulseApp(tracker.config, tracker=tracker)
            async with app.run_test(size=(170, 50)) as pilot:
                try:
                    await arrived(gate.started)
                    await pilot.pause()
                    assert app.view is None and messages(app) == []
                finally:
                    gate.release.set()
                await idle(app, pilot)
                assert app.view is not None and not app.view.excluded

    run(scenario())


def test_a_holding_with_no_saved_price_is_reported_only_once_the_refresh_fails(tracker, store, main):
    tracker.valuation(record=False)
    add_txn(store, main, "BUY", "2024-02-01", "NEW.TO", 1, 10)

    def fail(**kwargs):
        raise OSError("Fictional failure")

    gate = Gate(fail)

    async def scenario():
        with patch.object(tracker, "valuation", gate):
            app = MarketPulseApp(tracker.config, tracker=tracker)
            async with app.run_test(size=(170, 50)) as pilot:
                try:
                    await arrived(gate.started)
                    await pilot.pause()
                    assert app.view is not None and len(app.view.excluded) == 1
                    assert messages(app) == [], "the refresh is about to price it"
                finally:
                    gate.release.set()
                await idle(app, pilot)
                assert any("excludes 1 position(s) without a price" in m for m in messages(app))

    run(scenario())


# ── results for something the user has moved on from ──────────────────────────


def test_a_new_symbol_never_saves_at_the_previous_symbols_live_price(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("1", "b")
            form = app.screen
            assert isinstance(form, TransactionForm)
            form.query_one("#f-symbol", Input).value = "AAPL"
            await until(pilot, lambda: form.live_price == 200)
            form.query_one("#f-quantity", Input).value = "3"
            gate = Gate(tracker.market.quote)
            with patch.object(tracker.market, "quote", gate):
                try:
                    form.query_one("#f-symbol", Input).value = "XEQT.TO"
                    await arrived(gate.started)  # its lookup hasn't answered yet
                    await pilot.pause()
                    assert "Apple" not in str(form.query_one("#f-live", Static).content)
                    form.action_save()
                    await pilot.pause()
                    assert app.screen is form
                    assert "Enter a price" in str(form.query_one("#form-error", Static).content)
                finally:
                    gate.release.set()
                await threads_done(app, pilot)

    run(scenario())
    assert len(store.transactions()) == 2


def test_a_late_lookup_for_another_account_is_dropped(tracker, store, main):
    other = store.add_account(Account(name="Other"))

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            gate = Gate(tracker.market.quote, only_first=True)
            finished = Event()
            fetch = TransactionForm._set_live

            def track(form, *args):
                fetch(form, *args)
                finished.set()

            with patch.object(tracker.market, "quote", gate), patch.object(TransactionForm, "_set_live", track):
                app.push_screen(TransactionForm(tracker, symbol="XEQT.TO", account_id=main.saved_id))
                await arrived(gate.started)  # opening it with a symbol looks that up
                form = app.screen
                form.account_id = other.saved_id
                form._lookup()
                await arrived(finished)
                assert "held" not in str(form.query_one("#f-live", Static).content)
                gate.release.set()
                await threads_done(app, pilot)
                assert "held" not in str(form.query_one("#f-live", Static).content)

    run(scenario())


def test_moving_through_holdings_fetches_history_for_the_row_that_is_left_selected(tracker, store, fake, main):
    symbols = [f"FIC{i}.TO" for i in range(12)]
    for symbol in symbols:
        fake.set_quote(symbol, 10, 10, "CAD")
        add_txn(store, main, "BUY", "2024-02-01", symbol, 1, 10)

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            started, release = Event(), Event()
            asked = []

            def history(symbol, period):
                asked.append(symbol)
                started.set()
                assert release.wait(10)
                return []

            with patch.object(tracker.market, "history", history):
                try:
                    await pilot.press("2", *["j"] * 13)
                    await arrived(started)
                    assert len(asked) <= 2, "passing over a row doesn't queue a request for it"
                finally:
                    release.set()
                await idle(app, pilot)
                await idle(app, pilot)
            selected = app.context_symbol()
            assert selected in asked and len(asked) <= 4

    run(scenario())


def test_a_refresh_keeps_the_selected_holding_and_its_detail(tracker, store, fake, main):
    fake.set_history("AAPL", {"2024-01-02": 100.0, "2024-01-03": 101.0})
    fake.set_history("XEQT.TO", {"2024-01-02": 30.0, "2024-01-03": 31.0})

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("2", "j")
            await idle(app, pilot)
            selected = app._detail_key
            assert selected == keys(table(app, "#holdings-table"))[1]
            shown = []
            show = app._show_position
            app._show_position = lambda key: (shown.append(key), show(key))
            fake.set_quote("AAPL", 210.0, 190.0, "USD", "Apple Inc.")
            fake.set_quote("XEQT.TO", 41.0, 40.5, "CAD", "iShares Core Equity ETF Portfolio", "ETF")
            await pilot.press("r")
            await idle(app, pilot)
            assert app._selected_key(table(app, "#holdings-table")) == selected == app._detail_key
            assert shown == [], "the detail pane never jumped to the first row"

    run(scenario())


def test_refresh_and_price_flash_timers_only_update_a_running_app(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            with (
                patch.object(app, "load_data") as load,
                patch.object(app, "render_holdings", wraps=app.render_holdings) as holdings,
                patch.object(app, "render_watchlist", wraps=app.render_watchlist) as watchlist,
            ):
                app._timed_refresh()
                load.assert_called_once_with()
                app.flash = {"AAPL": 1}
                app._clear_flash()
                assert not app.flash
                holdings.assert_called_once_with()
                watchlist.assert_called_once_with()
            app.flash = {"AAPL": -1}
        # Textual can deliver queued timer callbacks after it has removed the widgets.
        app._clear_flash()
        app._timed_refresh()

    run(scenario())


def test_a_refresh_keeps_typing_focus_and_scroll_position(tracker, store, fake, main):
    for i in range(80):
        fake.set_quote(f"FIC{i:02}.TO", 10, 10, "CAD")
        add_txn(store, main, "BUY", "2024-02-01", f"FIC{i:02}.TO", 1, 10)

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 30)) as pilot:
            await idle(app, pilot)
            await pilot.press("2")
            holdings = table(app, "#holdings-table")
            holdings.move_cursor(row=40)
            await pilot.pause()
            holdings.scroll_to(y=35, animate=False, immediate=True)
            await pilot.pause()
            assert holdings.scroll_y == 35
            selected, line = app._selected_key(holdings), holdings.cursor_row - holdings.scroll_y
            # Wide enough to need a wider column, and now the largest holding, so it moves to the top.
            fake.set_quote("FIC50.TO", 1234567.89, 10, "CAD")
            app.load_data(force=True)
            await idle(app, pilot)
            await pilot.pause()
            assert keys(holdings)[0].endswith("FIC50.TO")
            assert app._selected_key(holdings) == selected
            assert holdings.cursor_row - holdings.scroll_y == line, "it stays on the same line of the screen"

            await pilot.press("F", "f", "i")
            app.load_data(force=True)
            await pilot.press("c")
            await idle(app, pilot)
            assert app.focused is app.query_one("#holdings-filter") and app.focused.value == "fic"

            await pilot.press("escape", "b")
            form = app.screen
            form.query_one("#f-note", Input).value = "half typed"
            form.query_one("#f-note").focus()
            app.load_data(force=True)
            await idle(app, pilot)
            assert app.screen is form and form.query_one("#f-note", Input).value == "half typed"
            assert app.focused is form.query_one("#f-note")

    run(scenario())


# ── failures that used to close the app ───────────────────────────────────────


def test_an_unexpected_lookup_error_keeps_the_form_and_its_values(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("1", "b")
            form = app.screen
            form.query_one("#f-quantity", Input).value = "3"
            for failure in (KeyError("meta"), LOCKED):
                symbol = f"AAPL{failure.args[0][0].upper()}"
                with patch.object(tracker.market, "quote", side_effect=failure) as quote:
                    form.query_one("#f-symbol", Input).value = symbol
                    await until(pilot, lambda quote=quote, symbol=symbol: call(symbol) in quote.mock_calls)
                    await threads_done(app, pilot)
            assert app.is_running and app.screen is form
            assert form.query_one("#f-quantity", Input).value == "3"

    run(scenario())


def test_an_unexpected_chart_error_replaces_the_loading_message(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 40)) as pilot:
            await idle(app, pilot)
            with patch.object(tracker.market, "history", side_effect=ValueError("Bad response")):
                app.open_chart("AAPL")
                await idle(app, pilot)
            assert app.is_running
            assert app.query_one(ChartView).message == "Bad response"

    run(scenario())


def test_a_failed_chart_refresh_keeps_the_chart_on_screen(tracker, fake, main):
    fake.set_history("AAPL", {"2024-01-02": 100.0, "2024-01-03": 101.0})

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 40)) as pilot:
            await idle(app, pilot)
            app.open_chart("AAPL")
            await idle(app, pilot)
            bars = app.query_one(ChartView).bars
            assert bars
            with patch.object(tracker.market, "history", side_effect=MarketError("network error: offline")):
                await pilot.press("r")
                await idle(app, pilot)
            assert app.query_one(ChartView).bars == bars
            assert "network error: offline" in messages(app)

    run(scenario())


def test_an_unexpected_search_error_keeps_the_local_matches(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 40)) as pilot:
            await idle(app, pilot)
            await pilot.press("slash")
            screen = app.screen
            assert isinstance(screen, SearchScreen)
            screen.query_one("#q", Input).value = "AAP"
            await pilot.pause()
            with patch.object(tracker.market, "search", side_effect=TypeError("Bad response")):
                screen._search("AAP")
                await idle(app, pilot)
            assert app.screen is screen
            assert "Online search unavailable" in str(screen.query_one("#search-hint").render())

    run(scenario())


@pytest.mark.parametrize("failure", [LOCKED, RuntimeError("Fictional failure")])
def test_a_failed_import_is_reported(tracker, main, tmp_path, failure):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            with patch("marketpulse.csvio.import_transactions", side_effect=failure):
                app.import_csv(str(tmp_path / "fictional.csv"))
                await idle(app, pilot)
            assert app.is_running and str(failure) in messages(app)
            app.action_import_csv()
            await pilot.pause()
            typed = app.screen.query_one("#p-input", Input).value
            assert typed == str(tmp_path / "fictional.csv"), "it can be tried again without typing the path"

    run(scenario())


def test_a_locked_database_is_reported_by_every_direct_write(tracker, store, main):
    store.add_watch(["AAPL", "XEQT.TO"])
    store.add_alert(Alert(symbol="AAPL", condition="above", threshold=1000))

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            steps = [
                ("3", ["J"]),  # reorder the watchlist
                ("3", ["W"]),  # remove from the watchlist
                ("3", ["x", "y"]),
                ("8", ["space"]),  # pause an alert
                ("8", ["x", "y"]),
                ("7", ["x", "y"]),  # delete an account
                ("5", ["x", "y"]),  # delete a transaction
                ("5", ["u", "y"]),
            ]
            for workspace, presses in steps:
                await pilot.press(workspace)
                await idle(app, pilot)
                app.clear_notifications()
                with patch.object(store, "_write", side_effect=LOCKED):
                    for key in presses:
                        await pilot.press(key)
                        await pilot.pause()
                    await pilot.pause()
                assert app.is_running and "database is locked" in messages(app), (workspace, presses)
            assert len(app.screen_stack) == 1

    run(scenario())
    assert store.watchlist() == ["AAPL", "XEQT.TO"] and store.alerts()[0].active
    assert len(store.transactions()) == 2 and store.get_account(main.saved_id)


def test_a_refresh_that_cannot_read_the_database_keeps_an_open_form(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("1", "b")
            form = app.screen
            form.query_one("#f-note", Input).value = "half typed"
            query, ui = store._query, threading.get_ident()

            def fails_for_the_views(*args):
                if threading.get_ident() == ui:
                    raise LOCKED
                return query(*args)

            with patch.object(store, "_query", fails_for_the_views):
                app.load_data(force=True)
                await idle(app, pilot)
            assert app.is_running and app.screen is form
            assert form.query_one("#f-note", Input).value == "half typed"
            assert "database is locked" in messages(app)
            assert not app.query_one(TopBar).loading

    run(scenario())


def test_a_key_that_cannot_read_the_database_reports_it(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            for workspace, key in (("1", "b"), ("8", "space"), ("7", "x")):
                await pilot.press(workspace)
                await idle(app, pilot)
                app.clear_notifications()
                with patch.object(store, "_query", side_effect=LOCKED):
                    await pilot.press(key)
                    await pilot.pause()
                assert app.is_running and "database is locked" in messages(app), key

    run(scenario())


def test_alert_and_room_forms_stay_open_when_the_save_fails(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            for open_form, form_type, field, value in [
                (app.action_alert, AlertForm, "#l-threshold", "250"),
                (app.action_room, RoomForm, "#r-amount", "7000"),
            ]:
                open_form()
                await pilot.pause()
                form = app.screen
                assert isinstance(form, form_type)
                if form_type is AlertForm:
                    form.query_one("#l-symbol", Input).value = "AAPL"
                form.query_one(field, Input).value = value
                with patch.object(store, "_write", side_effect=LOCKED):
                    form.action_save()
                    await pilot.pause()
                assert app.screen is form and form.query_one(field, Input).value == value
                assert "database is locked" in str(form.query_one("#form-error", Static).content)
                form.action_save()
                await idle(app, pilot)
                assert app.screen is not form

    run(scenario())
    assert store.alerts()[0].threshold == 250 and store.rooms()["TFSA"][1] == 7000


def test_editing_an_entry_of_an_archived_account_works(tracker, store, main):
    old = store.add_account(Account(name="Closed"))
    entry = add_txn(store, old, "DEPOSIT", "2024-05-01", amount=5)
    old.archived = True
    store.update_account(old)

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("5")
            await pilot.pause()
            assert app._selected_key(table(app, "#activity-table")) == str(entry.id)
            await pilot.press("e")
            await pilot.pause()
            form = app.screen
            assert isinstance(form, TransactionForm)
            form.query_one("#f-note", Input).value = "corrected"
            form.action_save()
            await idle(app, pilot)

    run(scenario())
    saved = next(t for t in store.transactions() if t.id == entry.id)
    assert (saved.note, saved.account_id) == ("corrected", old.id)


# ── input that used to be lost ────────────────────────────────────────────────


@pytest.mark.parametrize(("kind", "price"), [("BUY", "151.25"), ("BUY", "0"), ("SELL", "0")])
def test_a_failed_save_reopens_the_form_with_what_was_typed(tracker, store, main, kind, price):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            app.action_trade(kind)
            await pilot.pause()
            form = app.screen
            fields = {"symbol": "AAPL", "quantity": "1", "price": price, "note": "typed"}
            for field, value in fields.items():
                form.query_one(f"#f-{field}", Input).value = value
            await pilot.pause()
            with patch.object(store, "_write", side_effect=LOCKED):
                form.action_save()
                await idle(app, pilot)
            reopened = app.screen
            assert isinstance(reopened, TransactionForm) and reopened is not form
            assert "database is locked" in str(reopened.query_one("#form-error", Static).content)
            await until(pilot, lambda: reopened.live_price == 200)
            assert {f: reopened.query_one(f"#f-{f}", Input).value for f in fields} == fields
            reopened.action_save()
            await idle(app, pilot)
            assert len(app.screen_stack) == 1

    run(scenario())
    added = [t for t in store.transactions() if t.note == "typed"]
    assert len(added) == 1 and (added[0].type, added[0].quantity, added[0].price) == (kind, 1, float(price))


@pytest.mark.parametrize("kind", ["BUY", "SELL"])
def test_edit_and_duplicate_keep_a_zero_price_with_a_live_quote(tracker, store, main, kind):
    entry = add_txn(store, main, kind, today(), "AAPL", 1, 0, ccy="USD", note="zero")

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("5")
            for key in ("e", "d"):
                activity = table(app, "#activity-table")
                activity.move_cursor(row=activity.get_row_index(str(entry.id)), animate=False)
                await pilot.press(key)
                await pilot.pause()
                form = app.screen
                assert isinstance(form, TransactionForm)
                await until(pilot, lambda form=form: form.live_price == 200)
                assert form.query_one("#f-price", Input).value == "0"
                form.action_save()
                await idle(app, pilot)
                assert len(app.screen_stack) == 1

    run(scenario())
    assert [t.price for t in store.transactions() if t.note == "zero"] == [0, 0]


def test_an_entry_comes_back_when_another_window_deleted_its_accounts(tracker, store, main):
    gone, other = store.add_account(Account(name="Gone")), store.add_account(Account(name="Other"))

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            entry = Transaction(gone.saved_id, TxnType.TRANSFER, today(), "AAPL", 3, note="typed", currency="USD")
            entry.target_account_id = other.saved_id
            store.delete_account(gone.saved_id)
            store.delete_account(other.saved_id)
            app.save_txn(entry)
            await idle(app, pilot)
            form = app.screen
            assert isinstance(form, TransactionForm) and form.query_one("#f-note", Input).value == "typed"
            assert "deleted" in str(form.query_one("#form-error", Static).content)
            assert form.query_one("#f-account", Select).value == main.saved_id
            assert form.query_one("#f-target", Select).value is Select.NULL

    run(scenario())


def test_a_failed_save_waits_for_another_open_form(tracker, store, main):
    entry = Transaction(main.saved_id, TxnType.DEPOSIT, today(), amount=12, note="first", currency="CAD")

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(140, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("1", "b")
            other = app.screen
            with patch.object(store, "_write", side_effect=LOCKED):
                app.save_txn(entry)
                await idle(app, pilot)
            assert app.screen is other, "typing in the open form isn't interrupted"
            await pilot.press("escape")
            app._tick()
            await pilot.pause()
            assert isinstance(app.screen, TransactionForm) and app.screen is not other
            assert app.screen.query_one("#f-note", Input).value == "first"

    run(scenario())


def test_a_save_never_waits_behind_stuck_refreshes(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            release = Event()

            def stuck(**kwargs):
                assert release.wait(60)
                raise MarketError("network error: offline")

            with patch.object(tracker, "valuation", stuck):
                try:
                    for _ in range(40):  # more than any default thread pool holds
                        app.load_data(force=True)
                        await pilot.pause()
                    app.save_txn(Transaction(main.saved_id, TxnType.DEPOSIT, today(), amount=9, currency="CAD"))
                    saved = Event()
                    with patch.object(app, "after_change", lambda *a, **k: saved.set()):
                        await arrived(saved)
                finally:
                    release.set()
                await idle(app, pilot)

    run(scenario())
    assert any(t.amount == 9 for t in store.transactions())


QUIT = """
import sys, threading
from marketpulse import alerts, themes
themes.omarchy_active = lambda dirs=None: None
alerts.notify = lambda *a, **k: True
from marketpulse.config import Config
from marketpulse.db import Store
from marketpulse.market import CurlTransport
from marketpulse.models import Account, Alert, Transaction, TxnType
from marketpulse.tui import app as tui_app, run

store = Store()
account = store.add_account(Account(name="Fictional"))
store.add_transaction(Transaction(account.id, TxnType.BUY, "2024-01-02", "XEQT.TO", 1, 30, currency="CAD"))
if sys.argv[1] == "alert":
    store.add_alert(Alert("ONLY", "above", 10))
store.close()
asked = threading.Event()

def never_answers(self, url, params, **kwargs):
    if sys.argv[1] == "alert" and "ONLY" not in params.get("symbols", "").split(","):
        return {"spark": {"result": []}}
    asked.set()
    threading.Event().wait()

CurlTransport.get_json = never_answers
start, add = tui_app.MarketPulseApp.run, Store.add_transaction

async def quit_(pilot):
    app = pilot.app
    while not asked.is_set():
        await pilot.pause(0.01)

    def add_once_closed(self, txn):
        while app.is_running:
            threading.Event().wait(0.01)
        if txn.amount == 13:
            raise ValueError("Fictional refusal")
        return add(self, txn)

    Store.add_transaction = add_once_closed
    for amount in (12, 13):
        app.save_txn(Transaction(account.id, TxnType.DEPOSIT, "2024-01-03", amount=amount, currency="CAD"))
    app.action_backfill()  # asks for years of prices before it writes anything
    await pilot.press("q")

tui_app.MarketPulseApp.run = lambda self: start(self, headless=True, auto_pilot=quit_)
run(Config())
print("closed")
"""


@pytest.mark.parametrize("blocked", ["holding", "alert"])
def test_quitting_finishes_saves_but_never_waits_for_the_network(tmp_path, blocked):
    env = {
        **os.environ,
        "MARKETPULSE_DATA": str(tmp_path / "quit"),
        "MARKETPULSE_CONFIG": str(tmp_path / "quit" / "config.toml"),
    }
    done = subprocess.run([sys.executable, "-c", QUIT, blocked], env=env, capture_output=True, text=True, timeout=45)
    assert done.returncode == 0, done.stderr
    assert "Not saved" in done.stderr and "Fictional refusal" in done.stderr
    store = Store(tmp_path / "quit" / "marketpulse.db")
    try:
        assert [t.amount for t in store.transactions() if t.type is TxnType.DEPOSIT] == [12]
    finally:
        store.close()


# ── failures hidden from the user, or states that never end ───────────────────


def test_a_failed_first_load_lists_the_watchlist_without_loading_forever(tracker, store):
    store.add_watch(["AAPL"])

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        failing = patch.object(tracker, "valuation", side_effect=OSError("Fictional failure"))
        failing.start()
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            failing.stop()
            await pilot.press("3")
            row = " ".join(str(c) for c in table(app, "#watch-table").get_row_at(0))
            assert "AAPL" in row and "loading" not in row
            await pilot.press("r")
            await idle(app, pilot)
            assert "200.00" in " ".join(str(c) for c in table(app, "#watch-table").get_row_at(0))

    run(scenario())


def test_a_failed_alert_check_still_shows_the_new_prices(tracker, store, main):
    store.add_alert(Alert(symbol="AAPL", condition="above", threshold=150))

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        with patch.object(tracker, "check_alerts", side_effect=LOCKED):
            async with app.run_test() as pilot:
                await idle(app, pilot)
                assert_prices_shown(app)

    def assert_prices_shown(app):
        assert app.view is not None and app.view.net_worth > 0 and "portfolio" not in app.load_errors
        assert "database is locked" in messages(app)
        assert not app.query_one(TopBar).loading

    run(scenario())


def test_a_stale_watchlist_quote_cannot_hide_the_price_that_triggered_an_alert(tracker, store, main, notifications):
    store.add_alert(Alert("AAPL", "above", 150))
    watch = (["AAPL"], {"AAPL": Quote("AAPL", 120, 115, currency="USD", stale=True)}, {})

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        with patch.object(tracker, "watchlist_quotes", return_value=watch):
            async with app.run_test() as pilot:
                await idle(app, pilot)
                await pilot.press("8")
                row = table(app, "#alerts-table").get_row_at(0)
                assert "triggered" in str(row[2]) and "200.00" in str(row[3])
                assert len(notifications) == 1

    run(scenario())


def test_an_unavailable_alert_quote_is_not_retried_during_the_write(tracker, store, main, fake, notifications):
    store.add_alert(Alert("ONLY", "above", 10))
    store.add_alert(Alert("AAPL", "above", 150))

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            assert app.view is not None and not app.load_errors

    run(scenario())
    requests = [params.get("symbols", "").split(",") for _, params in fake.calls]
    assert [symbols for symbols in requests if "ONLY" in symbols] == [["ONLY"]]
    assert [a.symbol for a in store.alerts() if a.triggered_at] == ["AAPL"]
    assert len(notifications) == 1


def test_cancelling_an_alert_lookup_only_defers_alerts_still_waiting_for_a_price(
    tracker, store, fake, main, notifications
):
    tracker.config.market_strip = []
    fake.set_quote("WATCH", 30)
    store.add_watch(["WATCH"])
    fake.set_quote("ONLY", 20)
    get_json = fake.get_json
    gate = Gate(get_json)

    def wait_for_alert_only(url, params):
        if "ONLY" in params.get("symbols", "").split(","):
            return gate(url, params)
        return get_json(url, params)

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            store.add_alert(Alert("AAPL", "above", 150))
            store.add_alert(Alert("WATCH", "above", 20))
            store.add_alert(Alert("ONLY", "above", 10))
            with patch.object(fake, "get_json", wait_for_alert_only):
                try:
                    worker = app.load_data(force=True)
                    await arrived(gate.started)
                    assert {a.symbol for a in store.alerts() if a.triggered_at} == {"AAPL", "WATCH"}
                    assert len(notifications) == 2
                    worker.cancel()
                finally:
                    gate.release.set()
                await threads_done(app, pilot)
            assert {a.symbol for a in store.alerts() if a.triggered_at} == {"AAPL", "WATCH"}
            assert len(notifications) == 2
            app.load_data()
            await idle(app, pilot)
            assert all(a.triggered_at for a in store.alerts()) and len(notifications) == 3

    run(scenario())


def test_an_alert_fired_by_a_superseded_refresh_is_still_announced(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            store.add_alert(Alert(symbol="AAPL", condition="above", threshold=150, note="Fictional note"))
            check = tracker.check_alerts
            checked, release = Event(), Event()

            def slow(*args, **kwargs):
                fired = check(*args, **kwargs)
                if fired:
                    checked.set()
                    assert release.wait(10)
                return fired

            with patch.object(tracker, "check_alerts", slow):
                try:
                    app.load_data()
                    await arrived(checked)
                    app.load_data()  # cancels the refresh that has just fired the alert
                    await pilot.pause()
                finally:
                    release.set()
                await threads_done(app, pilot)
            assert messages(app).count("Fictional note") == 1

    run(scenario())


def test_a_refresh_shows_entries_recorded_by_another_process(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("5")
            await pilot.pause()
            activity = table(app, "#activity-table")
            selected = app._selected_key(activity)
            other = Store(store.path)
            try:
                added = add_txn(other, main, "DEPOSIT", "2024-06-01", amount=5)
            finally:
                other.close()
            await pilot.press("r")
            await idle(app, pilot)
            assert keys(activity)[0] == str(added.id) and len(keys(activity)) == 3
            assert app._selected_key(activity) == selected

    run(scenario())


def test_a_snapshot_that_cannot_be_saved_still_shows_the_prices_and_says_so(tracker, store, main):
    async def scenario():
        with patch.object(store, "upsert_snapshot", side_effect=LOCKED):
            app = MarketPulseApp(tracker.config, tracker=tracker)
            async with app.run_test() as pilot:
                await idle(app, pilot)
                assert app.view is not None and app.view.net_worth > 0
                assert "Today's snapshot wasn't saved: database is locked" in messages(app)
                await pilot.press("exclamation_mark")
                body = str(app.screen.query_one("#problems", Static).content)
                assert "Not saved (1)\n  Today's snapshot wasn't saved: database is locked" in body
                assert "Quotes unavailable" not in body

    run(scenario())


def test_privacy_hides_amounts_even_when_the_setting_cannot_be_saved(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("2")
            holdings = table(app, "#holdings-table")
            before = {str(cell) for key in keys(holdings) for cell in holdings.get_row(key)}
            with patch.object(type(app.config), "save", side_effect=OSError(28, "No space left on device")):
                await pilot.press("p")
                await pilot.pause()
            after = {str(cell) for key in keys(holdings) for cell in holdings.get_row(key)}
            assert app.privacy and "+200.00" in before and "+200.00" not in after
            [problem] = [n for n in app._notifications if n.severity == "error"]
            assert problem.title == "Setting not saved" and "No space left on device" in problem.message

    run(scenario())


def test_a_second_transaction_save_cannot_pop_the_base_screen(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            app.action_trade("DEPOSIT")
            await pilot.pause()
            form = app.screen
            assert isinstance(form, TransactionForm)
            form.query_one("#f-amount", Input).value = "75"
            form.action_save()
            form.action_save()
            await pilot.pause()
            await idle(app, pilot)
            assert len(app.screen_stack) == 1

    run(scenario())
    assert [t.amount for t in store.transactions() if t.type is TxnType.DEPOSIT] == [75]


def test_stale_account_actions_cannot_save_again_or_close_another_form(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            underneath = RoomForm()
            await app.push_screen(underneath)
            saved: list[Account] = []
            form = AccountForm(tracker.base, saved.append)
            await app.push_screen(form)
            form.query_one("#a-name", Input).value = "Fictional"
            form.action_save()
            form.action_save()
            assert [a.name for a in saved] == ["Fictional"]
            form.action_cancel()
            await pilot.pause()
            assert app.screen is underneath

    run(scenario())


def test_a_form_sent_twice_saves_once(tracker, store, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            app.push_screen(RoomForm(save=lambda room: saved.append(room)))
            await pilot.pause()
            form = app.screen
            assert isinstance(form, RoomForm)
            form.query_one("#r-amount", Input).value = "7000"
            form.action_save()
            form.action_save()
            await pilot.pause()
            assert not isinstance(app.screen, RoomForm)
        assert len(saved) == 1

    saved: list = []
    run(scenario())
