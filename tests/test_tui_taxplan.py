"""The tax-loss plan in the terminal app's Tax workspace."""

import asyncio
from datetime import date, timedelta
from unittest.mock import patch

import pytest
from conftest import add_txn

from marketpulse import fmt
from marketpulse.models import Account, AccountType, Transaction, TxnType
from marketpulse.tui import extras
from marketpulse.tui.app import MarketPulseApp


@pytest.fixture
def margin(store):
    """XEQT.TO bought at $50 and worth $40, and a sale made on New Year's Eve."""
    account = store.add_account(Account(name="Birch Margin"))
    bought = (date.today() - timedelta(200)).isoformat()
    for kind, day, symbol, quantity, price in (
        (TxnType.BUY, bought, "XEQT.TO", 100, 50),
        (TxnType.BUY, "2024-01-05", "OLD.TO", 10, 10),
        (TxnType.SELL, "2024-12-31", "OLD.TO", 10, 15),
    ):
        store.add_transaction(Transaction(account.saved_id, kind, day, symbol, quantity, price, currency="CAD"))
    return account


def tax_workspace(tracker, steps):
    """Open the Tax workspace, then run `steps(app, pilot, text)`; `text()` waits and returns the report."""

    async def scenario():
        app = MarketPulseApp(tracker.config, tracker=tracker)
        app._clear_flash = lambda: None  # its timer can fire after the screen is gone
        async with app.run_test(size=(180, 52)) as pilot:

            async def text():
                await pilot.pause()
                # New prices start a second load, which cancels the first one if it's still running.
                while any(not worker.is_finished for worker in app.workers):
                    await pilot.pause(0.02)
                await pilot.pause()
                return extras.pane_text(app, "#tax-view")

            await text()
            await pilot.press("7")
            await steps(app, pilot, text)

    asyncio.run(scenario())


def test_plan_and_late_sales_follow_the_capital_gains_report(tracker, margin):
    async def steps(app, pilot, text):
        shown = await text()
        assert shown.index("Capital gains") < shown.index("If you sold everything today")
        assert "-1,000.00" in shown and "Sold too late in December" in shown
        await pilot.press("p")
        shown = await text()
        assert "If you sold everything today" in shown and fmt.MASK in shown and "1,000" not in shown

    tax_workspace(tracker, steps)


def test_unpriced_transfer_leaves_sale_and_year_to_date_gain_unknown(tracker, store):
    tfsa = store.add_account(Account(name="Birch TFSA", type=AccountType.TFSA))
    taxable = store.add_account(Account(name="Birch Margin"))
    add_txn(store, tfsa, TxnType.BUY, "2025-01-02", "FICT.TO", 4, 10)
    add_txn(store, tfsa, TxnType.TRANSFER, "2025-02-03", "FICT.TO", 4, target_account_id=taxable.saved_id)
    add_txn(store, taxable, TxnType.SELL, "2025-03-03", "FICT.TO", 4, 13)

    async def steps(app, pilot, text):
        shown = await text()
        assert "2025-03-03" in shown and "FICT.TO" in shown and "52.00" not in shown
        assert "transfer" in shown.lower() and "price" in shown.lower()
        assert "FX missing" not in shown and "FX rate missing" not in shown
        assert "net gain unavailable" in shown

    with patch("marketpulse.services.date", wraps=date) as clock:
        clock.today.return_value = date(2025, 4, 1)
        tax_workspace(tracker, steps)


def test_plan_follows_prices_and_ledger_changes(tracker, fake, margin):
    async def steps(app, pilot, text):
        assert "-1,000.00" in await text()
        fake.set_quote("XEQT.TO", 45.0, currency="CAD")
        await pilot.press("r")
        assert "-500.00" in await text()
        # A refresh elsewhere, then coming back.
        await pilot.press("1")
        fake.set_quote("XEQT.TO", 47.0, currency="CAD")
        await pilot.press("r")
        await text()
        await pilot.press("7")
        assert "-300.00" in await text()
        # The timed refresh, with the workspace open.
        fake.set_quote("XEQT.TO", 48.0, currency="CAD")
        app.load_data(force=True)
        assert "-200.00" in await text()
        sale = Transaction(margin.saved_id, TxnType.SELL, date.today().isoformat(), "XEQT.TO", 50, 48, currency="CAD")
        await app.save_txn(sale).wait()
        shown = (await text()).partition("If you sold everything today")[2]
        assert "-100.00" in shown and "-200.00" not in shown

    tax_workspace(tracker, steps)


def test_a_plan_failure_keeps_the_tax_report(tracker, margin):
    async def steps(app, pilot, text):
        shown = await text()
        assert "Capital gains" in shown and "Could not build the tax-loss plan" in shown
        assert "tax" not in app.load_errors

    with patch.object(tracker, "tax_plan", side_effect=OSError("Fictional price failure")):
        tax_workspace(tracker, steps)
