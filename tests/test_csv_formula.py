import csv
import io
import re
from pathlib import Path
from types import SimpleNamespace

import pytest
from click.testing import CliRunner

from marketpulse.cli import main
from marketpulse.csvio import CsvDictWriter, csv_cell, csv_text, csv_writer, export_capital_gains, export_transactions
from marketpulse.db import Store

_FORMULA_PREFIXES = ("=", "+", "-", "@", "\t", "\r", "\n")
_PLAIN_NUMBER = re.compile(r"[+-]?[$€£¥₣₹]?(?:\d[\d,]*(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?%?")

_IMPORT = (
    "date,account,type,symbol,quantity,price,amount,fees,currency,note,target_account\n"
    "2024-01-02,@SUM(A1),BUY,XEQT.TO,10,10,,,CAD,=1+1,\n"
    "2024-02-02,@SUM(A1),SELL,XEQT.TO,5,8,,,CAD,=1+1,\n"
    "2024-03-02,@SUM(A1),TRANSFER,XEQT.TO,1,8,,,CAD,,=Target\n"
)


@pytest.mark.parametrize(
    ("value", "expected"),
    [
        ("=1+1", "'=1+1"),
        ("+A1", "'+A1"),
        ("-1+1", "'-1+1"),
        ("@SUM(A1)", "'@SUM(A1)"),
        ("'=X", "''=X"),
        ("''@A", "'''@A"),
        ("\tx", "'\tx"),
        ("\rx", "'\rx"),
        ("\n=1+1", "'\n=1+1"),
        ("'-5", "'-5"),
        ("-12.50", "-12.50"),
        ("+3", "+3"),
        ("-1,234.56", "-1,234.56"),
        ("-4.5%", "-4.5%"),
        ("-1.2e-05", "-1.2e-05"),
        ("-$1,234.56", "-$1,234.56"),
        ("+€50.00", "+€50.00"),
        ("-$A$1", "'-$A$1"),
        ("Apple", "Apple"),
        ("", ""),
    ],
)
def test_csv_cell_and_csv_text(value, expected):
    assert csv_cell(value) == expected
    assert csv_text(csv_cell(value)) == value


@pytest.mark.parametrize("value", [1, -12.5, 0.0, None])
def test_csv_cell_leaves_non_text_values_unchanged(value):
    assert csv_cell(value) is value


def test_csv_text_keeps_unrelated_leading_apostrophes():
    assert csv_cell("'hello") == "'hello"
    assert csv_text("'hello") == "'hello"
    assert csv_cell("'-5") == "'-5"
    assert csv_text("'-5") == "'-5"


def test_writer_factories_apply_cell_safety_to_every_cell():
    stream = io.StringIO(newline="")
    writer = csv_writer(stream, delimiter="\t", lineterminator="\n")
    assert writer.writerow(["=formula", "-12.50"]) == len("'=formula\t-12.50\n")
    writer.writerows([["@SUM(A1)", 3]])
    assert list(csv.reader(io.StringIO(stream.getvalue()), delimiter="\t")) == [
        ["'=formula", "-12.50"],
        ["'@SUM(A1)", "3"],
    ]

    stream = io.StringIO(newline="")
    writer = CsvDictWriter(stream, fieldnames=["account", "amount"], lineterminator="\n")
    writer.writeheader()
    writer.writerows([{"account": "@SUM(A1)", "amount": -12.5}])
    assert list(csv.DictReader(io.StringIO(stream.getvalue()))) == [{"account": "'@SUM(A1)", "amount": "-12.5"}]


def test_tui_csv_copies_use_cell_safety(monkeypatch):
    from marketpulse.tui import extras, navigation

    copied = []
    app = SimpleNamespace(copy_to_clipboard=copied.append, notify=lambda *args, **kwargs: None)
    monkeypatch.setattr(navigation, "_table_matrix", lambda _: (["account"], [["=formula"]]))
    navigation.copy_table_csv(app)
    assert _rows(copied.pop()) == [["account"], ["'=formula"]]
    monkeypatch.setattr(navigation, "_table_matrix", lambda _: (["account", "value"], [["=formula", "-$1,234.56"]]))
    navigation.copy_table(app)
    assert copied.pop() == "account\tvalue\n'=formula\t-$1,234.56"

    bar = SimpleNamespace(date="2024-01-02", open="=formula", high=1, low=1, close=1, volume=1)
    bar.local = lambda: None
    app.chart_symbol = "TEST"
    app.chart_period = "1y"
    app.query_one = lambda *_: SimpleNamespace(bars=[bar])
    extras.copy_chart_csv(app)
    assert _rows(copied.pop()) == [
        ["date", "open", "high", "low", "close", "volume"],
        ["2024-01-02", "'=formula", "1", "1", "1", "1"],
    ]


