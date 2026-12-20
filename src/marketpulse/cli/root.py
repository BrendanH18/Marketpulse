"""The root `marketpulse` group and the TUI it opens by default."""

from __future__ import annotations

from collections.abc import MutableMapping
from dataclasses import asdict
from importlib import import_module
from pathlib import Path
from typing import Any

import click

from .. import __version__
from ..config import Config
from .base import App, explain, pass_app, theme_slug

# The commands each module adds to `main`, which it does when it's imported. Running a command loads only
# the modules that name it here, so `tax` gets the subcommands that tax_links attaches to it.
MODULES = {
    "accounts": ("accounts",),
    "allocation": ("allocation", "targets"),
    "assets": ("asset",),
    "data": ("backfill", "backup", "export", "import"),
    "discovery": ("commands",),
    "doctor": ("doctor",),
    "history": ("activity", "txn", "undo"),
    "native": ("automation", "desktop", "menubar"),
    "overview": ("holdings", "income", "perf", "status", "summary"),
    "positions": ("cash", "positions"),
    "provider": ("provider",),
    "quotes": ("chart", "compare", "quote", "search"),
    "realized": ("payouts", "realized"),
    "recording": (
        "acb-increase",
        "buy",
        "deposit",
        "dividend",
        "drip",
        "fee",
        "interest",
        "roc",
        "sell",
        "split",
        "transfer",
        "withdraw",
    ),
    "reports": ("report",),
    "root": ("tui",),
    "settings": ("config", "theme"),
    "snapshots": ("snapshots",),
    "summaries": ("summarize",),
    "tax_links": ("tax",),
    "taxes": ("tax",),
    "watchlist": ("alerts", "watch"),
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
        modules = [module for module, names in MODULES.items() if cmd_name in names]
        for module in modules:
            import_module(f".{module}", __package__)
        found = self._commands.get(cmd_name) if modules else None
        return found or self.commands.get(cmd_name)

    def invoke(self, ctx: click.Context) -> Any:
        try:
            return super().invoke(ctx)
        except Exception as e:
            if message := explain(e):
                raise click.ClickException(message) from e
            raise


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


class SessionConfig(Config):
    """Settings with some replaced for this session. `save` writes those as they were, unless they were set since."""

    def __init__(self, saved: Config, **session: Any) -> None:
        super().__init__(**asdict(saved) | session)
        self._kept = {name: getattr(saved, name) for name in session}

    def __setattr__(self, name: str, value: Any) -> None:
        self.__dict__.get("_kept", {}).pop(name, None)
        super().__setattr__(name, value)

    def save(self, path: Path | None = None) -> Path:
        session = {name: getattr(self, name) for name in self._kept}
        self.__dict__.update(self._kept)
        try:
            return super().save(path)
        finally:
            self.__dict__.update(session)


@main.command()
@click.option("-r", "--refresh", type=int, default=None, help="Quote refresh interval in seconds.")
@click.option("-t", "--theme", default=None, help="Theme for this session (see `marketpulse theme`).")
@pass_app
def tui(app: App, refresh: int | None, theme: str | None) -> None:
    """Open the interactive TUI (default command)."""
    from ..tui import run

    session: dict[str, Any] = {}
    if refresh is not None:
        session["refresh_seconds"] = max(refresh, 5)
    if theme:
        session["theme"] = theme_slug(theme)
    run(SessionConfig(app.config, **session) if session else app.config)
