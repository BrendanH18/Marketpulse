"""User configuration (~/.config/marketpulse/config.toml) and data paths."""

from __future__ import annotations

import os
import stat
import sys
import tomllib
from collections.abc import Iterator
from contextlib import contextmanager, suppress
from dataclasses import asdict, dataclass, field
from pathlib import Path
from uuid import uuid4

DEFAULT_MARKET_STRIP = ["^GSPC", "^IXIC", "^GSPTSE", "USDCAD=X", "BTC-USD", "GC=F", "^TNX"]
DEFAULT_WATCHLIST = ["XEQT.TO", "VFV.TO", "QQQ", "SPY", "AAPL", "NVDA", "BTC-USD"]


_warned: set[Path] = set()
# What this process last loaded from or saved to each file, for a copy of those settings (`dataclasses.replace`).
_last_loaded: dict[Path, dict] = {}


def data_dir(*, create: bool = True) -> Path:
    base = Path(os.environ.get("MARKETPULSE_DATA") or Path.home() / ".marketpulse")
    if create:
        base.mkdir(mode=0o700, parents=True, exist_ok=True)
        if base.stat().st_mode & 0o7777 != 0o700:
            base.chmod(0o700)
    return base


def config_path() -> Path:
    if env := os.environ.get("MARKETPULSE_CONFIG"):
        return Path(env)
    xdg = os.environ.get("XDG_CONFIG_HOME") or str(Path.home() / ".config")
    return Path(xdg) / "marketpulse" / "config.toml"


@dataclass
class Config:
    # Omarchy theme slug, or "auto" to follow the active Omarchy theme (falls back to tokyo-night)
    theme: str = "auto"
    base_currency: str = "CAD"
    refresh_seconds: int = 30
    privacy: bool = False
    benchmark: str = "XEQT.TO"
    chart_period: str = "3mo"
    default_account: str = ""
    market_strip: list[str] = field(default_factory=lambda: list(DEFAULT_MARKET_STRIP))
    capital_gains_inclusion: float = 0.5
    # Menu bar: day_pct | day_change | net_worth | symbol
    menubar_display: str = "day_pct"
    menubar_symbol: str = ""
    # Terminal used to open the TUI from the menu bar: auto | ghostty | iterm | terminal | kitty | wezterm
    terminal: str = "auto"
    # Fallback quote provider used when Yahoo can't be reached ("" = none), and the user's own
    # key for it. Set the key with `marketpulse provider key`; it is never printed or exported.
    quote_provider: str = ""
    quote_api_key: str = ""

    def __post_init__(self) -> None:
        # The values as loaded or last saved, so `save` can tell which ones this object changed.
        self._saved: dict | None = None

    @classmethod
    def load(cls, path: Path | None = None) -> Config:
        path = path or config_path()
        raw = _read(path) if path.is_file() else {}
        if raw is None and path not in _warned:  # once per process; nothing worse than silently losing every setting
            _warned.add(path)
            print(
                f"warning: {path}: invalid TOML; using default settings. "
                f"The next change saved here keeps this file as {_set_aside(path).name}.",
                file=sys.stderr,
            )
        cfg = cls(**_known(raw or {}))
        cfg._saved = _last_loaded[path] = asdict(cfg)
        return cfg

    def save(self, path: Path | None = None) -> Path:
        """Write the settings this object changed since it was loaded, keeping any another
        MarketPulse window has saved since. The file is replaced whole or not at all."""
        path = path or config_path()
        path.parent.mkdir(parents=True, exist_ok=True)
        mine = values = asdict(self)
        with _exclusive(path.parent):
            exists = path.is_file()
            raw = _read(path) if exists else {}
            base = self._saved or _last_loaded.get(path)
            if base and raw:
                theirs = asdict(Config(**_known(raw)))
                values = {k: theirs[k] if v == base[k] else v for k, v in mine.items()}
            lines = ["# MarketPulse configuration", "", *(f"{k} = {_toml_value(v)}" for k, v in values.items())]
            # Owner-only once it holds an API key. Otherwise the mode the user's file has (so a
            # removed key's file stays owner-only), or the usual one for a new file.
            mode = stat.S_IMODE(path.stat().st_mode) if exists else None
            if values["quote_api_key"]:
                mode = 0o600
            tmp = path.with_name(f".{path.name}.{uuid4().hex}")
            fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o644 if mode is None else mode)
            try:
                with os.fdopen(fd, "w", encoding="utf-8") as fh:
                    if mode is not None and hasattr(os, "fchmod"):  # the mode above is subject to the umask
                        os.fchmod(fh.fileno(), mode)
                    fh.write("\n".join(lines) + "\n")
                    fh.flush()
                    os.fsync(fh.fileno())  # or a power cut could leave the new name on an empty file
                if raw is None:
                    aside = _set_aside(path)
                    os.replace(path, aside)
                    with suppress(OSError):
                        aside.chmod(0o600)  # it may hold an API key
                os.replace(tmp, path)
            except BaseException:
                tmp.unlink(missing_ok=True)
                raise
        # Also for copies made from here on: one that changes a setting back must see it as changed.
        self._saved = _last_loaded[path] = mine
        return path

    def redacted(self) -> dict:
        """Every setting, with the API key replaced: for display, logs and bug reports."""
        data = asdict(self)
        if data.get("quote_api_key"):
            data["quote_api_key"] = "(set)"
        return data


