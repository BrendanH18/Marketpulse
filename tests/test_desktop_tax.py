"""The Tax workspace's bridge (`desktop tax`) and the accountant CSV (`tax --csv`), on a fictional ledger."""

import csv
import json

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse.cli import main
from marketpulse.desktop import tax_report
from marketpulse.models import Account, AccountType, Asset, AssetKind, Transaction, TxnType


@pytest.fixture
def cli(tracker, monkeypatch):
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    return lambda *args: CliRunner().invoke(main, list(args), catch_exceptions=False)


@pytest.fixture
def ledger(store, fake):
    """2024: a superficial loss. 2025: the rebought shares sold at a gain, a USD sale with
    trade-date FX, a EUR sale with no FX rate, and a sale in an account archived since."""
    taxable = store.add_account(Account(name="Fictional Taxable", type=AccountType.NONREG))
    store.add_account(Account(name="Fictional TFSA", type=AccountType.TFSA))
    add_txn(store, taxable, TxnType.BUY, "2024-01-02", "XEQT.TO", 10, 30)
    add_txn(store, taxable, TxnType.SELL, "2024-03-01", "XEQT.TO", 10, 25)  # −$50…
    add_txn(store, taxable, TxnType.BUY, "2024-03-15", "XEQT.TO", 10, 26)  # …bought back within 30 days
    add_txn(store, taxable, TxnType.SELL, "2025-02-03", "XEQT.TO", 10, 35)  # ACB 260 + the denied 50
    add_txn(store, taxable, TxnType.BUY, "2025-01-02", "AAPL", 1, 100, ccy="USD")  # US$100 × 1.30
    add_txn(store, taxable, TxnType.SELL, "2025-03-03", "AAPL", 1, 150, ccy="USD")  # US$150 × 1.40
    add_txn(store, taxable, TxnType.BUY, "2025-01-10", "SAP.DE", 2, 100, ccy="EUR")  # no EURCAD history
    add_txn(store, taxable, TxnType.SELL, "2025-04-01", "SAP.DE", 2, 120, ccy="EUR")
    old = store.add_account(Account(name="Old Margin", type=AccountType.MARGIN))
    add_txn(store, old, TxnType.BUY, "2025-01-06", "ZAG.TO", 100, 15)
    add_txn(store, old, TxnType.SELL, "2025-05-01", "ZAG.TO", 100, 16)
    old.archived = True
    store.update_account(old)
    store.set_room("TFSA", 2025, 7000)
    fake.set_history("USDCAD=X", {"2024-12-20": 1.3, "2025-01-02": 1.3, "2025-03-01": 1.4}, currency="CAD")
    return taxable


def test_tax_report_matches_the_cli_report_year_by_year(tracker, ledger):
    payload = tax_report(tracker)
    json.dumps(payload, allow_nan=False)  # what the CLI emits
    assert (payload["version"], payload["demo"], payload["base_currency"]) == (2, False, "CAD")
    years, _ = tracker.tax_years()  # what `marketpulse tax` shows
    assert [y["year"] for y in payload["years"]] == [y.year for y in years] == [2025, 2024]
    for got, want in zip(payload["years"], years, strict=True):
        assert got["proceeds"] == pytest.approx(want.proceeds)
        assert got["acb"] == pytest.approx(want.cost)
        assert got["denied"] == pytest.approx(want.denied)
        assert got["net_gain"] == pytest.approx(want.net_gain)
        assert got["taxable"] == pytest.approx(want.taxable)
        assert got["dispositions"] == len(want.rows) and got["missing_fx"] == len(want.missing_fx)
        # Per-security totals add up to the year's.
        assert sum(s["net_gain"] for s in got["securities"]) == pytest.approx(want.net_gain)
        assert sum(s["proceeds"] for s in got["securities"]) == pytest.approx(want.proceeds)


