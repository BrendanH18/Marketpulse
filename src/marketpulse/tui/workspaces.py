"""Workspaces helpers for the terminal app; Textual entry points stay on the app."""

from __future__ import annotations

from datetime import date, timedelta
from typing import TYPE_CHECKING

from rich.console import Group, RenderableType
from rich.table import Table
from rich.text import Text
from textual.widgets import Input, Static

from .. import fmt, render
from ..analytics import income_by_month, income_by_symbol
from ..models import AssetKind, TxnType
from ..taxplan import late_sales
from . import extras, navigation
from .constants import HOLDING_COLUMNS, NW_RANGES
from .widgets import Canvas, LiveTable, Tile, TopBar, money_tile, tile_content

if TYPE_CHECKING:
    from .app import MarketPulseApp


def render_store_views(app: MarketPulseApp) -> None:
    app.render_activity()
    app.render_accounts()
    app.render_alerts()
    app.render_tax()


def render_market_views(app: MarketPulseApp) -> None:
    app._render_topbar_status()
    app.render_dashboard()
    app.render_holdings()
    app.render_watchlist()
    app.render_accounts()
    app.render_alerts()
    app.render_income()
    app.render_position_detail()
    app.render_watch_detail()


def _render_topbar_status(app: MarketPulseApp) -> None:
    p, v = app.palette, app.view
    t = Text()
    if v is not None:
        state = {"REGULAR": ("●", p.up), "PRE": ("◐", p.warn), "POST": ("◑", p.warn), "CLOSED": ("○", p.muted)}.get(
            v.market_state
        )
        if state:
            t.append(f"{state[0]} ", style=state[1])
        t.append(fmt.money(v.net_worth, v.base, privacy=app.privacy, decimals=0), style=f"bold {p.bright}")
        t.append(
            f"  {fmt.arrow(v.day_change)} {fmt.pct(v.day_change_pct)}",
            style=f"bold {app._trend_hex(v.day_change)}",
        )
        if v.stale and not app.saved_prices:  # old prices while the first refresh runs don't mean offline
            t.append("  ◌ offline", style=p.warn)
    if app.privacy:
        t.append("  ◉ private", style=p.accent)
    bar = app.query_one(TopBar)
    bar.status = t
    bar.refresh()


def _snapshots(app: MarketPulseApp) -> list:
    today = date.today()
    since = {
        "1m": today - timedelta(days=31),
        "3m": today - timedelta(days=92),
        "6m": today - timedelta(days=183),
        "ytd": date(today.year, 1, 1),
        "1y": today - timedelta(days=366),
        "all": None,
    }[app.nw_range]
    base, start = app.tracker.base, since.isoformat() if since else ""
    if app.snapshots is None:
        app.snapshots = app.tracker.store.snapshots()
    return [s for s in app.snapshots if s.currency == base and s.date >= start]


