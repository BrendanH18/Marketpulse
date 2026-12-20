"""CSV import/export of the transaction ledger.

The importer reads a file through a broker profile (`brokers.py`): a named one for
exports it recognizes (Questrade, Wealthsimple), or the generic one, which maps common
column names onto MarketPulse transactions. Anything it can't interpret is skipped
with the line, the field and a reason rather than guessed.
"""

from __future__ import annotations

import csv
import dataclasses
import hashlib
import io
import json
import re
from collections import Counter, defaultdict
from collections.abc import Callable, Iterable, Iterator, Mapping, Sequence
from contextlib import contextmanager
from dataclasses import asdict, dataclass, field, replace
from datetime import date
from decimal import Decimal
from pathlib import Path
from tempfile import TemporaryDirectory
from typing import TYPE_CHECKING, Any, TextIO

from . import brokers
from .analytics import disposition_note
from .brokers import RowError, map_headers, parse_number
from .ledger import LedgerIssue, LedgerState, _apply, replay, sort_key
from .models import Account, AccountType, CodedError, MessageArgs, Transaction, TxnType, guess_currency, parse_date

if TYPE_CHECKING:
    from .analytics import TaxYear
    from .db import Store
    from .tax import Disposition

EXPORT_COLUMNS = [
    "date",
    "account",
    "type",
    "symbol",
    "quantity",
    "price",
    "amount",
    "fees",
    "currency",
    "note",
    "ratio",
    "target_account",
    "fx_rate_to_cad",
]
GENERIC_REQUIRED_COLUMNS = ("date", "type")

_TYPE_KEYWORDS = [
    (("phantom distribution", "increase cost base", "cost base increase", "acb increase"), TxnType.ACB_INCREASE),
    (("reinvest", "drip"), TxnType.DRIP),
    (("return of capital", "roc"), TxnType.ROC),
    (("dividend", "distribution", "div"), TxnType.DIVIDEND),
    (("interest", "int"), TxnType.INTEREST),
    (("deposit", "contribution", "cont", "eft in", "transfer in cash"), TxnType.DEPOSIT),
    (("withdraw", "wd", "eft out"), TxnType.WITHDRAWAL),
    (("split",), TxnType.SPLIT),
    (("fee", "commission charge"), TxnType.FEE),
    (("valuation", "mark"), TxnType.VALUATION),
    (("transfer",), TxnType.TRANSFER),
    (("buy", "bought", "purchase"), TxnType.BUY),
    (("sell", "sold", "sale"), TxnType.SELL),
]

_FORMULA_PREFIXES = ("=", "+", "-", "@", "\t", "\r", "\n")
# A number, optionally signed, with an optional currency symbol after the sign (as `fmt.money` writes it).
_PLAIN_NUMBER = re.compile(r"[+-]?[$€£¥₣₹]?(?:\d[\d,]*(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?%?")


def _formula_like(value: str) -> bool:
    core = value.lstrip("'")
    return core.startswith(_FORMULA_PREFIXES) and not _PLAIN_NUMBER.fullmatch(core)


def csv_cell(value: object) -> object:
    """Add a protective apostrophe when text after leading apostrophes is formula-like."""
    if isinstance(value, str) and _formula_like(value):
        return "'" + value
    return value


def csv_text(value: str) -> str:
    """Remove exactly one protective apostrophe when text after leading apostrophes is formula-like."""
    return value[1:] if value.startswith("'") and _formula_like(value) else value


class _CsvWriter:
    def __init__(self, stream: TextIO, **kw: Any) -> None:
        self._writer = csv.writer(stream, **kw)

    def writerow(self, row: Iterable[object]) -> Any:
        return self._writer.writerow(csv_cell(cell) for cell in row)

    def writerows(self, rows: Iterable[Iterable[object]]) -> Any:
        return self._writer.writerows((csv_cell(cell) for cell in row) for row in rows)


def csv_writer(stream: TextIO, **kw: Any) -> _CsvWriter:
    """Apply safety to every cell without classifying columns; the plain-number exemption preserves amounts."""
    return _CsvWriter(stream, **kw)


