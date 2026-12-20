"""Textual TUI."""

from __future__ import annotations

import os
import sys
from typing import TYPE_CHECKING

if TYPE_CHECKING:
    from ..config import Config


def run(config: Config) -> None:
    from .app import MarketPulseApp

    app = MarketPulseApp(config)
    app.run()
    for message in app.exit_messages:
        print(message, file=sys.stderr)
    for txn, _, _, reason in app._unsaved:
        what = " ".join(part for part in (txn.type.value, txn.symbol, txn.date) if part)
        print(f"Not saved: {what}. {reason}", file=sys.stderr)
    if app.threads.busy:
        # Saves are done by now; only a request that hasn't timed out yet is left, and Python would
        # wait for it before giving the terminal back.
        sys.stdout.flush()
        sys.stderr.flush()
        os._exit(app.return_code or 0)
