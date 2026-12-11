"""Appearance and configuration: themes and settings."""

from __future__ import annotations

import io
import json
import math
import tomllib
from dataclasses import fields, replace
from pathlib import Path

import click
from rich.text import Text

from .. import render
from ..config import Config, config_path
from ..market import PERIODS
from ..models import parse_symbols
from ..providers import PROVIDERS
from ..themes import OMARCHY_PALETTES, omarchy_active, palette_from_colors, pretty_name
from .base import App, fail, pass_app, theme_slug
from .root import main


@main.group(invoke_without_command=True)
@click.option("--json", "as_json", is_flag=True, help="List embedded themes as JSON.")
@click.pass_context
def theme(ctx: click.Context, as_json: bool) -> None:
    """Omarchy themes. `auto` follows your active Omarchy theme."""
    if as_json and ctx.invoked_subcommand is not None:
        raise click.UsageError("Use theme --json without a subcommand.")
    if ctx.invoked_subcommand is None:
        app = ctx.ensure_object(App)
        if as_json:
            themes = [
                {
                    "name": name,
                    "label": pretty_name(name),
                    "mode": "dark" if palette_from_colors(name, OMARCHY_PALETTES[name]).dark else "light",
                }
                for name in sorted(OMARCHY_PALETTES)
            ]
            payload = {"theme": app.config.theme, "current": app.palette.name, "themes": themes}
            click.echo(json.dumps(payload, ensure_ascii=False))
            return
        active = omarchy_active()
        app.console.print(render.theme_table(app.palette.name))
        note = (
            f"Omarchy detected — auto follows '{pretty_name(active[0])}'."
            if active
            else "auto → Tokyo Night (no Omarchy install detected)."
        )
        app.console.print(Text(f'config: theme = "{app.config.theme}"   {note}', style="muted"))


@theme.command("list")
@click.option("--search", help="Find text in a theme name or label, ignoring case.")
@click.option("--mode", type=click.Choice(["dark", "light"], case_sensitive=False), help="Only dark or light themes.")
@click.option("--json", "as_json", is_flag=True, help="Export matching themes as JSON.")
@click.option("--page-info", is_flag=True, help="With --json, include total, offset and limit before pagination.")
@click.option("--csv", "as_csv", is_flag=True, help="Export name, label and mode as CSV.")
@click.option("--count", "count_only", is_flag=True, help="Count matching themes before pagination.")
@click.option("--names", is_flag=True, help="Print just the theme slugs, one per line.")
@click.option("--offset", type=click.IntRange(min=0), default=0, help="Skip matching themes.")
@click.option("--limit", type=click.IntRange(min=1), help="Show at most this many matching themes.")
@click.option("--descending", is_flag=True, help="Reverse alphabetical order before pagination.")
@pass_app
def theme_list(
    app: App,
    search: str | None,
    mode: str | None,
    as_json: bool,
    page_info: bool,
    as_csv: bool,
    count_only: bool,
    names: bool,
    offset: int,
    limit: int | None,
    descending: bool,
) -> None:
    """Browse the embedded theme catalog without changing the active theme."""
    if sum((as_json, as_csv, count_only, names)) > 1:
        raise click.UsageError("Choose one of --json, --csv, --count or --names.")
    if page_info and not as_json:
        raise click.UsageError("--page-info requires --json.")
    if search is not None and not search.strip():
        raise click.UsageError("--search cannot be blank.")
    needle = (search or "").strip().casefold()
    rows = [
        {
            "name": name,
            "label": pretty_name(name),
            "mode": "dark" if palette_from_colors(name, colors).dark else "light",
        }
        for name, colors in sorted(OMARCHY_PALETTES.items(), reverse=descending)
        if needle in name.casefold() or needle in pretty_name(name).casefold()
    ]
    if mode:
        rows = [row for row in rows if row["mode"] == mode]
    total = len(rows)
    if count_only:
        click.echo(total)
        return
    rows = rows[offset:] if limit is None else rows[offset : offset + limit]
    if as_json:
        payload = {"rows": rows, "total": total, "offset": offset, "limit": limit} if page_info else rows
        click.echo(json.dumps(payload, ensure_ascii=False))
    elif as_csv:
        stream = io.StringIO(newline="")
        from ..csvio import CsvDictWriter

        writer = CsvDictWriter(stream, fieldnames=["name", "label", "mode"])
        writer.writeheader()
        writer.writerows(rows)
        click.echo(stream.getvalue(), nl=False)
    elif names:
        if rows:
            click.echo("\n".join(row["name"] for row in rows))
    else:
        table = render.table("Name", "Label", "Mode", title="Embedded themes")
        for row in rows:
            table.add_row(Text(row["name"]), Text(row["label"]), Text(row["mode"]))
        app.console.print(table)