class CsvDictWriter(csv.DictWriter):
    """Apply `csv_cell` to every dictionary value before writing."""

    def writerow(self, rowdict: Mapping[Any, Any]) -> Any:
        return super().writerow({key: csv_cell(value) for key, value in rowdict.items()})

    def writerows(self, rowdicts: Iterable[Mapping[Any, Any]]) -> Any:
        return super().writerows({key: csv_cell(value) for key, value in row.items()} for row in rowdicts)


@dataclass
class RowIssue:
    """A skipped line: which field was at fault (empty if no single one), its value, and why."""

    line: int
    field: str
    value: str
    reason: str  # English, as the CLI shows it
    # For the Mac app: a stable code naming the reason and the values that fill it in, so it
    # can word it in the user's language. "" when the reason has no code (shown as is).
    code: str = ""
    args: MessageArgs = dataclasses.field(default_factory=dict)  # `field` above shadows the function


@dataclass
class DuplicateRow:
    """A line matching a transaction already in the ledger, so it was left out."""

    line: int
    summary: str


@dataclass
class ImportResult:
    added: int = 0
    duplicates: int = 0
    skipped: list[tuple[int, str]] = field(default_factory=list)  # (line, reason); `issues` has the detail
    accounts_created: list[str] = field(default_factory=list)
    backup: Path | None = None  # pre-import snapshot of the database (None on a dry run)
    fingerprint: str = ""  # the import's inputs; pass to `expect_fingerprint` to commit exactly a preview
    profile: str = brokers.GENERIC.name  # the broker profile that read the file
    profile_label: str = brokers.GENERIC.label
    issues: list[RowIssue] = field(default_factory=list)  # one per skipped line, in the same order
    duplicate_rows: list[DuplicateRow] = field(default_factory=list)


# Which field a `Transaction.validate()` message is about.
_VALIDATION_FIELDS = [
    ("symbol", "symbol"),
    ("quantity", "quantity"),
    ("price", "price"),
    ("amount", "amount"),
    ("fees", "fees"),
    ("split ratio", "ratio"),
    ("transfer", "target_account"),
    ("fx rate", "fx_rate_to_cad"),
    ("date", "date"),
]


def _coded(e: ValueError) -> tuple[str, MessageArgs]:
    """The code and values of a wrapped error, ("", {}) for one without (shown in English)."""
    return (e.code, e.details) if isinstance(e, CodedError) else ("", {})


def _validation_field(message: str) -> str:
    lowered = message.lower()
    return next((f for word, f in _VALIDATION_FIELDS if word in lowered), "")


def parse_type(raw: str) -> TxnType | None:
    s = raw.strip().lower()
    if not s:
        return None
    try:
        return TxnType(s.upper())
    except ValueError:
        pass
    words = set(re.split(r"[^a-z]+", s))
    for keywords, txn_type in _TYPE_KEYWORDS:
        for kw in keywords:
            # short codes must match a whole word; longer ones may prefix one ("reinvest" → "reinvestment")
            if (" " in kw and kw in s) or kw in words or (len(kw) >= 4 and any(w.startswith(kw) for w in words)):
                return txn_type
    return None


def export_transactions(store: Store, out: TextIO) -> int:
    accounts = store.account_map()
    writer = csv_writer(out)
    writer.writerow(EXPORT_COLUMNS)
    n = 0
    for t in store.transactions():
        target = accounts.get(t.target_account_id) if t.target_account_id else None
        writer.writerow(
            [
                t.date,
                accounts[t.account_id].name if t.account_id in accounts else t.account_id,
                t.type.value,
                t.symbol,
                f"{t.quantity:g}" if t.quantity else "",
                f"{t.price:g}" if t.price else "",
                f"{t.amount:g}" if t.amount else "",
                f"{t.fees:g}" if t.fees else "",
                t.currency,
                t.note,
                f"{t.ratio:g}" if t.ratio else "",
                target.name if target else "",
                _plain(t.fx_rate) if t.fx_rate is not None else "",
            ]
        )
        n += 1
    return n


DISPOSITION_KINDS = {
    "sale": "Sale",
    "roc": "Return of capital above ACB",
    "deemed": "Transfer in kind to a registered account",
}