def render_dashboard(app: MarketPulseApp) -> None:
    v, p, priv = app.view, app.palette, app.privacy
    if v is None:
        app.query_one("#nw-chart", Canvas).set_builder(
            lambda w, h: Text(app.load_errors.get("portfolio", "Loading portfolio…"), style="muted")
        )
        return
    strip = render.strip_text(app.strip)
    strip.append("   ")
    strip.append_text(render.market_state_text(v.market_state))
    app.query_one("#strip", Static).update(strip)

    sub = Text(f"invested {fmt.money(v.invested, v.base, privacy=priv, decimals=0)}", style="muted")
    if v.stale:
        sub.append(f"  ◌ {render.stale_note(v).removeprefix('offline — ')}", style="warn")
    app.query_one("#tile-networth", Tile).set_builder(
        money_tile(f"net worth · {v.base}", v.net_worth, v.base, sub, privacy=priv)
    )

    def tile(label: str, value: Text, sub_text: Text | None):
        return lambda w, h: tile_content(label, value, sub_text, w)

    today_value = Text(
        f"{fmt.arrow(v.day_change)} {fmt.money(v.day_change, v.base, sign=True, privacy=priv)}",
        style=f"bold {app._trend_hex(v.day_change)}",
    )
    app.query_one("#tile-today", Tile).set_builder(
        tile("today", today_value, Text(fmt.pct(v.day_change_pct), style=app._trend_hex(v.day_change)))
    )
    unreal = Text(
        fmt.money(v.unrealized, v.base, sign=True, privacy=priv), style=f"bold {app._trend_hex(v.unrealized)}"
    )
    app.query_one("#tile-unrealized", Tile).set_builder(
        tile("unrealized", unreal, Text(fmt.pct(v.unrealized_pct), style=app._trend_hex(v.unrealized)))
    )
    income = Text(fmt.money(v.income_ytd, v.base, privacy=priv), style=f"bold {p.up if v.income_ytd else p.muted}")
    realized = Text(f"realized {fmt.money(v.realized_ytd, v.base, sign=True, privacy=priv)}", style="muted")
    app.query_one("#tile-income", Tile).set_builder(tile("income ytd", income, realized))
    perf = app.perf
    if perf is not None and perf.xirr_pct is not None:
        ret = Text(f"{fmt.pct(perf.xirr_pct)}/yr", style=f"bold {app._trend_hex(perf.xirr_pct)}")
        ret_sub = Text(f"twr {fmt.pct(perf.twr_pct)}", style="muted")
    else:
        ret = Text(fmt.pct(v.unrealized_pct), style=f"bold {app._trend_hex(v.unrealized)}")
        ret_sub = Text("simple return", style="muted")
    app.query_one("#tile-returns", Tile).set_builder(tile("returns", ret, ret_sub))

    snaps = app._snapshots()
    empty = not v.positions and not v.cash

    def nw_chart(w: int, h: int) -> RenderableType:
        if empty:
            return Text.assemble(
                ("Welcome to MarketPulse.\n\n", "title"),
                ("n ", "accent"),
                ("record your first buy     ", "muted"),
                ("ctrl+p ", "accent"),
                ("new account, GIC or import CSV     ", "muted"),
                ("/ ", "accent"),
                ("search any symbol", "muted"),
            )
        if len(snaps) < 2:
            return Text("History builds daily. ctrl+p → “Backfill net worth history” rebuilds it now.", style="muted")
        change = snaps[-1].net_worth - snaps[0].net_worth
        pct = change / snaps[0].net_worth * 100 if snaps[0].net_worth else 0.0
        head = Text(
            f"{fmt.arrow(change)} {fmt.money(change, v.base, sign=True, privacy=priv)} ({fmt.pct(pct)})",
            style=app._trend_hex(change),
        )
        return Group(head, render.net_worth_chart(snaps, p, width=w, height=max(h - 2, 3), privacy=priv))

    app.query_one("#nw-chart", Canvas).set_builder(nw_chart)
    app.query_one("#pane-nw").border_subtitle = "  ".join(f"▸{r}" if r == app.nw_range else r for r in NW_RANGES)

    accounts = render.table("Account", "Type", ("Value", "right"), ("Today", "right"), "Weight", expand=True)
    acct_types = {str(a.id): a.type.label for a in app.tracker.store.accounts(include_archived=True)}
    for b in v.by_account:
        accounts.add_row(
            Text(b.label, style="bright"),
            Text(acct_types.get(b.key, ""), style="muted"),
            Text(fmt.money(b.value, v.base, privacy=priv)),
            render.trend(fmt.pct(b.day_change_pct), b.day_change),
            render.weight_cell(b.weight, 10),
        )
    app.query_one("#dash-accounts", Static).update(
        accounts if v.by_account else Text("No accounts with holdings yet.", style="muted")
    )

    breakdown = {"class": v.by_class, "account": v.by_account, "currency": v.by_currency}[app.alloc_mode]
    alloc = app.query_one("#alloc", Canvas)
    alloc.styles.height = max(len(breakdown), 1) + 1  # bar + one legend row per bucket
    alloc.set_builder(lambda w, h: render.allocation(breakdown, p, width=max(w - 1, 10), privacy=priv, base=v.base))
    app.query_one("#pane-alloc").border_subtitle = f"g ▸ {app.alloc_mode}"

    movers = Text()
    if app.movers_mode == "day $":
        mover_rows = sorted(
            [pos for pos in v.positions if pos.day_change_base is not None],
            key=lambda pos: abs(pos.day_change_base or 0.0),
            reverse=True,
        )[:6]
    elif app.movers_mode == "unrealized":
        mover_rows = sorted(
            [pos for pos in v.positions if pos.gain_base is not None],
            key=lambda pos: abs(pos.gain_base or 0.0),
            reverse=True,
        )[:6]
    else:
        mover_rows = v.movers(6)
    for i, pos in enumerate(mover_rows):
        if i:
            movers.append("\n")
        movers.append(f"{pos.symbol:<10}", style="bright")
        q = pos.quote
        if q and q.intraday:
            from ..charts import sparkline

            movers.append_text(sparkline(q.intraday, 12, app._trend_hex(q.change)))
        if app.movers_mode == "day $":
            val = pos.day_change_base or 0.0
            movers.append(
                f"  {fmt.arrow(val)} {fmt.money(val, v.base, sign=True, privacy=priv):>10}",
                style=app._trend_hex(val),
            )
        elif app.movers_mode == "unrealized":
            val = pos.gain_base or 0.0
            movers.append(
                f"  {fmt.arrow(val)} {fmt.money(val, v.base, sign=True, privacy=priv):>10}",
                style=app._trend_hex(val),
            )
        else:
            movers.append(
                f"  {fmt.arrow(pos.day_change_pct)} {fmt.pct(pos.day_change_pct):>8}",
                style=app._trend_hex(pos.day_change_pct),
            )
    app.query_one("#movers", Static).update(
        movers if movers.plain else Text("No market-priced holdings.", style="muted")
    )
    app.query_one("#pane-movers").border_subtitle = f"m ▸ {app.movers_mode}" if app.movers_mode != "day %" else ""

    grid = Table.grid(padding=(0, 2), expand=True)
    grid.add_column(ratio=1)
    grid.add_column(justify="right")
    if perf is not None:
        rows = [
            (
                "money-weighted",
                render.trend(f"{fmt.pct(perf.xirr_pct)}/yr" if perf.xirr_pct is not None else "—", perf.xirr_pct),
            ),
            ("time-weighted", render.trend(fmt.pct(perf.twr_pct), perf.twr_pct)),
            (
                "max drawdown",
                Text(fmt.pct(perf.max_drawdown_pct), style="down" if perf.max_drawdown_pct else "muted"),
            ),
            ("volatility", Text(fmt.pct(perf.volatility_pct, sign=False), style="muted")),
            (
                "total gain",
                render.trend(fmt.money(perf.total_gain, v.base, sign=True, privacy=priv), perf.total_gain),
            ),
        ]
        for label, value in rows:
            grid.add_row(Text(label, style="muted"), value)
    app.query_one("#perf", Static).update(grid)


