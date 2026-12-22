"""Shared pieces of the CLI: the per-invocation `App` context, errors and common options."""

from __future__ import annotations

import io
import json
import math
import os
import sys
from functools import cached_property, wraps
from typing import TYPE_CHECKING, NoReturn

import click

from ..config import Config, data_dir
from ..requests import AlreadyRecorded, check_request
from ..themes import OMARCHY_PALETTES, resolve_palette, rich_styles

if TYPE_CHECKING:  # for annotations only; the real imports stay lazy
    from rich.console import Console
    from rich.text import Text

    from ..db import Store
    from ..models import Account
    from ..services import Tracker
    from ..themes import Palette

for _stream in (sys.stdout, sys.stderr):
    # Replace unencodable characters instead of crashing on a non-UTF-8 terminal.
    # Only real text streams can be reconfigured (pytest/CliRunner swap in others).
    if isinstance(_stream, io.TextIOWrapper):
        try:
            _stream.reconfigure(errors="replace")
        except ValueError:
            pass


def _text(message: str, style: str) -> Text:
    from rich.text import Text

    return Text(message, style=style)


class App:
    """Lazy per-invocation context: the console (Rich) and the tracker (database + network
    client) are only opened by commands that need them, so `--json` starts without Rich."""

    def __init__(self) -> None:
        self.config = Config.load()
        self._theme = self.config.theme  # the output keeps the theme the command started with
        self._tracker: Tracker | None = None
        self.restore_id = ""
        self.request_id: str | None = None
        self.request_fingerprint = ""

    @cached_property
    def palette(self) -> Palette:
        return resolve_palette(self._theme)

    @cached_property
    def console(self) -> Console:
        from rich.console import Console
        from rich.theme import Theme

        return Console(theme=Theme(rich_styles(self.palette)), highlight=False)

    @property
    def tracker(self) -> Tracker:
        if self._tracker is None:
            # Imported here so `marketpulse --help` and friends start instantly.
            from ..services import Tracker

            self._tracker = Tracker.open(self.config)
            # Before this command reads anything: a restore after this point replaces what it read.
            self.restore_id = self._tracker.store.restore_id
        return self._tracker

    def reader(self) -> Tracker:
        """The tracker for a command that only reads and has to be quick: it leaves the daily backup to
        whatever opens the ledger next."""
        from ..services import Tracker

        if self._tracker is None:
            self._tracker = Tracker.open(self.config, backup=False)
        return self._tracker

    def close(self) -> None:
        """Close the ledger, if it was opened: SQLite then folds its write-ahead log back into it."""
        if self._tracker is not None:
            self._tracker.store.close()

    @property
    def store(self) -> Store:
        return self.tracker.store

    @property
    def privacy(self) -> bool:
        return self.config.privacy

    def busy(self, message: str):
        return self.console.status(_text(message, "accent"), spinner="dots")

    def ok(self, message: str) -> None:
        self.console.print(_text("✓ ", "up") + message)

    def warn(self, message: str) -> None:
        self.console.print(_text("! ", "warn") + _text(message, "muted"))

    def title(self, message: str) -> None:
        self.console.print(_text(f"▍{message}", "title"))

    def account(self, ref: str | None) -> Account:
        store = self.store
        if ref:
            acct = store.get_account(ref)
            if acct is None:
                names = ", ".join(a.name for a in store.accounts()) or "none yet"
                fail(f"No account '{ref}'. Accounts: {names}. Create one with `marketpulse accounts add`.")
            return acct
        if self.config.default_account:
            acct = store.get_account(self.config.default_account)
            if acct is not None:
                return acct
        accounts = store.accounts()
        if not accounts:
            acct = store.ensure_default_account(self.config.base_currency)
            self.warn(f"Created account '{acct.name}' ({acct.type.label}, {acct.currency}).")
            return acct
        if len(accounts) == 1:
            return accounts[0]
        fail(
            "Several accounts — choose one with -a/--account ("
            + ", ".join(a.name for a in accounts)
            + ") or set a default: `marketpulse config set default_account NAME`."
        )


pass_app = click.make_pass_decorator(App, ensure=True)


def fail(message: str) -> NoReturn:
    """Abort the command with a friendly error (exit code 1, no traceback).

    Typed NoReturn so the type checker knows code after `fail()` is
    unreachable, e.g. `if acct is None: fail(...)` narrows acct to Account.
    """
    raise click.ClickException(message)


