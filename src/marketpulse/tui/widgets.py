"""Custom widgets: Waybar-style top bar, big-digit tiles, sized canvases and the chart."""

from __future__ import annotations

from collections.abc import Callable, Iterable, Sequence
from datetime import datetime
from typing import TYPE_CHECKING

from rich.cells import cell_len
from rich.console import Group, RenderableType
from rich.text import Text
from textual.binding import Binding
from textual.containers import Vertical
from textual.widget import Widget
from textual.widgets import DataTable
from textual.widgets.data_table import RowKey

from .. import fmt, render
from ..models import Bar, Quote

if TYPE_CHECKING:
    from ..themes import Palette

WORKSPACES: list[tuple[str, str]] = [
    ("dashboard", "dash"),
    ("holdings", "holdings"),
    ("watchlist", "watch"),
    ("chart", "chart"),
    ("activity", "activity"),
    ("income", "income"),
    ("tax", "accounts"),
    ("alerts", "alerts"),
]

# 3x3 box-drawing glyphs for the big net-worth readout
_BIG = {
    "0": ("┏━┓", "┃ ┃", "┗━┛"),
    "1": (" ┓ ", " ┃ ", " ┻ "),
    "2": ("┏━┓", "┏━┛", "┗━╸"),
    "3": ("┏━┓", " ━┫", "┗━┛"),
    "4": ("╻ ╻", "┗━┫", "  ╹"),
    "5": ("┏━╸", "┗━┓", "┗━┛"),
    "6": ("┏━╸", "┣━┓", "┗━┛"),
    "7": ("┏━┓", "  ┃", "  ╹"),
    "8": ("┏━┓", "┣━┫", "┗━┛"),
    "9": ("┏━┓", "┗━┫", "┗━┛"),
    "$": ("┏╋┓", "┗╋┓", "┗╋┛"),
    "-": ("   ", "╺━╸", "   "),
    "+": ("   ", "╺╋╸", "   "),
    ",": (" ", " ", "╻"),
    ".": (" ", " ", "•"),
    "•": ("   ", " • ", "   "),
    " ": (" ", " ", " "),
}


def big_width(s: str) -> int:
    return sum(len(_BIG[c][0]) + 1 if c in _BIG else len(c) for c in s)


def big_text(s: str, style: str) -> Text:
    """Render digits/$ , . in a 3-row box-drawing font; unknown chars go on the middle row."""
    rows = [Text(), Text(), Text()]
    for ch in s:
        glyph = _BIG.get(ch)
        if glyph is None:
            rows[0].append(" " * len(ch))
            rows[1].append(ch, style=style)
            rows[2].append(" " * len(ch))
            continue
        for i in range(3):
            rows[i].append(glyph[i] + " ", style=style)
    return Text("\n").join(rows)


class Canvas(Widget):
    """Renders whatever its builder returns for the widget's current size,
    so charts reflow on resize without explicit plumbing."""

    DEFAULT_CSS = "Canvas { height: 1fr; }"

    def __init__(self, builder: Callable[[int, int], RenderableType] | None = None, **kwargs):
        super().__init__(**kwargs)
        self.builder = builder

    def set_builder(self, builder: Callable[[int, int], RenderableType] | None) -> None:
        self.builder = builder
        self.refresh()

    def render(self) -> RenderableType:
        if self.builder is None or self.size.width <= 0:
            return ""
        return self.builder(self.size.width, self.size.height)


class Tile(Canvas):
    DEFAULT_CSS = """
    Tile { width: 1fr; height: 100%; border: solid $mp-border; padding: 0 1; }
    """


def pane(*children: Widget, title: str, id: str | None = None, classes: str = "") -> Vertical:
    container = Vertical(*children, id=id, classes=f"pane {classes}".strip())
    container.border_title = title
    return container


def _same_cell(a: Text, b: Text) -> bool:
    return a is b or (a.plain == b.plain and a.style == b.style and a.justify == b.justify and a.spans == b.spans)


