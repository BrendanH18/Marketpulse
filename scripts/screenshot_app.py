"""Screenshot every workspace of a packaged MarketPulse.app on a fictional ledger, offline.

    uv run --locked python scripts/screenshot_app.py --app path/to/MarketPulse.app --out shots
    uv run --locked python scripts/screenshot_app.py --app ... --out shots --all                 # every state
    uv run --locked python scripts/screenshot_app.py --app ... --out shots --appearance dark --size 1440x900
    uv run --locked python scripts/screenshot_app.py --app ... --out shots --display 1920x1080   # as CI does
    uv run --locked python scripts/screenshot_app.py --app ... --out shots --language fr         # in French

For each appearance (light, dark) the app is launched once; at each window size (800x680, the
smallest; 1200x850, the size it opens at; and 1440x900 points) it is shown every workspace, and
the portfolio window alone is saved as `<appearance>-<width>-<workspace>.png`, e.g.
`light-800-overview.png`. Then come the states in STATES, such as an open sheet or privacy mode, as
`<appearance>-<width>-<state>.png`: the few that show the most, or with --all every one of them at every
size it names.
`index.md` in --out lists the files, with the size each window actually got: the app keeps its
own minimum size, and a window can't grow past the screen. On a small screen (a CI runner's is
1024x768), --display switches the main display to a bigger mode for the run and back afterwards.

The ledger is fictional and lives in a scratch folder: three accounts, eleven positions in CAD
and USD, a GIC, a year of trades, dividends, interest and daily net-worth history, contribution room,
allocation targets, a watchlist and alerts (one fired). OTHER_LEDGERS are smaller ones: an empty one,
one on its first day, one with problems to put right, one offline since yesterday and one with every type
of entry. They are seeded through an in-process fake of Yahoo, so nothing is fetched, and the prices they
save are stamped as just fetched before each launch, or a day ago for `offline`. The app itself must not
reach the network either:

- `MARKETPULSE_CLI` points the app at a wrapper around its own bundled CLI that turns the
  refresh (`desktop snapshot --fresh`, with any other options) into `desktop snapshot --cached`,
  the saved prices;
- the proxy variables name a port nothing listens on, so any other request (the Tax workspace's
  quotes, for one) fails at once and the engine falls back to the saved prices, marked cached;
- the update check reads a local feed that names this version.

macOS only. It drives the app through the Accessibility API (scripts/drive_app.swift) and saves
windows with `screencapture -l`, so the terminal or CI runner needs the Accessibility and Screen
Recording permissions. It takes about six minutes, or 12 to 15 with --all, and puts back the app's own
defaults (dev.marketpulse.app) afterwards. CI runs it in the menubar job and uploads --out as the
`app-screenshots` artifact. `--seed-only DIR` just seeds a scratch ledger in DIR, which must be a
new folder (any platform), for looking at it with the CLI: MARKETPULSE_DATA=DIR/data
MARKETPULSE_CONFIG=DIR/config.toml.
"""

from __future__ import annotations

import argparse
import json
import math
import os
import random
import re
import shlex
import subprocess
import sys
import tempfile
import time
from dataclasses import dataclass, replace
from datetime import UTC, date, datetime, timedelta
from itertools import accumulate
from pathlib import Path
from typing import Any
from urllib.parse import unquote

from marketpulse import __version__
from marketpulse.automation import TRIGGER_APP, TRIGGER_RUNNER, run_cycle
from marketpulse.config import Config
from marketpulse.db import Store
from marketpulse.market import CHART_URL, SEARCH_URL, SPARK_URL, STATUS_META, MarketData, MarketError
from marketpulse.models import (
    Account,
    AccountType,
    Alert,
    Asset,
    AssetClass,
    AssetKind,
    Transaction,
    TxnType,
)
from marketpulse.services import Tracker

ROOT = Path(__file__).resolve().parents[1]
BUNDLE_ID = "dev.marketpulse.app"
WORKSPACES = [  # in the sidebar's order
    "Overview", "Performance", "Holdings", "Allocation", "Watchlist",
    "Activity", "Accounts", "Income", "Tax", "Automation",
]  # fmt: skip
APPEARANCES = ["light", "dark"]
SIZES = ["800x680", "1200x850", "1440x900"]
# macOS's own French, for the menus and the item the app doesn't name itself.
SYSTEM_MENUS = {"File": "Fichier", "Edit": "Édition", "View": "Présentation", "Help": "Aide", "Close": "Fermer"}
DAYS = 400  # of price history; the first trade is a little after its start
NOWHERE = "http://127.0.0.1:9"  # a proxy nothing listens on, so a request fails at once
PROXIES = ("https_proxy", "HTTPS_PROXY", "http_proxy", "HTTP_PROXY", "all_proxy", "ALL_PROXY")  # curl reads these
CHART_PREFIX = CHART_URL.split("{symbol}")[0]

# symbol: (name, Yahoo instrument type, exchange, currency, price DAYS ago, price today, daily volatility)
LISTINGS: dict[str, tuple[str, str, str, str, float, float, float]] = {
    "XEQT.TO": ("iShares Core Equity ETF Portfolio", "ETF", "Toronto", "CAD", 29.40, 35.10, 0.007),
    "VFV.TO": ("Vanguard S&P 500 Index ETF", "ETF", "Toronto", "CAD", 128.0, 151.3, 0.008),
    "ZAG.TO": ("BMO Aggregate Bond Index ETF", "ETF", "Toronto", "CAD", 13.62, 13.95, 0.002),
    "XIC.TO": ("iShares Core S&P/TSX Capped Composite Index ETF", "ETF", "Toronto", "CAD", 36.1, 42.6, 0.007),
    "ENB.TO": ("Enbridge Inc.", "EQUITY", "Toronto", "CAD", 55.2, 63.4, 0.009),
    "RY.TO": ("Royal Bank of Canada", "EQUITY", "Toronto", "CAD", 150.5, 178.2, 0.009),
    "SHOP.TO": ("Shopify Inc.", "EQUITY", "Toronto", "CAD", 98.0, 142.5, 0.022),
    "MSFT": ("Microsoft Corporation", "EQUITY", "NasdaqGS", "USD", 410.0, 455.2, 0.012),
    "AAPL": ("Apple Inc.", "EQUITY", "NasdaqGS", "USD", 215.0, 248.6, 0.013),
    "NVDA": ("NVIDIA Corporation", "EQUITY", "NasdaqGS", "USD", 118.0, 172.4, 0.025),
    "INTC": ("Intel Corporation", "EQUITY", "NasdaqGS", "USD", 31.0, 21.8, 0.02),
    "VOO": ("Vanguard S&P 500 ETF", "ETF", "NYSEArca", "USD", 505.0, 586.0, 0.008),
    "GOOGL": ("Alphabet Inc.", "EQUITY", "NasdaqGS", "USD", 165.0, 198.4, 0.015),
    "COST": ("Costco Wholesale Corporation", "EQUITY", "NasdaqGS", "USD", 880.0, 951.0, 0.011),
    "USDCAD=X": ("USD/CAD", "CURRENCY", "CCY", "CAD", 1.358, 1.384, 0.003),
}


