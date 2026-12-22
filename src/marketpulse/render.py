"""Rich renderables shared by the CLI and the TUI.

Styles are semantic names (up, down, muted, accent…) registered from the
active Omarchy palette, so everything re-themes automatically.
"""

from __future__ import annotations

import calendar
import time
from collections.abc import Iterable, Iterator, Mapping, Sequence
from copy import copy
from typing import TYPE_CHECKING, cast

from rich import box
from rich.cells import cell_len, set_cell_size
from rich.console import Console, ConsoleOptions, Group, JustifyMethod, RenderableType
from rich.measure import Measurement
from rich.segment import Segment
from rich.style import Style
from rich.table import Table
from rich.text import Text

from . import charts, fmt
from .models import AssetKind, TxnType
from .themes import OMARCHY_PALETTES, palette_from_colors, pretty_name

if TYPE_CHECKING:  # the few functions used from these load when drawing needs them
    from .analytics import IncomeForecast, Performance, RebalanceRow, TaxYear
    from .ledger import RoomStatus
    from .market import SearchResult
    from .models import Account, Bar, Quote, Transaction
    from .tax import Disposition, ForeignPropertyYear, TaxReport
    from .taxplan import TaxPlan
    from .themes import Palette
    from .valuation import Breakdown, PortfolioView, PositionView

TXN_STYLES = {
    TxnType.BUY: "accent",
    TxnType.SELL: "warn",
    TxnType.DIVIDEND: "up",
    TxnType.DRIP: "up",
    TxnType.INTEREST: "up",
    TxnType.DEPOSIT: "info",
    TxnType.WITHDRAWAL: "down",
    TxnType.FEE: "down",
    TxnType.SPLIT: "muted",
    TxnType.ROC: "muted",
    TxnType.TRANSFER: "info",
    TxnType.VALUATION: "muted",
}
DASH = "—"


def stale_note(view: PortfolioView, now: float | None = None) -> str:
    """Why a view is marked stale, e.g. "offline — 2 cached prices, oldest 3 h old"."""
    stale = view.stale_quotes
    since = view.stale_since
    if not stale:
        return "offline — showing a cached exchange rate"
    count = f"{len(stale)} cached price{'s' if len(stale) != 1 else ''}"
    if since is None:
        return f"offline — {count}"
    return f"offline — {count}, oldest {fmt.age((time.time() if now is None else now) - since)} old"


def mix(fg: str, bg: str, amount: float) -> str:
    """Blend two hex colors; amount=1 is all fg."""
    a = [int(fg.lstrip("#")[i : i + 2], 16) for i in (0, 2, 4)]
    b = [int(bg.lstrip("#")[i : i + 2], 16) for i in (0, 2, 4)]
    return "#" + "".join(f"{round(x * amount + y * (1 - amount)):02x}" for x, y in zip(a, b, strict=True))


# A column is either a bare header (left-aligned) or (header, justify).
Column = str | tuple[str, JustifyMethod]


class _Column:
    """Stands in for a column's cells in the one row of `_Table` that Rich lays out."""

    def __init__(self, cells: list[RenderableType], mark: str) -> None:
        self.cells = cells
        self.mark = mark  # a private-use character, so it's found again in the row Rich returns
        self.options: ConsoleOptions | None = None

    def __rich_measure__(self, console: Console, options: ConsoleOptions) -> Measurement:
        # Rich sizes a column by its widest cell and doesn't use the minimum.
        width = 0
        for cell in self.cells:
            if isinstance(cell, Text) and cell.plain.isprintable():
                width = max(width, _cells(cell.plain))
            else:
                width = max(width, Measurement.get(console, options, cell).maximum)
        return Measurement(width, width)

    def __rich_console__(self, console: Console, options: ConsoleOptions) -> Iterator[Segment]:
        self.options = options  # what Rich would render each cell of this column with
        yield Segment(self.mark * options.max_width)


class _Table(Table):
    """A Rich table whose rows cost little to draw, with the same output.

    Rich measures every cell, twice if the table has to shrink, then wraps, aligns and pads each
    one as a document of its own: hundreds of calls for one number, and a second for 1,000 rows.
    So Rich lays out everything but the rows, around a single row of `_Column`s that tells us
    the widths and what goes between cells, and each row is that line with its own cells in it.
    """

    def __rich_console__(self, console: Console, options: ConsoleOptions) -> Iterator[Segment]:
        frame = None
        # Rich draws what `table()` and `add_row(cells)` never ask for.
        if self.rows and not any(row.style or row.end_section for row in self.rows):
            frame = self._frame(console, options)
        if frame is None:
            yield from super().__rich_console__(console, options)  # type: ignore[misc]
            return
        before, line, columns, after = frame
        yield from before
        styles: dict[str | Style, Style] = {}
        for cells in zip(*(column.cells for column in columns), strict=True):
            lines = [_cell_lines(*cell, console, styles) for cell in zip(cells, columns, strict=True)]
            for number in range(max(map(len, lines))):
                for piece in line:
                    if isinstance(piece, Segment):
                        yield piece
                    elif number < len(lines[piece]):
                        yield from lines[piece][number]
                    else:  # another cell of this row wrapped onto more lines
                        yield Segment(" " * _width(columns[piece]))
        yield from after

    def _frame(
        self, console: Console, options: ConsoleOptions
    ) -> tuple[list[Segment], list[Segment | int], list[_Column], list[Segment]] | None:
        """What Rich draws above the rows, one row (numbers mark its cells), the columns, and what's below."""
        columns = [_Column(list(column.cells), chr(0xE000 + i)) for i, column in enumerate(self.columns)]
        table = copy(self)
        table.columns = [column.copy() for column in self.columns]
        table.rows = []
        table.add_row(*columns)
        drawn = cast(list[Segment], list(Table.__rich_console__(table, console, options)))
        marks = {column.mark * _width(column): i for i, column in enumerate(columns) if column.options}
        line = [marks.get(segment.text, segment) for segment in drawn]
        cells = [at for at, piece in enumerate(line) if isinstance(piece, int)]
        # A column squeezed to nothing isn't drawn at all: the blank Rich left there is every row's.
        if not cells or [line[at] for at in cells] != [i for i, column in enumerate(columns) if column.options]:
            return None
        ends = [at + 1 for at, segment in enumerate(drawn) if segment.text.endswith("\n")]
        start = max((end for end in ends if end <= cells[0]), default=0)
        stop = min(end for end in ends if end > cells[-1])
        return drawn[:start], line[start:stop], columns, drawn[stop:]