def render_holdings(app: MarketPulseApp) -> None:
    v = app.view
    table = app.query_one("#holdings-table", LiveTable)
    if v is None:
        return
    rows: list[tuple[str, list[Text]]] = []
    positions = [p for p in v.positions if app.account_filter is None or p.account.id == app.account_filter]
    in_scope = len(positions)
    needle = navigation.holdings_needle(app)
    positions = [
        x for x in positions if navigation.holdings_match(needle, x.symbol, x.name, x.account.name, x.asset_class.label)
    ]
    if app.holdings_filter_mode == "gainers":
        positions = [x for x in positions if x.gain_base is not None and x.gain_base > 0]
    elif app.holdings_filter_mode == "losers":
        positions = [x for x in positions if x.gain_base is not None and x.gain_base < 0]
    elif app.holdings_filter_mode == "non-market":
        positions = [x for x in positions if x.kind is not AssetKind.MARKET]
    p = app.palette
    for pos in navigation.sort_positions(app, positions):
        cells = render.position_cells(pos, v.base, privacy=app.privacy)
        direction = app.flash.get(pos.symbol)
        if direction and pos.price is not None:
            cells[5] = Text(cells[5].plain, style=f"bold {p.background} on {p.up if direction > 0 else p.down}")
        row = app._justify([cells[i] for i in HOLDING_COLUMNS], range(2, 8))
        rows.append((f"{pos.account.id}:{pos.symbol}", row))
    show_cash = not app.hide_cash and app.holdings_filter_mode not in ("gainers", "losers")
    for c in v.cash if show_cash else []:
        if app.account_filter is not None and c.account.id != app.account_filter:
            continue
        if not navigation.holdings_match(needle, "cash", c.currency, c.account.name):
            continue
        cash_value = fmt.money(c.amount, privacy=app.privacy) + (f" {c.currency}" if c.currency != v.base else "")
        cells = [
            Text(render.truncate(c.account.name, 12), style="muted"),
            Text("CASH", style="info"),
            Text(f"{c.currency} balance", style="muted"),
            *(render.dash() for _ in range(4)),
            Text(cash_value),
            render.dash(),
            render.dash(),
            render.weight_cell((c.amount_base or 0) / v.net_worth * 100 if v.net_worth else 0),
        ]
        row = app._justify([cells[i] for i in HOLDING_COLUMNS], range(2, 8))
        rows.append((f"cash:{c.account.id}:{c.currency}", row))
    table.show_rows(rows)
    scope = "all accounts"
    if app.account_filter is not None:
        acct = app.tracker.store.get_account(app.account_filter)
        scope = acct.name if acct else scope
    total = sum(x.value_base or 0 for x in positions)
    if table.row_count == 0 and (needle or app.holdings_filter_mode != "all"):
        subtitle = f"f ▸ {scope} · no match — escape clears"
    elif table.row_count == 0:
        subtitle = "No holdings yet — b to buy" if app.account_filter is None else f"f ▸ {scope} · nothing held"
    else:
        money = fmt.money(total, v.base, privacy=app.privacy, decimals=0)
        count = f"{len(positions)} of {in_scope}" if needle else str(len(positions))
        subtitle = f"f ▸ {scope} · {count} positions · {money}"
        moves = [x.day_change_base for x in positions if x.day_change_base is not None]
        if moves:  # today's change of the positions listed, in the base currency like the total
            today = sum(moves)
            partial = " (partial)" if len(moves) < len(positions) else ""  # some listed positions have no change
            subtitle += f" · today {fmt.money(today, v.base, sign=True, privacy=app.privacy, decimals=0)}{partial}"
        if v.excluded:
            subtitle += f" · ⚠ {len(v.excluded)} excluded (! lists them)"
    if needle:
        subtitle += f" · F ▸ “{needle}”"
    if app.holdings_filter_mode != "all":
        subtitle += f" · M ▸ {app.holdings_filter_mode}"
    if app.hide_cash:
        subtitle += " · cash hidden ($)"
    order = navigation.sort_label(app, "holdings")
    if order:
        subtitle += f" · {order}"
    app.query_one("#pane-holdings").border_subtitle = subtitle
    detail = app._selected_key(table)
    if detail != app._detail_key or detail is None:
        if detail and not detail.startswith("cash:"):
            app._show_position(detail)
        else:
            app._detail_key = None
            app.render_position_detail()  # nothing selected (a filter matched no holding): clear the pane