@dataclass(frozen=True)
class State:
    """Something to shoot besides a workspace as it opens. `steps` and `back` are drive_app commands, each
    as it would be typed after the process id; `back` puts the app as it was for the next state."""

    name: str
    steps: list[str]
    back: list[str]
    sheet: bool = False  # shoot the open sheet rather than the window
    popover: bool = False  # shoot the menu bar item's popover
    window: str = ""  # shoot the window with this title, such as Settings with one of its tabs
    widths: tuple[int, ...] = ()  # the widest one when empty
    once: bool = False  # in the first appearance alone, when the other shows nothing new
    usual: int = 0  # the width it's taken at without --all, if it is


FIND = 'menu Edit "Find Anything…"'
RECORD = 'menu File "Record Transaction…"'
BROKER_CSV = "broker.csv"  # a step can name it; `write_csv` puts one there
# What goes to whatever has the keyboard's focus, or is under the pointer. Every other command waits for what it names.
BLIND = {"key", "type", "hover", "click", "drag", "adjust"}
# A line here is all a new state needs.
STATES = [
    State(
        "holdings-details",
        ["workspace Holdings", "select AAPL", "key down"],
        ["deselect NVDA"],
        widths=(1200, 1440),
        usual=1200,
    ),
    State(
        "holdings-details",
        ["workspace Holdings", "select NVDA", "key space"],
        ["press Done", "deselect NVDA"],
        sheet=True,
        widths=(800,),
        usual=800,
    ),
    State(
        "holdings-two-accounts",
        ["workspace Holdings", 'choose Grouping "Not grouped"', "select VFV.TO"],
        ["deselect VFV.TO", 'choose Grouping "Grouped by account"'],
        widths=(1200, 1440),
    ),
    State("holdings-cash", ["workspace Holdings", 'select "US dollars"'], ['deselect "US dollars"'], widths=(1200,)),
    State(
        "holdings-account",
        ["workspace Holdings", 'choose Account "Retirement RRSP"'],
        ['choose Account "All accounts"'],
        widths=(800,),
    ),
    State(
        "holdings-no-match",
        ["workspace Holdings", "key find", "type zinc"],
        ["key escape", "key escape"],
        widths=(800,),
    ),
    State(
        "holdings-privacy",
        ["workspace Holdings", "select NVDA", 'press "Hide amounts"'],
        ['press "Show amounts"', "deselect NVDA"],
        widths=(1200,),
    ),
    State(
        "activity-details", ["workspace Activity", "select INTC"], ["deselect INTC"], widths=(1200, 1440), usual=1200
    ),
    State(
        "activity-details",
        ["workspace Activity", "select INTC", "key space"],
        ["press Done", "deselect INTC"],
        sheet=True,
        widths=(800,),
    ),
    State(
        "holdings-sold",
        ["workspace Activity", "select INTC", 'press "Show INTC in Holdings"'],
        # Another selection takes its place, since it has no row to deselect.
        ["select NVDA", "deselect NVDA", "workspace Activity", "deselect INTC"],
        widths=(1200,),
        once=True,
    ),
    State(
        "activity-filtered",
        ["workspace Activity", 'choose Account "Everyday TFSA"', 'choose Dates "This year"'],
        ['choose Account "All accounts"', 'choose Dates "All dates"'],
        widths=(800, 1200),
        once=True,
    ),
    State(
        "activity-several",
        ["workspace Activity", "select VFV.TO", "key extend"],
        ["key escape"],
        widths=(1200,),
        once=True,
    ),
    State(
        "accounts-details",
        ["workspace Accounts", 'press-prefix "US Investing"', "key down", "key up"],
        ["key escape"],
        widths=(1200, 1440),
        usual=1200,
    ),
    State(
        "accounts-details",
        ["workspace Accounts", 'press-prefix "Everyday TFSA"'],
        ["press Done", "key escape"],
        sheet=True,
        widths=(800,),
    ),
    State(
        "income-month",
        ["workspace Income"] + ['adjust "Monthly income chart" down'] * 2,
        ["workspace Overview"],
        widths=(1200,),
    ),
    State(
        "watchlist-add",
        ["workspace Watchlist", "focus Symbol", "type v"],
        ["key escape", "key escape"],
        widths=(800, 1200),
        once=True,
    ),
    State(
        "watchlist-moved",
        ["workspace Watchlist", "drag COST SHOP.TO"],
        # Then selects a row only for Escape to let go of it.
        ["drag COST NVDA", "click 50 20", "key escape"],
        widths=(1200,),
        once=True,
    ),
    State(
        "alert-edit",
        ["workspace Watchlist", 'press-prefix "NVDA "'],
        ["press Cancel", "key escape"],
        sheet=True,
        widths=(1200,),
        once=True,
        usual=1200,
    ),
    State(
        "accounts-privacy",
        ["workspace Accounts", 'press "Hide amounts"', 'press-prefix "US Investing"'],
        ["key escape", 'press "Show amounts"'],
        widths=(1200,),
        once=True,
    ),
    State(
        "income-privacy",
        ["workspace Income", 'press "Hide amounts"'],
        ['press "Show amounts"'],
        widths=(1200,),
        once=True,
    ),
    State(
        "activity-privacy",
        ["workspace Activity", 'press "Hide amounts"', "select INTC"],
        ["deselect INTC", 'press "Show amounts"'],
        widths=(1200,),
        once=True,
    ),
    State("overview-pointing", ["workspace Overview", "hover 58 30"], ["hover 0 0"], widths=(800, 1200), usual=1200),
    State("overview-all", ["workspace Overview", "press All"], ["press 6M"], widths=(1200,)),
    State(
        "overview-keyboard",
        ["workspace Overview", "click 90 30", "key left", "key left"],
        ["key escape", "hover 0 0"],
        widths=(1200,),
    ),
    State("performance-pointing", ["workspace Performance", "hover 58 30"], ["hover 0 0"], widths=(800, 1200)),
    State("performance-6m", ["workspace Performance", "press 6M"], ["press All"], widths=(1200,)),
    State(
        "allocation-plan",
        [
            "workspace Allocation",
            'focus "Amount to invest"',
            "type 5000",
            'wait-text "Record a purchase…"',
        ],
        ["key escape"],
        widths=(800, 1200),
        usual=1200,
    ),
    State(
        "allocation-targets",
        ["workspace Allocation", 'press "Change targets…"'],
        ["press Cancel"],
        sheet=True,
        usual=1440,
    ),
    State(
        "privacy", ["workspace Overview", 'press "Hide amounts"'], ['press "Show amounts"'], widths=(1200,), usual=1200
    ),
    State("demo", ['menu Help "Explore a Demo Portfolio"'], ['press "Leave the demo"'], widths=(1200,)),
    State("record-transaction", [RECORD], ["press Cancel"], sheet=True, usual=1440),
    State(
        "record-buy",
        [RECORD, "focus Symbol", "type xeqt.to", "focus Quantity", "type 10", "focus Price", "type 35", "focus Fees"]
        + ["type 9.99"],
        ["press Cancel"],
        sheet=True,
        once=True,
        usual=1440,
    ),
    State(
        "record-sell",
        [RECORD, 'choose Account "US Investing"', "press Sell", "focus Symbol", "type nvda", "focus Quantity"]
        + ["type 50", 'press "Save transaction"'],
        ["press Cancel"],
        sheet=True,
        once=True,
    ),
    State(  # in another currency than the holding, which adds it to its cost base as it is
        "record-currency",
        [RECORD, 'choose Account "Retirement RRSP"', "focus Symbol", "type msft", "focus Quantity", "type 2"]
        + ["focus Price", "type 640", "focus Currency", "type cad"],
        ["press Cancel"],
        sheet=True,
        once=True,
    ),
    State(  # a symbol the app has no quote of, so it can't tell the currency
        "record-unknown",
        [RECORD, "focus Symbol", "type abcd", "focus Quantity", "type 2", "focus Price", "type 640"],
        ["press Cancel"],
        sheet=True,
        once=True,
    ),
    State(
        "record-transfer",
        [RECORD, 'choose Account "US Investing"', 'choose "Other types of transaction" "Transfer in kind"']
        + ['choose "To account" "Retirement RRSP"', "focus Symbol", "type voo", "focus Quantity", "type 5"],
        ["press Cancel"],
        sheet=True,
    ),
    State(
        "record-split",
        [RECORD, 'choose "Other types of transaction" "Stock split"', "focus Symbol", "type vfv.to", "focus Note"],
        ["press Cancel"],
        sheet=True,
        once=True,
    ),
    State(
        "record-edit",
        ["workspace Activity", "select INTC", "press Edit…"],
        ["press Cancel", "deselect INTC"],
        sheet=True,
        once=True,
    ),
    State("account-new", ["workspace Accounts", 'press "Add account…"'], ["press Cancel"], sheet=True, once=True),
    State("room", ["workspace Accounts", 'press "Update TFSA room"'], ["press Cancel"], sheet=True, once=True),
    State(
        "asset-gic",
        ["workspace Holdings", 'choose "Add asset" "GIC or bond…"', "focus Symbol", "type gic-2", 'press "Add asset"'],
        ["press Cancel"],
        sheet=True,
        once=True,
    ),
    State(
        "import",
        ['menu File "Import CSV…"', f"choose-file {BROKER_CSV}", 'wait-text "New transactions"'],
        ["press Cancel"],
        sheet=True,
        once=True,
        usual=1440,
    ),
    State(
        "restore",
        ["workspace Automation", 'press-prefix "Restore the backup from"', "wait-enabled Restore"],
        ["press Cancel"],
        sheet=True,
        once=True,
    ),
    # INTC is the most recent sale, so it's in the selected year even when NVDA sold last year.
    State(
        "tax-sales", ["workspace Tax", 'press-prefix "INTC, 1 sale"'], ['press-prefix "INTC, 1 sale"'], widths=(1200,)
    ),
    State("settings-general", ['menu MarketPulse "Settings…"'], [], window="General", usual=1440),
    State("settings-appearance", ["press Appearance"], [], window="Appearance", once=True),
    State("settings-portfolio", ["press Portfolio"], [], window="Portfolio", once=True),
    State("settings-data", ["press Data"], ["press General", "menu File Close"], window="Data", once=True),
    State("palette", ["workspace Holdings", FIND], ["key escape"], widths=(800, 1200)),
    State("palette-search", ["workspace Holdings", FIND, "type nv"], ["key escape"], widths=(1200,), usual=1200),
    State("palette-entry", ["workspace Holdings", FIND, 'type "buy 10 xeqt 35.10"'], ["key escape"], widths=(1200,)),
    State(  # two entries in French, which can write 1250 that way
        "palette-numbers",
        ["workspace Holdings", FIND, 'type "vendre 1 250 xeqt"'],
        ["key escape"],
        widths=(1200,),
        once=True,
    ),
    State("popover", ["menu-bar-item"], ["menu-bar-item"], popover=True, usual=1440),
    State("popover-pointing", ["menu-bar-item", "hover 60 18 popover"], ["menu-bar-item", "hover 0 0"], popover=True),
]
# The same on other ledgers (`seed_other`), each in a launch of its own.
OTHER_LEDGERS = {
    "empty": [
        State("welcome", [], [], sheet=True, usual=1200),
        State("first-run", ['press "Not now"'], [], usual=1200),
        *(
            State(f"empty-{name.lower()}", [f"workspace {name}"], [])
            for name in ("Performance", "Allocation", "Watchlist", "Activity", "Accounts", "Income")
        ),
    ],
    "new": [
        State("first-day", ["workspace Overview"], []),
        State("first-day-performance", ["workspace Performance"], []),
        State("first-day-allocation", ["workspace Allocation"], []),
    ],
    "problems": [
        State("problems", ["workspace Overview"], [], usual=1200),
        State("problems-performance", ["workspace Performance"], []),
        State("problems-accounts", ["workspace Accounts"], []),
        State("problems-tax", ["workspace Tax"], [], widths=(800, 1200), usual=1200),
        State(
            "problems-automation",
            ["workspace Automation", 'press "Verify backups"'],
            [],
            widths=(800, 1200),
            usual=1200,
        ),
    ],
    "offline": [State("offline", ["workspace Overview"], [], widths=(1200,))],
    "entries": [
        State("entries", ["workspace Activity"], [], widths=(800, 1200), usual=1200),
        State(
            "entries-transfer",
            ["workspace Activity", 'select "Transfer, ENB.TO"', "key down"],
            ["key escape"],
            widths=(1200,),
        ),
        # NEWCO.TO has no price, so every total is short of it.
        State("entries-overview", ["workspace Overview"], [], widths=(1200,)),
        State("entries-accounts", ["workspace Accounts"], [], widths=(1200,)),
        State(
            "entries-allocation",
            [
                "workspace Allocation",
                'focus "Amount to invest"',
                "type 5000",
                'wait-text "Record a purchase…"',
            ],
            ["key escape"],
            widths=(1200,),
        ),
        State("entries-popover", ["menu-bar-item"], ["menu-bar-item"], popover=True, widths=(1200,)),
        State(
            "entries-value",
            ["workspace Holdings", "select CABIN", 'press "Update value…"'],
            ["press Cancel", "deselect CABIN"],
            sheet=True,
            widths=(1200,),
        ),
        State("entries-watchlist", ["workspace Watchlist"], [], widths=(800, 1200), usual=1200),
    ],
}