def _read(path: Path) -> dict | None:
    """The file's contents, or None when it can't be read as TOML."""
    try:
        return tomllib.loads(path.read_text(encoding="utf-8"))
    except (OSError, UnicodeError, tomllib.TOMLDecodeError):
        return None


def _known(raw: dict) -> dict:
    """The settings in `raw` this version knows, leaving out any with the wrong type of value."""
    defaults = asdict(Config())
    out = {}
    for key, value in raw.items():
        if key not in defaults:
            continue
        default = defaults[key]
        if isinstance(default, bool):
            ok = isinstance(value, bool)
        elif isinstance(default, int | float):
            ok = isinstance(value, int | float) and not isinstance(value, bool)
        elif isinstance(default, list):
            ok = isinstance(value, list) and all(isinstance(v, str) for v in value)
        else:
            ok = isinstance(value, str)
        if ok:
            try:
                out[key] = type(default)(value) if isinstance(default, int | float) else value
            except (ValueError, OverflowError):
                continue  # Invalid numeric data remains diagnosable with `config validate`.
    return out


def _set_aside(path: Path) -> Path:
    """Where `save` keeps a file it can't read, rather than replace every setting in it."""
    return path.with_name(f"{path.name}.invalid")


@contextmanager
def _exclusive(directory: Path) -> Iterator[None]:
    """Keep other processes from saving settings meanwhile. Locks the folder itself, so no lock
    file is left in it; where that isn't possible (Windows, some network drives), goes ahead."""
    fd = None
    try:
        import fcntl

        fd = os.open(directory, os.O_RDONLY)
        fcntl.flock(fd, fcntl.LOCK_EX)
    except (ImportError, OSError):
        pass
    try:
        yield
    finally:
        if fd is not None:
            os.close(fd)


def _toml_value(value) -> str:
    if isinstance(value, bool):
        return "true" if value else "false"
    if isinstance(value, int | float):
        return repr(value)
    if isinstance(value, list):
        return "[" + ", ".join(_toml_value(v) for v in value) + "]"
    return '"' + "".join(_toml_char(c) for c in str(value)) + '"'


_TOML_ESCAPES = {'"': '\\"', "\\": "\\\\", "\b": "\\b", "\t": "\\t", "\n": "\\n", "\f": "\\f", "\r": "\\r"}


def _toml_char(c: str) -> str:
    """One character of a TOML basic string. Control characters must be escaped, or a value
    typed in the app (an account name with a newline) would make the whole file unreadable."""
    if c in _TOML_ESCAPES:
        return _TOML_ESCAPES[c]
    if ord(c) < 0x20 or ord(c) == 0x7F:
        return f"\\u{ord(c):04X}"
    return c
