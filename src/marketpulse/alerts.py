"""Price alerts and desktop notifications."""

from __future__ import annotations

import sys
from datetime import datetime
from time import monotonic

from .models import Alert, Quote

NOTIFY_TIMEOUT = 5  # seconds
HUNG_FOR = 60.0  # how long a notifier that timed out isn't tried again
_hung_until = 0.0


def evaluate(alerts: list[Alert], quotes: dict[str, Quote], now: str | None = None) -> tuple[list[Alert], list[Alert]]:
    """Return (fired, changed). An alert fires once when its condition
    becomes true and re-arms after the condition is false again. Stale
    (offline-cache) quotes never fire alerts."""
    now = now or datetime.now().isoformat(timespec="seconds")
    fired, changed = [], []
    for alert in alerts:
        if not alert.active:
            continue
        q = quotes.get(alert.symbol)
        if q is None or q.stale:
            continue
        met = alert.is_met(q)
        if met and not alert.triggered_at:
            alert.triggered_at = now
            fired.append(alert)
            changed.append(alert)
        elif not met and alert.triggered_at:
            alert.triggered_at = ""
            changed.append(alert)
    return fired, changed


def _applescript_string(s: str) -> str:
    return '"' + s.replace("\\", "\\\\").replace('"', '\\"') + '"'


def notify(title: str, message: str, subtitle: str = "") -> bool:
    """Best-effort macOS/Linux notification; Windows currently has no notification backend.

    A refresh waits for this, once per alert fired, so after a timeout the others are skipped."""
    import shutil
    import subprocess

    global _hung_until
    if sys.platform == "win32" or monotonic() < _hung_until:
        return False
    try:
        if sys.platform == "darwin":
            script = f"display notification {_applescript_string(message)} with title {_applescript_string(title)}"
            if subtitle:
                script += f" subtitle {_applescript_string(subtitle)}"
            script += ' sound name "Glass"'
            subprocess.run(["osascript", "-e", script], check=False, capture_output=True, timeout=NOTIFY_TIMEOUT)
            return True
        if shutil.which("notify-send"):
            # "--": an alert's note can start with a dash ("-5%: buy more").
            text = f"{subtitle}\n{message}".strip()
            subprocess.run(["notify-send", "--", title, text], check=False, timeout=NOTIFY_TIMEOUT)
            return True
    except subprocess.TimeoutExpired:
        _hung_until = monotonic() + HUNG_FOR
    except (OSError, subprocess.SubprocessError):
        pass
    return False