def trading_days(today: date) -> list[date]:
    return [d for n in range(DAYS, -1, -1) if (d := today - timedelta(days=n)).weekday() < 5]


def price_history(today: date) -> dict[str, dict[str, float]]:
    """Fictional daily closes: from the first price to the last along a random walk pinned at both
    ends, the same every run."""
    days = trading_days(today)
    history = {}
    for symbol, (*_, first, last, volatility) in LISTINGS.items():
        rng = random.Random(f"marketpulse-screenshots:{symbol}")
        walk = [0.0]
        for _ in days[1:]:
            walk.append(walk[-1] + rng.gauss(0, volatility))
        n = len(days) - 1
        history[symbol] = {
            d.isoformat(): round(first * (last / first) ** (i / n) * math.exp(walk[i] - walk[-1] * i / n), 4)
            for i, d in enumerate(days)
        }
    return history


class FakeYahoo:
    """Answers the engine's quote, history and search requests from `price_history`, in process."""

    def __init__(self, history: dict[str, dict[str, float]]):
        self.history = history

    def get_json(self, url: str, params: dict[str, Any]) -> dict:
        if url == SPARK_URL:
            return {"spark": {"result": [self._spark(s) for s in params["symbols"].split(",") if s in LISTINGS]}}
        if url.startswith(CHART_PREFIX):
            return self._chart(unquote(url[len(CHART_PREFIX) :]))
        if url == SEARCH_URL:
            return {"quotes": []}
        raise MarketError(f"no fake for {url}")

    def _spark(self, symbol: str) -> dict:
        name, kind, exchange, currency, *_ = LISTINGS[symbol]
        closes = list(self.history[symbol].values())
        price, prev = closes[-1], closes[-2]
        year = closes[-252:]
        meta = {
            "symbol": symbol,
            "regularMarketPrice": price,
            "previousClose": prev,
            "currency": currency,
            "longName": name,
            "instrumentType": kind,
            "fullExchangeName": exchange,
            "fiftyTwoWeekHigh": max(year),
            "fiftyTwoWeekLow": min(year),
            "regularMarketDayHigh": max(price, prev) * 1.004,
            "regularMarketDayLow": min(price, prev) * 0.996,
            "regularMarketVolume": 1_250_000,
            "regularMarketTime": int(time.time()) - 600,
        }
        # A day's five-minute closes for the sparkline: a walk from the previous close to today's.
        rng = random.Random(f"marketpulse-screenshots:intraday:{symbol}")
        walk = list(accumulate((rng.gauss(0, 0.0012) for _ in range(77)), initial=0.0))
        intraday = [(prev + (price - prev) * i / 77) * math.exp(walk[i] - walk[-1] * i / 77) for i in range(78)]
        return {"symbol": symbol, "response": [{"meta": meta, "indicators": {"quote": [{"close": intraday}]}}]}

    def _chart(self, symbol: str) -> dict:
        if symbol not in LISTINGS:
            return {"chart": {"result": None, "error": {"code": "Not Found", "description": "No data found"}}}
        closes = self.history[symbol]
        noon = [int(datetime.fromisoformat(d).replace(hour=12, tzinfo=UTC).timestamp()) for d in closes]
        values = list(closes.values())
        quote = {"open": values, "high": values, "low": values, "close": values, "volume": [1000] * len(values)}
        meta = {"symbol": symbol, "currency": LISTINGS[symbol][3], "gmtoffset": 0}
        result = {"meta": meta, "timestamp": noon, "indicators": {"quote": [quote]}, "events": {}}
        return {"chart": {"result": [result], "error": None}}