def _plain(value: float) -> str:
    """A number as written, never in exponent form a spreadsheet would misread: 1234567, 0.00000000125."""
    text = format(Decimal(str(value)), "f")
    return text.rstrip("0").rstrip(".") if "." in text else text


def capital_gains_header(base: str) -> list[str]:
    """The accountant CSV's columns (`marketpulse tax --csv`); amounts are in `base`."""
    return [
        "Tax year",
        "Date",
        "Account",
        "Account type",
        "Symbol",
        "Quantity",
        "Trading currency",
        f"FX rate to {base}",
        f"Proceeds ({base})",
        f"ACB ({base})",
        f"Gain or loss ({base})",
        f"Denied loss ({base})",
        f"Reported gain or loss ({base})",
        "Type",
        "Note",
    ]


def capital_gains_row(year: int, r: Disposition, accounts: dict[int, Account]) -> list[object]:
    """An incomplete disposition keeps its date, units and note but no uncertain amounts."""
    acct = accounts.get(r.account_id)
    amounts = [f"{v:.2f}" for v in (r.proceeds, r.acb, r.gain, r.denied, r.allowed_gain)] if r.complete else [""] * 5
    # The JSON bridge uses a fixed vocabulary of translated notes. The accountant
    # file can distinguish missing transfer prices from missing exchange rates.
    note = disposition_note(r)
    if r.missing.needs_price:
        note = "FX and transfer price missing" if r.missing.needs_rate else "Transfer price missing"
    return [
        year,
        r.date,
        acct.name if acct else r.account_id,
        acct.type.value if acct else "",
        r.symbol,
        _plain(r.quantity) if r.quantity else "",
        r.currency,
        f"{r.fx:.6f}" if r.fx is not None else "",
        *amounts,
        DISPOSITION_KINDS.get(r.kind, r.kind),
        note,
    ]


def export_capital_gains(
    years: Sequence[TaxYear], accounts: dict[int, Account], base: str, out: TextIO, *, year: int | None = None
) -> int:
    """Write every disposition (one year's, or all) as CSV for an accountant. Amounts are in
    `base`, as `marketpulse tax` reports them. Incomplete rows keep their date, units and note
    but no uncertain amounts."""
    writer = csv_writer(out)
    writer.writerow(capital_gains_header(base))
    n = 0
    for y in sorted(years, key=lambda y: y.year):
        if year is not None and y.year != year:
            continue
        for r in y.rows:
            writer.writerow(capital_gains_row(y.year, r, accounts))
            n += 1
    return n


def import_transactions(
    store: Store,
    source: Path | str | TextIO,
    *,
    default_account: Account | None = None,
    create_accounts: bool = True,
    dry_run: bool = False,
    expect_fingerprint: str | None = None,
    profile: str = "auto",
) -> ImportResult:
    """Import (or preview) CSV rows. A commit given `expect_fingerprint` from its preview
    refuses to write anything if the file or the ledger changed in between. `profile` names
    a broker profile from `brokers.PROFILES`; "auto" picks one from the header row."""
    text = Path(source).read_text(encoding="utf-8-sig") if isinstance(source, Path | str) else source.read()
    if not dry_run:
        # One transaction from the check to the last write: no other process can change the
        # ledger in between, and a failure leaves no half-import (or new accounts) behind.
        with store.transaction(), _csv_reader(text) as reader:
            default_account = _reread(store, default_account)
            fingerprint = import_fingerprint(store, text, default_account, create_accounts, profile)
            if expect_fingerprint is not None and expect_fingerprint != fingerprint:
                raise ValueError("The ledger or the file changed since the preview. Preview the import again.")
            result = _import(
                store,
                reader,
                default_account=default_account,
                create_accounts=create_accounts,
                profile=profile,
                backup=True,
            )
        result.fingerprint = fingerprint
        return result
    # A preview runs the real import against a throwaway copy of the ledger, so its
    # counts, new accounts and skipped lines are exactly what the import will produce.
    from .db import Store

    with TemporaryDirectory(prefix="marketpulse-preview-") as tmp, _csv_reader(text) as reader:
        scratch = Store(store.backup(dest=Path(tmp) / "preview.db"))
        try:
            # Use the exact copy the preview runs on, not the live ledger (or the caller's
            # account object) as it was a moment earlier.
            default_account = _reread(scratch, default_account)
            fingerprint = import_fingerprint(scratch, text, default_account, create_accounts, profile)
            result = _import(
                scratch,
                reader,
                default_account=default_account,
                create_accounts=create_accounts,
                profile=profile,
                backup=False,
            )
        finally:
            scratch.close()
    result.fingerprint = fingerprint
    return result