@theme.command("set")
@click.argument("name", nargs=-1, required=True)
@click.option("--dry-run", is_flag=True, help="Validate and preview the theme change without saving.")
@click.option("--json", "as_json", is_flag=True, help="Print a JSON receipt; supports --dry-run.")
@pass_app
def theme_set(app: App, name: tuple[str, ...], dry_run: bool, as_json: bool) -> None:
    slug = theme_slug(" ".join(name))
    if not dry_run:
        app.config.theme = slug
        app.config.save()
    if as_json:
        click.echo(json.dumps({"theme": slug, "label": pretty_name(slug), "saved": not dry_run}, ensure_ascii=False))
    elif dry_run:
        app.ok(f"Would set theme → {pretty_name(slug)} (not saved).")
    else:
        app.ok(f"Theme → {pretty_name(slug)}")


@main.group(invoke_without_command=True)
@click.option("--json", "as_json", is_flag=True, help="Print settings as JSON; API keys stay redacted.")
@click.option("--csv", "as_csv", is_flag=True, help="Print key,value CSV rows; API keys stay redacted.")
@click.pass_context
def config(ctx: click.Context, as_json: bool, as_csv: bool) -> None:
    """Show or change settings."""
    if (as_json or as_csv) and ctx.invoked_subcommand is not None:
        raise click.UsageError("Use config --json or --csv without a subcommand.")
    _one_format(as_json, as_csv)
    if ctx.invoked_subcommand is None:
        app = ctx.ensure_object(App)
        if as_json or as_csv:
            _print_settings(app, app.config.redacted(), as_json, as_csv)
            return
        app.console.print(Text(str(config_path()), style="muted"))
        for name, value in app.config.redacted().items():
            app.console.print(Text(f"{name:<24}", style="accent") + Text(repr(value)))


@config.command("set")
@click.argument("key")
@click.argument("value", nargs=-1, required=True)
@click.option("--dry-run", is_flag=True, help="Validate and preview the setting without saving.")
@click.option("--json", "as_json", is_flag=True, help="Print a normalized setting receipt; supports --dry-run.")
@pass_app
def config_set(app: App, key: str, value: tuple[str, ...], dry_run: bool, as_json: bool) -> None:
    known = {f.name: f for f in fields(Config)}
    if key not in known:
        fail(f"Unknown setting '{key}'. Known: {', '.join(known)}")
    if key == "quote_api_key":
        # On the command line it would sit in shell history and be visible in `ps`.
        fail("Set the key with `marketpulse provider key NAME`, which reads it from standard input.")
    raw = " ".join(value)
    current = getattr(app.config, key)
    parsed: object  # bool, int, float, list[str] or str, matching the setting's type
    try:
        if isinstance(current, bool):
            if raw.lower() not in ("true", "false", "yes", "no", "on", "off", "1", "0"):
                raise ValueError
            parsed = raw.lower() in ("true", "yes", "on", "1")
        elif isinstance(current, int):
            parsed = int(raw)
        elif isinstance(current, float):
            parsed = float(raw)
        elif isinstance(current, list):
            parsed = parse_symbols(raw)
        else:
            parsed = raw
    except ValueError:
        fail(f"Invalid value for {key}: {raw!r}")
    if key == "theme":
        parsed = theme_slug(raw)
    if key == "base_currency":
        parsed = raw.upper()
    if error := _setting_error(key, parsed):
        fail(error)
    if as_json:
        if not dry_run:
            setattr(app.config, key, parsed)
            app.config.save()
        click.echo(json.dumps({"key": key, "value": parsed, "saved": not dry_run}, ensure_ascii=False, allow_nan=False))
        return
    if dry_run:
        app.ok(f"Would set {key} = {parsed!r} (not saved).")
        return
    setattr(app.config, key, parsed)
    app.config.save()
    app.ok(f"{key} = {parsed!r}")