def seed(data: Path, config_path: Path) -> None:
    """The fictional ledger, its history and two refreshes, all through the fake Yahoo."""
    today = date.today()
    history = price_history(today)

    def day(ago: int) -> str:
        """The weekday `ago` days back, or the Friday before it."""
        d = today - timedelta(days=ago)
        return (d - timedelta(days=max(0, d.weekday() - 4))).isoformat()

    def close(symbol: str, ago: int) -> float:
        return round(history[symbol][day(ago)], 2)

    def fx(ago: int) -> float:
        return round(history["USDCAD=X"][day(ago)], 4)

    data.mkdir(mode=0o700, parents=True, exist_ok=True)
    config = Config(market_strip=[], benchmark="XEQT.TO")
    config.save(config_path)
    store = Store(data / "marketpulse.db")
    try:
        tfsa = store.add_account(
            Account(name="Everyday TFSA", type=AccountType.TFSA, institution="Wealthsimple", track_cash=True)
        ).saved_id
        rrsp = store.add_account(
            Account(name="Retirement RRSP", type=AccountType.RRSP, institution="Questrade")
        ).saved_id
        usd = store.add_account(
            Account(name="US Investing", currency="USD", institution="Interactive Brokers", track_cash=True)
        ).saved_id
        gic_start = today - timedelta(days=250)
        store.upsert_asset(
            Asset(
                symbol="GIC-3Y",
                kind=AssetKind.FIXED_INCOME,
                name="Fictional 3-year GIC",
                asset_class=AssetClass.FIXED_INCOME,
                currency="CAD",
                rate=4.2,
                start_date=gic_start.isoformat(),
                maturity_date=(gic_start + timedelta(days=3 * 365)).isoformat(),
            )
        )
        txns: list[Transaction] = []

        # USD entries carry the broker's rate, so tax and contribution room need no rate lookups.
        def trade(account: int, kind: TxnType, ago: int, symbol: str, quantity: float, note: str = "") -> None:
            ccy = LISTINGS[symbol][3]
            price, fee, rate = close(symbol, ago), 4.95 if account == usd else 0.0, fx(ago) if ccy == "USD" else None
            txns.append(
                Transaction(
                    account, kind, day(ago), symbol, quantity, price, fees=fee, currency=ccy, fx_rate=rate, note=note
                )
            )

        def cash(
            account: int, kind: TxnType, ago: int, amount: float, ccy: str, symbol: str = "", note: str = ""
        ) -> None:
            rate = fx(ago) if ccy == "USD" and kind.uses_fx_rate else None
            txns.append(
                Transaction(
                    account, kind, day(ago), symbol, amount=round(amount, 2), currency=ccy, fx_rate=rate, note=note
                )
            )

        # Everyday TFSA: contributions, three ETFs, their distributions.
        cash(tfsa, TxnType.DEPOSIT, 395, 7000, "CAD")
        trade(tfsa, TxnType.BUY, 394, "XEQT.TO", 180)
        cash(tfsa, TxnType.DEPOSIT, 345, 7000, "CAD")
        trade(tfsa, TxnType.BUY, 344, "VFV.TO", 30)
        trade(tfsa, TxnType.BUY, 300, "ZAG.TO", 120)
        cash(tfsa, TxnType.DEPOSIT, 180, 3500, "CAD", note="Half of this year's room")
        trade(tfsa, TxnType.BUY, 178, "XEQT.TO", 90)
        trade(tfsa, TxnType.BUY, 90, "VFV.TO", 10, "Topped up after a dip")
        for ago in (330, 240, 150, 60):
            cash(tfsa, TxnType.DIVIDEND, ago, (180 if ago > 178 else 270) * 0.19, "CAD", "XEQT.TO")
        for ago in (310, 220, 130, 40):
            cash(tfsa, TxnType.DIVIDEND, ago, (30 if ago > 90 else 40) * 0.52, "CAD", "VFV.TO")
        for ago in range(285, 0, -30):
            cash(tfsa, TxnType.DIVIDEND, ago, 120 * 0.041, "CAD", "ZAG.TO")
        # Retirement RRSP, fully invested: Canadian ETF and stock, a US stock and a GIC.
        trade(rrsp, TxnType.BUY, 390, "XIC.TO", 200)
        trade(rrsp, TxnType.BUY, 380, "ENB.TO", 80)
        trade(rrsp, TxnType.BUY, 370, "MSFT", 12)
        trade(rrsp, TxnType.BUY, 210, "VFV.TO", 20)  # which the TFSA has too
        txns.append(Transaction(rrsp, TxnType.BUY, gic_start.isoformat(), "GIC-3Y", 1, 10000, currency="CAD"))
        for ago in (320, 230, 140, 50):
            cash(rrsp, TxnType.DIVIDEND, ago, 80 * 0.9425, "CAD", "ENB.TO")
            cash(rrsp, TxnType.DIVIDEND, ago + 25, 12 * 0.83, "USD", "MSFT")
        for ago in (130, 40):
            cash(rrsp, TxnType.DIVIDEND, ago, 20 * 0.52, "CAD", "VFV.TO")
        # US Investing, non-registered in USD: a sale at a gain and one at a loss for the Tax workspace.
        cash(usd, TxnType.DEPOSIT, 385, 24000, "USD")
        trade(usd, TxnType.BUY, 384, "AAPL", 30)
        trade(usd, TxnType.BUY, 383, "NVDA", 60)
        trade(usd, TxnType.BUY, 360, "VOO", 15)
        trade(usd, TxnType.BUY, 250, "INTC", 120)
        trade(usd, TxnType.SELL, 120, "NVDA", 20, "Trimmed back to target")
        trade(usd, TxnType.SELL, 45, "INTC", 120, "Closed at a loss for this year's taxes")
        for ago in (340, 250, 160, 70):
            cash(usd, TxnType.DIVIDEND, ago, 30 * 0.25, "USD", "AAPL")
        for ago in (280, 190, 100, 10):
            cash(usd, TxnType.DIVIDEND, ago, 15 * 1.74, "USD", "VOO")
        for ago in range(355, 0, -30):
            cash(usd, TxnType.INTEREST, ago, 9 + (ago % 7), "USD")
        cash(usd, TxnType.FEE, 200, 10, "USD")
        store.add_transactions(sorted(txns, key=lambda t: t.date))

        store.set_targets({"etf": 55, "equity": 27, "fixed_income": 13, "cash": 5})
        store.set_room("TFSA", today.year - 1, 14000)
        store.set_room("RRSP", today.year, 18500)
        store.add_watch(["SHOP.TO", "RY.TO", "GOOGL", "COST", "NVDA"])
        nvda = history["NVDA"][day(0)]
        store.add_alert(Alert(symbol="NVDA", condition="above", threshold=round(nvda * 0.95), note="Trim to target?"))
        shop = history["SHOP.TO"][day(0)]
        store.add_alert(
            Alert(symbol="SHOP.TO", condition="below", threshold=round(shop * 0.85), note="Start a position")
        )
        store.add_alert(Alert(symbol="VOO", condition="down_pct", threshold=3))

        tracker = Tracker(store, MarketData(transport=FakeYahoo(history), store=store), config)
        tracker.backfill()
        # Two refreshes, as the app and a scheduled run would make them: saved prices, provider
        # status, today's snapshot, the daily backup, and the NVDA alert fired.
        run_cycle(tracker, fresh=True, notify=False, trigger=TRIGGER_RUNNER)
        run_cycle(tracker, fresh=True, notify=False, trigger=TRIGGER_APP)
    finally:
        store.close()