def _width(column: _Column) -> int:
    return column.options.max_width if column.options else 0


def _cells(text: str) -> int:
    """How many terminal cells printable text takes."""
    return len(text) if text.isascii() else cell_len(text)


def _cell_lines(
    cell: RenderableType, column: _Column, console: Console, styles: dict[str | Style, Style]
) -> list[list[Segment]]:
    """A cell as Rich draws it in this column: lines of segments, each as wide as the column."""
    options = column.options
    if options is None:
        return []
    width = options.max_width
    if (
        not isinstance(cell, Text)
        or cell.spans
        or cell.justify
        or cell.overflow
        or cell.no_wrap is not None
        or not cell.plain.isprintable()
        or options.justify not in ("left", "right")
        or not (_cells(cell.plain) <= width or (options.no_wrap and options.overflow == "ellipsis"))
    ):
        return console.render_lines(cell, options)
    right = options.justify == "right"
    text = cell.plain.rstrip() if right else cell.plain
    if _cells(text) > width:
        text = set_cell_size(text, width - 1) + "…"
    padding = " " * (width - _cells(text))
    if cell.style and cell.style not in styles:
        styles[cell.style] = console.get_style(cell.style, default=Style.null())
    return [[Segment(padding + text if right else text + padding, styles.get(cell.style))]]


def table(*headers: Column, title: str | None = None, expand: bool = False) -> Table:
    t = _Table(
        box=box.SIMPLE_HEAD,
        header_style="muted",
        border_style="border",
        title=title,
        title_style="title",
        title_justify="left",
        expand=expand,
        pad_edge=False,
    )
    for h in headers:
        name: str
        justify: JustifyMethod
        name, justify = (h, "left") if isinstance(h, str) else h
        # Descriptive columns give up space (and wrap) first so numbers never truncate
        flexible = name in FLEX_COLUMNS
        t.add_column(name, justify=justify, no_wrap=not flexible, overflow="fold" if flexible else "ellipsis")
    return t


FLEX_COLUMNS = {"Name", "Note", "Institution", "Alert", "Source", "Errors", "Alerts fired"}
NARROW_WIDTH = 110


def truncate(s: str, n: int) -> str:
    return s if len(s) <= n else s[: max(n - 1, 0)] + "…"


def trend(text: str, value: float | None, *, bold: bool = False) -> Text:
    style = fmt.trend_style(value)
    return Text(text, style=f"bold {style}" if bold else style)


def dash() -> Text:
    return Text(DASH, style="muted")


def change_text(
    value: float | None, pct_value: float | None, currency: str = "", *, privacy: bool = False, decimals: int = 2
) -> Text:
    parts = [fmt.arrow(value)]
    if not privacy and value is not None:
        parts.append(fmt.money(value, currency, sign=True, decimals=decimals))
        parts.append(f"({fmt.pct(pct_value)})")
    else:
        parts.append(fmt.pct(pct_value))
    return trend(" ".join(parts), value)


# ── Quotes ────────────────────────────────────────────────────────────────────

QUOTE_HEADERS: list[str | tuple[str, str]] = [
    "Symbol",
    "Name",
    ("Price", "right"),
    ("Chg", "right"),
    ("%", "right"),
    "Today",
    "52w range",
    "Ccy",
]


def quote_cells(q: Quote, spark_width: int = 16) -> list[Text]:
    return [
        Text(q.symbol, style="bright"),
        Text(truncate(q.name, 28), style="muted"),
        Text(fmt.price(q.price) + (" ◌" if q.stale else "")),
        trend(f"{q.change:+,.2f}", q.change),
        trend(f"{fmt.arrow(q.change)} {fmt.pct(q.change_pct)}", q.change),
        charts.sparkline(q.intraday, spark_width, fmt.trend_style(q.change)),
        charts.range_bar(q.week52_low, q.week52_high, q.price, 14, "accent", "border"),
        Text(q.currency, style="muted"),
    ]


def missing_quote_cells(symbol: str, reason: str) -> list[Text]:
    return [Text(symbol, style="down"), Text(truncate(reason, 28), style="muted"), *(dash() for _ in range(6))]


def quotes_table(
    symbols: Sequence[str],
    quotes: dict[str, Quote],
    errors: dict[str, str],
    title: str | None = None,
    width: int | None = None,
) -> Table:
    # Narrow terminals drop Name and the 52-week bar
    drop = {1, 6} if width is not None and width < NARROW_WIDTH else set()

    def keep(cells: list) -> list:
        return [c for i, c in enumerate(cells) if i not in drop]

    t = table(*keep(QUOTE_HEADERS), title=title)
    for s in symbols:
        q = quotes.get(s.upper())
        cells = quote_cells(q) if q else missing_quote_cells(s.upper(), errors.get(s.upper(), "no data"))
        t.add_row(*keep(cells))
    return t