def test_all_package_csv_writers_use_the_shared_helpers():
    source = Path(__file__).parents[1] / "src" / "marketpulse"
    unsafe = re.compile(r"csv\.(?:writer|DictWriter)\s*\(")
    for path in source.rglob("*.py"):
        text = path.read_text()
        lines = text.splitlines()
        for match in unsafe.finditer(text):
            line_number = text.count("\n", 0, match.start())
            line = lines[line_number]
            if unsafe.search(line):
                assert path.name == "csvio.py" and line.strip() == "self._writer = csv.writer(stream, **kw)", (
                    f"raw CSV writer in {path}: {line}"
                )
            else:
                pytest.fail(f"raw CSV writer in {path}: {line}")


@pytest.fixture
def formula_ledger(store, tracker, monkeypatch):
    from marketpulse.csvio import import_transactions

    imported = import_transactions(store, io.StringIO(_IMPORT), create_accounts=True)
    assert imported.added == 3 and imported.skipped == []
    monkeypatch.setattr("marketpulse.services.Tracker.open", classmethod(lambda cls, config=None: tracker))
    monkeypatch.setattr("marketpulse.cli.base.Config.load", lambda: tracker.config)
    return CliRunner(), tracker


def _rows(text: str, delimiter: str = ",") -> list[list[str]]:
    return list(csv.reader(io.StringIO(text), delimiter=delimiter))


def _assert_cells_safe(rows: list[list[str]]) -> None:
    for row in rows:
        for cell in row:
            if cell.startswith(_FORMULA_PREFIXES):
                assert cell.startswith("'") or _PLAIN_NUMBER.fullmatch(cell), cell


def test_transaction_and_capital_gains_exports_are_safe_and_reimportable(store, formula_ledger, tmp_path):
    from marketpulse.csvio import import_transactions

    _, tracker = formula_ledger
    ledger = io.StringIO(newline="")
    assert export_transactions(store, ledger) == 3
    exported = ledger.getvalue()
    rows = list(csv.DictReader(io.StringIO(exported)))
    assert rows[0]["account"] == "'@SUM(A1)"
    assert rows[0]["note"] == "'=1+1"
    assert rows[2]["target_account"] == "'=Target"
    _assert_cells_safe(_rows(exported))

    fresh = Store(tmp_path / "fresh.db")
    try:
        result = import_transactions(fresh, io.StringIO(exported), create_accounts=True)
        assert result.added == 3
        assert {account.name for account in fresh.accounts()} == {"@SUM(A1)", "=Target"}
        assert [transaction.note for transaction in fresh.transactions() if transaction.note] == ["=1+1", "=1+1"]
        transfer = next(
            transaction for transaction in fresh.transactions() if transaction.target_account_id is not None
        )
        assert fresh.get_account(transfer.target_account_id).name == "=Target"
    finally:
        fresh.close()

    years, _ = tracker.tax_years()
    gains = io.StringIO(newline="")
    export_capital_gains(years, store.account_map(), tracker.base, gains)
    gains_rows = list(csv.reader(io.StringIO(gains.getvalue())))
    _assert_cells_safe(gains_rows)
    assert any(float(cell.replace(",", "")) < 0 for row in gains_rows for cell in row if _PLAIN_NUMBER.fullmatch(cell))


def test_apostrophe_prefixed_account_names_roundtrip_distinctly(store, tmp_path):
    from marketpulse.csvio import import_transactions
    from marketpulse.models import Account, Transaction, TxnType

    accounts = [store.add_account(Account(name=name)) for name in ("=X", "'=X")]
    for account, date in zip(accounts, ("2024-01-02", "2024-01-03"), strict=True):
        store.add_transaction(
            Transaction(
                account_id=account.saved_id,
                type=TxnType.BUY,
                date=date,
                symbol="XEQT.TO",
                quantity=1,
                price=10,
                currency="CAD",
            )
        )

    exported = io.StringIO(newline="")
    assert export_transactions(store, exported) == 2
    exported_rows = list(csv.DictReader(io.StringIO(exported.getvalue())))
    assert [row["account"] for row in exported_rows] == ["'=X", "''=X"]

    fresh = Store(tmp_path / "apostrophe-roundtrip.db")
    try:
        result = import_transactions(fresh, io.StringIO(exported.getvalue()), create_accounts=True)
        names = [account.name for account in fresh.accounts()]
        assert result.added == 2
        assert len(names) == 2
        assert set(names) == {"=X", "'=X"}
    finally:
        fresh.close()