def render_watchlist(app: MarketPulseApp) -> None:
    rows: list[tuple[str, list[Text]]] = []
    p = app.palette
    quotes = app.watch_quotes

    def day_pct(sym: str) -> float | None:
        q = quotes.get(sym)
        return q.change_pct if q else None

    position = {s: i for i, s in enumerate(app.watch_symbols)}
    symbols = navigation.sort_items(
        app, "watchlist", app.watch_symbols, {"list": position.get, "symbol": lambda s: s, "day %": day_pct}
    )
    for sym in symbols:
        q = quotes.get(sym)
        if q is None:
            cells = render.missing_quote_cells(sym, app.watch_errors.get(sym, "loading…"))
        else:
            cells = render.quote_cells(q, spark_width=18)
            direction = app.flash.get(sym)
            if direction:
                cells[2] = Text(cells[2].plain, style=f"bold {p.background} on {p.up if direction > 0 else p.down}")
        rows.append((sym, app._justify(cells, range(2, 5))))
    app.query_one("#watch-table", LiveTable).show_rows(rows)
    if symbols:
        changes = [quotes[s].change for s in symbols if s in quotes]
        subtitle = f"{len(symbols)} symbol{'' if len(symbols) == 1 else 's'}"
        if changes:
            subtitle += f" · {sum(c > 0 for c in changes)} up · {sum(c < 0 for c in changes)} down"
        missing = sum(s in app.watch_errors and s not in quotes for s in symbols)
        if missing:
            subtitle += f" · {missing} unavailable"
        order = navigation.sort_label(app, "watchlist")
        if order:
            subtitle += f" · {order}"
    else:
        subtitle = "Empty — a to add a symbol"
    app.query_one("#pane-watch").border_subtitle = subtitle
    if app._watch_key is None and symbols:
        app._show_watch(symbols[0])