def write_csv(path: Path) -> None:
    """A broker's export for the import sheet: new transactions, two that `seed` recorded and two lines that
    can't be read."""

    def day(ago: int) -> str:
        d = date.today() - timedelta(days=ago)
        return (d - timedelta(days=max(0, d.weekday() - 4))).isoformat()

    path.write_text(
        "Date,Account,Type,Symbol,Quantity,Price,Amount,Currency\n"
        f"{day(395)},Everyday TFSA,Deposit,,,,7000,CAD\n"
        f"{day(345)},Everyday TFSA,Deposit,,,,7000,CAD\n"
        f"{day(35)},Everyday TFSA,Deposit,,,,1200,CAD\n"
        f"{day(34)},Everyday TFSA,Buy,XEQT.TO,30,34.62,,CAD\n"
        f"{day(33)},Everyday TFSA,Buy,ZAG.TO,,13.90,,CAD\n"
        f"{day(20)},Everyday TFSA,Dividend,VFV.TO,,,20.80,CAD\n"
        f"{day(12)},Everyday TFSA,Journal,,,,41.15,CAD\n"
        f"{day(9)},Spousal RRSP,Deposit,,,,2500,CAD\n",
        encoding="utf-8",
    )


def seed_entries(store: Store, today: date, history: dict[str, dict[str, float]]) -> None:
    """Every type of entry, an asset valued by hand, a symbol without a price, long names and an archived
    account."""

    def day(ago: int) -> str:
        return (today - timedelta(days=ago)).isoformat()

    def close(symbol: str, ago: int) -> float:
        return history[symbol][max(d for d in history[symbol] if d <= day(ago))]

    tfsa = store.add_account(
        Account(name="Everyday TFSA", type=AccountType.TFSA, institution="Wealthsimple", track_cash=True)
    ).saved_id
    joint = store.add_account(
        Account(
            name="Joint investments with Alex Example",
            type=AccountType.NONREG,
            institution="Fictional National Direct Brokerage",
        )
    ).saved_id
    old = store.add_account(Account(name="Old brokerage", type=AccountType.NONREG, archived=True)).saved_id
    store.upsert_asset(
        Asset(symbol="CABIN", kind=AssetKind.MANUAL, name="Cabin by the lake", asset_class=AssetClass.REAL_ESTATE)
    )
    kinds = TxnType
    store.add_transactions(
        [
            Transaction(tfsa, kinds.DEPOSIT, day(395), amount=24000, note="Moved over from my savings account"),
            Transaction(joint, kinds.BUY, day(392), "ENB.TO", 100, close("ENB.TO", 392), fees=9.99),
            Transaction(tfsa, kinds.BUY, day(390), "XEQT.TO", 200, close("XEQT.TO", 390)),
            Transaction(tfsa, kinds.BUY, day(388), "ZAG.TO", 1234.5678, close("ZAG.TO", 388)),
            Transaction(old, kinds.BUY, day(380), "RY.TO", 10, close("RY.TO", 380)),
            Transaction(old, kinds.DIVIDEND, day(200), "RY.TO", amount=14.8),
            Transaction(tfsa, kinds.DRIP, day(300), "XEQT.TO", 1.2345, close("XEQT.TO", 300)),
            Transaction(tfsa, kinds.ROC, day(210), "ZAG.TO", amount=61.73),
            Transaction(tfsa, kinds.SPLIT, day(150), "XEQT.TO", ratio=1.5),
            Transaction(
                joint,
                kinds.TRANSFER,
                day(120),
                "ENB.TO",
                40,
                close("ENB.TO", 120),
                currency="CAD",
                target_account_id=tfsa,
            ),
            Transaction(joint, kinds.TRANSFER, day(110), "ENB.TO", 10, currency="CAD", target_account_id=old),
            Transaction(joint, kinds.ACB_INCREASE, day(100), "ENB.TO", amount=25),
            Transaction(joint, kinds.DIVIDEND, day(95), "ENB.TO", amount=47.13),
            Transaction(joint, kinds.BUY, day(90), "CABIN", 1, 182000, note="My half, at the notary's figure"),
            Transaction(joint, kinds.VALUATION, day(60), "CABIN", price=188500),
            Transaction(joint, kinds.BUY, day(45), "NEWCO.TO", 100, 4.2, note="Private placement, not listed yet"),
            Transaction(tfsa, kinds.WITHDRAWAL, day(30), amount=500),
            Transaction(tfsa, kinds.FEE, day(20), amount=1.5),
            Transaction(tfsa, kinds.INTEREST, day(5), amount=3.21),
        ]
    )
    store.set_targets({"etf": 40, "equity": 20, "real_estate": 40})
    store.set_room("TFSA", today.year, 7000)
    store.set_room("RESP", today.year, 2500)
    store.add_watch(["RY.TO", "NEWCO.TO", "XEQT.TO", "AAPL"])
    store.add_alert(Alert(symbol="RY.TO", condition="above", threshold=205, active=False))
    store.add_alert(Alert(symbol="AAPL", condition="up_pct", threshold=5))
    store.add_alert(Alert(symbol="XEQT.TO", condition="below", threshold=33.25, note="Buy more"))