def quote_card(q: Quote) -> RenderableType:
    from .market import PRIMARY
    from .providers import provider_label

    head = Text()
    head.append(f"{q.symbol}  ", style="title")
    head.append(q.name, style="bright")
    head.append(f"   {q.exchange} · {q.asset_class.label} · {q.currency}", style="muted")
    price = Text()
    price.append(fmt.price(q.price), style="bright")
    price.append("  ")
    price.append_text(change_text(q.change, q.change_pct))
    if q.stale:
        price.append(f"   ◌ offline cache · {fmt.age(q.age())} old", style="warn")
    elif q.source != PRIMARY:
        price.append(f"   via {provider_label(q.source)}", style="muted")
    grid = Table.grid(padding=(0, 3))
    for _ in range(4):
        grid.add_column()
    grid.add_row(
        Text("Day range", style="muted"),
        Text(f"{fmt.price(q.day_low)} – {fmt.price(q.day_high)}"),
        Text("Volume", style="muted"),
        Text(f"{q.volume:,}" if q.volume else DASH),
    )
    grid.add_row(
        Text("52w range", style="muted"),
        Text(f"{fmt.price(q.week52_low)} – {fmt.price(q.week52_high)}"),
        Text("Prev close", style="muted"),
        Text(fmt.price(q.prev_close)),
    )
    state = {"REGULAR": "● open", "PRE": "◐ pre-market", "POST": "◑ after hours", "CLOSED": "○ closed"}.get(
        q.market_state, ""
    )
    return Group(
        head,
        price,
        grid,
        charts.range_bar(q.week52_low, q.week52_high, q.price, 40, "accent", "border"),
        Text(state, style="up" if q.market_state == "REGULAR" else "muted"),
    )


# ── Portfolio ─────────────────────────────────────────────────────────────────

POSITION_HEADERS: list[str | tuple[str, str]] = [
    "Account",
    "Symbol",
    "Name",
    ("Qty", "right"),
    ("Avg cost", "right"),
    ("Price", "right"),
    ("Day", "right"),
    ("Value", "right"),
    ("Gain", "right"),
    ("Gain %", "right"),
    "Weight",
]


def weight_cell(weight: float, width: int = 6) -> Text:
    t = charts.hbar(weight / 100, width, "accent", "border")
    t.append(f" {weight:5.1f}%", style="muted")
    return t


def position_cells(p: PositionView, base: str, *, privacy: bool = False, show_account: bool = True) -> list[Text]:
    ccy_suffix = f" {p.currency}" if p.currency != base else ""
    cells: list[Text] = []
    if show_account:
        cells.append(Text(truncate(p.account.name, 12), style="muted"))
    cells += [
        Text(p.symbol, style="bright"),
        Text(truncate(p.name, 20), style="muted"),
        Text(fmt.MASK if privacy else fmt.qty(p.quantity)),
        Text(fmt.price(p.avg_cost, privacy=privacy), style="muted"),
        Text(fmt.price(p.price, privacy=privacy and p.kind is not AssetKind.MARKET) + (" ◌" if p.stale else ""))
        if p.price is not None
        else dash(),
        trend(fmt.pct(p.day_change_pct), p.day_change_pct) if p.day_change_pct is not None else dash(),
        Text(fmt.money(p.market_value, privacy=privacy) + ccy_suffix) if p.market_value is not None else dash(),
        trend(fmt.money(p.gain, sign=True, privacy=privacy), p.gain) if p.gain is not None else dash(),
        trend(fmt.pct(p.gain_pct), p.gain) if p.gain_pct is not None else dash(),
        weight_cell(p.weight),
    ]
    return cells


def holdings_table(
    view: PortfolioView,
    *,
    privacy: bool = False,
    title: str | None = None,
    width: int | None = None,
    positions: Sequence[PositionView] | None = None,
) -> Table:
    """Every position (by account, largest first) and cash balance, or with `positions`
    exactly those rows in the given order and no cash rows."""
    # Narrow terminals drop Name, Avg cost and Weight rather than truncating numbers
    drop = {2, 4, 10} if width is not None and width < NARROW_WIDTH else set()
    if width is not None and width < 90:
        drop.add(8)  # keep Gain % over the absolute gain

    def keep(cells: list) -> list:
        return [c for i, c in enumerate(cells) if i not in drop]

    t = table(*keep(POSITION_HEADERS), title=title)
    if positions is not None:
        for p in positions:
            t.add_row(*keep(position_cells(p, view.base, privacy=privacy)))
        return t
    for p in sorted(view.positions, key=lambda p: (p.account.name, -(p.value_base or 0))):
        t.add_row(*keep(position_cells(p, view.base, privacy=privacy)))
    for c in view.cash:
        cash_value = fmt.money(c.amount, privacy=privacy) + (f" {c.currency}" if c.currency != view.base else "")
        weight = (c.amount_base or 0) / view.net_worth * 100 if view.net_worth else 0
        t.add_row(
            *keep(
                [
                    Text(truncate(c.account.name, 12), style="muted"),
                    Text("CASH", style="info"),
                    Text(f"{c.currency} balance", style="muted"),
                    *(dash() for _ in range(4)),
                    Text(cash_value),
                    dash(),
                    dash(),
                    weight_cell(weight),
                ]
            )
        )
    return t


def summary(view: PortfolioView, perf: Performance | None = None, *, privacy: bool = False) -> RenderableType:
    head = Text()
    head.append("NET WORTH  ", style="muted")
    head.append(f"{fmt.money(view.net_worth, view.base, privacy=privacy)} {view.base}", style="bright")
    head.append("    ")
    head.append_text(change_text(view.day_change, view.day_change_pct, privacy=privacy))
    head.append(" today", style="muted")
    if view.stale:
        head.append(f"   ◌ {stale_note(view)}", style="warn")

    tiles: list[tuple[str, Text]] = [
        ("Invested", Text(fmt.money(view.invested, view.base, privacy=privacy))),
        ("Unrealized", change_text(view.unrealized, view.unrealized_pct, privacy=privacy)),
        ("Realized", trend(fmt.money(view.realized_total, view.base, sign=True, privacy=privacy), view.realized_total)),
        (
            "Income YTD",
            Text(fmt.money(view.income_ytd, view.base, privacy=privacy), style="up" if view.income_ytd else "muted"),
        ),
    ]
    if view.cash:
        tiles.append(("Cash", Text(fmt.money(view.cash_total, view.base, privacy=privacy))))
    if perf is not None:
        if perf.xirr_pct is not None:
            tiles.append(("Money-weighted", trend(fmt.pct(perf.xirr_pct) + "/yr", perf.xirr_pct)))
        if perf.twr_pct is not None:
            tiles.append(("Time-weighted", trend(fmt.pct(perf.twr_pct), perf.twr_pct)))
    grid = Table.grid(padding=(0, 4))
    for _ in tiles:
        grid.add_column()
    grid.add_row(*(Text(label.upper(), style="muted") for label, _ in tiles))
    grid.add_row(*(value for _, value in tiles))
    parts: list[RenderableType] = [head, Text(""), grid]
    if view.excluded:
        parts.append(Text(f"excludes {', '.join(sorted(set(view.excluded)))} (no price or FX rate)", style="warn"))
    if view.archived_with_value:
        names = ", ".join(view.archived_with_value)
        parts.append(Text(f"excludes archived {names}, which still holds value; snapshots paused", style="warn"))
    return Group(*parts)