def test_superficial_loss_is_denied_and_moves_into_the_rebought_shares(tracker, ledger):
    y2025, y2024 = tax_report(tracker)["years"]
    assert (y2024["net_gain"], y2024["denied"], y2024["taxable"], y2024["superficial"]) == (0, 50, 0, 1)
    (loss,) = y2024["rows"]
    assert loss["superficial"] and loss["denied_reason"] == "superficial" and loss["note"] == "superficial"
    assert (loss["gain"], loss["denied"], loss["allowed_gain"]) == (pytest.approx(-50), pytest.approx(50), 0)
    assert (loss["acquired_in_window"], loss["held_after_window"], loss["window_open"]) == (10, 10, False)
    xeqt = next(s for s in y2025["securities"] if s["symbol"] == "XEQT.TO")
    assert xeqt["acb"] == pytest.approx(310) and xeqt["net_gain"] == pytest.approx(40)  # not 90


def test_usd_sale_uses_each_trade_dates_rate_and_missing_fx_is_left_out(tracker, ledger):
    y2025 = tax_report(tracker)["years"][0]
    aapl = next(r for r in y2025["rows"] if r["symbol"] == "AAPL")
    assert (aapl["fx"], aapl["proceeds"], aapl["acb"]) == (1.4, pytest.approx(210), pytest.approx(130))
    assert aapl["allowed_gain"] == pytest.approx(80) and aapl["currency"] == "USD"
    sap = next(r for r in y2025["rows"] if r["symbol"] == "SAP.DE")
    assert not sap["complete"] and sap["note"] == "FX missing" and sap["fx"] is None
    assert [sap[k] for k in ("proceeds", "acb", "gain", "denied", "allowed_gain")] == [None] * 5  # unknown, not 0
    assert y2025["missing_fx"] == 1
    assert next(s for s in y2025["securities"] if s["symbol"] == "SAP.DE")["missing_fx"] == 1
    # XEQT 40 + AAPL 80 + ZAG 100; the EUR sale isn't guessed at.
    assert y2025["net_gain"] == pytest.approx(220) and y2025["taxable"] == pytest.approx(110)
    assert [s["symbol"] for s in y2025["securities"]] == ["AAPL", "SAP.DE", "XEQT.TO", "ZAG.TO"]


@pytest.fixture
def missing_inputs(store, fake):
    """2025 sales the engine can't total, each for a different reason, beside one it can: units moved
    out of a TFSA with no transfer price, a USD purchase with no USD/CAD rate (the sale has its
    broker's), and a USD transfer with neither."""
    taxable = store.add_account(Account(name="Birch Taxable", type=AccountType.NONREG))
    tfsa = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    add_txn(store, taxable, TxnType.BUY, "2025-01-02", "XEQT.TO", 10, 30)
    add_txn(store, taxable, TxnType.SELL, "2025-02-03", "XEQT.TO", 10, 35)
    add_txn(store, tfsa, TxnType.BUY, "2025-01-03", "FICT.TO", 5, 10)
    transfer = add_txn(store, tfsa, TxnType.TRANSFER, "2025-03-05", "FICT.TO", 5, target_account_id=taxable.saved_id)
    add_txn(store, taxable, TxnType.SELL, "2025-06-02", "FICT.TO", 5, 20)
    buy = add_txn(store, taxable, TxnType.BUY, "2025-01-06", "FICTUS", 4, 50, ccy="USD")
    add_txn(store, taxable, TxnType.SELL, "2025-04-01", "FICTUS", 4, 60, ccy="USD", fx_rate=1.4)
    add_txn(store, tfsa, TxnType.BUY, "2025-01-07", "FICTB", 2, 80, ccy="USD", fx_rate=1.35)
    both = add_txn(
        store, tfsa, TxnType.TRANSFER, "2025-03-10", "FICTB", 2, ccy="USD", target_account_id=taxable.saved_id
    )
    add_txn(store, taxable, TxnType.SELL, "2025-05-01", "FICTB", 2, 90, ccy="USD", fx_rate=1.4)
    return {"transfer": transfer.saved_id, "buy": buy.saved_id, "both": both.saved_id}


