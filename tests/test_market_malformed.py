"""Replies Yahoo (or whatever answered for it) can send that aren't usable quotes: the symbol is
reported, the last saved price stands in marked stale, and no refresh ever crashes or values them."""

from __future__ import annotations

import copy
import json
import random
import sqlite3
import threading

import pytest

from marketpulse import market as market_mod
from marketpulse.automation import run_cycle
from marketpulse.market import FALLBACK_META, SEARCH_URL, SPARK_URL, CurlTransport, MarketData, MarketError
from marketpulse.models import Account, Alert, Quote, Transaction, TxnType
from marketpulse.providers import AlphaVantage

NAN, INF = float("nan"), float("inf")


class Replies:
    """A transport answering every request with one fixed payload."""

    def __init__(self, payload):
        self.payload = payload
        self.calls = 0

    def get_json(self, url, params):
        self.calls += 1
        return copy.deepcopy(self.payload)


def spark(*items):
    return {"spark": {"result": list(items), "error": None}}


def item(symbol, price=100.0, *, closes=(99.0, 100.0), **meta):
    meta = {"symbol": symbol, "regularMarketPrice": price, "previousClose": 99.0, "currency": "CAD", **meta}
    return {"symbol": symbol, "response": [{"meta": meta, "indicators": {"quote": [{"close": list(closes)}]}}]}


def chart(closes, *, stamps=None, **result):
    stamps = [1704200400 + 86400 * i for i in range(len(closes))] if stamps is None else stamps
    body = {"meta": {"currency": "CAD"}, "timestamp": stamps, "indicators": {"quote": [{"close": closes}]}, **result}
    return {"chart": {"result": [body], "error": None}}


# ── quotes ────────────────────────────────────────────────────────────────────


@pytest.mark.parametrize("price", [NAN, INF, -INF, 0, 0.0, -5, "n/a", True, [1], {}])
def test_an_unusable_price_is_reported_and_the_saved_one_used(store, price):
    store.cache_quotes([Quote("BAD.TO", 50.0, 49.0, currency="CAD", fetched_at=1.0)])
    reply = Replies(spark(item("BAD.TO", price), item("NEW.TO", price), item("GOOD.TO")))
    market = MarketData(reply, store)
    quotes, errors = market.quotes(["BAD.TO", "NEW.TO", "GOOD.TO"])
    assert quotes["GOOD.TO"].price == 100 and not quotes["GOOD.TO"].stale
    assert quotes["BAD.TO"].price == 50 and quotes["BAD.TO"].stale
    assert set(errors) == {"NEW.TO"} and "no usable price" in errors["NEW.TO"]
    # Yahoo did answer: one bad symbol isn't an outage.
    assert market.provider_status()[0].ok is True


@pytest.mark.parametrize(
    "broken",
    [
        None,
        "text",
        7,
        {"symbol": "BAD.TO", "response": "oops"},
        {"symbol": "BAD.TO", "response": {"meta": {}}},
        {"symbol": "BAD.TO", "response": ["oops"]},
        {"symbol": "BAD.TO", "response": [{"meta": "oops"}]},
        {"symbol": "BAD.TO", "response": [{"meta": {"regularMarketPrice": 5}, "indicators": []}]},
        {"symbol": ["BAD.TO"], "response": [{"meta": {"regularMarketPrice": 5}}]},
    ],
)
def test_one_malformed_entry_does_not_lose_the_other_symbols(broken):
    quotes, errors = MarketData(Replies(spark(broken, item("GOOD.TO")))).quotes(["BAD.TO", "GOOD.TO"])
    assert quotes["GOOD.TO"].price == 100
    assert "BAD.TO" in quotes or "BAD.TO" in errors


def test_malformed_details_are_dropped_and_the_price_kept():
    entry = item(
        "ODD.TO",
        closes=[1.0, None, NAN, "x", 2.0],
        previousClose=NAN,
        longName={"en": "Odd"},
        shortName="Odd Inc.",
        regularMarketDayHigh="high",
        regularMarketDayLow=INF,
        regularMarketVolume=NAN,
        fiftyTwoWeekHigh=[],
        regularMarketTime="yesterday",
        currentTradingPeriod={"regular": {"start": "09:30", "end": None}, "pre": 4},
        instrumentType=9,
    )
    q = MarketData(Replies(spark(entry))).quote("ODD.TO")
    assert (q.price, q.prev_close, q.change) == (100, 100, 0)  # no day change, rather than a wrong one
    assert (q.name, q.instrument_type, q.intraday) == ("Odd Inc.", "", [1.0, 2.0])
    assert (q.day_high, q.day_low, q.volume, q.week52_high, q.market_time) == (None, None, None, None, None)
    json.dumps(vars(q), allow_nan=False)