def allocation(
    breakdown: Sequence[Breakdown],
    palette: Palette,
    *,
    width: int = 60,
    privacy: bool = False,
    base: str = "",
    hidden: float = 0.0,
) -> RenderableType:
    """Allocation bar and legend; `hidden` is the value of groups left out, drawn as a dim segment."""
    if not breakdown:
        return Text("Nothing to allocate yet.", style="muted")
    colors = [palette.series[i % len(palette.series)] for i in range(len(breakdown))]
    segments = [(b.value, c) for b, c in zip(breakdown, colors, strict=True)]
    if hidden > 0:
        segments.append((hidden, "dim"))
    bar = charts.stacked_bar(segments, width)
    legend = Table.grid(padding=(0, 2))
    for _ in range(3):
        legend.add_column()
    for b, c in zip(breakdown, colors, strict=True):
        legend.add_row(
            Text(f"■ {b.label}", style=c),
            Text(f"{b.weight:5.1f}%", style="bright"),
            Text(fmt.money(b.value, base, privacy=privacy), style="muted"),
        )
    return Group(bar, legend)


def strip_text(items: Sequence) -> Text:
    t = Text()
    for i, item in enumerate(items):
        if i:
            t.append("  │  ", style="border")
        t.append(f"{item.label} ", style="muted")
        q = item.quote
        if q is None:
            t.append(DASH, style="muted")
            continue
        t.append(fmt.price(q.price), style="bright")
        t.append(f" {fmt.arrow(q.change)}{abs(q.change_pct):.2f}%", style=fmt.trend_style(q.change))
    return t


def market_state_text(state: str) -> Text:
    label, style = {
        "REGULAR": ("● market open", "up"),
        "PRE": ("◐ pre-market", "warn"),
        "POST": ("◑ after hours", "warn"),
        "CLOSED": ("○ market closed", "muted"),
    }.get(state, ("", "muted"))
    return Text(label, style=style)


# ── Activity ──────────────────────────────────────────────────────────────────

ACTIVITY_HEADERS: list[Column] = [
    ("ID", "right"),
    "Date",
    "Account",
    "Type",
    "Symbol",
    ("Qty", "right"),
    ("Price", "right"),
    ("Amount", "right"),
    ("Fees", "right"),
    "Ccy",
    "Note",
]


def activity_cells(t: Transaction, accounts: dict[int, Account], *, privacy: bool = False) -> list[Text]:
    acct = accounts.get(t.account_id)
    name = acct.name if acct else f"#{t.account_id}"
    if t.type is TxnType.TRANSFER and t.target_account_id in accounts:
        name = f"{name} → {accounts[t.target_account_id].name}"
    qty = fmt.qty(t.quantity) if t.quantity else (f"×{t.ratio:g}" if t.ratio else DASH)
    return [
        Text(str(t.id), style="muted"),
        Text(t.date, style="muted"),
        Text(truncate(name, 22)),
        Text(t.type.value, style=TXN_STYLES.get(t.type, "")),
        Text(t.symbol or DASH, style="bright" if t.symbol else "muted"),
        Text(fmt.MASK if privacy and t.quantity else qty),
        Text(fmt.price(t.price, privacy=privacy) if t.price else DASH, style="" if t.price else "muted"),
        Text(fmt.money(t.gross_value, privacy=privacy) if t.gross_value else DASH),
        Text(fmt.money(t.fees, privacy=privacy) if t.fees else DASH, style="muted"),
        Text(t.currency or DASH, style="muted"),
        Text(truncate(t.note, 30), style="muted"),
    ]


def activity_table(
    txns: Sequence[Transaction], accounts: dict[int, Account], *, privacy: bool = False, limit: int | None = None
) -> Table:
    t = table(*ACTIVITY_HEADERS)
    rows = sorted(txns, key=lambda x: (x.date, x.id or 0), reverse=True)
    for txn in rows[:limit] if limit else rows:
        t.add_row(*activity_cells(txn, accounts, privacy=privacy))
    return t


# ── Charts ────────────────────────────────────────────────────────────────────


def _x_labels(bars: Sequence[Bar], period: str) -> tuple[str, str]:
    if period in ("1d", "5d"):
        f = "%H:%M" if period == "1d" else "%b %d %H:%M"
        return bars[0].local().strftime(f), bars[-1].local().strftime(f)
    return bars[0].date, bars[-1].date