def test_incomplete_rows_name_the_missing_rate_or_transfer_price(tracker, missing_inputs):
    report = tax_report(tracker)
    sources = {issue["transaction_id"] for issue in report["issues"]}
    assert sources == {missing_inputs["transfer"], missing_inputs["both"]}
    (y2025,) = report["years"]
    rows = {r["symbol"]: r for r in y2025["rows"]}
    complete = rows["XEQT.TO"]
    assert complete["complete"] and not complete["missing_rate"] and not complete["missing_price"]
    assert complete["missing_sources"] == []
    unpriced = rows["FICT.TO"]
    assert not unpriced["complete"] and (unpriced["missing_rate"], unpriced["missing_price"]) == (False, True)
    assert unpriced["missing_sources"] == [
        {
            "transaction_id": missing_inputs["transfer"],
            "date": "2025-03-05",
            "symbol": "FICT.TO",
            "type": "TRANSFER",
            "currency": "CAD",
            "needs_rate": False,
            "needs_price": True,
        }
    ]
    no_rate = rows["FICTUS"]
    assert not no_rate["complete"] and (no_rate["missing_rate"], no_rate["missing_price"]) == (True, False)
    assert no_rate["missing_sources"] == [
        {
            "transaction_id": missing_inputs["buy"],
            "date": "2025-01-06",
            "symbol": "FICTUS",
            "type": "BUY",
            "currency": "USD",
            "needs_rate": True,
            "needs_price": False,
        }
    ]
    neither = rows["FICTB"]
    assert (neither["missing_rate"], neither["missing_price"]) == (True, True)
    ((source,),) = [neither["missing_sources"]]
    assert source["transaction_id"] == missing_inputs["both"] and source["needs_rate"] and source["needs_price"]
    # A row missing both counts in both; `missing_fx` still counts every row left out.
    assert (y2025["missing_fx"], y2025["missing_rate"], y2025["missing_price"]) == (3, 2, 2)
    securities = {s["symbol"]: (s["missing_fx"], s["missing_rate"], s["missing_price"]) for s in y2025["securities"]}
    assert securities == {"FICT.TO": (1, 0, 1), "FICTB": (1, 1, 1), "FICTUS": (1, 1, 0), "XEQT.TO": (0, 0, 0)}
    assert y2025["net_gain"] == pytest.approx(50)  # only XEQT.TO's sale is totalled


def test_the_plan_counts_what_this_years_incomplete_sales_are_missing(tracker, missing_inputs):
    from dataclasses import replace

    from marketpulse.desktop import tax_plan_row

    (year,), _ = tracker.tax_years()
    plan = tax_plan_row(replace(tracker.tax_plan(), realized=year))
    assert (plan["realized_missing_fx"], plan["realized_missing_rate"], plan["realized_missing_price"]) == (3, 2, 2)
    assert plan["realized_net_gain"] == pytest.approx(50)


def test_archived_accounts_count_but_are_never_named(tracker, ledger):
    payload = tax_report(tracker)
    zag = next(r for r in payload["years"][0]["rows"] if r["symbol"] == "ZAG.TO")
    assert zag["allowed_gain"] == pytest.approx(100)  # CRA still counts the sale
    assert (zag["account"], zag["archived"], zag["account_type"]) == (None, True, "MARGIN")
    assert "Old Margin" not in json.dumps(payload)
    assert payload["years"][0]["rows"][0]["account"] == "Fictional Taxable"
    ((room,),) = [payload["room"]]
    assert room["account_type"] == "TFSA" and room["starting_room"] == 7000
    assert room["remaining"] == pytest.approx(room["starting_room"] + room["new_limits"])
    assert any("not tax advice" in note for note in payload["notes"])


def test_desktop_tax_cli_emits_the_report(cli, tracker, ledger, monkeypatch):
    out = cli("desktop", "tax")
    assert out.exit_code == 0
    assert json.loads(out.output) == json.loads(json.dumps(tax_report(tracker)))
    # The same figures as the terminal report.
    monkeypatch.setenv("COLUMNS", "160")
    report = cli("tax", "--year", "2025").output
    assert "+220.00" in report and "110.00  (50%)" in report and "FX missing" in report


