"""Capital gains report inspection for `marketpulse tax` (#128, items 1–10) on a fictional ledger."""

import csv
import io
import json
from datetime import date, timedelta
from pathlib import Path

import pytest
from click.testing import CliRunner
from conftest import add_txn

from marketpulse.cli import main
from marketpulse.models import Account, AccountType, Transaction, TxnType


@pytest.fixture
def cli(tracker, monkeypatch):
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    monkeypatch.setattr("marketpulse.cli.base.Config.load", lambda: tracker.config)
    monkeypatch.setenv("COLUMNS", "160")
    return lambda *args: CliRunner().invoke(main, list(args), catch_exceptions=False)


@pytest.fixture
def ledger(store, fake):
    """2024: a superficial loss, a pooled sale across two accounts, a return of capital past ACB,
    a deemed sale into a TFSA at a loss, and an unpriced transfer (a ledger issue).
    2025: the rebought shares sold at a gain, a USD sale with trade-date FX, a EUR sale with no
    FX rate, and a sale in an account archived since."""
    maple = store.add_account(Account(name="Maple Taxable", type=AccountType.NONREG))
    birch = store.add_account(Account(name="Birch Margin", type=AccountType.MARGIN))
    tfsa = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    add_txn(store, maple, TxnType.BUY, "2024-01-02", "XEQT.TO", 10, 30)
    add_txn(store, maple, TxnType.SELL, "2024-03-01", "XEQT.TO", 10, 25)  # −$50…
    add_txn(store, maple, TxnType.BUY, "2024-03-15", "XEQT.TO", 10, 26)  # …bought back within 30 days
    add_txn(store, maple, TxnType.BUY, "2024-02-01", "VFV.TO", 10, 100)
    add_txn(store, birch, TxnType.BUY, "2024-02-02", "VFV.TO", 10, 120)
    add_txn(store, birch, TxnType.SELL, "2024-09-03", "VFV.TO", 5, 130)  # pooled ACB 110/unit, not Birch's 120
    add_txn(store, maple, TxnType.ROC, "2024-12-02", "VFV.TO", amount=2000)  # pool ACB 1,650: 350 above it
    add_txn(store, maple, TxnType.BUY, "2024-04-01", "HXT.TO", 10, 50)
    add_txn(store, maple, TxnType.TRANSFER, "2024-05-01", "HXT.TO", 10, 40, target_account_id=tfsa.saved_id)
    add_txn(store, maple, TxnType.BUY, "2024-06-03", "ZCN.TO", 5, 20)
    add_txn(store, maple, TxnType.TRANSFER, "2024-07-02", "ZCN.TO", 5, 0, target_account_id=tfsa.saved_id)
    add_txn(store, maple, TxnType.SELL, "2025-02-03", "XEQT.TO", 10, 35)  # ACB 260 + the denied 50
    add_txn(store, birch, TxnType.BUY, "2025-01-02", "AAPL", 1, 100, ccy="USD")  # US$100 × 1.30
    add_txn(store, birch, TxnType.SELL, "2025-03-03", "AAPL", 1, 150, ccy="USD")  # US$150 × 1.40
    add_txn(store, maple, TxnType.BUY, "2025-01-10", "SAP.DE", 2, 100, ccy="EUR")  # no EURCAD history
    add_txn(store, maple, TxnType.SELL, "2025-04-01", "SAP.DE", 2, 120, ccy="EUR")
    old = store.add_account(Account(name="Old Cedar", type=AccountType.MARGIN))
    add_txn(store, old, TxnType.BUY, "2025-01-06", "ZAG.TO", 100, 15)
    add_txn(store, old, TxnType.SELL, "2025-05-01", "ZAG.TO", 100, 16)
    old.archived = True
    store.update_account(old)
    fake.set_history("USDCAD=X", {"2024-12-20": 1.3, "2025-01-02": 1.3, "2025-03-01": 1.4}, currency="CAD")
    return maple