def price_chart(
    symbol: str,
    bars: Sequence[Bar],
    period: str,
    palette: Palette,
    *,
    width: int,
    height: int = 14,
    quote: Quote | None = None,
    compare: Mapping[str, Sequence[Bar]] | None = None,
    marker: float | None = None,
) -> RenderableType:
    from .analytics import max_drawdown, period_return

    closes = [b.close for b in bars]
    if not closes:
        return Text(f"No {period} history for {symbol}.", style="muted")
    if compare:
        series, styles = [], []
        legend = Text()
        for i, (sym, bs) in enumerate([(symbol, bars), *compare.items()]):
            cs = [b.close for b in bs]
            if not cs or not cs[0]:
                continue
            series.append([(c / cs[0] - 1) * 100 for c in cs])
            color = palette.series[i % len(palette.series)]
            styles.append(color)
            legend.append(f"━━ {sym} ", style=f"bold {color}")
            legend.append(f"{fmt.pct(series[-1][-1])}    ", style=fmt.trend_style(series[-1][-1]))
        chart = charts.braille_chart(
            series,
            width,
            height,
            styles,
            baseline=0.0,
            label_format="{:+.1f}%",
            x_labels=_x_labels(bars, period),
            marker=marker,
        )
        return Group(legend, Text(""), chart)

    ret = period_return(closes) or 0.0
    color = palette.up if ret >= 0 else palette.down
    baseline = quote.prev_close if quote is not None and period == "1d" else None
    chart = charts.braille_chart(
        [closes],
        width,
        height,
        [color],
        fill_style=mix(color, palette.background, 0.22),
        baseline=baseline,
        x_labels=_x_labels(bars, period),
        marker=marker,
    )
    stats = Text()
    stats.append(f"{period}  ", style="muted")
    stats.append(f"{fmt.arrow(ret)} {fmt.pct(ret)}", style=fmt.trend_style(ret))
    stats.append(f"   high {fmt.price(max(closes))}   low {fmt.price(min(closes))}", style="muted")
    stats.append(f"   max drawdown {fmt.pct(max_drawdown(closes))}", style="muted")
    return Group(chart, stats)


def crosshair_text(bars: Sequence[Bar], position: float, period: str) -> Text:
    if not bars:
        return Text("")
    i = round(position * (len(bars) - 1))
    b = bars[i]
    when = b.local().strftime("%Y-%m-%d %H:%M" if period in ("1d", "5d", "1mo") else "%Y-%m-%d")
    first = bars[0].close
    t = Text()
    t.append(f"◆ {when}  ", style="accent")
    t.append(
        f"O {fmt.price(b.open)}  H {fmt.price(b.high)}  L {fmt.price(b.low)}  C {fmt.price(b.close)}", style="bright"
    )
    if first:
        chg = (b.close / first - 1) * 100
        t.append(f"   {fmt.pct(chg)} from start", style=fmt.trend_style(chg))
    if b.volume:
        t.append(f"   vol {b.volume:,}", style="muted")
    return t


# ── Performance, income, tax, allocation ──────────────────────────────────────


def performance_group(
    perf: Performance, view: PortfolioView, palette: Palette, *, width: int, privacy: bool = False
) -> RenderableType:
    grid = Table.grid(padding=(0, 4))
    for _ in range(2):
        grid.add_column()
    rows = [
        ("Tracking since", Text(perf.since or DASH)),
        ("Net contributions", Text(fmt.money(perf.net_contributions, view.base, privacy=privacy))),
        ("Total gain", trend(fmt.money(perf.total_gain, view.base, sign=True, privacy=privacy), perf.total_gain)),
        (
            "Money-weighted (XIRR)",
            trend(fmt.pct(perf.xirr_pct) + " /yr" if perf.xirr_pct is not None else DASH, perf.xirr_pct),
        ),
        ("Time-weighted", trend(fmt.pct(perf.twr_pct), perf.twr_pct)),
        ("Time-weighted /yr", trend(fmt.pct(perf.twr_annual_pct), perf.twr_annual_pct)),
        ("Max drawdown", Text(fmt.pct(perf.max_drawdown_pct), style="down" if perf.max_drawdown_pct else "muted")),
        ("Volatility /yr", Text(fmt.pct(perf.volatility_pct, sign=False), style="muted")),
    ]
    for label, value in rows:
        grid.add_row(Text(label, style="muted"), value)
    parts: list[RenderableType] = [grid]
    if len(perf.index) >= 2:
        series = [(v - 1) * 100 for _, v in perf.index]
        color = palette.up if series[-1] >= 0 else palette.down
        parts += [
            Text(""),
            Text("TIME-WEIGHTED GROWTH", style="muted"),
            charts.braille_chart(
                [series],
                width,
                10,
                [color],
                fill_style=mix(color, palette.background, 0.2),
                baseline=0.0,
                label_format="{:+.1f}%",
                x_labels=(perf.index[0][0], perf.index[-1][0]),
            ),
        ]
    else:
        parts.append(
            Text("\nNo history yet — run `marketpulse backfill` to rebuild it from your ledger.", style="muted")
        )
    return Group(*parts)


def net_worth_chart(
    snapshots: Sequence, palette: Palette, *, width: int, height: int = 10, privacy: bool = False
) -> RenderableType:
    values = [s.net_worth for s in snapshots]
    if len(values) < 2:
        return Text("Net worth history builds daily — or run `marketpulse backfill` to rebuild it now.", style="muted")
    from .analytics import period_return

    ret = period_return(values) or 0.0
    color = palette.up if ret >= 0 else palette.down
    fmt_label = "{:,.0f}" if not privacy else "····"
    chart = charts.braille_chart(
        [values],
        width,
        height,
        [color],
        fill_style=mix(color, palette.background, 0.22),
        label_format=fmt_label,
        x_labels=(snapshots[0].date, snapshots[-1].date),
    )
    return chart