def test_a_listing_sent_without_a_currency_is_not_assumed_to_be_in_us_dollars():
    quotes, _ = MarketData(Replies(spark(item("XEQT.TO", currency=None), item("AAPL", currency=None)))).quotes(
        ["XEQT.TO", "AAPL"]
    )
    assert quotes["XEQT.TO"].currency == "CAD" and quotes["AAPL"].currency == "USD"


@pytest.mark.parametrize(
    "payload",
    [
        None,
        [],
        "<html>",
        {},
        {"spark": None},
        {"spark": "oops"},
        {"spark": {"result": None, "error": None}},
        {"spark": {"result": {}, "error": "rate limited"}},
        # What a 401 carries: an error under another root, not an answer about the symbols.
        {"finance": {"result": None, "error": {"code": "Unauthorized", "description": "Invalid Crumb"}}},
        {"spark": {"result": None, "error": {"code": "Internal", "description": "try later"}}},
    ],
)
def test_a_reply_that_is_not_an_answer_falls_back_to_saved_prices(store, payload):
    store.cache_quotes([Quote("AAPL", 190.0, 189.0, fetched_at=1.0)])
    market = MarketData(Replies(payload), store)
    quotes, errors = market.quotes(["AAPL", "MSFT"])
    assert quotes["AAPL"].stale and quotes["AAPL"].price == 190
    assert set(errors) == {"MSFT"} and errors["MSFT"] != "symbol not found"
    assert market.provider_status()[0].ok is False


def test_yahoo_knowing_none_of_the_symbols_is_not_an_outage(store):
    error = {"code": "Not Found", "description": "No data found for spark symbols"}
    market = MarketData(Replies({"spark": {"result": None, "error": error}}), store)
    assert market.quotes(["NOPE"]) == ({}, {"NOPE": "symbol not found"})
    assert market.provider_status()[0].ok is True


@pytest.mark.parametrize("price", [NAN, 0.0, -1.0])
def test_an_unusable_price_never_reaches_net_worth_alerts_or_history(tracker, fake, notifications, price):
    account = tracker.store.add_account(Account(name="Fictional"))
    tracker.store.add_transaction(
        Transaction(account.saved_id, TxnType.BUY, "2025-01-02", "XEQT.TO", 10, 30.0, currency="CAD")
    )
    tracker.store.add_alert(Alert("XEQT.TO", "below", 35))
    run_cycle(tracker, fresh=True)
    day = tracker.store.latest_snapshot()
    fake.set_quote("XEQT.TO", price, 40.5, "CAD")
    cycle = run_cycle(tracker, fresh=True)
    assert cycle.view.net_worth == pytest.approx(400)  # the last good price, marked stale
    assert cycle.report["stale"] is True and cycle.report["fired"] == [] and notifications == []
    assert tracker.store.latest_snapshot() == day


# ── history, dividends, search ────────────────────────────────────────────────


def test_history_skips_unusable_bars():
    reply = chart([1.0, NAN, "x", None, 2.0, 3.0, 4.0], stamps=[1704200400, 1, 2, 3, None, 1e30, 1704286800])
    reply["chart"]["result"][0]["indicators"]["quote"][0].update(open=[NAN], high="oops", low=None, volume=[NAN, 5])
    reply["chart"]["result"][0]["meta"]["gmtoffset"] = INF
    bars = MarketData(Replies(reply)).history("ODD.TO", "1mo")
    assert [(b.date, b.open, b.high, b.low, b.close, b.volume) for b in bars] == [
        ("2024-01-02", 1, 1, 1, 1, 0),
        ("2024-01-03", 4, 4, 4, 4, 0),
    ]
    assert bars[0].local().utcoffset().total_seconds() == 0