def test_tax_csv_for_an_accountant(cli, ledger, tmp_path):
    path = tmp_path / "gains.csv"
    out = cli("tax", "--year", "2025", "--csv", str(path))
    assert out.exit_code == 0 and "Exported 4 disposition(s)" in out.output
    rows = list(csv.DictReader(path.open(encoding="utf-8")))
    assert [r["Symbol"] for r in rows] == ["XEQT.TO", "AAPL", "SAP.DE", "ZAG.TO"]
    aapl = rows[1]
    assert (aapl["Tax year"], aapl["Date"], aapl["Account"], aapl["Trading currency"]) == (
        "2025",
        "2025-03-03",
        "Fictional Taxable",
        "USD",
    )
    assert (aapl["FX rate to CAD"], aapl["Proceeds (CAD)"], aapl["ACB (CAD)"]) == ("1.400000", "210.00", "130.00")
    assert aapl["Reported gain or loss (CAD)"] == "80.00" and aapl["Type"] == "Sale"
    sap = rows[2]
    assert sap["Note"] == "FX missing" and sap["Proceeds (CAD)"] == sap["Reported gain or loss (CAD)"] == ""
    # The file is for the user's accountant, so it names every account, archived ones too.
    assert rows[3]["Account"] == "Old Margin" and rows[3]["Account type"] == "MARGIN"

    every = tmp_path / "all.csv"
    assert cli("tax", "--csv", str(every)).exit_code == 0
    rows = list(csv.DictReader(every.open(encoding="utf-8")))
    assert [r["Tax year"] for r in rows] == ["2024"] + ["2025"] * 4
    assert (rows[0]["Denied loss (CAD)"], rows[0]["Reported gain or loss (CAD)"]) == ("50.00", "0.00")
    assert rows[0]["Note"] == "superficial"

    none = cli("tax", "--year", "2023", "--csv", str(tmp_path / "empty.csv"))
    assert none.exit_code == 1 and "No capital gains or losses in 2023" in none.output
    assert not (tmp_path / "empty.csv").exists()


@pytest.mark.parametrize("today", ["2026-04-15", "2026-10-23"])
def test_demo_tax_never_opens_the_real_ledger(monkeypatch, tmp_path, today):
    """The demo works even when its two sales fall in different tax years."""
    from datetime import date

    class DemoDay(date):
        @classmethod
        def today(cls):
            return cls.fromisoformat(today)

    monkeypatch.setattr("marketpulse.desktop.date", DemoDay)

    def fail_open(*args, **kwargs):
        raise AssertionError("Real portfolio must not be opened")

    monkeypatch.setattr("marketpulse.services.Tracker.open", fail_open)
    monkeypatch.setattr(
        "marketpulse.market.MarketData._chart", lambda *a, **k: pytest.fail("The demo must not fetch history")
    )
    result = CliRunner().invoke(main, ["desktop", "tax", "--demo"], catch_exceptions=False)
    assert result.exit_code == 0
    payload = json.loads(result.output)
    assert payload["demo"] is True and not (tmp_path / "data").exists()
    rows = [r for y in reversed(payload["years"]) for r in y["rows"]]
    assert len(payload["years"]) == (2 if today == "2026-04-15" else 1)
    # A superficial loss, then a gain on the rebought shares, both converted from USD.
    assert [r["superficial"] for r in rows] == [True, False]
    assert all(r["complete"] and r["currency"] == "USD" and r["account"] == "Personal investing" for r in rows)
    assert sum(y["net_gain"] for y in payload["years"]) > 0
    # The 45 NVDA still held: what selling them today would do.
    plan = payload["plan"]
    assert not payload["plan_unavailable"] and [s["symbol"] for s in plan["sales"]] == ["NVDA"]
    assert plan["sales"][0]["quantity"] == 45 and plan["sales"][0]["gain"] > 0 and plan["base"] == "CAD"