def _reread(store: Store, account: Account | None) -> Account | None:
    """The default account as `store` has it now; it may have changed (e.g. been archived)."""
    if account is None:
        return None
    current = store.get_account(account.saved_id)
    if current is None:
        raise ValueError("The selected account no longer exists.")
    return current


def import_fingerprint(
    store: Store, text: str, default_account: Account | None, create_accounts: bool, profile: str = "auto"
) -> str:
    """Everything an import's outcome depends on: the file, the options, the ledger, and the
    day (dates in the future are rejected, so a preview from yesterday may no longer hold)."""
    inputs = {
        "today": date.today().isoformat(),
        "csv": text,
        "profile": profile,
        "default_account": default_account.id if default_account else None,
        "create_accounts": create_accounts,
        "accounts": [asdict(a) for a in store.accounts(include_archived=True)],
        "transactions": [t.fields() for t in store.transactions()],
    }
    return hashlib.sha256(json.dumps(inputs, sort_keys=True, default=str).encode()).hexdigest()


@contextmanager
def _csv_reader(text: str) -> Iterator[csv.DictReader]:
    """Report malformed records as ValueErrors for both header detection and import."""
    # The default reader treats EOF as a closing quote, swallowing later rows into the field.
    reader = csv.DictReader(io.StringIO(text), strict=True)
    try:
        yield reader
    except csv.Error as e:
        # DictReader counts physical lines through the last complete record, including multiline notes.
        raise ValueError(
            f"The CSV can't be read near line {reader.line_num + 1} ({e}). "
            "Close each quoted field, double any quote mark inside it, "
            "and remove text or spaces after the closing quote."
        ) from e


def read_headers(text: str) -> list[str]:
    with _csv_reader(text) as reader:
        return list(reader.fieldnames or [])


def _row_reader(profile: brokers.BrokerProfile, headers: list[str]) -> Callable[[dict], dict[str, str]]:
    """A function from one CSV row to the importer's canonical fields."""
    convert = profile.convert
    if convert is None:
        cols = map_headers(headers)
        missing = [f for f in GENERIC_REQUIRED_COLUMNS if f not in cols]
        if missing:
            raise ValueError(f"CSV is missing required column(s): {', '.join(missing)}. Found: {', '.join(headers)}")
        return lambda row: {name: (row.get(col) or "").strip() for name, col in cols.items()}
    # Short rows leave None values and long ones a None key; profiles see normalized headers.
    return lambda row: convert({brokers.norm(k): v or "" for k, v in row.items() if isinstance(k, str)})


def _summary(txn: Transaction, account: str) -> str:
    """One line describing a transaction, for duplicate reports."""
    if txn.type.uses_quantity:
        what = f"{txn.quantity:g} {txn.symbol} @ {txn.price:g}"
    elif txn.type.uses_amount:
        what = f"{txn.symbol} {txn.amount:,.2f}".strip()
    else:
        what = txn.symbol
    return f"{txn.date} {txn.type.value} {what} {txn.currency} · {account}"