@config.command("path")
def config_path_cmd() -> None:
    click.echo(config_path())


@config.command("edit")
@pass_app
def config_edit(app: App) -> None:
    path = config_path()
    if not path.exists():
        app.config.save(path)
    click.edit(filename=str(path))


_TERMINALS = ("auto", "ghostty", "iterm", "terminal", "kitty", "wezterm")


def _setting_error(key: str, value: object) -> str | None:
    """Domain checks shared by writes and read-only raw-file diagnostics."""
    if isinstance(value, float) and not math.isfinite(value):
        return f"{key} must be finite."
    if key == "base_currency" and (
        not isinstance(value, str) or len(value) != 3 or not value.isascii() or not value.isalpha()
    ):
        return "base_currency must be a 3-letter code like CAD."
    if key == "menubar_display" and value not in ("day_pct", "day_change", "net_worth", "symbol"):
        return "menubar_display must be day_pct, day_change, net_worth or symbol."
    if key == "chart_period" and value not in PERIODS:
        return f"chart_period must be one of {', '.join(PERIODS)}"
    if key == "capital_gains_inclusion" and not (isinstance(value, int | float) and 0 < value <= 1):
        return "capital_gains_inclusion is a fraction: > 0 and <= 1 (e.g. 0.5)."
    if key == "refresh_seconds" and isinstance(value, int | float) and value < 5:
        return "refresh_seconds must be at least 5."
    if key == "quote_provider" and value and value not in PROVIDERS:
        return f"quote_provider must be empty or one of {', '.join(PROVIDERS)}."
    if key == "terminal" and value not in _TERMINALS:
        return f"terminal must be one of {', '.join(_TERMINALS)}."
    if key == "theme" and value not in ("auto", "omarchy", *OMARCHY_PALETTES):
        return "theme must be a known theme; see `marketpulse theme`."
    return None


def _known_key(key: str) -> None:
    if key not in {f.name for f in fields(Config)}:
        fail(f"Unknown setting '{key}'.")


def _select(values: dict, keys: tuple[str, ...]) -> dict:
    """Restrict redacted settings to the requested keys, in request order; no keys keeps all."""
    for key in keys:
        _known_key(key)
    return {key: values[key] for key in dict.fromkeys(keys)} if keys else values


def _one_format(as_json: bool, as_csv: bool) -> None:
    if as_json and as_csv:
        raise click.UsageError("Choose one output format: --json or --csv.")


def _plain(value: object) -> str:
    """Script-friendly text: lowercase booleans, comma-joined lists, everything else as str()."""
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, list):
        return ",".join(str(v) for v in value)
    return str(value)


def _print_settings(app: App, values: dict, as_json: bool, as_csv: bool = False) -> None:
    if as_csv:
        stream = io.StringIO(newline="")
        from ..csvio import csv_writer

        writer = csv_writer(stream, lineterminator="\n")
        writer.writerow(["key", "value"])
        writer.writerows([key, _plain(value)] for key, value in values.items())
        click.echo(stream.getvalue(), nl=False)
    elif as_json:
        # JSON cannot represent invalid legacy Infinity/NaN values.
        safe = {
            key: None if isinstance(value, float) and not math.isfinite(value) else value
            for key, value in values.items()
        }
        click.echo(json.dumps(safe, ensure_ascii=False, allow_nan=False))
    else:
        for key, value in values.items():
            app.console.print(Text(f"{key:<24}", style="accent") + Text(repr(value)))