def test_ledger_revision_follows_everything_the_tax_report_reads(tracker, ledger):
    from marketpulse.desktop import ledger_revision

    store = tracker.store
    first = ledger_revision(tracker)
    assert ledger_revision(tracker) == first  # nothing changed, so the app keeps its report
    # An archived account's sale, edited in the terminal: the snapshot's activity never shows it.
    old = store.get_account("Old Margin")
    sale = next(t for t in store.transactions() if t.account_id == old.saved_id and t.type is TxnType.SELL)
    sale.price = 17
    store.update_transaction(sale)
    edited = ledger_revision(tracker)
    assert edited != first
    tracker.config.capital_gains_inclusion = 2 / 3
    inclusion = ledger_revision(tracker)
    assert inclusion != edited
    # A holding valued by hand leaves the year-end plan, which lists market-priced ones only.
    store.upsert_asset(Asset(symbol="FICT.TO", kind=AssetKind.MANUAL, currency="CAD"))
    assert ledger_revision(tracker) != inclusion


def test_ledger_revision_changes_with_the_day(tracker, ledger, monkeypatch):
    """Room rolls over on January 1 and superficial-loss windows close: a new day, a new report."""
    from datetime import date

    from marketpulse.desktop import ledger_revision

    class NewYearsEve(date):
        @classmethod
        def today(cls):
            return cls(2026, 12, 31)

    class NewYear(date):
        @classmethod
        def today(cls):
            return cls(2027, 1, 1)

    monkeypatch.setattr("marketpulse.desktop.date", NewYearsEve)
    before = ledger_revision(tracker)
    assert ledger_revision(tracker) == before
    monkeypatch.setattr("marketpulse.desktop.date", NewYear)
    assert ledger_revision(tracker) != before


def test_tax_csv_warns_about_sales_it_cannot_include(cli, store, tmp_path):
    taxable = store.add_account(Account(name="Fictional Taxable"))
    tfsa = store.add_account(Account(name="Fictional TFSA", type=AccountType.TFSA))
    add_txn(store, taxable, TxnType.BUY, "2024-01-02", "XEQT.TO", 10, 30)
    add_txn(store, taxable, TxnType.SELL, "2024-02-01", "XEQT.TO", 5, 31)
    # Moved into the TFSA with no price: a deemed sale whose proceeds aren't known.
    store.add_transaction(
        Transaction(
            account_id=taxable.saved_id,
            type=TxnType.TRANSFER,
            date="2024-07-02",
            symbol="XEQT.TO",
            quantity=5,
            target_account_id=tfsa.saved_id,
        )
    )
    out = cli("tax", "--year", "2024", "--csv", str(tmp_path / "gains.csv"))
    assert out.exit_code == 0 and "Exported 1 disposition(s)" in out.output
    assert "1 issue(s) may leave sales out of this file" in out.output and "2024-07-02" in out.output
    # The app's export reports what this export found, not what its loaded report showed.
    app = cli("desktop", "tax-csv", "--year", "2024", "--", str(tmp_path / "app.csv"))
    result = json.loads(app.output)
    assert result["exported"] == 1 and [i["date"] for i in result["issues"]] == ["2024-07-02"]
    assert (tmp_path / "app.csv").read_text(encoding="utf-8") == (tmp_path / "gains.csv").read_text(encoding="utf-8")
    missing = cli("desktop", "tax-csv", "--year", "2023", "--", str(tmp_path / "none.csv"))
    assert missing.exit_code == 1 and "No capital gains or losses in 2023" in missing.output


def test_tax_csv_quantities_are_never_rounded_or_in_exponent_form(tracker, store, tmp_path):
    from marketpulse.csvio import export_capital_gains

    taxable = store.add_account(Account(name="Fictional Taxable"))
    for symbol, qty in (("BIG.TO", 1234567), ("SMALL.TO", 0.000125), ("TINY.TO", 1.25e-09)):
        add_txn(store, taxable, TxnType.BUY, "2024-01-02", symbol, qty, 1)
        add_txn(store, taxable, TxnType.SELL, "2024-02-01", symbol, qty, 2)
    years, _ = tracker.tax_years()
    path = tmp_path / "gains.csv"
    with path.open("w", newline="", encoding="utf-8") as f:
        export_capital_gains(years, store.account_map(), "CAD", f)
    rows = list(csv.DictReader(path.open(encoding="utf-8")))
    assert [r["Quantity"] for r in rows] == ["1234567", "0.000125", "0.00000000125"]


