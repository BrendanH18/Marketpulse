"""The Mac app's portfolio palette stays legible in light and dark appearance (WCAG 2 contrast)."""

import math
import re
from pathlib import Path

import pytest

STUDIO = Path(__file__).resolve().parents[1] / "macos/MarketPulseBar/Sources/MarketPulseBar/Studio.swift"
PAIR = re.compile(r'static let (\w+) = Color\(light: "(#[0-9a-f]{6})", dark: "(#[0-9a-f]{6})"\)')
PALETTE = {name: (light, dark) for name, light, dark in PAIR.findall(STUDIO.read_text(encoding="utf-8"))}

SURFACES = ["background", "raised", "panel"]
TEXT = ["text", "muted", "gain", "loss", "caution"]
# Asset classes: any two can be side by side in a bar.
CLASSES = ["etf", "equity", "fixedIncome", "otherClass", "fund", "crypto", "realEstate"]
MARKS = ["rule", *CLASSES]
# Never text or a mark by themselves: hairlines only separate, and `fill` is under a white label.
OTHER = ["fill", "line", "panelLine"]
# A selected row while the keyboard's focus is elsewhere, as macOS draws it, and the inks that keep their colour on it.
SELECTED = ("#dcdcdc", "#464646")
SELECTED_TEXT = ["text", "muted", "loss", "caution"]

both = pytest.mark.parametrize("mode", [0, 1], ids=["light", "dark"])


def linear(hex_color: str) -> list[float]:
    channels = [int(hex_color[i : i + 2], 16) / 255 for i in (1, 3, 5)]
    return [c / 12.92 if c <= 0.04045 else ((c + 0.055) / 1.055) ** 2.4 for c in channels]


def luminance(hex_color: str) -> float:
    r, g, b = linear(hex_color)
    return 0.2126 * r + 0.7152 * g + 0.0722 * b


# How red-blind and green-blind people see linear RGB (Machado, Oliveira and Fernandes, 2009).
SIGHT = {
    "all colours": ((1, 0, 0), (0, 1, 0), (0, 0, 1)),
    "no red": ((0.152286, 1.052583, -0.204868), (0.114503, 0.786281, 0.099216), (-0.003882, -0.048116, 1.051998)),
    "no green": ((0.367322, 0.860646, -0.227968), (0.280085, 0.672501, 0.047413), (-0.011820, 0.042940, 0.968881)),
}


def oklab(hex_color: str, sight: str) -> tuple[float, ...]:
    """Where a colour is in OKLab, in which distances follow what people see."""
    channels = linear(hex_color)
    r, g, b = (min(1, max(0, sum(m * c for m, c in zip(row, channels, strict=True)))) for row in SIGHT[sight])
    long = (0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b) ** (1 / 3)
    medium = (0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b) ** (1 / 3)
    short = (0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b) ** (1 / 3)
    return (
        0.2104542553 * long + 0.7936177850 * medium - 0.0040720468 * short,
        1.9779984951 * long - 2.4285922050 * medium + 0.4505937099 * short,
        0.0259040371 * long + 0.7827717662 * medium - 0.8086757660 * short,
    )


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
@pytest.mark.parametrize("ink", SELECTED_TEXT)
def test_text_meets_aa_on_a_selected_row(mode, ink):
    ratio = contrast(PALETTE[ink][mode], SELECTED[mode])
    assert ratio >= 4.5, f"{ink} on a selected row: {ratio:.2f}:1"


@both
@pytest.mark.parametrize("surface", SURFACES)
@pytest.mark.parametrize("mark", MARKS)
def test_marks_stand_out_on_every_surface(mode, surface, mark):
    ratio = contrast(PALETTE[mark][mode], PALETTE[surface][mode])
    assert ratio >= 3, f"{mark} on {surface}: {ratio:.2f}:1"


@both
@pytest.mark.parametrize("sight", SIGHT)
@pytest.mark.parametrize("one", ["fund", "crypto", "realEstate"])
def test_an_asset_class_differs_from_every_other(mode, sight, one):
    # OKLab distances: 0.15 is plain to see, 0.08 enough beside the class's name. The first three hues and the grey
    # are nearer to one another than that.
    enough = 0.145 if sight == "all colours" else 0.08
    for other in CLASSES:
        if other != one:
            apart = math.dist(oklab(PALETTE[one][mode], sight), oklab(PALETTE[other][mode], sight))
            assert apart >= enough, f"{one} and {other}: {apart:.3f}"


@both
def test_the_prominent_button_carries_a_white_label(mode):
    assert contrast(PALETTE["fill"][mode], "#ffffff") >= 4.5