ACTIVITY_TYPES: dict[str, set[TxnType]] = {
    "trades": {TxnType.BUY, TxnType.SELL},
    "income": {TxnType.DIVIDEND, TxnType.DRIP, TxnType.INTEREST},
    "cash": {TxnType.DEPOSIT, TxnType.WITHDRAWAL},
}


def render_activity(app: MarketPulseApp) -> None:
    if app.workspace != "activity":
        return  # thousands of rows nobody is looking at; opening the workspace draws them
    ledger = app.ledger
    needle = app.query_one("#activity-filter", Input).value.strip().lower()
    since = extras.window_start(app.activity_window)
    sort = navigation.sort_state(app, "activity")
    listed = (needle, app.activity_filter_mode, app.activity_account_filter, app.activity_window, since, sort)
    # Several keys typed while one was being drawn all arrive with the final text: draw that once.
    before, app.activity_shown = app.activity_shown, (listed, ledger, app.privacy)
    if app.activity_shown == before:
        return
    accounts, txns = ledger.accounts, ledger.transactions
    if app.activity_order is None or app.activity_order[:2] != (ledger, sort):
        app.activity_order = (ledger, sort, navigation.sort_transactions(app, txns, accounts))
    formatted = app.activity_rows.update(ledger, privacy=app.privacy)
    # "=SYM": that symbol only. A lone "=" (on the way to typing one) doesn't filter yet.
    exact = needle[1:].strip().upper() if needle.startswith("=") else None
    if exact == "":
        exact, needle = None, ""
    wanted_types = ACTIVITY_TYPES.get(app.activity_filter_mode)
    rows = []
    for t in app.activity_order[2]:
        if app.activity_account_filter is not None and t.account_id != app.activity_account_filter:
            continue
        if since is not None and t.date < since:
            continue
        if wanted_types is not None and t.type not in wanted_types:
            continue
        if exact is not None:
            if t.symbol != exact:
                continue
        elif needle and needle not in formatted[t.id].text:
            continue
        rows.append(formatted[t.id])
    # The same list after a deletion: stay beside the deleted row instead of going back to the top.
    keep_place = before is not None and before[0] == listed
    app.query_one("#activity-table", LiveTable).show_rows(
        [(str(r.txn.id), r.cells) for r in rows], keep_place=keep_place
    )
    dates = [r.txn.date for r in rows]
    issues = ledger.state.issues
    subtitle = f"{len(dates)} of {len(txns)} transactions" if txns else "No transactions — n to add one"
    if dates:
        first, last = min(dates), max(dates)
        subtitle += f" · {first}" if first == last else f" · {first} → {last}"
    elif txns and (
        needle or app.activity_filter_mode != "all" or app.activity_account_filter is not None or since is not None
    ):
        subtitle += " · no match — escape clears"
    if since is not None:
        subtitle += f" · % ▸ {app.activity_window}"
    if app.activity_account_filter is not None:
        acct = accounts.get(app.activity_account_filter)
        if acct:
            subtitle += f" · @ ▸ {acct.name}"
    if app.activity_filter_mode != "all":
        subtitle += f" · M ▸ {app.activity_filter_mode}"
    if issues:
        subtitle += f" · ⚠ {len(issues)} ledger issue(s) (! lists them)"
    order = navigation.sort_label(app, "activity")
    if order:
        subtitle += f" · {order}"
    app.query_one("#pane-activity").border_subtitle = subtitle