def test_cli_csv_outputs_are_formula_neutral(formula_ledger, store):
    from marketpulse.models import Quote

    runner, _ = formula_ledger
    store.cache_quotes([Quote(symbol="AAPL", price=100.0, prev_close=99.0)])
    cases = [
        (["export"], ","),
        (["accounts", "list", "--csv"], ","),
        (["accounts", "list", "--summary", "type", "--csv"], ","),
        (["positions", "--csv"], ","),
        (["allocation", "--csv"], ","),
        (["realized", "--csv"], ","),
        (["activity", "--csv"], ","),
        (["activity", "--summary", "account", "--csv"], ","),
        (["activity", "--totals", "--csv"], ","),
        (["report", "accounts", "--format", "csv"], ","),
        (["summarize", "accounts", "--group-by", "name", "--metric", "rows=count", "--format", "tsv"], "\t"),
        (["holdings", "--csv"], ","),
        (["income", "--csv"], ","),
        (["perf", "--csv"], ","),
        (["snapshots", "--csv"], ","),
        (["snapshots", "--summary", "year", "--csv"], ","),
        (["watch", "list", "--csv"], ","),
        (["alerts", "list", "--csv"], ","),
        (["alerts", "list", "--summary", "symbol", "--csv"], ","),
        (["quote", "--cached", "AAPL", "--csv"], ","),
        (["asset", "list", "--csv"], ","),
        (["theme", "list", "--csv"], ","),
        (["config", "--csv"], ","),
        (["config", "diff", "--csv", "--details"], ","),
        (["doctor", "--offline", "--csv"], ","),
        (["provider", "status", "--csv"], ","),
        (["provider", "status", "--supported", "--csv"], ","),
        (["commands", "--csv"], ","),
        (["tax", "--year", "2024", "--csv", "-"], ","),
        (["tax", "foreign-property", "--csv", "-"], ","),
        (["automation", "history", "--csv"], ","),
        (["backup", "list", "--csv"], ","),
        (["backup", "list", "--summary", "reason", "--csv"], ","),
    ]
    for args, delimiter in cases:
        result = runner.invoke(main, args, catch_exceptions=False)
        assert result.exit_code == 0, f"{args}: {result.output}"
        rows = _rows(result.stdout, delimiter)
        assert rows, args
        _assert_cells_safe(rows)
        if args == ["export"]:
            assert any("'@SUM(A1)" in row for row in rows)
            assert any("'=1+1" in row for row in rows)


def test_backup_verification_csv_uses_safe_writer(formula_ledger, store):
    runner, _ = formula_ledger
    backup = store.backups()[0]
    result = runner.invoke(main, ["backup", "verify", "--csv", str(backup)], catch_exceptions=False)
    assert result.exit_code == 0, result.output
    rows = _rows(result.stdout)
    assert len(rows) > 1
    _assert_cells_safe(rows)


def test_tax_and_desktop_tax_csv_files_are_safe(formula_ledger, tmp_path):
    runner, _ = formula_ledger
    tax_path = tmp_path / "tax.csv"
    tax_result = runner.invoke(main, ["tax", "--year", "2024", "--csv", str(tax_path)], catch_exceptions=False)
    assert tax_result.exit_code == 0, tax_result.output
    tax_rows = _rows(tax_path.read_text())
    _assert_cells_safe(tax_rows)
    assert any(float(cell.replace(",", "")) < 0 for row in tax_rows for cell in row if _PLAIN_NUMBER.fullmatch(cell))

    desktop_path = tmp_path / "desktop-tax.csv"
    result = runner.invoke(
        main,
        ["desktop", "tax-csv", "--year", "2024", "--", str(desktop_path)],
        catch_exceptions=False,
    )
    assert result.exit_code == 0, result.output
    desktop_rows = _rows(desktop_path.read_text())
    assert len(desktop_rows) > 1
    _assert_cells_safe(desktop_rows)
