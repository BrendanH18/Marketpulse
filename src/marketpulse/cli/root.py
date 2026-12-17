"""The root `marketpulse` group and the TUI it opens by default."""

from __future__ import annotations

from collections.abc import MutableMapping
from dataclasses import replace
from importlib import import_module

import click

from .. import __version__
from .base import App, pass_app, theme_slug

# Importing one of these adds its commands to `main`.
MODULES = (
    "accounts",
    "allocation",
    "assets",
    "data",
    "discovery",
    "doctor",
    "history",
    "native",
    "overview",
    "positions",
    "provider",
    "quotes",
    "realized",
    "recording",
    "reports",
    "settings",
    "snapshots",
    "summaries",
    "tax_links",
    "taxes",
    "watchlist",
)
# The module behind each command the Mac app runs, so each of its one-shot calls loads one module, not all.
APP_COMMANDS = {
    "accounts": "accounts",
    "alerts": "watchlist",
    "asset": "assets",
    "backup": "data",
    "config": "settings",
    "desktop": "native",
    "export": "data",
    "provider": "provider",
    "status": "overview",
    "txn": "history",
    "watch": "watchlist",
    **dict.fromkeys(
        ("buy", "sell", "deposit", "withdraw", "dividend", "interest", "fee", "transfer", "split", "drip", "roc"),
        "recording",
    ),
}


class Root(click.Group):
    """A group that imports its command modules on demand."""

    _loaded = False

    @property
    def commands(self) -> MutableMapping[str, click.Command]:
        """Every command, for help, listings and anything else that looks through them."""
        if not self._loaded:
            self._loaded = True  # first: a module may read this while it loads
            for module in MODULES:
                import_module(f".{module}", __package__)
        return self._commands

    @commands.setter
    def commands(self, value: MutableMapping[str, click.Command]) -> None:
        self._commands = value

    def add_command(self, cmd: click.Command, name: str | None = None) -> None:
        self._commands[name or cmd.name or ""] = cmd

    def get_command(self, ctx: click.Context, cmd_name: str) -> click.Command | None:
        if not self._loaded and cmd_name in APP_COMMANDS:
            import_module(f".{APP_COMMANDS[cmd_name]}", __package__)
        return self._commands.get(cmd_name) or self.commands.get(cmd_name)


@click.group(
    cls=Root,
    invoke_without_command=True,
    context_settings={"help_option_names": ["-h", "--help"], "max_content_width": 110},
)
@click.version_option(__version__, "-V", "--version", prog_name="MarketPulse")
@click.pass_context
def main(ctx: click.Context) -> None:
    """⚡ MarketPulse — a fast, keyboard-first investment tracker.

    \b
    Run with no command to open the TUI.
    \b
      marketpulse buy XEQT.TO 20            buy at the live price
      marketpulse sell AAPL 5 230 -a TFSA   sell at a price, in an account
      marketpulse dividend VFV.TO 42.10     record income
      marketpulse holdings                  priced holdings
      marketpulse chart NVDA -p 1y --vs QQQ braille chart with comparison
      marketpulse status --waybar           for Omarchy's Waybar
      marketpulse menubar install           macOS menu bar companion
    """
    ctx.ensure_object(App)
    if ctx.invoked_subcommand is None:
        ctx.invoke(tui)


@main.command()
@click.option("-r", "--refresh", type=int, default=None, help="Quote refresh interval in seconds.")
@click.option("-t", "--theme", default=None, help="Theme for this session (see `marketpulse theme`).")
@pass_app
def tui(app: App, refresh: int | None, theme: str | None) -> None:
    """Open the interactive TUI (default command)."""
    from ..tui import run

    cfg = app.config
    if refresh is not None:
        cfg = replace(cfg, refresh_seconds=max(refresh, 5))
    if theme:
        cfg = replace(cfg, theme=theme_slug(theme))
    run(cfg)