def explain(error: Exception) -> str | None:
    """What to tell the user about a database or file problem that no command handled.

    None for anything else, such as a bug, which keeps its traceback.
    """
    if isinstance(error, OSError):
        if isinstance(error, BrokenPipeError):  # `| head` closed the pipe; Click ends the command quietly
            return None
        _drop_unwritten_output()
        if not error.strerror:  # one of ours, written for the user
            return str(error)
        return f"{error.filename}: {error.strerror}." if error.filename else f"{error.strerror}."
    if "sqlite3" not in sys.modules:  # no command opened a database
        return None
    import sqlite3

    from ..db import SchemaError, open_error

    if isinstance(error, SchemaError):
        return str(error)
    if isinstance(error, sqlite3.Error) and (problem := open_error(data_dir(create=False) / "marketpulse.db", error)):
        return str(problem)
    return None


def _drop_unwritten_output() -> None:
    """If standard output can't be written (a full disk), discard what's left in its buffer.

    Python would otherwise try again on exit and report that as a second error.
    """
    try:
        if sys.stdout:  # None if the command was started with it closed
            sys.stdout.flush()
    except OSError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())


def date_callback(ctx: click.Context, param: click.Parameter, value: str | None) -> str | None:
    """Normalize a date option to ISO up front, so a typo is a usage error rather than a traceback."""
    if value is None:
        return None
    from ..models import parse_date

    try:
        return parse_date(value)
    except ValueError as e:
        raise click.BadParameter(str(e), ctx=ctx, param=param) from None


def retryable(f):
    """Add `--request-id`, so the app can retry a save without recording it twice."""
    original = f

    @wraps(original)
    def requested(*args, **kwargs):
        ctx = click.get_current_context()
        app = ctx.ensure_object(App)
        request_id = kwargs.pop("request_id", None)
        app.request_id = str(request_id) if request_id is not None else None
        if app.request_id is None:
            return original(*args, **kwargs)
        # Fingerprint the user's parsed command, before inferred quotes/currency or
        # current holdings can change. Replays skip resolution and validation entirely.
        fields = kwargs
        if "fx_rate" in kwargs and kwargs["fx_rate"] is None:
            # Keep the fingerprints of saves from before the option existed.
            fields = {key: value for key, value in kwargs.items() if key != "fx_rate"}
        if "as_json" in kwargs:  # asset value
            if kwargs["dry_run"]:
                raise click.UsageError("--dry-run cannot be combined with --request-id.")
            fields = {key: value for key, value in kwargs.items() if key not in ("as_json", "dry_run")}
            if fields["account"] is None:
                del fields["account"]  # preserve receipts saved before the account option existed
        import hashlib

        intent = json.dumps([ctx.command.name, fields], sort_keys=True)
        app.request_fingerprint = hashlib.sha256(intent.encode()).hexdigest()
        try:
            check_request(app.store, app.request_id, app.request_fingerprint)
            return original(*args, **kwargs)
        except AlreadyRecorded as saved:
            if kwargs.get("as_json"):
                click.echo(json.dumps({"transaction_id": saved.transaction_id, "saved": True}))
            else:
                app.ok(f"Transaction already recorded (#{saved.transaction_id}).")
        except ValueError as e:
            fail(str(e))

    return click.option("--request-id", type=click.UUID, help="Retry identity for a native transaction save.")(
        requested
    )


def fx_rate_callback(ctx: click.Context, param: click.Parameter, value: float | None) -> float | None:
    if value is not None and not (math.isfinite(value) and value > 0):
        raise click.BadParameter("must be a positive number.", ctx=ctx, param=param)
    return value


def fx_rate_option(f):
    """`--fx-rate`: the rate the broker charged, which tax and contribution room then use."""
    return click.option(
        "--fx-rate",
        type=float,
        default=None,
        callback=fx_rate_callback,
        metavar="RATE",
        help="FX rate the broker charged, in CAD per unit of the entry's currency (e.g. 1.3612 for USD). "
        "CAD figures use it instead of the day's looked-up rate: contribution room, the T1135 estimate, "
        "and capital gains when the base currency is CAD.",
    )(f)


def txn_options(f):
    f = retryable(f)
    f = click.option("-m", "--note", default="", help="Free-text note.")(f)
    f = click.option(
        "-d",
        "--date",
        "when",
        default=None,
        callback=date_callback,
        help="YYYY-MM-DD, 'yesterday' or -3d (default: today).",
    )(f)
    f = click.option("-a", "--account", default=None, help="Account name, id or type (e.g. TFSA).")(f)
    return f


def theme_slug(name: str) -> str:
    slug = name.strip().lower().replace(" ", "-")
    if slug in ("auto", "omarchy") or slug in OMARCHY_PALETTES:
        return slug
    fail(f"Unknown theme '{name}'. Run `marketpulse theme` to see them all.")