def _import(
    store: Store,
    reader: csv.DictReader,
    *,
    default_account: Account | None,
    create_accounts: bool,
    profile: str,
    backup: bool,
) -> ImportResult:
    if not reader.fieldnames:
        raise ValueError("CSV has no header row.")
    broker = brokers.resolve(profile, list(reader.fieldnames))
    fields_of = _row_reader(broker, list(reader.fieldnames))

    result = ImportResult(profile=broker.name, profile_label=broker.label)
    if backup:
        # An import can add hundreds of rows (and new accounts) in one go, and
        # a mis-mapped CSV is easy to do. Snapshot the ledger first so the
        # whole import can be reverted by restoring this one file. Taken before
        # the loop because resolve_account() may already write.
        result.backup = store.backup(reason="import")

    def key_of(account_id: int, when: str, kind: TxnType, symbol: str, qty: float, price: float, cash: float) -> tuple:
        return (account_id, when, kind, symbol, round(qty, 6), round(price, 6), round(cash, 2))

    def key(t: Transaction) -> tuple:
        return key_of(t.account_id, t.date, t.type, t.symbol, t.quantity, t.price, t.amount)

    # A multiset: each file row consumes one matching stored row, so re-importing the
    # same export is a no-op while genuine repeated fills (two identical partial
    # executions on one day) are all kept.
    stored = store.transactions()
    existing = Counter(key(t) for t in stored)
    # Symbols each account has entries for, in the ledger or earlier in this file.
    held = {(t.account_id, t.symbol) for t in stored} | {(t.target_account_id, t.symbol) for t in stored}
    pending: list[Transaction] = []
    lines: list[int] = []  # each pending row's line in the file
    created: list[Account] = []

    named: dict[str, Account | None] = {}  # accounts already looked up, by the name in the file

    def resolve_account(name: str) -> Account | None:
        if not name:
            return default_account
        if name in named:
            return named[name]
        acct = store.get_account(name)
        if acct is None and create_accounts:
            named.clear()  # a new account can change what the other names find
            guessed = next((t for t in AccountType if t.value.lower() in name.lower()), AccountType.NONREG)
            acct = store.add_account(
                Account(name=name, type=guessed, currency=default_account.currency if default_account else "CAD")
            )
            created.append(acct)
        named[name] = acct
        return acct

    def magnitude(fields: dict[str, str], name: str) -> float:
        # Brokers sign quantities and amounts by direction; the type already says which way.
        return abs(parse_number(fields.get(name), name) or 0.0)

    def build(fields: dict[str, str]) -> tuple[Transaction, Account]:
        def get(name: str) -> str:
            return (fields.get(name) or "").strip()

        txn_type = parse_type(get("type"))
        if txn_type is None:
            raise RowError(
                f"unrecognized type '{get('type')}'", "type", get("type"), "unknown_type", {"value": get("type")}
            )
        raw_date = get("date")
        try:
            when = parse_date(raw_date[:10] if re.match(r"\d{4}", raw_date) else raw_date)
        except ValueError as e:
            raise RowError(str(e), "date", raw_date, *_coded(e)) from None
        acct = resolve_account(get("account"))
        if acct is None or acct.id is None:
            if get("account"):
                raise RowError(
                    f"unknown account '{get('account')}'",
                    "account",
                    get("account"),
                    "unknown_account",
                    {"account": get("account")},
                )
            raise RowError("no account", "account", "", "no_account")
        # Archived accounts are closed to new entries; their rows would vanish from view.
        if acct.archived:
            raise RowError(
                f"account '{acct.name}' is archived",
                "account",
                get("account"),
                "archived_account",
                {"account": acct.name},
            )
        symbol = get("symbol").upper()
        qty, price, fees = (magnitude(fields, f) for f in ("quantity", "price", "fees"))
        cash = parse_number(get("amount"), "amount") or 0.0
        if txn_type is not TxnType.ACB_INCREASE:
            cash = abs(cash)
        ratio = parse_number(get("ratio"), "ratio") or 0.0
        raw_rate = get("fx_rate_to_cad")
        if raw_rate and "," in raw_rate:
            # parse_number drops commas as thousands separators, which would make 1,3612 into 13612.
            raise RowError(
                "expected a rate like 1.3612, with a decimal point",
                "fx_rate_to_cad",
                raw_rate,
                "not_a_number",
                {"value": raw_rate},
            )
        fx_rate = parse_number(raw_rate, "fx_rate_to_cad")
        if txn_type in (TxnType.BUY, TxnType.SELL) and not price and qty and cash:
            price = cash / qty
        if txn_type is not TxnType.ACB_INCREASE and txn_type.uses_amount and not cash and qty and price:
            cash = qty * price
        if choices := get("symbol_choices").upper().split():
            # A row imported before under one of its listings is that listing (a re-import
            # finds the duplicate); otherwise it is the one listing the account holds.
            stored = [c for c in choices if existing[key_of(acct.id, when, txn_type, c, qty, price, cash)] > 0]
            matches = stored or [c for c in choices if (acct.id, c) in held]
            if len(matches) != 1:
                listed = " or ".join(choices)
                found = "both" if matches else "neither"
                raise RowError(
                    f"can't tell whether this is {listed}: the account holds {found}; record it by hand",
                    "symbol",
                    get("symbol"),
                    f"ambiguous_listing_{found}",
                    {"symbols": " ".join(choices)},
                )
            symbol = matches[0]
        # Only transfers have a destination; other rows never create one.
        target_name = get("target_account") if txn_type is TxnType.TRANSFER else ""
        target = resolve_account(target_name) if target_name else None
        if target is not None and target.archived:
            raise RowError(
                f"account '{target.name}' is archived",
                "target_account",
                target_name,
                "archived_account",
                {"account": target.name},
            )
        txn = Transaction(
            account_id=acct.id,
            type=txn_type,
            date=when,
            symbol=symbol,
            quantity=qty,
            price=price,
            amount=cash,
            fees=fees,
            currency=get("currency").upper() or (guess_currency(symbol, acct.currency) if symbol else acct.currency),
            note=get("note"),
            ratio=ratio,
            target_account_id=target.id if target else None,
            fx_rate=fx_rate,
        )
        try:
            txn.validate()
            txn.check_fx_rate()
            if txn_type.uses_amount and txn.amount <= 0:
                raise RowError(
                    f"{txn_type.value} row has no amount",
                    "amount",
                    get("amount"),
                    "no_amount",
                    {"type": txn_type.value},
                )
        except RowError:
            raise
        except ValueError as e:
            name = _validation_field(str(e))
            raise RowError(str(e), name, get(name) if name else "", *_coded(e)) from None
        return txn, acct

    for line_no, row in enumerate(reader, start=2):
        try:
            normalized = {key: csv_text(value) if isinstance(value, str) else value for key, value in row.items()}
            txn, acct = build(fields_of(normalized))
        except RowError as e:
            result.skipped.append((line_no, e.reason))
            result.issues.append(RowIssue(line_no, e.field, e.value, e.reason, e.code, e.details))
            continue
        k = key(txn)
        if existing[k] > 0:
            existing[k] -= 1
            result.duplicates += 1
            result.duplicate_rows.append(DuplicateRow(line_no, _summary(txn, acct.name)))
            continue
        pending.append(txn)
        lines.append(line_no)
        if txn.type is not TxnType.SELL:  # a sale never brings a listing into an account
            held.update({(txn.account_id, txn.symbol), (txn.target_account_id, txn.symbol)})

    # Each sale, transfer and split is judged at its own date, as recording it by hand is.
    kept, short = _short_rows(stored, list(zip(lines, pending, strict=True)), store.account_map())
    if short:
        pending = [t for _, t in kept]
        for issue in short:
            result.skipped.append((issue.line, issue.reason))
            result.issues.append(issue)
        result.issues.sort(key=lambda i: i.line)
        result.skipped.sort(key=lambda s: s[0])

    # An account created only for rows that were then skipped would be left empty.
    used = {t.account_id for t in pending} | {t.target_account_id for t in pending}
    for acct in created:
        if acct.id in used:
            result.accounts_created.append(acct.name)
        else:
            store.delete_account(acct.saved_id)
    if pending:
        store.add_transactions(pending)
    result.added = len(pending)
    return result