def income_group(
    months: Sequence[tuple[str, float]],
    by_symbol: Sequence[tuple[str, float]],
    forecast: Sequence[IncomeForecast] | None,
    view: PortfolioView,
    *,
    privacy: bool = False,
    source_period: str = "This year",
) -> RenderableType:
    values = [v for _, v in months]
    labels = [calendar.month_abbr[int(m[5:7])] for m, _ in months]
    total_12m = sum(values)
    head = Text()
    head.append("LAST 12 MONTHS  ", style="muted")
    head.append(fmt.money(total_12m, view.base, privacy=privacy), style="up bold")
    head.append("    YTD  ", style="muted")
    head.append(fmt.money(view.income_ytd, view.base, privacy=privacy), style="up")
    if forecast:
        fwd = sum(r.annual_base or 0 for r in forecast)
        head.append("    NEXT 12M EST.  ", style="muted")
        head.append(fmt.money(fwd, view.base, privacy=privacy), style="accent")
    parts: list[RenderableType] = [head, Text("")]
    if any(values):
        parts.append(charts.column_chart(values, labels, 8, "up", col_width=4))
    else:
        parts.append(Text("No dividends or interest recorded in the last 12 months.", style="muted"))
    if by_symbol:
        t = table("Source", (source_period, "right"), title="By source")
        for sym, amount in by_symbol[:12]:
            t.add_row(Text(sym, style="bright"), Text(fmt.money(amount, view.base, privacy=privacy), style="up"))
        parts += [Text(""), t]
    if forecast:
        t = table(
            "Symbol",
            ("Qty", "right"),
            ("TTM / share", "right"),
            ("Est. annual", "right"),
            ("Yield", "right"),
            ("Yield on cost", "right"),
            title="Forward income (trailing 12m distributions)",
        )
        for r in forecast:
            t.add_row(
                Text(r.symbol, style="bright"),
                Text(fmt.MASK if privacy else fmt.qty(r.quantity)),
                Text(f"{r.per_share_ttm:,.4f} {r.currency}", style="muted"),
                Text(fmt.money(r.annual_base, view.base, privacy=privacy), style="up"),
                Text(fmt.pct(r.yield_pct, sign=False)),
                Text(fmt.pct(r.yield_on_cost_pct, sign=False), style="accent"),
            )
        parts += [Text(""), t]
    return Group(*parts)


INCOMPLETE_TAX_NOTE = Text(
    "Totals exclude incomplete rows. Check FX rates and transfer prices on these and earlier transactions.",
    style="warn",
)


def _tax_gain(gain: float | None, privacy: bool) -> Text:
    if gain is None:
        return dash()
    # Colour would give away the sign of a masked gain.
    return Text(fmt.MASK) if privacy else trend(fmt.money(gain, sign=True), gain)


def _disposition_note(r: Disposition) -> Text:
    """Short tag explaining anything unusual about a disposition row."""
    if not r.complete:
        # A known sale rate can still leave the pooled cost or a prior loss uncertain.
        return Text("FX missing" if r.fx is None else "Incomplete", style="down")
    from .analytics import disposition_note
    from .tax import DENIED_REGISTERED

    style = "warn" if r.denied_reason == DENIED_REGISTERED or r.superficial else "muted"
    return Text(disposition_note(r), style=style)


def tax_totals(years: Sequence[TaxYear], *, title: str, privacy: bool, show_rows: bool = False) -> RenderableType:
    """Annual totals in the Tax workspace, the full CLI report and its filtered summary."""
    headers: list[Column] = ["Year"]
    if show_rows:
        headers.append(("Rows", "right"))
    headers.extend(
        [("Proceeds", "right"), ("ACB", "right"), ("Denied", "right"), ("Net gain", "right"), ("Taxable", "right")]
    )
    incomplete = any(y.missing_fx for y in years)
    if incomplete:
        headers.append(("Excluded", "right"))
    t = table(*headers, title=title)
    t.collapse_padding = show_rows  # fit the extra count in the 80-column summary
    for y in years:
        row = [Text(str(y.year), style="bright")]
        if show_rows:
            row.append(Text(str(len(y.rows)), style="muted"))
        excluded = len(y.missing_fx)
        if excluded == len(y.rows):
            # An empty sum would look like a confirmed zero gain.
            row.extend(dash() for _ in range(5))
        else:
            row.extend(
                [
                    Text(fmt.money(y.proceeds, privacy=privacy)),
                    Text(fmt.money(y.cost, privacy=privacy), style="muted"),
                    Text(fmt.money(y.denied, privacy=privacy), style="warn") if y.denied else dash(),
                    _tax_gain(y.net_gain, privacy),
                    Text(
                        f"{fmt.money(y.taxable, privacy=privacy)}  ({y.inclusion_rate:.0%})",
                        style="warn" if not privacy and y.taxable else "muted",
                    ),
                ]
            )
        if incomplete:
            row.append(Text(str(excluded), style="down") if excluded else dash())
        t.add_row(*row)
    return Group(t, INCOMPLETE_TAX_NOTE) if incomplete else t


def tax_dispositions(rows: Iterable[Disposition], accounts: dict[int, Account], *, title: str, privacy: bool) -> Table:
    t = table(
        "Date",
        "Account",
        "Symbol",
        ("Qty", "right"),
        ("Proceeds", "right"),
        ("ACB", "right"),
        ("Gain", "right"),
        "Ccy",
        ("FX", "right"),
        "",
        title=title,
    )
    for r in rows:
        acct = accounts.get(r.account_id)
        t.add_row(
            Text(r.date, style="muted"),
            Text(acct.name) if acct and not acct.archived else Text("(archived)", style="muted"),
            Text(r.symbol, style="bright"),
            Text(fmt.qty(r.quantity, privacy=privacy)),
            Text(fmt.money(r.proceeds, privacy=privacy)) if r.complete else dash(),
            Text(fmt.money(r.acb, privacy=privacy), style="muted") if r.complete else dash(),
            _tax_gain(r.allowed_gain if r.complete else None, privacy),
            Text(r.currency, style="muted"),
            Text(f"{r.fx:.4f}" if r.fx else "missing", style="muted" if r.fx else "down"),
            _disposition_note(r),
        )
    return t


def foreign_property_line(
    years: Sequence[ForeignPropertyYear], year: int | None = None, *, privacy: bool = False
) -> Text | None:
    """One line on specified foreign property (form T1135) for the tax view: `year`'s, or the
    newest year's. None when the ledger never held any."""
    if not years:
        return None
    focus = next((y for y in years if y.year == year), None) if year is not None else years[0]
    if focus is None:
        return Text(f"Foreign property (T1135), {year}: none in non-registered accounts.\n", style="muted")
    from .tax import T1135_NOT_REQUIRED

    line = Text.assemble(
        (f"Foreign property (T1135), {focus.year}: highest cost ", "muted"),
        (fmt.money(focus.max_cost, "CAD", privacy=privacy), "bright"),
        (f" on {focus.max_cost_date}" if focus.max_cost_date else "", "muted"),
        (" · ", "muted"),
        (focus.label, "muted" if focus.status == T1135_NOT_REQUIRED and not focus.incomplete else "warn"),
    )
    if focus.incomplete:
        line.append(" · an FX rate is missing, so this may be too low", style="down")
    line.append(
        f"\nEstimate, not tax advice: `marketpulse tax foreign-property -y {focus.year}` details it.\n", "muted"
    )
    return line