def test_closes_used_for_valuation_are_positive_but_charts_show_what_was_traded():
    # CL=F really settled below zero in April 2020; a holding or an exchange rate never does.
    market = MarketData(Replies(chart([18.0, -37.0, 0.0, 10.0])))
    assert [b.close for b in market.history("CL=F", "1mo")] == [18, -37, 0, 10]
    closes, _ = market.daily_closes("CL=F", "2024-01-01")
    assert list(closes.values()) == [18, 10]


@pytest.mark.parametrize(
    "payload",
    [
        None,
        [],
        {"chart": "oops"},
        {"chart": {"result": "oops", "error": None}},
        {"chart": {"result": ["oops"], "error": None}},
        {"chart": {"result": {}, "error": None}},
        {"chart": {"error": "oops"}},
    ],
)
def test_malformed_history_is_a_market_error(payload):
    market = MarketData(Replies(payload))
    for ask in (
        lambda: market.history("AAPL", "1mo"),
        lambda: market.daily_closes("AAPL", "2024-01-01"),
        lambda: market.dividends("AAPL"),
    ):
        with pytest.raises(MarketError):
            ask()


def test_malformed_dividends_are_skipped():
    day = 1704200400
    events = [
        {"date": day, "amount": 0.25},
        None,
        {"date": day},
        {"date": "x", "amount": 1},
        {"date": day, "amount": NAN},
    ]
    reply = chart([1.0], events={"dividends": {str(i): e for i, e in enumerate(events)}})
    assert MarketData(Replies(reply)).dividends("ODD.TO") == [("2024-01-02", 0.25)]
    for odd in ({"dividends": []}, {"dividends": "x"}, [], "x"):
        assert MarketData(Replies(chart([1.0], events=odd))).dividends("ODD.TO") == []


def test_search_skips_malformed_rows_and_reports_a_refusal():
    rows = [None, "x", {"symbol": 5}, {"symbol": "ENB.TO", "longname": 4, "shortname": "Enbridge", "exchDisp": []}]
    (found,) = MarketData(Replies({"quotes": rows})).search("enbridge")
    assert (found.symbol, found.name, found.exchange, found.type) == ("ENB.TO", "Enbridge", "", "")
    refusal = {"finance": {"result": None, "error": {"code": "Unauthorized", "description": "Invalid Crumb"}}}
    with pytest.raises(MarketError, match="Invalid Crumb"):  # not "no matches"
        MarketData(Replies(refusal)).search("enbridge")
    for odd in (None, [], {"quotes": "x"}):
        with pytest.raises(MarketError):
            MarketData(Replies(odd)).search("enbridge")


def _mutations(payload, rng, n):
    """`n` copies of `payload`, each with one randomly chosen value replaced or removed."""
    junk = [None, "x", "", 0, -1, NAN, INF, 1e300, True, [], {}, [None], {"a": 1}]

    def paths(node, at=()):
        yield at
        children = node.items() if isinstance(node, dict) else enumerate(node) if isinstance(node, list) else ()
        for key, child in children:
            yield from paths(child, (*at, key))

    every = list(paths(payload))[1:]
    for _ in range(n):
        out = copy.deepcopy(payload)
        *parents, key = rng.choice(every)
        node = out
        for step in parents:
            node = node[step]
        if isinstance(node, dict) and rng.random() < 0.2:
            del node[key]
        else:
            node[key] = rng.choice(junk)
        yield out


def test_no_single_wrong_value_can_crash_a_lookup():
    rng = random.Random(20261220)
    quote_reply = spark(item("AAA.TO", currentTradingPeriod={"regular": {"start": 1, "end": 2}}), item("BBB.TO"))
    for payload in _mutations(quote_reply, rng, 600):
        quotes, errors = MarketData(Replies(payload)).quotes(["AAA.TO", "BBB.TO"])
        assert quotes.keys() | errors.keys() == {"AAA.TO", "BBB.TO"}, payload
        json.dumps([vars(q) for q in quotes.values()], allow_nan=False)
        assert all(q.price > 0 and q.prev_close > 0 for q in quotes.values()), payload
    history = chart([1.0, 2.0], events={"dividends": {"1": {"date": 1704200400, "amount": 0.2}}})
    for payload in _mutations(history, rng, 600):
        market = MarketData(Replies(payload))
        for ask in (
            lambda m: m.history("A", "1y"),
            lambda m: m.daily_closes("A", "2024-01-01"),
            lambda m: m.dividends("A"),
        ):
            try:
                got = ask(market)
            except MarketError:
                continue
            if isinstance(got, list) and got and not isinstance(got[0], tuple):
                assert all(b.date and b.local() for b in got)