def seed_other(name: str, data: Path, config_path: Path) -> None:
    """One of OTHER_LEDGERS: nothing at all, a portfolio on its first day, one with things to put right, an
    ordinary one to show with old prices, or one with every type of entry."""
    today = date.today()
    history = price_history(today)
    data.mkdir(mode=0o700, parents=True)
    config = Config.load(config_path)
    store = Store(data / "marketpulse.db")
    try:
        if name == "empty":
            return
        if name == "entries":
            seed_entries(store, today, history)
            tracker = Tracker(store, MarketData(transport=FakeYahoo(history), store=store), config)
            run_cycle(tracker, fresh=True, notify=False, trigger=TRIGGER_APP)
            return
        days = 0 if name == "new" else 60
        start = (today - timedelta(days=days)).isoformat()
        tfsa = store.add_account(
            Account(name="Everyday TFSA", type=AccountType.TFSA, institution="Wealthsimple", track_cash=True)
        ).saved_id
        price = history["XEQT.TO"][max(d for d in history["XEQT.TO"] if d <= start)]
        entries = [
            Transaction(tfsa, TxnType.DEPOSIT, start, amount=7000),
            Transaction(tfsa, TxnType.BUY, start, "XEQT.TO", 190, price),
        ]
        if name == "problems":

            def day(ago: int) -> str:
                return (today - timedelta(days=ago)).isoformat()

            # Overdrawn, over its room, a sale of more than is held, and deposits to an account whose cash
            # isn't tracked, so what was put in isn't known. For Tax, a loss denied in part because of a
            # purchase just after it, and a move into the TFSA without the market price it needs.
            other = store.add_account(Account(name="Fictional Margin", type=AccountType.MARGIN)).saved_id
            entries += [
                Transaction(tfsa, TxnType.BUY, start, "VFV.TO", 12, 130),
                Transaction(other, TxnType.DEPOSIT, start, amount=2500),
                Transaction(other, TxnType.BUY, start, "RY.TO", 10, 170),
                Transaction(other, TxnType.BUY, start, "SHOP.TO", 10, 131.4),
                Transaction(other, TxnType.SELL, day(20), "ENB.TO", 5, 60),
                Transaction(other, TxnType.SELL, day(18), "RY.TO", 5, 158.1),
                Transaction(other, TxnType.TRANSFER, day(12), "SHOP.TO", 10, target_account_id=tfsa),
                Transaction(other, TxnType.BUY, day(8), "RY.TO", 2, 159.3),
            ]
            store.set_room("TFSA", today.year, 5000)
            store.add_alert(Alert(symbol="RY.TO", condition="above", threshold=100))
        store.add_transactions(entries)
        tracker = Tracker(store, MarketData(transport=FakeYahoo(history), store=store), config)
        if days:
            tracker.backfill()
        run_cycle(tracker, fresh=True, notify=False, trigger=TRIGGER_APP)
    finally:
        store.close()


def restamp(data: Path, providers: str, age: float = 0) -> None:
    """Mark the saved prices as just fetched, so the app shows them as current, not cached (or as fetched
    `age` seconds ago, to show that), and put back the quote provider's status from the seeding (`providers`),
    as of now. A Tax report on the last launch asked for quotes through the dead proxy, and its failure would
    show in Automation."""
    store = Store(data / "marketpulse.db")
    try:
        now = time.time()
        store.cache_quotes([replace(q, fetched_at=now - age) for q in store.all_cached_quotes().values()])
        stamp = datetime.fromtimestamp(now).isoformat(timespec="seconds")
        status = {
            name: {**fields, "last_attempt": stamp, "last_success": stamp}
            for name, fields in json.loads(providers).items()
        }
        store.set_meta(STATUS_META, json.dumps(status))
    finally:
        store.close()


def provider_status(data: Path) -> str:
    store = Store(data / "marketpulse.db")
    try:
        return store.get_meta(STATUS_META) or "{}"
    finally:
        store.close()


def run(*args: str | Path, **kwargs: Any) -> subprocess.CompletedProcess:
    kwargs.setdefault("check", True)
    kwargs.setdefault("capture_output", not kwargs["check"])  # a check's output only matters when it fails
    return subprocess.run([str(a) for a in args], **kwargs)


def backend_running() -> bool:
    return run("pgrep", "-f", "MarketPulse.app/Contents/Resources/backend/bin", check=False).returncode == 0


def wait_for_backend(timeout: float = 60, quiet: float = 0.0) -> None:
    """Until no CLI the app started is running, and none has for `quiet` seconds: at launch the app
    reads the ledger, then refreshes; after it quits, one may still be writing to the scratch folder."""
    deadline = time.monotonic() + timeout
    idle = time.monotonic()
    while time.monotonic() < deadline:
        if backend_running():
            idle = time.monotonic()
        elif time.monotonic() - idle >= quiet:
            return
        time.sleep(0.1)


def size_arg(text: str) -> str:
    if not re.fullmatch(r"\d{3,4}x\d{3,4}", text):
        raise argparse.ArgumentTypeError(f"{text!r} isn't WIDTHxHEIGHT in points, e.g. 1440x900")
    return text


