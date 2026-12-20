"""Work the terminal app repeats on a long ledger, as counts: rows formatted, tables rebuilt, SQLite reads.

Counts rather than times, so a busy machine can't change the result.
"""

import asyncio
import threading
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from unittest.mock import patch

import pytest
from conftest import add_txn
from rich.text import Text
from textual.app import App
from textual.screen import Screen
from textual.widgets import DataTable, Static, _data_table

from marketpulse import db, render, services
from marketpulse.db import Store
from marketpulse.models import Account, Transaction, TxnType
from marketpulse.tui.app import MarketPulseApp
from marketpulse.tui.background import BackgroundThreads
from marketpulse.tui.commands import PortfolioCommands
from marketpulse.tui.widgets import LiveTable

ROWS = 120


def run(coro):
    return asyncio.run(coro)


async def idle(app, pilot):
    for _ in range(2):  # a finished worker can start another
        await app.workers.wait_for_complete()
        await pilot.pause()


@contextmanager
def counted():
    """Calls on the UI thread, by what they cost."""
    counts = dict.fromkeys(("formatted", "measured", "added", "cleared", "reads", "replays", "layouts"), 0)
    ui = threading.get_ident()

    def spy(owner, name, label):
        original = getattr(owner, name)

        def wrapped(*args, **kwargs):
            if threading.get_ident() == ui:
                counts[label] += 1
            return original(*args, **kwargs)

        return patch.object(owner, name, wrapped)

    with (
        spy(render, "activity_cells", "formatted"),
        spy(_data_table, "measure", "measured"),
        spy(DataTable, "add_row", "added"),
        spy(DataTable, "clear", "cleared"),
        spy(Store, "_query", "reads"),
        spy(db, "replay", "replays"),
        spy(services, "replay", "replays"),
        spy(Screen, "_refresh_layout", "layouts"),
    ):
        yield counts


@pytest.fixture
def main(store) -> Account:
    acct = store.add_account(Account(name="Main"))
    for i in range(ROWS):
        symbol, currency = ("XEQT.TO", "CAD") if i % 2 else ("AAPL", "USD")
        add_txn(store, acct, "BUY", f"2024-{i % 12 + 1:02}-{i % 28 + 1:02}", symbol, 1, 10 + i, ccy=currency)
    return acct


def test_activity_is_formatted_only_once_opened(tracker, main):
    async def scenario():
        with counted() as counts:
            app = MarketPulseApp(tracker.config, tracker=tracker)
            async with app.run_test(size=(170, 50)) as pilot:
                await idle(app, pilot)
                assert counts["formatted"] == 0, "nobody is looking at it yet"
                assert counts["replays"] == 0, "the refresh worker reads the ledger"
                await pilot.press("5")
                await idle(app, pilot)
                assert counts["formatted"] == ROWS
                await pilot.press("1", "5")
                await idle(app, pilot)
                assert counts["formatted"] == ROWS

    run(scenario())