def render_accounts(app: MarketPulseApp) -> None:
    rows: list[tuple[str, list[Text]]] = []
    values = {b.key: b for b in app.view.by_account} if app.view else {}
    base = app.tracker.base
    every = app.tracker.store.accounts(include_archived=True)
    archived = sum(a.archived for a in every)
    active = len(every) - archived
    shown_accounts = [a for a in every if not (app.hide_archived and a.archived)]
    order = navigation.sort_label(app, "tax")
    app.query_one("#pane-accts").border_subtitle = (
        f"{active} account{'' if active == 1 else 's'}"
        + (f" · {archived} archived{' (hidden)' if app.hide_archived else ''}" if archived else "")
        + (f" · {order}" if order else "")
        if every
        else "No accounts — n to add one"
    )

    def value(a) -> float | None:
        b = values.get(str(a.id))
        return b.value if b else None

    keys = {"id": lambda a: a.id, "name": lambda a: a.name.lower(), "type": lambda a: a.type.label, "value": value}
    for a in navigation.sort_items(app, "tax", shown_accounts, keys):
        b = values.get(str(a.id))
        # Currency and cash tracking live in the edit form (e) to keep this pane narrow
        cells = [
            Text(str(a.id), style="muted"),
            Text(a.name + (" (archived)" if a.archived else ""), style="bright"),
            Text(a.type.label, style="accent" if a.type.registered else ""),
            Text(fmt.money(b.value, base, privacy=app.privacy)) if b else render.dash(),
            render.trend(fmt.pct(b.day_change_pct), b.day_change) if b else render.dash(),
        ]
        rows.append((str(a.id), app._justify(cells, (0, 3, 4))))
    app.query_one("#accounts-table", LiveTable).show_rows(rows)