FIXTURES = Path(__file__).parent / "fixtures"


def rows(cli, *args) -> list[dict]:
    result = cli("tax", "--json", *args)
    assert result.exit_code == 0, result.output
    return json.loads(result.output)


def picked(cli, *args) -> list[tuple[str, str]]:
    return [(r["date"], r["symbol"]) for r in rows(cli, *args)]


def stripped(text: str) -> list[str]:
    return [line.rstrip() for line in text.splitlines()]


# ── Default reports and exports ───────────────────────────────────────────────


@pytest.mark.parametrize(("args", "golden"), [((), "tax_report_default.txt"), (("-y", "2024"), "tax_report_2024.txt")])
def test_plain_tax_report(cli, ledger, args, golden):
    result = cli("tax", *args)
    assert result.exit_code == 0
    assert stripped(result.output) == stripped((FIXTURES / golden).read_text(encoding="utf-8"))


def test_unknown_sale_proceeds_do_not_create_a_denied_loss_or_zero_totals(cli, store, tracker):
    account = store.add_account(Account(name="Pine"))
    add_txn(store, account, TxnType.BUY, "2025-01-09", "FICT.TO", 4, 55)
    add_txn(store, account, TxnType.SELL, "2025-03-10", "FICT.TO", 4, 110, ccy="EUR")
    add_txn(store, account, TxnType.BUY, "2025-03-15", "FICT.TO", 4, 60)

    # Without EUR/CAD, treating the sale as zero proceeds would deny a $220 loss.
    report = cli("tax").output
    assert "FX missing" in report and "loss denied" not in report and "220.00" not in report
    assert cli("tax", "--superficial", "--count").output.strip() == "0"
    for output in (report, cli("tax", "--summary", "--incomplete").output):
        assert "Excluded" in output and "0.00" not in output
        assert "FX rates" in output and "transfer prices" in output
    tracker.config.privacy = True
    selected = cli("tax", "--incomplete").output
    assert "FICT.TO" in selected and "••••" in selected and "FX rates" in selected


def test_csv_file_export_is_unchanged(cli, ledger, tmp_path):
    path = tmp_path / "gains.csv"
    out = cli("tax", "--year", "2024", "--csv", str(path))
    assert out.exit_code == 0 and "Exported 4 disposition(s)" in out.output
    assert "1 issue(s) may leave sales out of this file" in out.output
    raw = path.read_bytes()
    assert b"\r\n" in raw  # the accountant file keeps its line endings
    file_rows = list(csv.DictReader(io.StringIO(raw.decode("utf-8"))))
    assert [r["Symbol"] for r in file_rows] == ["XEQT.TO", "HXT.TO", "VFV.TO", "VFV.TO"]
    missing = cli("tax", "--year", "1999", "--csv", str(tmp_path / "none.csv"))
    assert missing.exit_code == 1 and "No capital gains or losses in 1999." in missing.output


# ── 1. --json ─────────────────────────────────────────────────────────────────


def test_json_lists_every_disposition_in_ledger_order(cli, ledger):
    payload = rows(cli)
    assert [(r["year"], r["date"], r["symbol"], r["kind"]) for r in payload] == [
        (2024, "2024-03-01", "XEQT.TO", "sale"),
        (2024, "2024-05-01", "HXT.TO", "deemed"),
        (2024, "2024-09-03", "VFV.TO", "sale"),
        (2024, "2024-12-02", "VFV.TO", "roc"),
        (2025, "2025-02-03", "XEQT.TO", "sale"),
        (2025, "2025-03-03", "AAPL", "sale"),
        (2025, "2025-04-01", "SAP.DE", "sale"),
        (2025, "2025-05-01", "ZAG.TO", "sale"),
    ]
    aapl = payload[5]
    assert (aapl["account"], aapl["fx"], aapl["proceeds"], aapl["acb"], aapl["allowed_gain"]) == (
        "Birch Margin",
        1.4,
        pytest.approx(210),
        pytest.approx(130),
        pytest.approx(80),
    )
    sap = payload[6]
    assert sap["complete"] is False and sap["proceeds"] is None and sap["note"] == "FX missing"
    # Archived accounts still count, but are never named.
    zag = payload[7]
    assert (zag["account"], zag["archived"], zag["allowed_gain"]) == (None, True, pytest.approx(100))
    assert "Old Cedar" not in json.dumps(payload)
    assert picked(cli, "-y", "2025") == [d for d in picked(cli) if d[0].startswith("2025")]