# ── Before year end: the tax-loss plan ────────────────────────────────────────


@pytest.fixture
def holdings(store, fake):
    """Held today in a taxable account: XEQT.TO at a $1,000 loss, a quarter of it denied by 25
    bought in a TFSA five days ago; VFV.TO at a $500 gain; and ZZZ.TO, which has no quote."""
    from datetime import date, timedelta

    margin = store.add_account(Account(name="Birch Margin"))
    tfsa = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    ago = lambda days: (date.today() - timedelta(days)).isoformat()  # noqa: E731
    add_txn(store, margin, TxnType.BUY, ago(200), "XEQT.TO", 100, 50)  # worth 40 now
    add_txn(store, tfsa, TxnType.BUY, ago(5), "XEQT.TO", 25, 50)
    add_txn(store, margin, TxnType.BUY, ago(150), "VFV.TO", 10, 100)
    add_txn(store, margin, TxnType.BUY, ago(120), "ZZZ.TO", 3, 10)
    fake.set_quote("VFV.TO", 150.0, 149.0, "CAD", "Vanguard S&P 500 Index ETF", "ETF")
    return margin


def test_plan_lists_each_sale_largest_loss_first(tracker, holdings):
    from datetime import date, timedelta

    payload = tax_report(tracker)
    json.dumps(payload, allow_nan=False)
    plan = payload["plan"]
    assert payload["plan_unavailable"] is False
    want = tracker.tax_plan()  # the same figures as `marketpulse tax plan`
    assert (plan["today"], plan["year"], plan["base"]) == (want.today, want.year, "CAD")
    assert (plan["last_sale_day"], plan["buy_back_date"]) == (want.last_sale_day, want.buy_back_date)
    assert plan["realized_net_gain"] == 0 and plan["realized_missing_fx"] == 0
    assert plan["realized_missing_rate"] == plan["realized_missing_price"] == 0
    loss, gain, unpriced = plan["sales"]
    # A loss, part of it denied by the TFSA purchase, claimable in full from the clear date.
    assert (loss["symbol"], loss["symbols"], loss["quantity"]) == ("XEQT.TO", ["XEQT.TO"], 100)
    assert (loss["acb"], loss["value"], loss["gain"]) == pytest.approx((5000, 4000, -1000))
    assert (loss["denied"], loss["allowed_gain"]) == pytest.approx((250, -750))
    assert loss["clear_date"] == (date.today() + timedelta(26)).isoformat() and not loss["stale"]
    assert (gain["symbol"], gain["gain"], gain["denied"], gain["clear_date"]) == ("VFV.TO", pytest.approx(500), 0, None)
    # No price: the value and gain are unknown, not zero, and the row sorts last.
    assert unpriced["symbol"] == "ZZZ.TO" and unpriced["acb"] == pytest.approx(30)
    assert [unpriced[k] for k in ("value", "gain", "allowed_gain")] == [None] * 3
    # Planning records nothing.
    assert len(tracker.store.transactions()) == 4 and tracker.store.snapshots() == []


def test_plan_offline_marks_cached_prices_stale(tracker, holdings, fake):
    tax_report(tracker)  # caches today's quotes
    tracker.market.clear_cache()  # as in a new `desktop tax` process
    fake.offline = True
    plan = tax_report(tracker)["plan"]
    assert [s["symbol"] for s in plan["sales"]] == ["XEQT.TO", "VFV.TO", "ZZZ.TO"]
    assert plan["sales"][0]["stale"] and plan["sales"][0]["gain"] == pytest.approx(-1000)