class LiveTable(DataTable[Text]):
    """A table redrawn by refreshes while someone is using it. `show_rows` changes only the cells that differ
    and keeps the selected row where it is on screen."""

    MOST_CELLS_IN_PLACE = 500  # past this, filling the table again costs less than updating cells one by one

    def __init__(self, **kwargs) -> None:
        super().__init__(**kwargs)
        self._shown: Sequence[tuple[str, Sequence[Text]]] = []
        self._filled: dict[str, Sequence[Text]] = {}  # `_shown` by row key
        self._measured: dict[str, Sequence[Text]] = {}

    @property
    def selected_key(self) -> str | None:
        return self._shown[self.cursor_row][0] if 0 <= self.cursor_row < len(self._shown) else None

    def show_rows(self, rows: Sequence[tuple[str, Sequence[Text]]], *, keep_place: bool = False) -> None:
        """Show `rows`, as (key, cells). When the selected row is gone the cursor goes to the top, or with
        `keep_place` to the row that took its place."""
        if self._update_in_place(rows):
            return
        selected, row, scroll = self.selected_key, self.cursor_row, self.scroll_offset
        self._shown, self._filled = rows, dict(rows)
        self.clear()
        for key, cells in rows:
            self.add_row(*cells, key=key)
        target = next((i for i, (key, _) in enumerate(rows) if key == selected), None)
        if target is None and keep_place and selected is not None and rows:
            target = min(row, len(rows) - 1)
        if target is None:
            return
        self.move_cursor(row=target, animate=False)
        # A row in view stays on the same line of the screen; scrolled out of view, the view stays put.
        in_view = scroll.y <= row < scroll.y + self.scrollable_content_region.height
        top = scroll.y + (target - row if in_view else 0)
        # After the rows have been laid out, and after the scrolling `move_cursor` asks for.
        self.call_after_refresh(self.scroll_to, scroll.x, top, animate=False, force=True, immediate=True)

    def _update_in_place(self, rows: Sequence[tuple[str, Sequence[Text]]]) -> bool:
        if len(rows) != len(self._shown) or any(new[0] != old[0] for new, old in zip(rows, self._shown, strict=True)):
            return False
        columns = self.ordered_columns
        changed: list[tuple[str, int, Text]] = []
        for (key, cells), (_, old_cells) in zip(rows, self._shown, strict=True):
            if cells is old_cells:
                continue
            for index, (cell, old) in enumerate(zip(cells, old_cells, strict=True)):
                if _same_cell(cell, old):
                    continue
                if cell.cell_len > columns[index].content_width or len(changed) == self.MOST_CELLS_IN_PLACE:
                    return False
                changed.append((key, index, cell))
        self._shown, self._filled = rows, dict(rows)
        for key, index, cell in changed:
            self.update_cell(key, columns[index].key, cell)
        return True

    def _update_dimensions(self, new_rows: Iterable[RowKey]) -> None:
        """Widen the columns to fit rows just added. Textual measures every cell as if it could be anything Rich
        renders, which is most of the work of showing thousands of rows. These are all `Text`, as wide as their
        longest line, and since clearing a table keeps its column widths, each row needs measuring only once."""
        columns = self.ordered_columns
        for row_key in new_rows:
            key = row_key.value or ""
            cells = self._filled.get(key)
            if cells is None or self._measured.get(key) is cells:
                continue
            self._measured[key] = cells
            for column, cell in zip(columns, cells, strict=True):
                width = max(map(cell_len, cell.plain.splitlines()), default=0)
                column.content_width = max(column.content_width, width)
        super()._update_dimensions([])  # the scrollable size


