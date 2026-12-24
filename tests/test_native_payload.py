"""The Mac app and the engine agree on the coded messages and on the fields of the snapshot, and the
app's views show only what they're redrawn for.

`scripts/check_native_bridge.py` checks the rest in Swift, on a Mac. All data here is fictional."""

import json
import re
from pathlib import Path

from marketpulse import desktop_portfolio, desktop_reports
from marketpulse.desktop import demo_snapshot

ROOT = Path(__file__).resolve().parents[1]
APP = ROOT / "macos/MarketPulseBar/Sources/MarketPulseBar"
MODELS = APP / "ReportModels.swift"
FIXTURE = ROOT / "tests/fixtures/desktop_payload.json"

ATTENTION = {
    "room_exceeded",
    "alert_triggered",
    "cash_overdrawn",
    "matured",
    "maturing_soon",
    "valuation_old",
    "off_target",
}
PERFORMANCE_NOTES = {
    "time_weighted_needs_snapshots",
    "time_weighted_needs_days",
    "time_weighted_total_loss",
    "statement_rounding",
    "money_weighted_needs_days",
    "flows_without_rate",
    "holdings_excluded",
    "untracked_deposits",
    "snapshots_paused",
    "time_weighted_starts_later",
}
LATER_START_REASONS = {"flows_differ", "currency_changed", "large_flow", "split"}


def worded(swift_type: str) -> set[str]:
    """The texts a Swift type tells apart: the codes it has its own words for, among others."""
    body = MODELS.read_text(encoding="utf-8").split(f"struct {swift_type}: ", 1)[1].split("\n}\n", 1)[0]
    return set(re.findall(r'case "(\w+)"', body))


def test_the_app_words_every_code():
    assert worded("AttentionItem") == ATTENTION | {"critical", "info"}  # and two severities
    assert worded("PerformanceNote") == PERFORMANCE_NOTES | LATER_START_REASONS


def test_the_app_knows_every_attention_code_the_engine_sends():
    source = Path(desktop_portfolio.__file__).read_text(encoding="utf-8")
    sent = set(re.findall(r'(?<!\.)\badd\(\s*"(\w+)"', source))
    assert sent == ATTENTION


def test_the_app_knows_every_note_and_refusal_the_engine_sends():
    source = Path(desktop_reports.__file__).read_text(encoding="utf-8")
    assert set(re.findall(r'notes\.add\(\s*"(\w+)"', source)) == PERFORMANCE_NOTES
    assert set(desktop_reports.STARTS_LATER) == LATER_START_REASONS


def missing(sent: object, known: object, path: str = "") -> list[str]:
    """The fields of `sent` that `known` doesn't have. Of a list, `known` needs one row with them all."""
    if isinstance(sent, dict) and isinstance(known, dict) and not path.endswith("args"):
        absent = [f"{path}.{key}" for key in sent if known.get(key) is None]
        return absent + [
            m for key in sent.keys() & known.keys() for m in missing(sent[key], known[key], f"{path}.{key}")
        ]
    if isinstance(sent, list) and isinstance(known, list) and known:
        return sorted({m for row in sent for m in missing(row, known[0], f"{path}[]")})
    return []


def test_the_full_payload_has_every_field():
    """The bridge check changes each field of this payload in turn, and expects the app to notice: a field
    that's missing or null there goes unchecked."""
    assert missing(demo_snapshot(), json.loads(FIXTURE.read_text(encoding="utf-8"))) == []


def test_views_that_dont_observe_the_model_show_nothing_of_it():
    """SwiftUI skips a view whose inputs are all the same, and the model always is: what such a view reads
    from it stays on screen as it was, a report still loading for one. It has to be given the values."""
    published = set(re.findall(r"@Published [^\n]*?var (\w+)", (APP / "StatusModel.swift").read_text(encoding="utf-8")))
    assert {"desktop", "status", "taxReport", "performanceReport"} <= published
    checked, stale = set(), []
    for source in sorted(APP.glob("*.swift")):
        for name, body in re.findall(
            r"^(?:private )?struct (\w+)[^\n]*\{\n(.*?)^\}", source.read_text("utf-8"), re.M | re.S
        ):
            # The window reads them only to give them to a workspace, each time the workspace's key changes.
            if name == "PortfolioWindow" or "\n  let model: StatusModel\n" not in f"\n{body}":
                continue
            checked.add(name)
            stale += [f"{name}: model.{read}" for read in re.findall(r"\bmodel\.(\w+)", body) if read in published]
    assert {"ActivityWorkspace", "AutomationWorkspace", "TaxWorkspace", "WatchlistWorkspace"} <= checked
    assert stale == []