def tax_group(
    years: Sequence[TaxYear],
    report: TaxReport,
    rooms: Sequence[tuple[RoomStatus, list[Account]]],
    accounts: dict[int, Account],
    base: str,
    *,
    privacy: bool = False,
    year: int | None = None,
    late: Sequence[Disposition] = (),
) -> RenderableType:
    """The tax report: yearly totals, one year's dispositions, notes, and contribution room.

    `late` sales (see `taxplan.late_sales`) are flagged: they may belong to the next year.
    Every money figure is already in `base` (pooled ACB, trade-date FX): see tax.py.
    """
    parts: list[RenderableType] = []
    if years:
        parts.append(tax_totals(years, title=f"Capital gains — taxable accounts, pooled ACB ({base})", privacy=privacy))
        focus = next((y for y in years if y.year == year), None) if year else years[0]
        if focus:
            parts.append(Text(""))
            parts.append(
                tax_dispositions(focus.rows, accounts, title=f"{focus.year} dispositions ({base})", privacy=privacy)
            )
    else:
        parts.append(Text("No realized gains in taxable accounts.", style="muted"))

    # Explain every denied loss: how much, why, and the numbers behind it.
    superficial = [r for y in years for r in y.counted if r.superficial]
    if superficial:
        w = Text("\n⚠ Superficial losses (bought back within 30 days and still held):\n", style="warn")
        for r in superficial:
            w.append(
                f"   {r.date} {r.symbol}: {fmt.money(r.denied, privacy=privacy)} of a "
                f"{fmt.money(-r.gain, privacy=privacy)} loss denied — sold {fmt.qty(r.quantity, privacy=privacy)}, "
                f"bought {fmt.qty(r.acquired_in_window, privacy=privacy)} within 30 days, "
                f"holding {fmt.qty(r.held_after_window, privacy=privacy)}"
                + (" (window still open)" if r.window_open else "")
                + "\n",
                style="muted",
            )
        w.append(
            "   The denied loss is added to the ACB of the shares you bought back in taxable accounts "
            "(and lost for shares bought back in a TFSA/RRSP).\n",
            style="muted",
        )
        parts.append(w)
    if late:
        w = Text("\n⚠ Sold too late in December to settle that year:\n", style="warn")
        for r in late:
            w.append(
                f"   {r.date} {r.symbol}: shown in {r.date[:4]}. If that's the trade date, "
                f"it belongs on your {int(r.date[:4]) + 1} return. Check your T5008.\n",
                style="muted",
            )
        parts.append(w)
    if report.issues:
        w = Text("\n⚠ Needs attention:\n", style="warn")
        for issue in report.issues:
            detail = "Issue details hidden in privacy mode" if privacy else issue.message
            w.append(f"   {issue.date} {detail}\n", style="muted")
        parts.append(w)
    if rooms:
        parts += [Text(""), room_table(rooms, privacy=privacy)]
    return Group(*parts)


def tax_plan_group(plan: TaxPlan, *, privacy: bool = False) -> RenderableType:
    """What selling each taxable holding today would do (`marketpulse tax plan`)."""

    missing = len(plan.realized.missing_fx)
    net = None if missing and not plan.realized.counted else plan.realized.net_gain
    head = Text.assemble(
        (f"{plan.year} so far: net gain ", "muted"),
        _tax_gain(net, privacy) if net is not None else Text("unavailable", "down"),
        (f" ({missing} excluded). Check FX rates and transfer prices." if missing else "", "down"),
        ("\nLast day to sell for ", "muted"),
        (f"{plan.year}: {plan.last_sale_day}", "bright"),
        ("\nTo keep a loss you take today, don't buy the same shares in any account before ", "muted"),
        (plan.buy_back_date, "bright"),
        ("\n", ""),
    )
    if not plan.sales:
        return Group(head, Text("No market-priced holdings in taxable accounts.", style="muted"))
    t = table(
        "Symbol",
        ("ACB", "right"),
        ("Gain", "right"),
        ("Denied", "right"),
        "Full loss from",
        title=f"If you sold everything today ({plan.base})",
    )
    for s in plan.sales:
        if s.gain is None:
            gain = Text("no price" if s.value is None else "unknown cost", style="down")
        else:
            gain = _tax_gain(s.gain, privacy)
        t.add_row(
            Text(" + ".join(s.symbols), style="bright"),
            Text(DASH if s.acb is None else fmt.money(s.acb, privacy=privacy), style="muted"),
            gain,
            Text(fmt.money(s.denied, privacy=privacy) if s.denied else DASH, style="warn" if s.denied else "muted"),
            Text(s.clear_date or DASH, style="warn" if s.clear_date else "muted"),
        )
    parts: list[RenderableType] = [head, t]
    if any(s.denied for s in plan.sales):
        parts.append(
            Text("Denied: the part you can't claim, because you bought the same shares in the last 30 days.", "muted")
        )
    if any(s.stale for s in plan.sales):
        parts.append(Text("Some prices are cached, so these gains may be out of date.", style="warn"))
    return Group(*parts)