# ── the transport ─────────────────────────────────────────────────────────────


class Clock:
    """Stands in for `time` in market.py: sleeping moves it on at once."""

    def __init__(self):
        self.now = 1000.0

    def monotonic(self):
        return self.now

    def time(self):
        return 1.8e9 + self.now

    def sleep(self, seconds):
        self.now += seconds


class Response:
    def __init__(self, status=200, body=None, headers=None):
        self.status_code = status
        self.body = body
        self.headers = headers or {}

    def json(self):
        if self.body is None:
            raise ValueError("not JSON")
        return self.body


class Server:
    """A curl session whose answers come from `reply(timeout)`, which may raise or use up time."""

    def __init__(self, reply):
        self.reply = reply
        self.timeouts = []

    def get(self, url, *, params, headers, timeout=10.0):  # the session's own default
        self.timeouts.append(timeout)
        return self.reply(timeout)


@pytest.fixture
def clock(monkeypatch):
    clock = Clock()
    monkeypatch.setattr(market_mod, "time", clock)
    return clock


def connect(monkeypatch, reply, **options):
    transport, server = CurlTransport(**options), Server(reply)
    monkeypatch.setattr(transport, "_session", lambda: server)
    return transport, server


def black_hole(clock):
    def hang(timeout):
        clock.sleep(timeout)
        raise TimeoutError("timed out")

    return hang


def test_an_unanswered_request_has_a_total_budget(monkeypatch, clock):
    transport, server = connect(monkeypatch, black_hole(clock))
    start = clock.now
    with pytest.raises(MarketError, match="network error"):
        transport.get_json(SPARK_URL, {})
    assert clock.now - start <= market_mod.REQUEST_BUDGET <= 15
    assert len(server.timeouts) == 2  # it still retries once


def test_the_rest_of_a_refresh_does_not_wait_out_the_same_outage(monkeypatch, clock):
    transport, server = connect(monkeypatch, black_hole(clock))
    market = MarketData(transport)
    start = clock.now
    # What one TUI refresh asks for: holdings, exchange rates, the market strip, watchlist, alerts.
    for symbols in (["AAPL"], ["USDCAD=X"], ["^GSPC"], ["NVDA"], ["MSFT"]):
        _, errors = market.quotes(symbols, use_cache=False)
        assert "network error" in errors[symbols[0]]
    assert clock.now - start < 30  # five times 31 s before
    # Back online, the next request gets through and the full retries return.
    server.reply = lambda timeout: Response(body=spark(item("AAPL")))
    assert market.quotes(["AAPL"], use_cache=False)[0]["AAPL"].price == 100
    server.reply, server.timeouts = black_hole(clock), []
    market.quotes(["AAPL"], use_cache=False)
    assert len(server.timeouts) == 2


@pytest.mark.parametrize("header", ["2", " 2 "])
def test_retry_after_is_waited_for_when_it_fits(monkeypatch, clock, header):
    answers = [Response(429, headers={"Retry-After": header}), Response(body={"ok": 1})]
    transport, _ = connect(monkeypatch, lambda timeout: answers.pop(0))
    start = clock.now
    assert transport.get_json(SPARK_URL, {}) == {"ok": 1}
    assert clock.now - start == pytest.approx(2)


def test_a_long_retry_after_stops_the_retries(monkeypatch, clock):
    transport, server = connect(monkeypatch, lambda timeout: Response(429, headers={"Retry-After": "120"}))
    start = clock.now
    with pytest.raises(MarketError, match="HTTP 429"):
        transport.get_json(SPARK_URL, {})
    assert len(server.timeouts) == 1 and clock.now == start


@pytest.mark.parametrize("header", ["soon", "-5", "nan", "Wed, 21 Oct 2026 07:28:00 GMT"])
def test_an_unreadable_retry_after_uses_the_usual_backoff(monkeypatch, clock, header):
    transport, server = connect(monkeypatch, lambda timeout: Response(429, headers={"Retry-After": header}))
    with pytest.raises(MarketError, match="HTTP 429"):
        transport.get_json(SPARK_URL, {})
    assert len(server.timeouts) == 3