def render_alerts(app: MarketPulseApp) -> None:
    rows: list[tuple[str, list[Text]]] = []
    quotes = app.view.quotes_with_watchlist(app.watch_quotes) if app.view else app.watch_quotes
    alerts = app.tracker.store.alerts()  # by symbol, then id
    if app.alerts_filter_mode == "armed":
        filtered_alerts = [a for a in alerts if a.active and not a.triggered_at]
    elif app.alerts_filter_mode == "triggered":
        filtered_alerts = [a for a in alerts if bool(a.triggered_at)]
    elif app.alerts_filter_mode == "paused":
        filtered_alerts = [a for a in alerts if not a.active]
    else:
        filtered_alerts = alerts
    if app.alerts_symbol:
        filtered_alerts = [a for a in filtered_alerts if a.symbol == app.alerts_symbol]
    if alerts:
        subtitle = f"{sum(a.active for a in alerts)} armed of {len(alerts)}"
        triggered = sum(bool(a.triggered_at) for a in alerts)
        if triggered:
            subtitle += f" · {triggered} triggered"
        if app.alerts_symbol:
            subtitle += f" · & ▸ {app.alerts_symbol}" + ("" if filtered_alerts else " · no match — escape clears")
        if app.alerts_filter_mode != "all":
            subtitle += f" · M ▸ {app.alerts_filter_mode}"
        order = navigation.sort_label(app, "alerts")
        if order:
            subtitle += f" · {order}"
    else:
        subtitle = "No alerts — A to add one"
    app.query_one("#pane-alerts").border_subtitle = subtitle

    def state_rank(a) -> int:  # triggered first, then armed, then paused
        return 0 if a.triggered_at else (1 if a.active else 2)

    keys = {"symbol": lambda a: (a.symbol, a.id), "id": lambda a: a.id, "state": lambda a: (state_rank(a), a.id)}
    for a in navigation.sort_items(app, "alerts", filtered_alerts, keys):
        q = quotes.get(a.symbol)
        state = (
            Text("● triggered", style="warn")
            if a.triggered_at
            else Text("armed" if a.active else "paused", style="muted" if a.active else "down")
        )
        last = render.trend(f"{fmt.price(q.price)} {fmt.pct(q.change_pct)}", q.change) if q else render.dash()
        cells = [Text(str(a.id), style="muted"), Text(a.describe(), style="bright"), state, last]
        rows.append((str(a.id), [*cells, Text(a.note, style="muted")]))
    app.query_one("#alerts-table", LiveTable).show_rows(rows)


def render_position_detail(app: MarketPulseApp) -> None:
    key, v = app._detail_key, app.view
    target = app.query_one("#holding-detail", Static)
    if not key or v is None:
        target.update(Text("Select a holding.", style="muted"))
        return
    pos = app.position(key)
    if pos is None:
        target.update(Text("Position closed.", style="muted"))
        return
    priv = app.privacy
    width = max(target.size.width, 30)
    head = Text()
    head.append(pos.symbol, style="title")
    head.append(f"  {pos.name}", style="bright")
    parts: list[RenderableType] = [
        head,
        Text(
            f"{pos.account.name} · {pos.asset_class.label} · {pos.kind.value.replace('_', ' ')} · {pos.currency}",
            style="muted",
        ),
    ]
    if pos.price is not None:
        price = Text(fmt.price(pos.price, privacy=priv and pos.kind is not AssetKind.MARKET), style="bright")
        if pos.day_change_pct is not None and pos.kind is AssetKind.MARKET:
            price.append(
                f"  {fmt.arrow(pos.day_change_pct)} {fmt.pct(pos.day_change_pct)} today",
                style=app._trend_hex(pos.day_change_pct),
            )
        parts += [Text(""), price]
    grid = Table.grid(padding=(0, 2))
    grid.add_column(style="muted")
    grid.add_column(justify="right")
    for label, value in (
        ("Quantity", Text(fmt.MASK if priv else fmt.qty(pos.quantity))),
        ("Average cost", Text(fmt.price(pos.avg_cost, privacy=priv))),
        ("Book value", Text(fmt.money(pos.book, privacy=priv))),
        ("Market value", Text(fmt.money(pos.market_value, privacy=priv))),
        (
            "Gain",
            render.trend(f"{fmt.money(pos.gain, sign=True, privacy=priv)} ({fmt.pct(pos.gain_pct)})", pos.gain),
        ),
        ("Today", render.trend(fmt.money(pos.day_change, sign=True, privacy=priv), pos.day_change)),
        ("Weight", Text(fmt.pct(pos.weight, sign=False))),
        ("Held since", Text(pos.first_date or "—")),
    ):
        grid.add_row(label, value)
    parts += [Text(""), grid]
    bars = app._detail_bars.get(pos.symbol)
    if bars:
        parts += [
            Text(""),
            Text("3 MONTHS", style="muted"),
            render.price_chart(pos.symbol, bars, "3mo", app.palette, width=width, height=7),
        ]
    txns = app.ledger.by_holding.get((pos.account.saved_id, pos.symbol), [])[-6:]
    if txns:
        lines = Text("\nRECENT\n", style="muted")
        for t in reversed(txns):
            lines.append(f"{t.date}  ", style="muted")
            lines.append(f"{t.type.value:<9}", style=render.TXN_STYLES.get(t.type, ""))
            detail = (
                f"{fmt.qty(t.quantity, privacy=priv)} @ {fmt.price(t.price, privacy=priv)}"
                if t.quantity
                else fmt.money(t.gross_value, privacy=priv)
            )
            lines.append(f" {detail}\n")
        parts.append(lines)
    target.update(Group(*parts))