def room_table(rooms: Sequence[tuple[RoomStatus, list[Account]]], *, privacy: bool = False) -> Table:
    """Contribution room per account type (`marketpulse tax`, `tax --room`)."""
    # Only FHSA room can be forfeited (carry-forward and lifetime caps), so
    # the column appears only when it has something to say.
    capped = any((status.forfeited or 0.0) > 0.005 for status, _ in rooms)
    headers: list[Column] = [
        "Type",
        ("Since", "right"),
        ("Start", "right"),
        ("+ Limits", "right"),
        ("+ Back", "right"),
        ("− Contrib.", "right"),
    ]
    if capped:
        headers.append(("− Capped", "right"))
    headers.append(("Remaining", "right"))
    t = table(*headers, title="Contribution room (CAD)")
    warnings = Text(style="warn")
    for status, members in rooms:
        label = Text(status.account_type, style="bright")
        others = [a.name for a in members if a.name.upper() != status.account_type]
        if others:
            label.append(f"  {', '.join(others)}", style="muted")
        cells = [
            label,
            Text(str(status.as_of_year), style="muted"),
            Text(fmt.money(status.starting_room, privacy=privacy)),
            Text(fmt.money(status.new_limits, privacy=privacy), style="muted"),
            Text(fmt.money(status.withdrawals_added_back, privacy=privacy), style="muted"),
            Text(fmt.money(status.contributions, privacy=privacy)),
        ]
        if capped:
            cells.append(
                Text(fmt.money(status.forfeited, privacy=privacy), style="warn")
                if (status.forfeited or 0.0) > 0.005
                else Text("—", style="muted")
            )
        if status.remaining is None:
            cells.append(Text("Unavailable", style="warn"))
            reasons = []
            if status.missing_transfer_values:
                reasons.append("enter the market price on each unpriced in-kind transfer")
            if status.missing_fx:
                fx = "historical CAD exchange rates unavailable"
                if not privacy:
                    details = ", ".join(f"{rate.currency} on {rate.date}" for rate in status.missing_fx)
                    fx += f" ({details})"
                reasons.append(fx)
            if warnings:
                warnings.append("\n")
            warnings.append(f"{status.account_type}: {', '.join(reasons)}")
        else:
            cells.append(
                Text(
                    fmt.money(status.remaining, privacy=privacy),
                    style="" if privacy else "down bold" if status.remaining < 0 else "up bold",
                )
            )
        t.add_row(*cells)
    if warnings:
        t.caption = warnings
        t.columns[-1].min_width = len("Unavailable")
    return t


def rebalance_table(rows: Sequence[RebalanceRow], base: str, *, privacy: bool = False) -> Table:
    t = table(
        "Bucket",
        ("Value", "right"),
        ("Weight", "right"),
        ("Target", "right"),
        ("Drift", "right"),
        ("To rebalance", "right"),
        title="Allocation vs target",
    )
    for r in rows:
        action = (
            DASH
            if abs(r.delta) < 1
            else f"{'buy' if r.delta > 0 else 'sell'} {fmt.money(abs(r.delta), base, privacy=privacy)}"
        )
        t.add_row(
            Text(r.label, style="bright"),
            Text(fmt.money(r.value, base, privacy=privacy)),
            Text(fmt.pct(r.weight, sign=False)),
            Text(fmt.pct(r.target, sign=False) if r.target else DASH, style="muted"),
            Text(fmt.pct(r.drift), style="warn" if abs(r.drift) >= 5 else "muted"),
            Text(action, style="accent" if r.delta > 0 else "warn"),
        )
    return t


def invest_table(plan: dict, *, privacy: bool = False) -> RenderableType:
    """`allocation --invest`: what each asset class gets, and where that leaves it."""
    base = plan["base_currency"]
    source = "of your cash" if plan["from_cash"] else "of new money"
    t = table(
        "Class",
        ("Invest", "right"),
        ("Weight now", "right"),
        ("Weight after", "right"),
        ("Target", "right"),
        title=f"Investing {fmt.money(plan['amount'], base, privacy=privacy)} {source}",
    )
    for r in plan["rows"]:
        t.add_row(
            Text(r["label"], style="bright"),
            Text(fmt.money(r["invest"], base, privacy=privacy) if r["invest"] else DASH, style="accent"),
            Text(fmt.pct(r["weight"], sign=False)),
            Text(fmt.pct(r["weight_after"], sign=False)),
            Text(fmt.pct(r["target"], sign=False) if r["target"] else DASH, style="muted"),
        )
    notes = []
    if plan["unassigned"]:
        left = fmt.money(plan["unassigned"], base, privacy=privacy)
        notes.append(f"{left} has no target: your targets add up to {plan['targets_total']:g}%.")
    if not plan["complete"]:
        notes.append("Holdings without a price are left out of the weights.")
    if plan["stale"]:
        notes.append("Some prices are out of date.")
    return Group(t, *(Text(note, style="warn") for note in notes))


def search_table(results: Sequence[SearchResult]) -> Table:
    t = table("Symbol", "Name", "Exchange", "Type")
    for r in results:
        t.add_row(
            Text(r.symbol, style="bright"),
            Text(truncate(r.name, 40)),
            Text(r.exchange, style="muted"),
            Text(r.type, style="muted"),
        )
    return t


def theme_table(current: str) -> Table:
    t = table("", "Theme", "Mode", "Palette")
    for name in sorted(OMARCHY_PALETTES):
        p = palette_from_colors(name, OMARCHY_PALETTES[name])
        swatch = Text()
        for color in (p.accent, *p.series[1:4], p.up, p.down):
            swatch.append("██", style=color)
        t.add_row(
            Text("●" if name == current else " ", style="accent"),
            Text(pretty_name(name), style="bright" if name == current else ""),
            Text("dark" if p.dark else "light", style="muted"),
            swatch,
        )
    return t


def loss_cancelled_text(sales: Sequence[Disposition], *, privacy: bool = False) -> str:
    """The warning for a purchase that may deny the loss on `sales` (see `Tracker.losses_cancelled`)."""
    sold = "" if privacy else " from selling " + " and ".join(dict.fromkeys(f"{d.symbol} on {d.date}" for d in sales))
    # The purchase can also come before the sale, so this doesn't say "bought back".
    return f"This may cancel a tax loss{sold}, because you bought within 30 days of selling."