@config.command("get")
@click.argument("keys", nargs=-1, required=True)
@click.option("--json", "as_json", is_flag=True)
@click.option("--csv", "as_csv", is_flag=True, help="Print key,value CSV rows.")
@click.option("--value", "value_only", is_flag=True, help="Print only the value(s), one per line, for scripts.")
@pass_app
def config_get(app: App, keys: tuple[str, ...], as_json: bool, as_csv: bool, value_only: bool) -> None:
    """Inspect one or more settings (API keys remain redacted)."""
    _one_format(as_json, as_csv)
    if value_only and (as_json or as_csv):
        raise click.UsageError("--value cannot be combined with --json or --csv.")
    values = _select(app.config.redacted(), keys)
    if value_only:
        for value in values.values():
            click.echo(_plain(value))
        return
    _print_settings(app, values, as_json, as_csv)


@config.command("defaults")
@click.argument("keys", nargs=-1)
@click.option("--json", "as_json", is_flag=True)
@click.option("--csv", "as_csv", is_flag=True, help="Print key,value CSV rows.")
@click.option("--value", "value_only", is_flag=True, help="Print only the default value(s), one per line.")
@pass_app
def config_defaults(app: App, keys: tuple[str, ...], as_json: bool, as_csv: bool, value_only: bool) -> None:
    """Show factory defaults (optionally only KEYS) without modifying the saved configuration."""
    _one_format(as_json, as_csv)
    if value_only and (as_json or as_csv):
        raise click.UsageError("--value cannot be combined with --json or --csv.")
    values = _select(Config().redacted(), keys)
    if value_only:
        for value in values.values():
            click.echo(_plain(value))
        return
    _print_settings(app, values, as_json, as_csv)


@config.command("diff")
@click.argument("keys", nargs=-1)
@click.option("--json", "as_json", is_flag=True)
@click.option("--csv", "as_csv", is_flag=True, help="Print key,value CSV rows.")
@click.option("--details", is_flag=True, help="Include both default and effective values side by side.")
@click.option("--exit-code", is_flag=True, help="Exit 1 when any (selected) setting differs from its default.")
@pass_app
def config_diff(app: App, keys: tuple[str, ...], as_json: bool, as_csv: bool, details: bool, exit_code: bool) -> None:
    """Show effective settings (optionally only KEYS) that differ from factory defaults; API keys stay redacted."""
    _one_format(as_json, as_csv)
    defaults = Config().redacted()
    current = _select(app.config.redacted(), keys)
    changed = {key: value for key, value in current.items() if value != defaults[key]}
    if details:
        detail_rows = [{"key": key, "default": defaults[key], "value": value} for key, value in changed.items()]
        if as_csv:
            stream = io.StringIO(newline="")
            from ..csvio import csv_writer

            writer = csv_writer(stream, lineterminator="\n")
            writer.writerow(["key", "default", "value"])
            writer.writerows([r["key"], _plain(r["default"]), _plain(r["value"])] for r in detail_rows)
            click.echo(stream.getvalue(), nl=False)
        elif as_json:
            safe_rows = [
                {
                    "key": r["key"],
                    "default": None
                    if isinstance(r["default"], float) and not math.isfinite(r["default"])
                    else r["default"],
                    "value": None if isinstance(r["value"], float) and not math.isfinite(r["value"]) else r["value"],
                }
                for r in detail_rows
            ]
            click.echo(json.dumps(safe_rows, ensure_ascii=False, allow_nan=False))
        elif detail_rows:
            for r in detail_rows:
                app.console.print(
                    Text(f"{r['key']:<24}", style="accent")
                    + Text(repr(r["default"]), style="muted")
                    + Text(" → ", style="muted")
                    + Text(repr(r["value"]))
                )
        else:
            app.ok("All settings match defaults." if not keys else "Selected settings match defaults.")
    else:
        _print_settings(app, changed, as_json, as_csv)
        if not changed and not (as_json or as_csv):
            app.ok("All settings match defaults." if not keys else "Selected settings match defaults.")
    if exit_code and changed:
        raise click.exceptions.Exit(1)