class TopBar(Widget):
    """Waybar-inspired status line: workspaces left, clock center, portfolio right."""

    DEFAULT_CSS = "TopBar { dock: top; height: 1; }"

    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.active = "dashboard"
        self.status = Text()
        self.loading = False

    def render(self) -> RenderableType:
        p: Palette = self.app.palette  # type: ignore[attr-defined]
        width = self.size.width
        left = Text()
        left.append(" ◆ marketpulse ", style=f"bold {p.background} on {p.accent}")
        left.append(" ")
        for i, (key, label) in enumerate(WORKSPACES, 1):
            if key == self.active:
                left.append(f" {i} {label} ", style=f"bold {p.accent} on {p.panel}")
            else:
                left.append(f" {i} ", style=p.muted)
        center = Text(datetime.now().strftime("%a %d %b  %H:%M:%S"), style=p.foreground)
        right = self.status.copy()
        if self.loading:
            right.append("  ⟳", style=p.accent)
        right.append(" ")
        gap_total = width - left.cell_len - center.cell_len - right.cell_len
        if gap_total < 2:
            center = Text("")
            gap_total = width - left.cell_len - right.cell_len
        left_gap = max(gap_total // 2, 1)
        right_gap = max(gap_total - left_gap, 1)
        line = Text()
        line.append_text(left)
        line.append(" " * left_gap)
        line.append_text(center)
        line.append(" " * right_gap)
        line.append_text(right)
        line.truncate(width)
        return line


class ChartView(Widget, can_focus=True):
    """Interactive braille chart: ←/→ move a crosshair, shift for bigger steps."""

    DEFAULT_CSS = "ChartView { height: 1fr; }"
    BINDINGS = [
        Binding("left,h", "move(-1)", "◀", show=False),
        Binding("right,l", "move(1)", "▶", show=False),
        Binding("shift+left,H", "move(-10)", show=False),
        Binding("shift+right,L", "move(10)", show=False),
        Binding("home", "jump(0)", show=False),
        Binding("end", "jump(-1)", show=False),
        Binding("escape", "clear_marker", show=False),
    ]

    def __init__(self, **kwargs):
        super().__init__(**kwargs)
        self.symbol = ""
        self.period = "3mo"
        self.bars: list[Bar] = []
        self.compare: dict[str, list[Bar]] = {}
        self.quote: Quote | None = None
        self.marker: int | None = None
        self.message = "Type a symbol above, or press / to search."

    def set_data(
        self, symbol: str, period: str, bars: list[Bar], quote: Quote | None, compare: dict[str, list[Bar]]
    ) -> None:
        self.symbol, self.period, self.bars, self.quote, self.compare = symbol, period, bars, quote, compare
        if self.marker is not None and self.marker >= len(bars):
            self.marker = None
        self.refresh()

    def set_message(self, message: str) -> None:
        self.message = message
        self.bars = []
        self.refresh()

    def render(self) -> RenderableType:
        if not self.bars:
            return Text(self.message, style="muted")
        width, height = self.size.width, self.size.height
        n = len(self.bars)
        position = None if self.marker is None or n < 2 else self.marker / (n - 1)
        chart_height = max(height - (4 if position is not None else 3), 4)
        chart = render.price_chart(
            self.symbol,
            self.bars,
            self.period,
            self.app.palette,  # type: ignore[attr-defined]
            width=width,
            height=chart_height,
            quote=self.quote,
            compare=self.compare or None,
            marker=position,
        )
        if position is None:
            return chart
        return Group(render.crosshair_text(self.bars, position, self.period), chart)

    def action_move(self, delta: int) -> None:
        if not self.bars:
            return
        n = len(self.bars)
        if self.marker is None:
            self.marker = n - 1 if delta < 0 else 0
        else:
            self.marker = max(0, min(n - 1, self.marker + delta))
        self.refresh()

    def action_jump(self, index: int) -> None:
        if self.bars:
            self.marker = index % len(self.bars)
            self.refresh()

    def action_clear_marker(self) -> None:
        self.marker = None
        self.refresh()


def tile_content(label: str, value: Text, sub: Text | None, width: int) -> RenderableType:
    head = Text(label.upper(), style="muted")
    parts: list[RenderableType] = [head, value]
    if sub is not None:
        parts.append(sub)
    del width
    return Group(*parts)


def money_tile(label: str, amount: float, currency: str, sub: Text | None, *, privacy: bool, style: str = "bright"):
    """Tile builder that uses the big font when there's room."""

    def build(width: int, height: int) -> RenderableType:
        inner = width - 2
        full = fmt.money(amount, currency, privacy=privacy, decimals=0)
        compact = fmt.compact(amount, currency, privacy=privacy)
        head = Text(label.upper(), style="muted")
        if height >= 5:
            for candidate in (full, compact):
                if big_width(candidate) <= inner:
                    return Group(head, big_text(candidate, style), *([sub] if sub is not None else []))
        return Group(
            head, Text(full if len(full) <= inner else compact, style=f"bold {style}"), *([sub] if sub else [])
        )

    return build