class Shooter:
    """Drives one running copy of the app and saves its window."""

    def __init__(self, driver: Path, pid: int, out: Path, debug: bool, words: dict[str, str] | None = None):
        self.driver, self.pid, self.out, self.debug = driver, pid, out, debug
        self.words = words or {}  # the app's language, by the English that the steps are written in
        self.rows: list[dict[str, str]] = []

    def drive(self, *args: str, check: bool = True) -> str:
        if args[0] == "workspace":
            args = (*args, "Workspace")
        if self.words and args[0] not in ("key", "type"):
            command, *labels = args
            words = [arg if arg in ("up", "down") else translated(arg, self.words) for arg in labels]
            if command == "menu":
                words = [SYSTEM_MENUS.get(label, word) for label, word in zip(labels, words, strict=True)]
            args = (command, *words)
        done = run(self.driver, str(self.pid), *args, check=False, capture_output=True, text=True, timeout=90)
        output = done.stdout.strip()
        if done.returncode != 0 and check:
            why, _, tree = output.partition("\n")
            raise RuntimeError(f"drive_app {' '.join(args)} failed ({done.returncode}): {why}\n{tree[-3000:]}")
        if self.debug or done.returncode != 0:
            print(f"  drive_app {' '.join(args)}: {output.splitlines()[-1] if output else '(no output)'}", flush=True)
        return output

    def settle(self) -> str:
        """What kept changing, or "" once the app is still."""
        settled = self.drive("settle", check=False)
        return "" if settled.endswith("Settled") else settled.splitlines()[-1].removeprefix("WARNING: ")

    def play(self, steps: list[str], *, check: bool = True) -> None:
        before = ""
        for step in steps:
            command, *args = shlex.split(step)
            if command in BLIND and not (command == "type" and before == "focus"):
                self.settle()
            self.drive(command, *args, check=check)
            before = command

    def capture(self, name: str, target: str, **row: str) -> None:
        path = self.out / f"{name}.png"
        path.unlink(missing_ok=True)  # from an earlier run into the same folder
        note = self.settle()
        time.sleep(0.3)  # what fades in is in the accessibility tree from its start
        try:
            number = self.drive("window-id", *([target] if target else [])).splitlines()[-1]
            run("screencapture", "-x", "-o", f"-l{number}", path, capture_output=True, timeout=30)
        except (RuntimeError, subprocess.SubprocessError) as e:
            self.missed(name, f"{note}; {e}".strip("; "), **row)
        else:
            print(f"Saved {path.name}" + (f" ({note})" if note else ""), flush=True)
            self.rows.append({"file": path.name, "note": note, **row})

    def missed(self, name: str, why: str, **row: str) -> None:
        (self.out / f"{name}.png").unlink(missing_ok=True)  # setup can fail before capture runs
        print(f"FAILED {name}: {why}", flush=True)
        self.rows.append({"file": "", "note": f"not captured: {why.splitlines()[0]}", **row})


def french() -> dict[str, str]:
    """The app's own translations."""
    strings = ROOT / "macos" / "MarketPulseBar" / "Localization" / "fr.lproj" / "Localizable.strings"
    text = r'"((?:[^"\\]|\\.)*)"'
    pairs = re.findall(f"^{text} = {text};", strings.read_text(encoding="utf-8"), re.MULTILINE)
    return dict(pairs)


def translated(label: str, words: dict[str, str]) -> str:
    """What the app calls the control that a step names in English, by its whole label or the start of it."""
    if label in words:
        return words[label]
    if ", " in label:  # a row, as VoiceOver reads it
        return ", ".join(translated(part, words) for part in label.split(", "))
    for english, french in words.items():
        start, hole, end = english.partition("%@")
        if not start or not hole or "%@" in end:
            continue
        if label == start.strip():
            return french.split("%@")[0].strip()
        if end and label.startswith(start) and label.endswith(end):
            return translated(label.removeprefix(start).removesuffix(end), words).join(french.split("%@"))
    return label


def chosen(states: list[State], every: bool) -> list[State]:
    return states if every else [replace(state, widths=(state.usual,)) for state in states if state.usual]


def shoot(
    app: Path,
    out: Path,
    appearances: list[str],
    sizes: list[str],
    display: str | None,
    debug: bool,
    language: str = "en",
    every: bool = False,
) -> list[dict[str, str]]:
    binary = app / "Contents" / "MacOS" / "MarketPulseBar"
    cli = app / "Contents" / "Resources" / "backend" / "bin" / "marketpulse"
    rows: list[dict[str, str]] = []
    with tempfile.TemporaryDirectory(prefix="marketpulse-screenshots-") as tmp:
        scratch = Path(tmp)
        data, config = scratch / "data", scratch / "config.toml"
        started = time.monotonic()
        seed(data, config)
        write_csv(scratch / BROKER_CSV)
        # Which appearance, ledger, sizes, workspaces and states each launch is for.
        runs = [(appearance, data, sizes, WORKSPACES, chosen(STATES, every)) for appearance in appearances]
        for name, states in OTHER_LEDGERS.items():
            if not (states := chosen(states, every)):
                continue
            seed_other(name, scratch / name, config)
            asked = {width for state in states for width in state.widths}
            wanted = [size for size in sizes if int(size.split("x")[0]) in asked] or sizes[1:2] or sizes
            runs.append((appearances[0], scratch / name, wanted, [], states))
        providers = {folder: provider_status(folder) for _, folder, *_ in runs}
        print(f"Seeded the fictional ledgers in {time.monotonic() - started:.1f} s", flush=True)
        feed = scratch / "update-feed.json"  # the update check reads this instead of GitHub
        feed.write_text(json.dumps({"tag_name": f"v{__version__}", "prerelease": False, "draft": False}))
        wrapper = scratch / "marketpulse"
        wrapper.write_text(
            "#!/bin/sh\n"
            "# The app's refresh reads the prices saved on this computer; every other command runs as is.\n"
            'if [ "$1 $2" = "desktop snapshot" ]; then\n'
            "  for argument; do\n"
            "    shift\n"
            '    [ "$argument" = --fresh ] && argument=--cached\n'
            '    set -- "$@" "$argument"\n'
            "  done\n"
            "fi\n"
            f'exec {shlex.quote(str(cli))} "$@"\n'
        )
        wrapper.chmod(0o755)
        env = {
            "PATH": "/usr/bin:/bin",
            "HOME": os.environ["HOME"],
            "MARKETPULSE_CONFIG": str(config),
            "MARKETPULSE_UPDATE_FEED": str(feed),
            "MARKETPULSE_CLI": str(wrapper),
            "NO_COLOR": "1",
            **dict.fromkeys(PROXIES, NOWHERE),
        }
        driver = scratch / "drive_app"
        run("swiftc", "-O", ROOT / "scripts" / "drive_app.swift", "-o", driver)
        saved = scratch / "defaults.plist"
        domains = run("defaults", "domains", capture_output=True, text=True).stdout.strip().split(", ")
        had_defaults = BUNDLE_ID in domains
        if had_defaults:
            run("defaults", "export", BUNDLE_ID, saved)  # stops here, before launch, if it can't be saved
        screen = Shooter(driver, 0, out, debug)  # `display` and `screen` need no app
        before = ""
        try:
            if display:  # at the screen's own size if it can't switch
                switched = screen.drive("display", *display.split("x"), check=False)
                before = m.group(1) if (m := re.search(r"was (\d+x\d+)", switched)) else ""
                print(switched, flush=True)
            print(screen.drive("screen", check=False), flush=True)
            for appearance, folder, asked, workspaces, states in runs:
                # A clean slate each launch: no remembered window frame, this appearance, no update check.
                run("defaults", "delete", BUNDLE_ID, check=False, capture_output=True)
                run("defaults", "write", BUNDLE_ID, "appearance", "-string", appearance)
                run("defaults", "write", BUNDLE_ID, "checkForUpdates", "-bool", "false")
                run("defaults", "write", BUNDLE_ID, "hotKeyEnabled", "-bool", "false")
                run("defaults", "write", BUNDLE_ID, "refreshSeconds", "-int", "300")  # none during the run
                restamp(folder, providers[folder], age=86_400 if folder.name == "offline" else 0)
                # With Canadian number formats, and scroll bars that show only while scrolling, as on a Mac
                # with a trackpad, for this process only.
                command = [str(binary), "-AppleLanguages", f"({language})", "-AppleLocale", f"{language}_CA"]
                command += ["-AppleShowScrollBars", "WhenScrolling"]
                process = subprocess.Popen(command, env={**env, "MARKETPULSE_DATA": str(folder)}, cwd="/")
                shooter = Shooter(driver, process.pid, out, debug, french() if language == "fr" else None)
                try:
                    shooter.settle()  # the window is up
                    wait_for_backend(quiet=1.0)  # and has shown the ledger, then refreshed
                    for size in asked:
                        width, height = size.split("x")
                        got = shooter.drive("resize", width, height).splitlines()[-1]
                        window = m.group(1) if (m := re.search(r"(\d+x\d+)", got)) else "?"
                        print(f"{appearance} {size}: {got}", flush=True)
                        # Off the line: the last launch can have left the pointer where this window opened.
                        shooter.drive("hover", "0", "0")
                        meta = {"appearance": appearance, "asked": size, "window": window}
                        for workspace in workspaces:
                            shooter.drive("workspace", workspace)
                            shooter.capture(f"{appearance}-{width}-{workspace.lower()}", "", view=workspace, **meta)
                            if debug and workspace == WORKSPACES[0]:
                                run("screencapture", "-x", out / f"debug-screen-{appearance}-{width}.png")
                        for state in states:
                            if int(width) not in (state.widths or (int(asked[-1].split("x")[0]),)):
                                continue
                            if state.once and appearance != appearances[0]:
                                continue
                            name = f"{appearance}-{width}-{state.name}"
                            try:
                                shooter.play(
                                    [step.replace(BROKER_CSV, str(scratch / BROKER_CSV)) for step in state.steps]
                                )
                            except RuntimeError as e:
                                # The next ones may still work.
                                shooter.missed(name, str(e), view=state.name, **meta)
                            else:
                                target = state.window or (
                                    "sheet" if state.sheet else "popover" if state.popover else ""
                                )
                                shooter.capture(name, target, view=state.name, **meta)
                            if state.back:
                                shooter.play(state.back, check=False)
                                shooter.settle()
                except (RuntimeError, subprocess.SubprocessError) as e:
                    print(f"FAILED in {appearance}: {e}", flush=True)
                finally:
                    rows += shooter.rows
                    process.terminate()
                    try:
                        process.wait(timeout=15)
                    except subprocess.TimeoutExpired:
                        process.kill()
                    wait_for_backend()
        finally:
            if before and before != display:
                print(screen.drive("display", *before.split("x"), check=False), flush=True)
            if had_defaults:
                run("defaults", "import", BUNDLE_ID, saved)
            else:
                run("defaults", "delete", BUNDLE_ID, check=False, capture_output=True)
    return rows