def render_watch_detail(app: MarketPulseApp) -> None:
    target = app.query_one("#watch-detail", Static)
    sym = app._watch_key
    q = app.watch_quotes.get(sym) if sym else None
    if q is None:
        target.update(Text("Select a symbol.", style="muted"))
        return
    parts: list[RenderableType] = [render.quote_card(q)]
    bars = app._detail_bars.get(q.symbol)
    if bars:
        parts += [
            Text(""),
            Text("3 MONTHS", style="muted"),
            render.price_chart(q.symbol, bars, "3mo", app.palette, width=max(target.size.width, 30), height=8),
        ]
    held = [x for x in (app.view.positions if app.view else []) if x.symbol == q.symbol]
    if held:
        qty = sum(x.quantity for x in held)
        parts.append(
            Text(
                f"\nYou hold {fmt.MASK if app.privacy else fmt.qty(qty)} across {len(held)} account(s).",
                style="accent",
            )
        )
    target.update(Group(*parts))


def render_income(app: MarketPulseApp, *, refresh_history: bool = True) -> None:
    v = app.view
    if v is None or app._income_ledger_changed:
        pending = "Loading income history…" if v is None else "Updating income history after the ledger change…"
        hint = app.load_errors.get("portfolio", pending)
        app.query_one("#income-hint", Static).update(
            Text(hint, style="warn" if "portfolio" in app.load_errors else "muted")
        )
        app.query_one("#income-view", Static).update("")
        return
    if refresh_history:
        state = app.ledger.state
        app._income_history = (
            income_by_month(state, v.fx.convert),
            income_by_symbol(state, v.fx.convert, app.income_year),
        )
    months, sources = app._income_history
    period = "This year" if app.income_year == date.today().year else str(app.income_year or "All time")
    body = render.income_group(months, sources, app._income_forecast, v, privacy=app.privacy, source_period=period)
    hint = app.load_errors.get("income", "")
    if not hint and app._income_forecast is None:
        hint = app.load_errors.get("portfolio", "Forward estimate pending.")
    app.query_one("#income-hint", Static).update(Text(hint, style="warn" if "income" in app.load_errors else "muted"))
    app.query_one("#income-view", Static).update(body)


def render_tax(app: MarketPulseApp) -> None:
    target = app.query_one("#tax-view", Static)
    if app._tax is None or "tax" in app.load_errors:
        target.update(Text(app.load_errors.get("tax", "Building tax report…"), style="muted"))
        return
    years, report, rooms, foreign, plan = app._tax
    tr = app.tracker
    body = render.tax_group(
        years,
        report,
        rooms,
        tr.store.account_map(),
        tr.base,
        privacy=app.privacy,
        year=app.tax_year,
        late=late_sales((r for y in years for r in y.rows), tr.store.assets()),
    )
    line = render.foreign_property_line(foreign, app.tax_year, privacy=app.privacy)
    if line is not None:
        body = Group(line, body)
    if app.tax_year is not None:
        body = Group(Text(f"Tax year: {app.tax_year} (- / + to change year)\n", style="muted"), body)
    if plan is None:
        planned: RenderableType = Text("Could not build the tax-loss plan. Press r to retry.", style="warn")
    else:
        planned = render.tax_plan_group(plan, privacy=app.privacy)
    body = Group(body, Text(""), planned)
    target.update(Group(body, Text("\nEstimates only — confirm against broker slips (T5008/T3/T5).", style="muted")))