# Entries that can fall short of what's held on their date.
_CHECKED_TYPES = (TxnType.SELL, TxnType.TRANSFER, TxnType.SPLIT, TxnType.ACB_INCREASE)


def _short_rows(
    stored: list[Transaction], rows: list[tuple[int, Transaction]], accounts: dict[int, Account]
) -> tuple[list[tuple[int, Transaction]], list[RowIssue]]:
    """The file's rows to keep, and an issue for each one left out because it falls short at its
    date (a sale of shares bought later) or would leave another entry short.

    A sale, transfer, split or ACB increase is kept when, with the rows kept so far, every entry still adds up
    at its own date: the check recording it by hand makes. Problems the ledger already had are
    left alone. A preview runs this same import, so it reports the same rows."""
    first_id = max((t.id or 0 for t in stored), default=0) + 1
    # The ids the rows will be stored under, so same-day entries sort as replay will sort them.
    probes = [(line, replace(t, id=first_id + n)) for n, (line, t) in enumerate(rows)]
    # A holding's problems only involve entries for its symbol in its account and the accounts
    # transfers of that symbol link it to. Each such group is judged on its own entries: cheaper,
    # and a row in an unrelated account can't change what happens to another account's rows.
    groups: dict[tuple[str, int], tuple[list[Transaction], list[tuple[int, Transaction]]]] = {}
    adjusted = {t.symbol for t in stored if t.type is TxnType.ACB_INCREASE}
    symbols = {
        t.symbol
        for _, t in probes
        if t.type in _CHECKED_TYPES or (t.type in (TxnType.BUY, TxnType.DRIP) and t.symbol in adjusted)
    }
    stored_of: dict[str, list[Transaction]] = defaultdict(list)
    for t in stored:
        stored_of[t.symbol].append(t)
    probes_of: dict[str, list[tuple[int, Transaction]]] = defaultdict(list)
    for line, t in probes:
        probes_of[t.symbol].append((line, t))
    for symbol in sorted(symbols):
        mine, rows_of = stored_of[symbol], probes_of[symbol]
        group = _linked_accounts([*mine, *(t for _, t in rows_of)])
        for t in mine:
            groups.setdefault((symbol, group(t.account_id)), ([], []))[0].append(t)
        for line, t in rows_of:
            groups.setdefault((symbol, group(t.account_id)), ([], []))[1].append((line, t))
    left_out: dict[int | None, RowIssue] = {}
    for mine, rows_of in groups.values():
        # A backdated purchase can change the currency of a holding before an
        # already-recorded increase, making the adjustment invalid.
        checked = (
            (*_CHECKED_TYPES, TxnType.BUY, TxnType.DRIP)
            if any(t.type is TxnType.ACB_INCREASE for t in mine)
            else _CHECKED_TYPES
        )
        if any(t.type in checked for _, t in rows_of):
            left_out |= _short_rows_of(mine, rows_of, accounts, checked)
    kept = [row for row, (_, probe) in zip(rows, probes, strict=True) if probe.id not in left_out]
    return kept, sorted(left_out.values(), key=lambda i: i.line)