@config.command("keys")
@click.option("--json", "as_json", is_flag=True, help="Print setting names as a JSON array.")
@click.option("--search", metavar="TEXT", help="Only names containing TEXT (case-insensitive).")
@click.option("--changed", is_flag=True, help="Only settings whose effective value differs from the default.")
@click.option(
    "--type",
    "value_type",
    type=click.Choice(["bool", "int", "float", "str", "list"]),
    help="Filter by the setting's declared value type.",
)
@click.option("--count", "count_only", is_flag=True, help="Print only the number of matching setting names.")
@pass_app
def config_keys(
    app: App, as_json: bool, search: str | None, changed: bool, value_type: str | None, count_only: bool
) -> None:
    """List accepted setting names, one per line."""
    if as_json and count_only:
        raise click.UsageError("Choose one of --json or --count.")
    defaults_config = Config()
    names = [
        f.name
        for f in fields(Config)
        if value_type is None or type(getattr(defaults_config, f.name)).__name__ == value_type
    ]
    if search is not None:
        if not search.strip():
            raise click.UsageError("--search cannot be blank.")
        needle = search.strip().casefold()
        names = [name for name in names if needle in name.casefold()]
    if changed:
        current, defaults = app.config.redacted(), Config().redacted()
        names = [name for name in names if current[name] != defaults[name]]
    if count_only:
        click.echo(len(names))
    elif as_json:
        click.echo(json.dumps(names))
    elif names:
        click.echo("\n".join(names))


@config.command("reset")
@click.argument("key")
@click.option("--dry-run", is_flag=True, help="Preview the default without saving.")
@click.option("--json", "as_json", is_flag=True, help="Print a reset receipt; supports --dry-run.")
@pass_app
def config_reset(app: App, key: str, dry_run: bool, as_json: bool) -> None:
    """Reset one non-secret setting to its factory default."""
    _known_key(key)
    if key == "quote_api_key":
        fail("Manage API keys with `marketpulse provider key` or `marketpulse provider clear`.")
    value = getattr(Config(), key)
    updated = replace(app.config, **{key: value})
    if not dry_run:
        updated.save()
    if as_json:
        click.echo(json.dumps({"key": key, "value": value, "saved": not dry_run}, ensure_ascii=False, allow_nan=False))
    elif dry_run:
        app.ok(f"Would reset {key} = {value!r} (not saved).")
    else:
        app.ok(f"Reset {key} = {value!r}.")


@config.command("validate")
@click.option("--json", "as_json", is_flag=True, help="Print diagnostics; exit 1 if the file is invalid.")
@click.option("--quiet", "-q", is_flag=True, help="Print nothing; report validity only through the exit status.")
@click.option(
    "--file",
    "file_path",
    type=click.Path(dir_okay=False, path_type=Path),
    default=None,
    help="Validate a specific TOML file instead of the active configuration file.",
)
@pass_app
def config_validate(app: App, as_json: bool, quiet: bool, file_path: Path | None) -> None:
    """Check the raw TOML file, setting names, types and values without writing it."""
    if as_json and quiet:
        raise click.UsageError("--quiet cannot be combined with --json.")
    issues: list[dict[str, str]] = []
    path = file_path if file_path is not None else config_path()
    raw: dict = {}
    try:
        if file_path is not None and not path.exists():
            issues.append({"key": "", "message": "Configuration file does not exist."})
        elif path.exists():
            raw = tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, tomllib.TOMLDecodeError):
        # TOML parser exceptions can include source text holding the API key.
        issues.append({"key": "", "message": "Cannot read configuration as UTF-8 TOML."})
    defaults = Config()
    for key, value in raw.items():
        if key not in {f.name for f in fields(Config)}:
            # Unknown names can contain user data, so do not echo them.
            issues.append({"key": "", "message": "Unknown setting in configuration."})
            continue
        default = getattr(defaults, key)
        if isinstance(default, float):
            valid_type = isinstance(value, int | float) and not isinstance(value, bool)
        elif isinstance(default, list):
            valid_type = isinstance(value, list) and all(isinstance(v, str) for v in value)
        else:
            valid_type = type(value) is type(default)
        error = _setting_error(key, value) if valid_type else "Incorrect value type."
        if error:
            issues.append({"key": key, "message": error})
    if quiet:
        pass
    elif as_json:
        click.echo(json.dumps({"ok": not issues, "issues": issues}, ensure_ascii=False))
    elif issues:
        for issue in issues:
            app.warn(f"{issue['key'] + ': ' if issue['key'] else ''}{issue['message']}")
    else:
        app.ok("Configuration is valid.")
    if issues:
        raise click.exceptions.Exit(1)