def test_json_is_raw_even_with_privacy(cli, ledger, tracker):
    tracker.config.privacy = True
    payload = rows(cli, "--symbol", "AAPL")
    assert payload[0]["proceeds"] == pytest.approx(210)
    human = cli("tax", "--symbol", "AAPL").output
    assert "210.00" not in human and "••••" in human


# ── 2. --csv - ────────────────────────────────────────────────────────────────


def test_csv_to_stdout_uses_the_accountant_columns_and_lf(cli, ledger):
    result = cli("tax", "--csv", "-", "--symbol", "vfv")
    assert result.exit_code == 0
    assert "\r" not in result.stdout
    parsed = list(csv.DictReader(io.StringIO(result.stdout)))
    assert [(r["Date"], r["Type"]) for r in parsed] == [
        ("2024-09-03", "Sale"),
        ("2024-12-02", "Return of capital above ACB"),
    ]
    assert parsed[0]["ACB (CAD)"] == "550.00" and parsed[1]["Gain or loss (CAD)"] == "350.00"
    # Issues go to stderr, so stdout stays pure CSV.
    assert "ZCN.TO" in result.stderr and "ZCN.TO" not in result.stdout
    everything = cli("tax", "--csv", "-").stdout.splitlines()
    assert len(everything) == 9 and everything[0].startswith("Tax year,Date,Account")


def test_filtered_csv_file_keeps_the_file_format(cli, ledger, tmp_path):
    path = tmp_path / "birch.csv"
    out = cli("tax", "-a", "Birch Margin", "--csv", str(path))
    assert out.exit_code == 0 and "Exported 2 disposition(s)" in out.output
    assert b"\r\n" in path.read_bytes()
    assert [r["Symbol"] for r in csv.DictReader(path.open(encoding="utf-8"))] == ["VFV.TO", "AAPL"]


# ── 3. --symbol ───────────────────────────────────────────────────────────────


def test_symbol_matches_text_ignoring_case_and_repeats(cli, ledger):
    assert picked(cli, "--symbol", "xeqt") == [("2024-03-01", "XEQT.TO"), ("2025-02-03", "XEQT.TO")]
    assert [s for _, s in picked(cli, "--symbol", "aapl", "--symbol", "SAP")] == ["AAPL", "SAP.DE"]
    blank = cli("tax", "--symbol", "  ")
    assert blank.exit_code == 2 and "--symbol cannot be blank" in blank.output


def test_filters_never_change_pooled_acb(cli, ledger):
    full = {(r["date"], r["symbol"], r["kind"]): r for r in rows(cli)}
    for args in (("-a", "Birch Margin"), ("--symbol", "VFV"), ("--kind", "sale"), ("--gains-only",)):
        for r in rows(cli, *args):
            same = full[(r["date"], r["symbol"], r["kind"])]
            assert (r["acb"], r["proceeds"], r["gain"], r["denied"]) == (
                same["acb"],
                same["proceeds"],
                same["gain"],
                same["denied"],
            )
    # Birch's VFV sale uses the pooled cost (110/unit across both accounts), not Birch's own 120.
    (vfv,) = rows(cli, "-a", "Birch Margin", "--symbol", "VFV")
    assert vfv["acb"] == pytest.approx(550)