def test_a_failed_plan_leaves_the_rest_of_the_report(tracker, ledger, holdings, monkeypatch):
    def fail(**kwargs):
        raise RuntimeError("quotes unavailable")

    monkeypatch.setattr(tracker, "tax_plan", fail)
    payload = tax_report(tracker)
    assert payload["plan"] is None and payload["plan_unavailable"] is True
    assert [y["year"] for y in payload["years"]] == [2025, 2024] and payload["room"] and payload["notes"]


@pytest.mark.parametrize("rates_known", [True, False])
def test_the_plan_limits_its_exchange_rate_lookups(tracker, store, holdings, fake, monkeypatch, rates_known):
    from marketpulse.desktop import PLAN_FX_BUDGET_SECONDS

    budgets = []
    real = tracker._tax_fx

    def spy(*args, budget=None, **kwargs):
        budgets.append(budget)
        return real(*args, budget=budget, **kwargs)

    monkeypatch.setattr(tracker, "_tax_fx", spy)
    add_txn(store, holdings, TxnType.BUY, "2025-03-03", "AAPL", 5, 100, ccy="USD")
    if rates_known:
        fake.set_history("USDCAD=X", {"2025-03-03": 1.4}, "CAD")
    assert tax_report(tracker)["plan"] is not None
    # The report's own lookup, which has no limit. The plan shares its rates, and looks again, for
    # a few seconds at most, only when one was missing.
    assert budgets == ([None] if rates_known else [None, PLAN_FX_BUDGET_SECONDS])


def test_a_slow_report_skips_the_plan(tracker, ledger, holdings, monkeypatch):
    import marketpulse.desktop as desktop

    clock = iter([0.0, desktop.PLAN_DEADLINE_SECONDS + 1])
    monkeypatch.setattr(desktop, "monotonic", lambda: next(clock))
    monkeypatch.setattr(tracker, "tax_plan", lambda **kwargs: pytest.fail("the plan should be skipped"))
    payload = tax_report(tracker)
    assert payload["plan"] is None and payload["plan_unavailable"] is True and payload["years"]


def test_a_plan_still_running_at_the_deadline_is_left_out(tracker, ledger, holdings, monkeypatch):
    import threading

    import marketpulse.desktop as desktop

    release = threading.Event()

    def stuck(**kwargs):
        release.wait(5)  # a provider that never answers
        raise RuntimeError("fictional timeout")

    monkeypatch.setattr(desktop, "PLAN_DEADLINE_SECONDS", 0.2)
    monkeypatch.setattr(desktop, "monotonic", lambda: 0.0)  # the report itself took no time
    monkeypatch.setattr(tracker, "tax_plan", stuck)
    try:
        payload = tax_report(tracker)
    finally:
        release.set()
    assert payload["plan"] is None and payload["plan_unavailable"] is True and payload["years"]


def test_desktop_tax_exits_without_waiting_for_an_abandoned_plan(tmp_path):
    """Exit waits for a thread pool's workers, daemon thread or not: the app would wait too."""
    import subprocess
    import sys
    import time

    script = tmp_path / "slow_plan.py"
    script.write_text(
        "import sys, time\n"
        "from concurrent.futures import ThreadPoolExecutor\n"
        "import marketpulse.desktop as desktop\n"
        "from marketpulse.services import Tracker\n"
        "desktop.PLAN_DEADLINE_SECONDS = 0.5\n"
        "Tracker.tax_plan = lambda self, **kw: ThreadPoolExecutor(1).submit(time.sleep, 30).result()\n"
        "from marketpulse.cli import main\n"
        "sys.argv = ['marketpulse', 'desktop', 'tax']\n"
        "main()\n"
    )
    started = time.monotonic()
    result = subprocess.run([sys.executable, str(script)], capture_output=True, text=True, timeout=60)
    assert result.returncode == 0, result.stderr
    assert time.monotonic() - started < 20
    payload = json.loads(result.stdout)
    assert payload["plan"] is None and payload["plan_unavailable"] is True
