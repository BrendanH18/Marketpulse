"""The Mac app's portfolio palette stays legible in light and dark appearance (WCAG 2 contrast)."""

import re
from pathlib import Path

import pytest

STUDIO = Path(__file__).resolve().parents[1] / "macos/MarketPulseBar/Sources/MarketPulseBar/Studio.swift"
PAIR = re.compile(r'static let (\w+) = Color\(light: "(#[0-9a-f]{6})", dark: "(#[0-9a-f]{6})"\)')
PALETTE = {name: (light, dark) for name, light, dark in PAIR.findall(STUDIO.read_text(encoding="utf-8"))}

SURFACES = ["background", "raised", "panel"]
TEXT = ["text", "muted", "gain", "loss", "caution"]
MARKS = ["rule", "etf", "equity", "fixedIncome", "otherClass"]
# Never text or a mark by themselves: hairlines only separate, and `fill` is under a white label.
OTHER = ["fill", "line", "panelLine"]

both = pytest.mark.parametrize("mode", [0, 1], ids=["light", "dark"])


def luminance(hex_color: str) -> float:
    channels = [int(hex_color[i : i + 2], 16) / 255 for i in (1, 3, 5)]
    r, g, b = (c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in channels)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


def contrast(a: str, b: str) -> float:
    hi, lo = sorted((luminance(a), luminance(b)), reverse=True)
    return (hi + 0.05) / (lo + 0.05)


def test_every_colour_is_checked():
    assert sorted(PALETTE) == sorted(SURFACES + TEXT + MARKS + OTHER)


@both
@pytest.mark.parametrize("surface", SURFACES)
@pytest.mark.parametrize("ink", TEXT)
def test_text_meets_aa_on_every_surface(mode, surface, ink):
    ratio = contrast(PALETTE[ink][mode], PALETTE[surface][mode])
    assert ratio >= 4.5, f"{ink} on {surface}: {ratio:.2f}:1"


@both
@pytest.mark.parametrize("surface", SURFACES)
@pytest.mark.parametrize("mark", MARKS)
def test_marks_stand_out_on_every_surface(mode, surface, mark):
    ratio = contrast(PALETTE[mark][mode], PALETTE[surface][mode])
    assert ratio >= 3, f"{mark} on {surface}: {ratio:.2f}:1"


@both
def test_the_prominent_button_carries_a_white_label(mode):
    assert contrast(PALETTE["fill"][mode], "#ffffff") >= 4.5