# ── 4. -a/--account ───────────────────────────────────────────────────────────


def test_account_selects_active_accounts_only(cli, ledger):
    assert picked(cli, "-a", "birch margin") == [("2024-09-03", "VFV.TO"), ("2025-03-03", "AAPL")]
    for ref in ("Old Cedar", "Nowhere"):
        result = cli("tax", "-a", ref)
        assert result.exit_code == 1 and f"No active account '{ref}'." in result.output


# ── 5. --kind ─────────────────────────────────────────────────────────────────


def test_kind_filters_and_repeats(cli, ledger):
    assert picked(cli, "--kind", "roc") == [("2024-12-02", "VFV.TO")]
    assert picked(cli, "--kind", "DEEMED", "--kind", "roc") == [("2024-05-01", "HXT.TO"), ("2024-12-02", "VFV.TO")]
    assert cli("tax", "--kind", "gift").exit_code == 2


# ── 6. --gains-only / --losses-only / --denied / --incomplete ─────────────────


def test_outcome_filters(cli, ledger):
    assert [s for _, s in picked(cli, "--gains-only")] == ["VFV.TO", "VFV.TO", "XEQT.TO", "AAPL", "ZAG.TO"]
    assert picked(cli, "--losses-only") == [("2024-03-01", "XEQT.TO"), ("2024-05-01", "HXT.TO")]
    denied = rows(cli, "--denied")
    assert [(r["symbol"], r["denied_reason"]) for r in denied] == [
        ("XEQT.TO", "superficial"),
        ("HXT.TO", "registered"),
    ]
    assert picked(cli, "--incomplete") == [("2025-04-01", "SAP.DE")]
    for args in (("--gains-only", "--losses-only"), ("--incomplete", "--denied")):
        assert cli("tax", *args).exit_code == 2


def test_incomplete_traces_an_earlier_purchase_outside_the_sale_filters(cli, store, tracker):
    old = store.add_account(Account(name="Old Cedar", archived=True))
    active = store.add_account(Account(name="Birch"))
    buy = add_txn(store, old, TxnType.BUY, "2024-06-04", "FICT-U.TO", 5, 10, ccy="USD")
    add_txn(store, active, TxnType.BUY, "2025-02-03", "FICT.TO", 4, 12)
    add_txn(store, active, TxnType.SELL, "2025-05-01", "FICT.TO", 4, 20)
    store.link_identical("FICT-U.TO", "FICT.TO")
    add_txn(store, active, TxnType.BUY, "2025-02-04", "OTHER", 1, 10, ccy="EUR")
    add_txn(store, active, TxnType.SELL, "2025-05-02", "OTHER", 1, 20, ccy="EUR")

    args = ("tax", "--incomplete", "--year", "2025", "--exact-symbol", "FICT.TO")
    output = cli(*args).output
    assert all(part in output for part in (f"#{buy.saved_id}", buy.date, buy.symbol, "USD/CAD"))
    assert f"marketpulse txn edit {buy.saved_id} --fx-rate RATE" in output
    assert "Old Cedar" not in output and "EUR/CAD" not in output
    tracker.config.privacy = True
    private = cli(*args).output
    assert "••••" in private and buy.date not in private and f"#{buy.saved_id}" not in private


