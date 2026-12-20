"""The ledger as the terminal app last read it, with the lookups and formatted rows its views repeat.

Reading and replaying a few thousand transactions takes long enough to be felt, so the views share one
read until the ledger changes, instead of going back to SQLite on every key press."""

from __future__ import annotations

from dataclasses import dataclass
from functools import cached_property

from rich.text import Text

from .. import render
from ..ledger import LedgerState
from ..models import Account, Transaction
from ..services import LedgerRead

NUMERIC_CELLS = (0, 5, 6, 7, 8)  # right-aligned in the activity table


class Ledger:
    def __init__(self, read: LedgerRead):
        self.transactions: list[Transaction] = read.transactions
        self.accounts: dict[int, Account] = read.accounts
        self.state: LedgerState = read.state

    def matches(self, read: LedgerRead) -> bool:
        """Whether `read` found the same entries and accounts, so what was built from this one still holds."""
        return self.transactions == read.transactions and self.accounts == read.accounts

    @cached_property
    def by_id(self) -> dict[str, Transaction]:
        """Every transaction by its row key in the activity table."""
        return {str(t.id): t for t in self.transactions}

    @cached_property
    def by_holding(self) -> dict[tuple[int, str], list[Transaction]]:
        """Each account's transactions in a symbol, oldest first."""
        out: dict[tuple[int, str], list[Transaction]] = {}
        for t in self.transactions:
            out.setdefault((t.account_id, t.symbol), []).append(t)
        return out


@dataclass(slots=True)
class ActivityRow:
    txn: Transaction
    cells: list[Text]
    text: str  # lower case: what the activity filter searches


class ActivityRows:
    """The activity table's formatted rows by transaction id. The filter, sorting and refreshes reuse them,
    and after a save only the entries that changed are formatted again."""

    def __init__(self) -> None:
        self._rows: dict[int | None, ActivityRow] = {}
        self._made_for: tuple[dict[int, Account], bool] | None = None

    def update(self, ledger: Ledger, *, privacy: bool) -> dict[int | None, ActivityRow]:
        made_for = (ledger.accounts, privacy)  # every row can name an account, and privacy masks amounts
        old = self._rows if made_for == self._made_for else {}
        self._made_for = made_for
        self._rows = {}
        for t in ledger.transactions:
            row = old.get(t.id)
            self._rows[t.id] = row if row is not None and row.txn == t else self._make(t, ledger.accounts, privacy)
        return self._rows

    @staticmethod
    def _make(t: Transaction, accounts: dict[int, Account], privacy: bool) -> ActivityRow:
        cells = render.activity_cells(t, accounts, privacy=privacy)
        for i in NUMERIC_CELLS:
            cells[i].justify = "right"
        source = accounts.get(t.account_id)
        target = accounts.get(t.target_account_id) if t.target_account_id is not None else None
        # In full: the cells cut long notes and account names short.
        full = [t.note, source.name if source else "", target.name if target else ""]
        return ActivityRow(t, cells, " ".join([*full, *(c.plain for c in cells)]).lower())