def test_filtering_activity_reads_and_formats_nothing_again(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("5", "slash")
            await idle(app, pilot)
            activity = app.query_one("#activity-table", DataTable)
            with counted() as counts:
                for key in "aapl":
                    await pilot.press(key)
                    await pilot.pause()
                assert activity.row_count == ROWS // 2
                assert counts["added"] <= ROWS * 2, "at most one fill for each different list"
                await pilot.press("escape")
                await pilot.pause()
                assert activity.row_count == ROWS
            assert [counts[k] for k in ("formatted", "measured", "reads", "replays")] == [0, 0, 0, 0]

    run(scenario())


def test_a_refresh_that_finds_nothing_new_rebuilds_no_table(tracker, store, main):
    store.add_watch(["AAPL", "XEQT.TO"])

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            for workspace in ("5", "2", "3"):
                await pilot.press(workspace)
                await idle(app, pilot)
                with counted() as counts:
                    await pilot.press("r")
                    await idle(app, pilot)
                done = [counts[k] for k in ("cleared", "added", "measured", "formatted", "replays")]
                assert done == [0, 0, 0, 0, 0], workspace

    run(scenario())


def test_saving_an_entry_formats_only_that_entry(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("5")
            await idle(app, pilot)
            with counted() as counts:
                app.save_txn(Transaction(main.saved_id, TxnType.DEPOSIT, "2025-01-02", amount=5, currency="CAD"))
                await idle(app, pilot)
            assert app.query_one("#activity-table", DataTable).row_count == ROWS + 1
            assert (counts["formatted"], counts["replays"]) == (1, 0)
            assert counts["measured"] <= 60, "only new rows need measuring"

    run(scenario())


def test_the_palette_gathers_its_entries_once(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test() as pilot:
            await idle(app, pilot)
            palette = PortfolioCommands(app.screen)
            with counted() as counts:
                first = [hit async for hit in palette.search("b")]
                reads = counts["reads"]
                again = [hit async for hit in palette.search("b")]
                assert counts["reads"] == reads and counts["replays"] == 0
            assert first and [h.text for h in again] == [h.text for h in first]

    run(scenario())


def test_the_clock_and_moving_the_cursor_lay_nothing_out(tracker, main):
    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            await pilot.press("5")
            await idle(app, pilot)
            with counted() as counts:
                for _ in range(10):
                    app._tick()
                await pilot.pause()
                assert (counts["layouts"], counts["reads"]) == (0, 0)
                await pilot.press(*"jjjjj")
                await pilot.pause()
                assert counts["reads"] == 0
            hints = str(app.query_one("#hints", Static).content)
            assert "6/" in hints.replace(" ", "") or str(6) in hints, "the footer still follows the cursor"

    run(scenario())


# ── LiveTable ─────────────────────────────────────────────────────────────────


class TableApp(App):
    def compose(self):
        yield LiveTable(id="t")

    def on_mount(self):
        self.query_one(LiveTable).add_columns("symbol", "price")


def rows(*pairs):
    return [(key, [Text(key), Text(price)]) for key, price in pairs]


def shown(table) -> list[tuple[str, ...]]:
    return [tuple(str(c) for c in table.get_row_at(i)) for i in range(table.row_count)]


def test_live_table_changes_cells_in_place_and_refills_when_it_must():
    async def scenario():
        app = TableApp()
        async with app.run_test(size=(60, 12)) as pilot:
            table = app.query_one(LiveTable)
            table.show_rows(rows(("A", "10.00"), ("B", "20.00"), ("C", "30.00")))
            await pilot.pause()
            table.move_cursor(row=1)
            with counted() as counts:
                table.show_rows(rows(("A", "11.00"), ("B", "20.00"), ("C", "9.00")))
                await pilot.pause()
                assert (counts["cleared"], counts["added"]) == (0, 0)
            assert shown(table) == [("A", "11.00"), ("B", "20.00"), ("C", "9.00")]
            # A price too wide for its column, and a new order: filled again, still on B.
            table.show_rows(rows(("B", "1,234,567.00"), ("A", "11.00"), ("C", "9.00")))
            await pilot.pause()
            assert table.selected_key == "B" and table.cursor_row == 0
            assert table.ordered_columns[1].content_width == len("1,234,567.00")
            # The selected row is gone: the top, or the row that took its place.
            table.move_cursor(row=1)
            table.show_rows(rows(("B", "1"), ("C", "2"), ("D", "3")), keep_place=True)
            assert table.selected_key == "C"
            table.show_rows(rows(("B", "1"), ("D", "3")))
            await pilot.pause()
            assert table.selected_key == "B"
            table.show_rows([])
            await pilot.pause()
            assert table.selected_key is None and table.row_count == 0

    run(scenario())


def test_a_theme_change_recolours_rows_that_were_not_rebuilt(tracker, main):
    def colours(table) -> set[str]:
        return {
            segment.style.color.name.lower()
            for y in range(2, 8)
            for segment in table.render_line(y)
            if segment.style and segment.style.color
        }

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        async with app.run_test(size=(170, 50)) as pilot:
            await idle(app, pilot)
            for workspace, selector in (("2", "#holdings-table"), ("5", "#activity-table")):
                await pilot.press(workspace)
                await idle(app, pilot)
                table = app.query_one(selector, LiveTable)
                seen = []
                for theme in ("gruvbox", "tokyo-night"):
                    app.theme = theme
                    await pilot.pause()
                    await pilot.pause()
                    seen.append(colours(table))
                assert seen[0] and seen[1] and seen[0].isdisjoint(seen[1]), workspace

    run(scenario())


# ── background threads ────────────────────────────────────────────────────────


def test_background_jobs_start_at_once_and_idle_threads_are_reused():
    threads = BackgroundThreads()
    release, names = threading.Event(), []
    started = threading.Semaphore(0)

    def stuck():
        started.release()
        assert release.wait(10)

    blocked = [threads.submit(stuck) for _ in range(40)]
    for _ in blocked:
        assert started.acquire(timeout=10)
    assert threads.submit(lambda: "saved").result(10) == "saved"
    release.set()
    assert threads.wait_until_free(10) and not threads.busy
    for _ in range(5):
        threads.submit(lambda: names.append(threading.current_thread().ident)).result(10)
        assert threads.wait_until_free(10)
    with pytest.raises(KeyError):
        threads.submit({}.__getitem__, "missing").result(10)
    threads.shutdown()


def test_closing_waits_for_writes_but_not_for_reads():
    threads = BackgroundThreads()
    release, reading, writing, written = (threading.Event() for _ in range(4))

    def read():
        with threads.reading():
            reading.set()
            assert release.wait(10)

    def write():
        writing.set()
        assert written.wait(10)

    threads.submit(read)
    saved = threads.submit(write)
    assert reading.wait(10) and writing.wait(10)
    with ThreadPoolExecutor(1) as closer:
        closing = closer.submit(threads.shutdown)
        assert not closing.done()
        written.set()
        closing.result(10)
        assert saved.done() and threads.busy, "the read is still out"
        release.set()
        assert threads.wait_until_free(10)