def _linked_accounts(entries: list[Transaction]) -> Callable[[int], int]:
    """For one symbol's entries: a function giving each account a representative of the accounts
    transfers link it to, directly or through others."""
    parent: dict[int, int] = {}

    def find(account: int) -> int:
        while parent.setdefault(account, account) != account:
            account = parent[account]
        return account

    for t in entries:
        if t.type is TxnType.TRANSFER and t.target_account_id is not None:
            parent[find(t.account_id)] = find(t.target_account_id)
    return find


def _short_rows_of(
    stored: list[Transaction],
    probes: list[tuple[int, Transaction]],
    accounts: dict[int, Account],
    checked: tuple[TxnType, ...],
) -> dict[int | None, RowIssue]:
    """`_short_rows` for one symbol's entries: the rows left out, by the id they'd have had."""
    known = {i.txn_id for i in replay(stored, accounts).issues}
    lines = {t.id: line for line, t in probes}
    found: dict[int | None, LedgerIssue] = {}
    # 1. With every other row in place, leave out the earliest row that falls short itself, until
    # none does. Rows that only add up together (a transfer out and back) are kept together.
    # Leaving a row out changes nothing before it, so one walk along the ledger finds them all.
    state, broken = LedgerState(), False
    for t in sorted([*stored, *(t for _, t in probes)], key=sort_key):
        if issue := _new_issue(state, t, accounts, known):
            if t.id not in lines:
                broken = True  # a saved entry no longer adds up
                break
            found[t.id] = issue
    if not found and not broken:
        return {}  # the usual case: every row adds up
    waiting = [r for r in probes if r[1].id in found]
    kept = [r for r in probes if r[1].id not in found]
    if broken:
        # 2. Judge the checked rows in date order, each with the rows accepted before it, as
        # recording them by hand would.
        suspects = [r for r in kept if r[1].type in checked]
        kept = [r for r in kept if r[1].type not in checked]
        accepted, refused = _judge([*stored, *(t for _, t in kept)], suspects, accounts, known)
        kept += accepted
        waiting += [r for r in suspects if r[1].id in refused]
        found |= refused
    # 3. Try the rows left out again, in date order, in case a row they waited on was left out
    # too; until a round accepts nothing. Each accepted row leaves every entry adding up, so the
    # import never adds a problem to the ledger.
    while waiting:
        accepted, refused = _judge([*stored, *(t for _, t in kept)], waiting, accounts, known)
        kept += accepted
        waiting = [r for r in waiting if r[1].id in refused]
        found |= refused
        if not accepted:
            break
    return {probe.id: _short_row_issue(line, probe, found[probe.id], lines) for line, probe in waiting}


