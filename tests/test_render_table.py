"""`render.table` draws rows itself, for speed. Its output has to be exactly what Rich would draw."""

import cProfile
import io
import pstats
import random

import pytest
from rich.console import Console
from rich.style import Style
from rich.table import Table
from rich.text import Text
from rich.theme import Theme

from marketpulse import render
from marketpulse.themes import resolve_palette, rich_styles

# Every way a cell can be awkward: wide, joined and combining characters, line breaks, tabs, spaces at
# either end, markup in a plain string, more than one style, and nothing at all.
WORDS = [
    "",
    " ",
    "—",
    "2026-01-02",
    "+$1,234.56",
    "••••",
    "Compte d’épargne libre d’impôt",
    "東京証券取引所 指数連動型",
    "👩‍👩‍👧 family 🇨🇦",
    "e\u0301tude",
    "two\nlines",
    "tab\tbed",
    "sep\u2028arated",
    "no\u00a0break",
    "  padded  ",
    "right   ",
    "[bold]not markup[/bold]",
    "a-very-long-word-that-cannot-be-broken-anywhere-at-all",
    "several ordinary words that need to wrap when the terminal is narrow",
    "\ue000",
]
STYLES = ["", "muted", "up", "bold down", "bright", "not a style", Style(color="red"), "on blue"]


def draw(table: Table, width: int, **options) -> str:
    styles = rich_styles(resolve_palette("nord"))
    console = Console(file=io.StringIO(), width=width, theme=Theme(styles), highlight=False, **options)
    console.print(table)
    assert isinstance(console.file, io.StringIO)
    return console.file.getvalue()


def as_rich_draws(table: Table) -> Table:
    plain = Table(title=table.title, caption=table.caption, expand=table.expand, pad_edge=False, box=table.box)
    for name in ("header_style", "border_style", "title_style", "title_justify"):
        setattr(plain, name, getattr(table, name))
    plain.columns, plain.rows = table.columns, table.rows
    return plain


def check(table: Table, widths: tuple[int, ...] = (200, 110, 80, 30, 7, 1)) -> None:
    for width in widths:
        for options in (
            {"force_terminal": True, "color_system": "truecolor"},
            {"force_terminal": True, "color_system": "truecolor", "no_color": True},
            {"force_terminal": False, "color_system": None},
            {"force_terminal": False, "color_system": None, "safe_box": False, "legacy_windows": True},
        ):
            assert draw(table, width, **options) == draw(as_rich_draws(table), width, **options), (width, options)


def random_cell(rng: random.Random):
    text = " ".join(rng.choices(WORDS, k=rng.choice((1, 1, 1, 2))))
    kind = rng.random()
    if kind < 0.1:
        return text.replace("[", "(")  # a plain string, which Rich reads as markup
    if kind < 0.2:
        return Text.assemble((text, "up"), " ", ("more", "muted"))
    if kind < 0.25:
        return Text(text, style="info", justify=rng.choice(("left", "center", "right")))
    return Text(text, style=rng.choice(STYLES))


@pytest.mark.parametrize("seed", range(20))
def test_rows_look_exactly_as_rich_draws_them(seed):
    rng = random.Random(seed)
    headers = rng.sample(
        ["Name", "Note", "Date", ("Qty", "right"), ("Gain", "right"), "Symbol", ("Mid", "center"), ""],
        k=rng.randint(1, 7),
    )
    table = render.table(*headers, title=rng.choice((None, "Title 東京")), expand=rng.random() < 0.3)
    for _ in range(rng.randint(0, 6)):
        table.add_row(*(random_cell(rng) for _ in headers[: rng.randint(0, len(headers))]))
    if rng.random() < 0.3:
        table.caption = "a caption"
        table.columns[-1].min_width = 12
    check(table)


def test_row_styles_and_sections_are_still_drawn():
    table = render.table("Date", "Note")
    table.add_row(Text("2026-01-02"), Text("first"), style="bold")
    table.add_section()
    table.add_row(Text("2026-01-03"), Text("second"))
    check(table)


@pytest.mark.parametrize("width", [200, 80, 30])
def test_a_long_table_costs_few_calls_per_cell(width):
    """Also when it has to shrink, which can leave a column such as an empty note no room at all."""
    table = render.table("Date", "Account", ("Gain", "right"), "Symbol", "Note", title="Long")
    for i in range(500):
        table.add_row(
            Text(f"2026-01-02 {i}", style="muted"),
            Text("Fictional savings account"),
            Text(f"{i:,}.00", style="up"),
            Text("FICTIONAL.TO"),
            Text(""),
        )
    check(table, widths=(width,))
    profile = cProfile.Profile()
    profile.runcall(draw, table, width)
    # Rich itself makes over 400 calls for each of these cells.
    assert pstats.Stats(profile).total_calls / 2500 < 150  # type: ignore[attr-defined]