def write_index(out: Path, rows: list[dict[str, str]], seconds: float) -> None:
    lines = [
        "# MarketPulse app screenshots",
        "",
        f"MarketPulse {__version__}, {datetime.now().isoformat(timespec='minutes')}, "
        f"{len([r for r in rows if r['file']])} of {len(rows)} saved in {seconds:.0f} s. "
        "A fictional ledger, offline; scripts/screenshot_app.py says how they're made.",
        "",
        "| File | Appearance | Asked for | Window got | View | Note |",
        "| --- | --- | --- | --- | --- | --- |",
    ]
    for r in rows:
        file = f"[{r['file']}]({r['file']})" if r["file"] else "(none)"
        note = r["note"].replace("|", "/").replace("\n", " ")
        lines.append(f"| {file} | {r['appearance']} | {r['asked']} | {r['window']} | {r['view']} | {note} |")
    (out / "index.md").write_text("\n".join(lines) + "\n", encoding="utf-8")


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument("--app", type=Path, help="The MarketPulse.app that build_app.py produced.")
    parser.add_argument("--out", type=Path, help="Where to save the PNGs and index.md (created if missing).")
    parser.add_argument("--all", action="store_true", help="Every state in STATES, not only the usual ones.")
    parser.add_argument("--appearance", nargs="+", choices=APPEARANCES, default=APPEARANCES)
    parser.add_argument("--size", nargs="+", type=size_arg, default=SIZES, help="Window sizes in points.")
    parser.add_argument("--language", choices=["en", "fr"], default="en", help="The app's language.")
    parser.add_argument(
        "--display",
        type=size_arg,
        metavar="WxH",
        help="Switch the main display to this mode for the run, and back afterwards. CI's screen is 1024x768.",
    )
    parser.add_argument("--debug", action="store_true", help="Also save the whole screen, and log every step.")
    parser.add_argument("--seed-only", type=Path, metavar="DIR", help="Only seed a scratch ledger, in a new folder.")
    args = parser.parse_args()
    widths = [size.split("x")[0] for size in args.size]
    if len(set(widths)) != len(widths):
        parser.error("Give each --size its own width: the files are named by it.")
    if args.seed_only:
        # Never an existing folder, or a link to one: it could hold a real config.toml or ledger.
        if args.seed_only.exists() or args.seed_only.is_symlink():
            raise SystemExit(f"{args.seed_only} already exists. Choose a new folder for the scratch ledger.")
        args.seed_only.mkdir(mode=0o700, parents=True)
        seed(args.seed_only / "data", args.seed_only / "config.toml")
        print(f"Seeded {args.seed_only}")
        return
    if sys.platform != "darwin":
        raise SystemExit("Screenshots of the app need macOS.")
    if not (args.app and args.out):
        parser.error("--app and --out are required.")
    app: Path = args.app.resolve()
    if not (app / "Contents" / "MacOS" / "MarketPulseBar").is_file():
        raise SystemExit(f"{app} isn't a packaged MarketPulse.app.")
    if not (app / "Contents" / "Resources" / "backend" / "bin" / "marketpulse").is_file():
        raise SystemExit(f"{app} has no bundled backend; build it with scripts/build_app.py.")
    if run("pgrep", "-f", "MarketPulse.app/Contents/MacOS/", check=False, capture_output=True).returncode == 0:
        raise SystemExit("Quit MarketPulse first: this launches its own copy of the app.")
    out: Path = args.out.resolve()
    out.mkdir(parents=True, exist_ok=True)
    started = time.monotonic()
    rows = shoot(app, out, args.appearance, args.size, args.display, args.debug, args.language, args.all)
    seconds = time.monotonic() - started
    write_index(out, rows, seconds)
    saved = len([r for r in rows if r["file"]])
    print(f"Saved {saved} of {len(rows)} screenshots in {seconds:.0f} s; see {out / 'index.md'}")
    if not saved:
        raise SystemExit(1)


if __name__ == "__main__":
    main()