def _judge(
    entries: list[Transaction],
    rows: list[tuple[int, Transaction]],
    accounts: dict[int, Account],
    known: set[int | None],
) -> tuple[list[tuple[int, Transaction]], dict[int | None, LedgerIssue]]:
    """Add `rows` to `entries` in date order, keeping each one that leaves everything adding up
    with the rows kept before it. Returns those, and for each other row the earliest problem it
    would leave, by its id.

    The entries before a row are replayed once for all the rows. Only a row that adds up itself
    needs the entries after it replayed, to see whether they still do."""
    entries = sorted(entries, key=sort_key)
    state, reached = LedgerState(), 0  # `entries[:reached]` and the rows accepted among them
    earlier: LedgerIssue | None = None  # a problem in `entries` whatever the rows: it comes before any later row's
    accepted: list[tuple[int, Transaction]] = []
    refused: dict[int | None, LedgerIssue] = {}
    for row in sorted(rows, key=lambda r: sort_key(r[1])):
        probe = row[1]
        while earlier is None and reached < len(entries) and sort_key(entries[reached]) < sort_key(probe):
            earlier = _new_issue(state, entries[reached], accounts, known)
            reached += 1
        issue = earlier
        if issue is None:
            trial = LedgerState(holdings={k: replace(h) for k, h in state.holdings.items()})
            issue = _new_issue(trial, probe, accounts, known)
            if issue is None:
                after = (_new_issue(trial, t, accounts, known) for t in entries[reached:])
                issue = next((i for i in after if i), None)
        if issue is None:
            _apply(state, probe, accounts)
            accepted.append(row)
        else:
            refused[probe.id] = issue
    return accepted, refused


def _new_issue(
    state: LedgerState, txn: Transaction, accounts: dict[int, Account], known: set[int | None]
) -> LedgerIssue | None:
    """Apply an entry to `state`. If it has a problem that isn't in `known`, return that instead
    and leave the holdings as they were."""
    if txn.type not in _CHECKED_TYPES:
        _apply(state, txn, accounts)  # never a problem
        return None
    touched = [(account, txn.symbol) for account in (txn.account_id, txn.target_account_id) if account is not None]
    before = {k: replace(state.holdings[k]) for k in touched if k in state.holdings}
    _apply(state, txn, accounts)
    if not state.issues:
        return None
    issue = state.issues.pop()  # an entry has one at most
    if issue.txn_id in known:
        return None
    for k in touched:
        state.holdings.pop(k, None)
    state.holdings.update(before)
    return issue


def _short_row_issue(line: int, probe: Transaction, issue: LedgerIssue, lines: dict[int | None, int]) -> RowIssue:
    """Why a row was left out: it falls short at its date, or leaves another entry short."""
    args: MessageArgs = {**issue.args, "date": issue.date}
    if issue.txn_id == probe.id:
        return RowIssue(line, "", "", f"{issue.date}: {issue.message}", issue.code, args)
    args["issue_code"] = issue.code
    if issue.txn_id in lines:  # another row of this file, accepted before this one
        other = lines[issue.txn_id]
        args["line"] = str(other)
        reason = f"line {other} on {issue.date} would no longer add up ({issue.message})"
        return RowIssue(line, "", "", reason, "breaks_later_row", args)
    args["txn_id"] = str(issue.txn_id)
    reason = f"transaction #{issue.txn_id} on {issue.date} would no longer add up ({issue.message})"
    return RowIssue(line, "", "", reason, "breaks_later_entry", args)