@pytest.mark.parametrize(("ccy", "note"), [("CAD", "Transfer price missing"), ("USD", "FX and transfer price missing")])
def test_incomplete_explains_unpriced_transfer_and_corrects_csv_note(cli, store, tracker, tmp_path, ccy, note):
    tfsa = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    taxable = store.add_account(Account(name="Birch"))
    add_txn(store, tfsa, TxnType.BUY, "2024-01-03", "FICT", 5, 10, ccy=ccy)
    transfer = add_txn(
        store, tfsa, TxnType.TRANSFER, "2024-03-05", "FICT", 5, ccy=ccy, target_account_id=taxable.saved_id
    )
    add_txn(store, taxable, TxnType.SELL, "2025-01-06", "FICT", 5, 20, ccy=ccy, fx_rate=1.4 if ccy == "USD" else None)

    output = cli("tax", "--incomplete", "--year", "2025").output
    assert f"#{transfer.saved_id}" in output and transfer.date in output and "transfer price" in output.lower()
    assert f"marketpulse txn edit {transfer.saved_id} --price PRICE" in output
    assert ("USD/CAD" in output) == (ccy == "USD")
    tracker.config.privacy = True
    private = cli("tax", "--incomplete").output
    # Without a year filter the separate ledger warning also mentions the original transfer.
    assert "Issue details hidden" in private and transfer.date not in private and "txn edit" not in private
    path = tmp_path / "gains.csv"
    assert cli("tax", "--csv", str(path)).exit_code == 0
    (sale,) = csv.DictReader(io.StringIO(path.read_text(encoding="utf-8")))
    assert sale["Note"] == note and sale["ACB (CAD)"] == sale["Reported gain or loss (CAD)"] == ""
    (raw,) = rows(cli, "--incomplete")
    assert raw["note"] == "FX missing" and raw["acb"] is None  # The JSON contract stays unchanged.


# ── 7. --sort / --descending ──────────────────────────────────────────────────


def test_sort_and_descending(cli, ledger):
    by_gain = [s for _, s in picked(cli, "--sort", "gain", "--descending")]
    # Reported gain: ROC 350, ZAG 100 and VFV 100 (ties reversed by date too), AAPL 80, XEQT 40, then
    # the fully denied losses at 0; the row missing an FX rate has no gain, so it stays last.
    assert by_gain == ["VFV.TO", "ZAG.TO", "VFV.TO", "AAPL", "XEQT.TO", "HXT.TO", "XEQT.TO", "SAP.DE"]
    assert picked(cli, "--sort", "acb")[-1] == ("2025-04-01", "SAP.DE")
    assert picked(cli, "--descending")[0] == ("2025-05-01", "ZAG.TO")
    assert [s for _, s in picked(cli, "--sort", "symbol")][:2] == ["AAPL", "HXT.TO"]
    # Archived accounts sort after the named ones, never by their name.
    assert picked(cli, "--sort", "account")[-1] == ("2025-05-01", "ZAG.TO")
    assert picked(cli, "--sort", "account", "--descending")[-1] == ("2025-05-01", "ZAG.TO")


# ── 8. --count / --limit / --offset / --page-info ─────────────────────────────


def test_count_and_paging(cli, ledger):
    assert cli("tax", "--count").output.strip() == "8"
    assert cli("tax", "--count", "-y", "2024", "--kind", "sale").output.strip() == "2"
    page = json.loads(cli("tax", "--json", "--limit", "2", "--offset", "3", "--page-info").output)
    assert (page["total"], page["offset"], page["limit"]) == (8, 3, 2)
    assert [r["symbol"] for r in page["rows"]] == ["VFV.TO", "XEQT.TO"]
    human = cli("tax", "--limit", "2", "--offset", "3").output
    assert "Showing 4–5 of 8 dispositions." in human
    assert "No dispositions on this page." in cli("tax", "--offset", "20").output
    assert "No dispositions match these filters." in cli("tax", "--symbol", "NOPE").output


# ── 9. --summary ──────────────────────────────────────────────────────────────