def test_an_error_page_that_is_json_but_not_an_object_reports_the_status(monkeypatch, clock):
    transport, _ = connect(monkeypatch, lambda timeout: Response(403, body="Forbidden"))
    with pytest.raises(MarketError, match="HTTP 403"):
        transport.get_json(SEARCH_URL, {})


# ── one shared instance, several threads ──────────────────────────────────────


def test_answers_for_one_refresh_are_not_lost_to_another_thread(fake):
    market = MarketData(fake)
    with market.asked_once(["AAPL"]):
        other = threading.Thread(target=lambda: market.asked_once(["XEQT.TO"]).__enter__())
        other.start()
        other.join()
        asked = len(fake.calls)
        assert market.quotes(["AAPL"], use_cache=False)[0]["AAPL"].price == 200
        assert len(fake.calls) == asked  # answered from what this refresh already asked


# ── saving what was fetched is optional ───────────────────────────────────────


def test_prices_still_arrive_when_they_cannot_be_saved(store, fake):
    store._conn.execute("PRAGMA query_only = ON")  # every write fails, as on a full or read-only disk
    quotes, errors = MarketData(fake, store).quotes(["AAPL"])
    assert quotes["AAPL"].price == 200 and not quotes["AAPL"].stale and errors == {}


def test_prices_still_arrive_while_another_process_holds_the_ledger(store, fake):
    store._conn.execute("PRAGMA busy_timeout = 0")
    writer = sqlite3.connect(store.path, isolation_level=None)
    writer.execute("BEGIN IMMEDIATE")
    try:
        assert MarketData(fake, store).quotes(["AAPL"])[0]["AAPL"].price == 200
    finally:
        writer.rollback()
        writer.close()


# ── the fallback provider ─────────────────────────────────────────────────────


@pytest.mark.parametrize("price", ["nan", "inf", "0.0000", "-3", "", None, []])
def test_alpha_vantage_prices_must_be_usable(price):
    listing = AlphaVantage("k", Replies({"Global Quote": {"05. price": price}}))
    assert listing.quotes(["SHOP.TO"]) == ({}, {"SHOP.TO": "symbol not found"})
    rate = AlphaVantage("k", Replies({"Realtime Currency Exchange Rate": {"5. Exchange Rate": price}}))
    assert rate.quotes(["USDCAD=X"]) == ({}, {"USDCAD=X": "symbol not found"})


def test_alpha_vantage_drops_malformed_details():
    row = {"05. price": "10", "08. previous close": "nan", "06. volume": "inf", "03. high": "nan"}
    row["07. latest trading day"] = None
    q = AlphaVantage("k", Replies({"Global Quote": row})).quotes(["SHOP.TO"])[0]["SHOP.TO"]
    assert (q.price, q.prev_close, q.volume, q.day_high, q.market_time) == (10, 10, None, None, None)


@pytest.mark.parametrize("payload", [{}, {"message": "Forbidden"}, {"Global Quote": "x"}, {"Global Quote": ["x"]}])
def test_an_alpha_vantage_refusal_is_not_an_unknown_symbol(payload):
    with pytest.raises(MarketError, match="invalid response from Alpha Vantage"):
        AlphaVantage("k", Replies(payload)).quotes(["SHOP.TO"])


@pytest.mark.parametrize("used", ["three", None, [], -4])
def test_a_damaged_fallback_budget_is_started_again(store, fake, used):
    from datetime import date

    class Stub:
        name, label, batch_limit, min_interval, daily_limit = "stub", "Stub", 2, 900.0, 5

        def covers(self, symbol):
            return True

        def quotes(self, symbols):
            return {s: Quote(s, 5.0, 5.0, fetched_at=1.0) for s in symbols}, {}

    fake.offline = True
    day = date.today().isoformat()
    store.set_meta(FALLBACK_META, json.dumps({"last": 0, "day": day, "used": used}))
    assert MarketData(fake, store, Stub()).quotes(["AAPL"])[0]["AAPL"].price == 5
    # An attempt recorded while the computer's clock was ahead doesn't block the fallback until then.
    store.set_meta(FALLBACK_META, json.dumps({"last": 4e9, "day": day, "used": 0}))
    assert MarketData(fake, store, Stub()).quotes(["MSFT"])[0]["MSFT"].price == 5