def test_summary_reuses_the_report_totals(cli, ledger, tracker):
    years, _ = tracker.tax_years()
    summary = json.loads(cli("tax", "--summary", "--json").output)
    assert [s["year"] for s in summary] == [y.year for y in years] == [2025, 2024]
    for got, want in zip(summary, years, strict=True):
        assert (got["proceeds"], got["acb"], got["denied"], got["net_gain"], got["taxable"]) == pytest.approx(
            (want.proceeds, want.cost, want.denied, want.net_gain, want.taxable)
        )
    assert (summary[0]["dispositions"], summary[0]["missing_fx"], summary[1]["superficial"]) == (4, 1, 1)
    (birch,) = json.loads(cli("tax", "--summary", "--json", "-a", "Birch Margin", "-y", "2025").output)
    assert (birch["proceeds"], birch["acb"], birch["net_gain"]) == pytest.approx((210, 130, 80))
    human = cli("tax", "--summary", "--symbol", "SAP").output
    assert "selected dispositions" in human and "Totals cover only the selected" in human
    # The unpriced transfer into the TFSA can't be in the totals, so the summary says so.
    assert "1 issue(s) may leave sales out of these totals" in cli("tax", "--summary").output
    assert "1 issue(s) may leave sales out of this report" in cli("tax", "--symbol", "SAP").output
    assert "may leave sales out" not in cli("tax", "--summary", "-y", "1999").output


# ── 10. --issues / --exit-code / --room ───────────────────────────────────────


def test_issues_and_exit_code(cli, ledger):
    (issue,) = json.loads(cli("tax", "--issues", "--json").output)
    assert (issue["date"], issue["code"]) == ("2024-07-02", "transfer_to_registered_unpriced")
    flagged = cli("tax", "--issues", "--exit-code")
    assert flagged.exit_code == 1 and "ZCN.TO" in flagged.output
    clean = cli("tax", "--issues", "--exit-code", "-y", "2025")
    assert clean.exit_code == 0 and "No ledger issues affect the tax report." in clean.output
    assert cli("tax", "--exit-code").exit_code == 2


def test_cad_only_room_needs_no_fx_history(cli, ledger, store, fake):
    assert "No contribution room recorded" in cli("tax", "--room").output
    store.set_room("TFSA", 2025, 7000)
    fake.calls.clear()
    (room,) = json.loads(cli("tax", "--room", "--json").output)
    assert (room["account_type"], room["starting_room"], room["accounts"]) == ("TFSA", 7000, ["Maple TFSA"])
    assert room["remaining"] == pytest.approx(room["starting_room"] + room["new_limits"] - room["contributions"])
    assert "Contribution room" in cli("tax", "--room").output
    assert fake.calls == []


def test_room_counts_in_kind_transfers_at_recorded_market_value(cli, store, fake):
    today = date.today()
    year = today.year
    day = today.isoformat()
    source = store.add_account(Account(name="Fictional taxable"))
    tfsa = store.add_account(Account(name="Fictional TFSA", type=AccountType.TFSA, track_cash=False))
    other = store.add_account(Account(name="Second TFSA", type=AccountType.TFSA))
    fhsa = store.add_account(Account(name="Fictional FHSA", type=AccountType.FHSA))
    store.set_room("TFSA", year, 7000)
    store.set_room("FHSA", year, 8000)
    store.add_transaction(Transaction(source.saved_id, TxnType.BUY, day, "AAPL", quantity=20, price=50, currency="USD"))
    for origin, target, symbol, quantity, price, currency in (
        (source, tfsa, "AAPL", 4, 100, "USD"),
        (source, fhsa, "AAPL", 2, 0, "USD"),
        (tfsa, other, "AAPL", 1, 110, "USD"),
    ):
        store.add_transaction(
            Transaction(
                origin.saved_id,
                TxnType.TRANSFER,
                day,
                symbol,
                quantity=quantity,
                price=price,
                currency=currency,
                target_account_id=target.saved_id,
            )
        )
    store.add_transaction(Transaction(tfsa.saved_id, TxnType.BUY, day, "AAPL", quantity=1, price=80, currency="USD"))
    fake.set_history("USDCAD=X", {(today - timedelta(days=1)).isoformat(): 1.25}, currency="CAD")

    fhsa_room, tfsa_room = rows(cli, "--room", "--details")
    assert tfsa_room["remaining"] == 6500
    assert [(f["role"], f["amount"], f["cad_amount"]) for f in tfsa_room["flows"]] == [
        ("in_kind_contribution", 400, 500),
    ]
    assert fhsa_room["remaining"] is None and fhsa_room["missing_transfer_values"] == 1
    assert fhsa_room["missing_fx"] == []
    assert fhsa_room["flows"][0]["amount"] is None
    output = cli("tax", "--room", "--details").output
    assert "In-kind contribution" in output and "Missing transfer price" in output
    assert store.ledger().flows == []


def test_room_commands_show_missing_historical_fx_without_partial_amounts(cli, tracker, store, fake):
    old = store.add_account(Account(name="Old RRSP", type=AccountType.RRSP, archived=True))
    add_txn(store, old, TxnType.DEPOSIT, "2025-01-03", "", ccy="USD", amount=100)
    add_txn(store, old, TxnType.DEPOSIT, "2025-01-03", "", ccy="CAD", amount=200)
    # A later rate cannot stand in for a missing rate on an earlier day.
    fake.set_history("USDCAD=X", {"2025-01-06": 1.40}, currency="CAD")
    store.set_room("RRSP", 2025, 7000)
    for command in (("accounts", "room"), ("tax", "--room")):
        (room,) = json.loads(cli(*command, "--json").output)
        assert room["remaining"] is None and room["contributions"] is None
        assert room["missing_fx"] == [{"date": "2025-01-03", "currency": "USD"}]
        assert room["accounts"] == []
        output = cli(*command).output
        assert "Unavailable" in output and "USD on 2025-01-03" in output and "Old RRSP" not in output
    tracker.config.privacy = True
    output = cli("tax").output
    assert "historical CAD exchange rates unavailable" in output and "Unavailable" in output
    assert "2025-01-03" not in output and "7,000.00" not in output


def test_room_details_match_tfsa_and_fhsa_estimates(cli, store, fake):
    year = date.today().year
    tfsa = store.add_account(Account(name="Maple TFSA", type=AccountType.TFSA))
    fhsa = store.add_account(Account(name="Birch FHSA", type=AccountType.FHSA))
    store.set_room("TFSA", year - 1, 7000)
    store.set_room("FHSA", year, 16000)
    add_txn(store, tfsa, TxnType.DEPOSIT, f"{year - 1}-01-02", "", ccy="USD", amount=100)
    add_txn(store, tfsa, TxnType.WITHDRAWAL, f"{year - 1}-03-02", "", ccy="USD", amount=80)
    add_txn(store, tfsa, TxnType.WITHDRAWAL, f"{year}-01-02", "", ccy="EUR", amount=50)
    add_txn(store, fhsa, TxnType.DEPOSIT, f"{year - 1}-02-02", "", amount=35000)
    add_txn(store, fhsa, TxnType.DEPOSIT, f"{year}-01-02", "", amount=1000)
    fake.set_history("USDCAD=X", {f"{year - 1}-01-02": 1.25, f"{year - 1}-03-02": 1.5}, currency="CAD")

    summaries = rows(cli, "--room")
    detailed = rows(cli, "--room", "--details")
    fhsa_details, tfsa_details = [room.pop("flows") for room in detailed]
    assert detailed == summaries
    assert detailed[0]["remaining"] == 4000
    assert detailed[1]["contributions"] == 125 and detailed[1]["withdrawals_added_back"] == 120
    assert tfsa_details == [
        {
            "date": f"{year - 1}-01-02",
            "account": "Maple TFSA",
            "role": "contribution",
            "amount": 100,
            "currency": "USD",
            "cad_amount": 125,
        },
        {
            "date": f"{year - 1}-03-02",
            "account": "Maple TFSA",
            "role": "withdrawal_added_back",
            "amount": -80,
            "currency": "USD",
            "cad_amount": -120,
        },
    ]
    assert [(f["role"], f["cad_amount"]) for f in fhsa_details] == [
        ("fhsa_lifetime_cap", 35000),
        ("contribution", 1000),
    ]
    assert {url.rsplit("/", 1)[-1] for url, _ in fake.calls} == {"USDCAD%3DX"}
    output = cli("tax", "--room", "--details").output
    assert "Withdrawal added back" in output and "-120.00" in output
    assert "FHSA lifetime cap" in output and "35,000.00" in output


def test_room_details_anonymize_archived_accounts_and_mask_terminal_amounts(cli, tracker, store):
    tfsa = store.add_account(Account(name="Old Cedar TFSA", type=AccountType.TFSA, archived=True))
    add_txn(store, tfsa, TxnType.DEPOSIT, "2025-01-03", "", ccy="USD", amount=123.45)
    add_txn(store, tfsa, TxnType.DEPOSIT, "2025-01-04", "", amount=234.56)
    store.set_room("TFSA", 2025, 7000)
    tracker.config.privacy = True

    (room,) = rows(cli, "--room", "--details")
    assert room["remaining"] is None
    assert room["flows"] == [
        {
            "date": "2025-01-03",
            "account": None,
            "role": "contribution",
            "amount": 123.45,
            "currency": "USD",
            "cad_amount": None,
        },
        {
            "date": "2025-01-04",
            "account": None,
            "role": "contribution",
            "amount": 234.56,
            "currency": "CAD",
            "cad_amount": 234.56,
        },
    ]
    output = cli("tax", "--room", "--details").output
    assert "Archived account" in output and "Missing rate" in output and "••••" in output
    assert all(secret not in output for secret in ("Old Cedar TFSA", "123.45", "234.56"))


@pytest.mark.parametrize("width", [45, 65, 80, 110, 160])
def test_room_details_preserve_amounts_and_literal_currency(cli, store, monkeypatch, width):
    year = date.today().year - 1
    day = f"{year}-03-12"
    tfsa = store.add_account(Account(name="Maple Retirement Savings Account Holdings", type=AccountType.TFSA))
    store.set_room("TFSA", year, 70000)
    add_txn(store, tfsa, TxnType.WITHDRAWAL, day, "", amount=52345.67)
    add_txn(store, tfsa, TxnType.DEPOSIT, day, "", ccy="[/]", amount=123.45)
    monkeypatch.setenv("COLUMNS", str(width))

    details = cli("tax", "--room", "--details").output.split("TFSA cash flows", 1)[1]
    assert day in details and details.count("-52,345.67") == 2
    assert "[/]" in details and "Missing rate" in details


def test_room_details_explain_fhsa_deposit_with_next_year_baseline(cli, store):
    year = date.today().year
    fhsa = store.add_account(Account(name="Birch FHSA", type=AccountType.FHSA))
    store.set_room("FHSA", year + 1, 16000)
    add_txn(store, fhsa, TxnType.DEPOSIT, f"{year}-01-02", "", amount=1000)

    (room,) = rows(cli, "--room", "--details")
    assert room["remaining"] == 15000 and room["forfeited"] == 0
    assert room["flows"][0]["role"] == "fhsa_current_year"


# ── Conflicting options ──────────────────────────────────────────────────────


@pytest.mark.parametrize(
    "args",
    [
        ("--json", "--csv", "-"),
        ("--count", "--json"),
        ("--count", "--limit", "1"),
        ("--summary", "--issues"),
        ("--summary", "--sort", "gain"),
        ("--room", "--symbol", "VFV"),
        ("--room", "-y", "2024"),
        ("--details",),
        ("--issues", "--csv", "-"),
        ("--page-info",),
    ],
)
def test_conflicting_options_are_usage_errors(cli, ledger, args):
    result = cli("tax", *args)
    assert result.exit_code == 2 and "Traceback" not in result.output
