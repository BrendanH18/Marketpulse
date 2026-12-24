"""Market data from Yahoo Finance, without yfinance or pandas.

Yahoo rejects non-browser TLS fingerprints (plain httpx/curl get HTTP 429),
so requests go through curl_cffi with Chrome impersonation. Quotes use the
batch `spark` endpoint (20 symbols per call, includes intraday closes for
sparklines); history, dividends and search use `chart` and `search`.

When Yahoo can't be reached, quotes come from an optional fallback provider
(`providers.py`, enabled by a key the user supplies), then from the offline
cache marked stale. History, dividends and search are Yahoo only.
"""

from __future__ import annotations

import json
import math
import sqlite3
import threading
import time
from collections.abc import Iterable, Iterator
from contextlib import contextmanager, nullcontext, suppress
from dataclasses import dataclass
from datetime import UTC, date, datetime
from typing import TYPE_CHECKING, Any, Protocol

from .models import Bar, FxRates, Quote, guess_currency

if TYPE_CHECKING:
    from .db import Store

CHART_URL = "https://query1.finance.yahoo.com/v8/finance/chart/{symbol}"
SPARK_URL = "https://query1.finance.yahoo.com/v7/finance/spark"
SEARCH_URL = "https://query2.finance.yahoo.com/v1/finance/search"
SPARK_LIMIT = 20
QUOTE_TTL = 15.0
PRIMARY = "yahoo"
PRIMARY_LABEL = "Yahoo Finance"
INVALID_REPLY = f"invalid response from {PRIMARY_LABEL}"
NO_PRICE = f"no usable price from {PRIMARY_LABEL}"  # it answered, but not with a price
# A cached price younger than this is good enough while Yahoo is down: the fallback's free
# tier has few calls a day, so it's saved for prices that are missing or getting old.
FALLBACK_AFTER = 3600.0
# How old a saved price can be and still read as current in `CachedMarket`: twice the app's
# longest refresh interval.
SAVED_PRICE_CURRENT = 600.0
# Seconds one request may take, its retries included. An unanswered one is remembered for
# OUTAGE_MEMORY seconds, and until then each request gets one attempt of OUTAGE_TIMEOUT: a refresh
# makes several, and would otherwise wait out the same outage in each.
REQUEST_BUDGET = 15.0
OUTAGE_MEMORY = 30.0
OUTAGE_TIMEOUT = 3.0
STATUS_META = "quote_provider_status"
FALLBACK_META = "quote_fallback_last_attempt"

PERIOD_INTERVALS = {
    "1d": "5m",
    "5d": "30m",
    "1mo": "1h",
    "3mo": "1d",
    "6mo": "1d",
    "ytd": "1d",
    "1y": "1d",
    "2y": "1d",
    "5y": "1wk",
    "10y": "1mo",
    "max": "1mo",
}
PERIODS = list(PERIOD_INTERVALS)
# Bars per year for each chart interval (6.5-hour regular session, 252 trading days)
BARS_PER_YEAR = {"5m": 252 * 78, "30m": 252 * 13, "1h": 252 * 7, "1d": 252, "1wk": 52, "1mo": 12}

# Minor-unit currencies Yahoo uses for some exchanges: (major, divisor)
_MINOR_UNITS = {"GBp": ("GBP", 100.0), "GBX": ("GBP", 100.0), "ZAc": ("ZAR", 100.0), "ILA": ("ILS", 100.0)}


# Yahoo's JSON is read through these, so a missing or mistyped value is left out rather than raised.


def _dict(v: Any) -> dict:
    return v if isinstance(v, dict) else {}


def _list(v: Any) -> list:
    return v if isinstance(v, list) else []


def _first(v: Any) -> dict:
    return _dict(v[0]) if isinstance(v, list) and v else {}


def _text(v: Any) -> str:
    return v if isinstance(v, str) else ""


def finite(v: Any) -> float | None:
    """`v` (a number, or text holding one) as a float, or None: NaN and infinity aren't numbers here."""
    if isinstance(v, bool):
        return None
    try:
        n = float(v)
    except (TypeError, ValueError, OverflowError):
        return None
    return n if math.isfinite(n) else None


def positive(v: Any) -> float | None:
    """`finite`, for a price or an exchange rate: zero or less would value a holding at nothing."""
    n = finite(v)
    return n if n is not None and n > 0 else None


def epoch_seconds(v: Any) -> float | None:
    """Epoch seconds, as sent, when they name a date Python can represent."""
    return v if isinstance(v, int | float) and finite(v) is not None and abs(v) < 6e10 else None


def _gmt_offset(meta: dict) -> int:
    """Exchange UTC offset in seconds from a chart/spark `meta` block (0 if absent)."""
    offset = int(finite(meta.get("gmtoffset")) or 0)
    return offset if abs(offset) < 86400 else 0


def _listing_currency(meta: dict, symbol: str) -> tuple[str, float]:
    """(currency, quoted units in one of it) for a listing, guessed from its symbol when Yahoo
    leaves the currency out: taking a Toronto price for US dollars would overstate it by a third."""
    currency = _text(meta.get("currency")) or guess_currency(symbol)
    return _MINOR_UNITS.get(currency, (currency, 1.0))


def _exchange_date(ts: float, offset: int) -> str:
    return datetime.fromtimestamp(ts + offset, tz=UTC).date().isoformat()


class MarketError(RuntimeError):
    pass


class Transport(Protocol):
    def get_json(self, url: str, params: dict[str, Any]) -> dict: ...


class CurlTransport:
    """curl_cffi session per thread, Chrome TLS fingerprint, retry with backoff.

    `service` names the provider in error messages. `headers` go with every request.
    Errors aren't scrubbed here: a provider whose key is in the URL (Alpha Vantage)
    must scrub it from every `MarketError` it passes on."""

    def __init__(
        self,
        timeout: float = 10.0,
        attempts: int = 3,
        backoff: float = 0.4,
        *,
        service: str = "Yahoo",
        headers: dict[str, str] | None = None,
    ):
        self.timeout = timeout
        self.attempts = attempts
        self.backoff = backoff
        self.service = service
        self.headers = dict(headers or {})
        self._local = threading.local()
        self._outage_until = 0.0  # monotonic; see OUTAGE_MEMORY

    def _session(self):
        session = getattr(self._local, "session", None)
        if session is None:
            from curl_cffi import requests as curl_requests

            session = self._local.session = curl_requests.Session(impersonate="chrome", timeout=self.timeout)
        return session

    def get_json(self, url: str, params: dict[str, Any], *, timeout: float | None = None) -> dict:
        if timeout is not None:
            # A caller with a wall-clock budget gets a single attempt within its remaining time.
            attempts, left, longest = 1, timeout, timeout
        elif time.monotonic() < self._outage_until:
            attempts, left, longest = 1, OUTAGE_TIMEOUT, self.timeout
        else:
            attempts, left, longest = self.attempts, REQUEST_BUDGET, self.timeout
        full = timeout is None and left == REQUEST_BUDGET
        deadline = time.monotonic() + left
        last: Exception = MarketError("no attempts made")
        for attempt in range(attempts):
            wait = self.backoff * (2**attempt)
            answered = True
            try:
                resp = self._session().get(url, params=params, headers=self.headers or None, timeout=min(longest, left))
            except Exception as e:  # curl errors: DNS, timeouts, resets
                last = MarketError(f"network error: {e}")
                answered = False
            else:
                self._outage_until = 0.0
                if resp.status_code == 200:
                    try:
                        return resp.json()
                    except ValueError:
                        last = MarketError(f"invalid response from {self.service}")
                elif resp.status_code in (429, 500, 502, 503, 504):
                    last = MarketError(f"{self.service} returned HTTP {resp.status_code}")
                    asked = finite(resp.headers.get("Retry-After"))  # seconds; a date isn't worth parsing here
                    wait = asked if asked is not None and asked >= 0 else wait
                else:
                    # 400/404 carry a JSON error body describing the problem. Callers check for one.
                    try:
                        body = resp.json()
                    except ValueError:
                        body = None
                    if isinstance(body, dict):
                        return body
                    raise MarketError(f"{self.service} returned HTTP {resp.status_code}")
            left = deadline - time.monotonic() - wait
            if attempt == attempts - 1 or left < 1:  # too little time for another attempt to succeed
                break
            time.sleep(wait)
        if full and not answered:
            self._outage_until = time.monotonic() + OUTAGE_MEMORY
        raise last


@dataclass
class SearchResult:
    symbol: str
    name: str
    exchange: str
    type: str


def _market_state(meta: dict, now: float | None = None) -> str:
    if meta.get("instrumentType") == "CRYPTOCURRENCY":
        return "REGULAR"
    periods = _dict(meta.get("currentTradingPeriod"))
    now = now if now is not None else time.time()
    for key, label in (("regular", "REGULAR"), ("pre", "PRE"), ("post", "POST")):
        p = _dict(periods.get(key))
        if (finite(p.get("start")) or 0) <= now < (finite(p.get("end")) or 0):
            return label
    return "CLOSED" if periods else ""


def quote_from_meta(meta: dict, closes: Iterable[float | None] = ()) -> Quote | None:
    """The quote in a spark or chart `meta` block, or None without a usable price. Everything
    else is optional: a detail that can't be read is left out."""
    price = positive(meta.get("regularMarketPrice"))
    if price is None:
        return None
    prev = positive(meta.get("previousClose")) or positive(meta.get("chartPreviousClose")) or price
    symbol = _text(meta.get("symbol"))
    currency, scale = _listing_currency(meta, symbol)

    def s(v: Any) -> float | None:
        n = finite(v)
        return None if n is None else n / scale

    volume = finite(meta.get("regularMarketVolume"))
    return Quote(
        symbol=symbol.upper(),
        price=price / scale,
        prev_close=prev / scale,
        name=_text(meta.get("longName")) or _text(meta.get("shortName")) or symbol,
        currency=currency,
        exchange=_text(meta.get("fullExchangeName")) or _text(meta.get("exchangeName")),
        instrument_type=_text(meta.get("instrumentType")),
        day_high=s(meta.get("regularMarketDayHigh")),
        day_low=s(meta.get("regularMarketDayLow")),
        volume=None if volume is None else int(volume),
        week52_high=s(meta.get("fiftyTwoWeekHigh")),
        week52_low=s(meta.get("fiftyTwoWeekLow")),
        market_time=epoch_seconds(meta.get("regularMarketTime")),
        market_state=_market_state(meta),
        intraday=[c for v in closes if (c := s(v)) is not None],
        fetched_at=time.time(),
    )


def _yahoo_error(payload: dict, *roots: str) -> tuple[str, str]:
    """(code, message) of the error under the first of `roots` that has one, or two empty strings."""
    for root in roots:
        if err := _dict(payload.get(root)).get("error"):
            code = _text(_dict(err).get("code"))
            return code, _text(_dict(err).get("description")) or code or _text(err) or "unknown error"
    return "", ""


class QuoteProvider(Protocol):
    """A fallback source of latest quotes (see `providers.py`)."""

    name: str
    label: str
    batch_limit: int  # most symbols to ask for in one attempt
    min_interval: float  # seconds between attempts, across processes
    daily_limit: int  # symbols per local day

    def covers(self, symbol: str) -> bool:
        """Whether it can quote this (Yahoo-spelled) symbol at all."""
        ...

    def quotes(self, symbols: list[str]) -> tuple[dict[str, Quote], dict[str, str]]:
        """Quotes it found, and why the others are missing. Raises `MarketError` when the
        provider can't be reached or refuses the request (bad key, rate limit)."""
        ...


@dataclass
class ProviderStatus:
    """How a quote provider fared on its latest attempt. Times are local ISO seconds."""

    name: str
    label: str
    role: str  # primary | fallback
    configured: bool = True
    ok: bool | None = None  # None: not tried yet
    last_attempt: str | None = None
    last_success: str | None = None
    last_error: str | None = None
    quotes: int = 0  # served on the latest attempt


def _now_iso() -> str:
    return datetime.now().isoformat(timespec="seconds")


class MarketData:
    # Never makes a request (`CachedMarket`, the demo), so saved data is used whatever its age.
    offline = False

    def __init__(
        self,
        transport: Transport | None = None,
        store: Store | None = None,
        fallback: QuoteProvider | None = None,
    ):
        self.transport = transport or CurlTransport()
        self.store = store
        self.fallback = fallback
        self._lock = threading.Lock()
        self._quote_cache: dict[str, tuple[Quote, float]] = {}
        self._history_cache: dict[tuple[str, str], tuple[list[Bar], float]] = {}
        self._fallback_attempt = 0.0  # epoch seconds, when no store keeps it
        self._asked = threading.local()  # `answers`, per thread: see `asked_once`

    # ── provider status ───────────────────────────────────────────────────────

    def _saved_status(self) -> dict[str, dict]:
        raw = self.store.get_meta(STATUS_META) if self.store is not None else None
        try:
            saved = json.loads(raw) if raw else {}
        except ValueError:
            return {}
        return saved if isinstance(saved, dict) else {}

    def provider_status(self) -> list[ProviderStatus]:
        """Yahoo, then the fallback when one is configured, with each one's latest attempt
        (kept in the database, so a one-shot CLI run reports what the last refresh saw)."""
        saved = self._saved_status()
        rows = [(PRIMARY, PRIMARY_LABEL, "primary")]
        if self.fallback is not None:
            rows.append((self.fallback.name, self.fallback.label, "fallback"))
        out = []
        for name, label, role in rows:
            status = ProviderStatus(name, label, role)
            entry = saved.get(name)
            if isinstance(entry, dict):
                for key in ("ok", "last_attempt", "last_success", "last_error", "quotes"):
                    if key in entry:
                        setattr(status, key, entry[key])
            out.append(status)
        return out

    def _record(self, name: str, *, error: str | None, served: int) -> None:
        if self.store is None:
            return
        now = _now_iso()
        with suppress(sqlite3.Error), self._lock, self.store.optional(), self.store.atomic():  # see `_save_quotes`
            saved = self._saved_status()
            prior = saved.get(name)
            entry: dict[str, Any] = prior if isinstance(prior, dict) else {}
            entry.update(ok=error is None, last_attempt=now, last_error=error, quotes=served)
            if error is None:
                entry["last_success"] = now
            saved[name] = entry
            self.store.set_meta(STATUS_META, json.dumps(saved))

    def _fallback_budget(self, wanted: int) -> int:
        """How many symbols the fallback may be asked for now (0 = wait), within its
        interval and daily limit. Shared by every process through the database."""
        assert self.fallback is not None
        now = time.time()
        today = date.today().isoformat()
        try:
            # BEGIN IMMEDIATE: another process can't read the same budget before this one spends it.
            store = self.store
            with self._lock, store.optional() if store else nullcontext(), store.atomic() if store else nullcontext():
                saved: dict = {}
                if self.store is not None:
                    with suppress(ValueError):
                        saved = _dict(json.loads(self.store.get_meta(FALLBACK_META) or "{}"))
                last = max(finite(saved.get("last")) or 0.0, self._fallback_attempt)
                used = max(int(finite(saved.get("used")) or 0), 0) if saved.get("day") == today else 0
                left = self.fallback.daily_limit - used
                # One recorded further ahead than that dates from a wrong clock, and says nothing.
                if abs(now - last) < self.fallback.min_interval or left <= 0:
                    return 0
                n = min(wanted, self.fallback.batch_limit, left)
                if self.store is not None:
                    self.store.set_meta(FALLBACK_META, json.dumps({"last": now, "day": today, "used": used + n}))
                self._fallback_attempt = now
                return n
        except sqlite3.Error:
            return 0  # an attempt that can't be counted could overrun the daily limit

    def _from_fallback(self, symbols: list[str], cached: dict[str, Quote]) -> dict[str, Quote]:
        """Quotes from the fallback for symbols Yahoo couldn't supply.

        Free tiers allow a few calls an hour, so it's asked only for symbols with no cached
        price or one older than FALLBACK_AFTER, those it knows nothing about first, then the
        oldest. A fallback price replaces a cached one only if it's for a later trading time
        (a free tier's price may be the previous close, older than Yahoo's last intraday quote).
        """
        if self.fallback is None:
            return {}
        cutoff = time.time() - FALLBACK_AFTER
        wanted = sorted(
            (s for s in symbols if self.fallback.covers(s) and (s not in cached or cached[s].fetched_at < cutoff)),
            key=lambda s: cached[s].fetched_at if s in cached else -1.0,
        )
        n = self._fallback_budget(len(wanted)) if wanted else 0
        if not n:
            return {}
        try:
            got, _ = self.fallback.quotes(wanted[:n])
        except MarketError as e:
            self._record(self.fallback.name, error=str(e), served=0)
            return {}
        out = {}
        for sym, q in got.items():
            old = cached.get(sym)
            if sym not in wanted[:n]:
                continue
            if old and old.market_time and q.market_time and old.market_time >= q.market_time:
                continue  # e.g. a previous close, when Yahoo's cached quote is from later
            q.source = self.fallback.name
            if old:  # a fallback knows less about a listing than Yahoo did
                q.name = q.name if q.name and q.name != sym else old.name
                q.exchange = q.exchange or old.exchange
                q.instrument_type = q.instrument_type or old.instrument_type
            out[sym] = q
        self._record(self.fallback.name, error=None, served=len(out))
        return out

    def clear_cache(self) -> None:
        with self._lock:
            self._quote_cache.clear()
            self._history_cache.clear()

    # ── quotes ────────────────────────────────────────────────────────────────

    def _request(self, url: str, params: dict[str, Any], *, timeout: float | None = None) -> dict:
        if timeout is not None and isinstance(self.transport, CurlTransport):
            payload = self.transport.get_json(url, params, timeout=timeout)
        else:
            payload = self.transport.get_json(url, params)
        if not isinstance(payload, dict):
            raise MarketError(INVALID_REPLY)
        return payload

    def _spark(self, symbols: list[str]) -> dict[str, tuple[Quote | None, str | None]]:
        """Each symbol Yahoo answered for: its quote, or NO_PRICE. Raises when the reply isn't an
        answer about the symbols at all, such as the error a refused request carries."""
        payload = self._request(
            SPARK_URL, {"symbols": ",".join(symbols), "range": "1d", "interval": "5m", "includePrePost": "false"}
        )
        results = _dict(payload.get("spark")).get("result")
        if not results or not isinstance(results, list):
            code, message = _yahoo_error(payload, "spark")
            if code.lower() == "not found" or (results == [] and not message):
                return {}
            raise MarketError(message or _yahoo_error(payload, "finance")[1] or INVALID_REPLY)
        out: dict[str, tuple[Quote | None, str | None]] = {}
        for item in map(_dict, results):
            if not item.get("response"):
                continue
            response = _first(item.get("response"))
            meta = _dict(response.get("meta"))
            symbol = (_text(item.get("symbol")) or _text(meta.get("symbol"))).upper()
            closes = _first(_dict(response.get("indicators")).get("quote")).get("close")
            q = quote_from_meta({**meta, "symbol": symbol}, _list(closes))
            out[symbol] = (q, None if q else NO_PRICE)
        return out

    def _ask(self, symbols: list[str]) -> dict[str, tuple[Quote | None, str | None]]:
        """Yahoo's answer for each symbol: its quote, or why there's none (the request failed, or
        NO_PRICE). Neither means Yahoo answered without it."""
        if not symbols:
            return {}
        chunks = [symbols[i : i + SPARK_LIMIT] for i in range(0, len(symbols), SPARK_LIMIT)]

        def run(chunk: list[str]) -> dict[str, tuple[Quote | None, str | None]]:
            try:
                got = self._spark(chunk)
            except MarketError as e:
                return dict.fromkeys(chunk, (None, str(e)))
            return {sym: got.get(sym, (None, None)) for sym in chunk}

        from concurrent.futures import ThreadPoolExecutor  # slow to load, and few portfolios need it

        with ThreadPoolExecutor(max_workers=min(len(chunks), 4)) as pool:
            return {sym: answer for answers in pool.map(run, chunks) for sym, answer in answers.items()}

    @contextmanager
    def asked_once(self, symbols: Iterable[str], *, use_cache: bool = True) -> Iterator[None]:
        """Ask Yahoo for every symbol a refresh needs together, and answer this thread's `quotes`
        from that inside the block. Holdings, exchange rates, the watchlist and alerts each call `quotes`;
        on their own they'd wait for one request after another, and repeat the symbols they share."""
        wanted = list(dict.fromkeys(s.upper() for s in symbols if s))
        if use_cache:
            now = time.monotonic()
            with self._lock:
                wanted = [s for s in wanted if (entry := self._quote_cache.get(s)) is None or entry[1] <= now]
        self._asked.answers = {} if self.offline else self._ask(wanted)
        try:
            yield
        finally:
            self._asked.answers = {}

    def quotes(self, symbols: Iterable[str], *, use_cache: bool = True) -> tuple[dict[str, Quote], dict[str, str]]:
        """Batch quotes. Returns (quotes, errors). When the network is down, or a symbol comes back
        without a usable price, last-known quotes come from the store with `stale=True`."""
        wanted = list(dict.fromkeys(s.upper() for s in symbols if s))
        out: dict[str, Quote] = {}
        errors: dict[str, str] = {}
        need = []
        now = time.monotonic()
        with self._lock:
            for sym in wanted:
                entry = self._quote_cache.get(sym)
                if use_cache and entry and entry[1] > now:
                    out[sym] = entry[0]
                else:
                    need.append(sym)
        if not need:
            return out, errors

        asked = getattr(self._asked, "answers", {})
        answers = {s: asked[s] for s in need if s in asked}
        answers.update(self._ask([s for s in need if s not in answers]))
        fresh: dict[str, Quote] = {}
        offline: list[str] = []
        failure: str | None = None
        for sym in need:
            quote, err = answers[sym]
            if err != NO_PRICE:  # one symbol's bad data doesn't mean Yahoo is down
                failure = failure or err
            if quote is not None:
                fresh[sym] = quote
            elif err:
                errors[sym] = err
                offline.append(sym)
            else:
                errors[sym] = "symbol not found"
        self._record(PRIMARY, error=failure, served=len(fresh))
        cached = self.store.cached_quotes(offline) if self.store is not None and offline else {}
        # Yahoo couldn't supply these: ask the fallback before the offline cache.
        for sym, q in self._from_fallback(offline, cached).items():
            fresh[sym] = q
            errors.pop(sym, None)
            offline.remove(sym)
        out.update(fresh)
        if fresh:
            expiry = time.monotonic() + QUOTE_TTL
            with self._lock:
                for sym, q in fresh.items():
                    self._quote_cache[sym] = (q, expiry)
        if self.store is not None:
            if fresh:
                self._save_quotes(list(fresh.values()))
            for sym in offline:
                if sym in cached:
                    out[sym] = cached[sym]
                    errors.pop(sym, None)
        return out, errors

    def _save_quotes(self, quotes: list[Quote]) -> None:
        """Keep prices for when Yahoo is down. They're already in hand, so a ledger that can't be
        written now (a full disk, or another process writing for longer than the lock wait) costs
        the offline copy, not the refresh."""
        assert self.store is not None
        with suppress(sqlite3.Error), self.store.optional():
            self.store.cache_quotes(quotes)

    def quote(self, symbol: str) -> Quote:
        quotes, errors = self.quotes([symbol])
        q = quotes.get(symbol.upper())
        if q is None:
            raise MarketError(f"{symbol.upper()}: {errors.get(symbol.upper(), 'no data')}")
        return q

    # ── FX ────────────────────────────────────────────────────────────────────

    def fx_rates(self, currencies: Iterable[str], base: str) -> tuple[FxRates, dict[str, str]]:
        base = base.upper()
        wanted = sorted({c.upper() for c in currencies if c and c.upper() != base})
        rates = {base: 1.0}
        errors: dict[str, str] = {}
        stale = False
        if wanted:
            pairs = {f"{c}{base}=X": c for c in wanted}
            quotes, errs = self.quotes(pairs)
            for pair, ccy in pairs.items():
                if pair in quotes:
                    rates[ccy] = quotes[pair].price
                else:
                    errors[ccy] = errs.get(pair, "no rate")
            stale = any(quotes[p].stale for p in pairs if p in quotes)
        return FxRates(base=base, rates=rates, stale=stale), errors

    # ── history ───────────────────────────────────────────────────────────────

    def _chart(self, symbol: str, params: dict[str, Any], *, timeout: float | None = None) -> dict:
        from urllib.parse import quote as urlquote

        url = CHART_URL.format(symbol=urlquote(symbol.upper(), safe=""))
        payload = self._request(url, params, timeout=timeout)
        if message := _yahoo_error(payload, "chart", "finance")[1]:
            raise MarketError(f"{symbol.upper()}: {message}")
        result = _first(_dict(payload.get("chart")).get("result"))
        if not result:
            raise MarketError(f"{symbol.upper()}: no data")
        return result

    @staticmethod
    def _bars(result: dict) -> list[Bar]:
        """Bars with a time and a close, as traded: a future can settle at or below zero."""
        q = _first(_dict(result.get("indicators")).get("quote"))
        meta = _dict(result.get("meta"))
        scale = _MINOR_UNITS.get(_text(meta.get("currency")), ("", 1.0))[1]
        offset = _gmt_offset(meta)
        opens, highs, lows, closes, vols = (_list(q.get(k)) for k in ("open", "high", "low", "close", "volume"))

        def pick(seq: list, i: int, default: float) -> float:
            v = finite(seq[i]) if i < len(seq) else None
            return default if v is None else v

        bars = []
        for i, (stamp, close) in enumerate(zip(_list(result.get("timestamp")), closes, strict=False)):
            ts, c = epoch_seconds(stamp), finite(close)
            if ts is None or c is None:
                continue
            bars.append(
                Bar(
                    float(ts),
                    pick(opens, i, c) / scale,
                    pick(highs, i, c) / scale,
                    pick(lows, i, c) / scale,
                    c / scale,
                    int(pick(vols, i, 0)),
                    offset,
                )
            )
        return bars

    def history(self, symbol: str, period: str = "3mo") -> list[Bar]:
        if period not in PERIOD_INTERVALS:
            raise MarketError(f"Unknown period '{period}'. Choose from: {', '.join(PERIODS)}")
        key = (symbol.upper(), period)
        now = time.monotonic()
        with self._lock:
            entry = self._history_cache.get(key)
            if entry and entry[1] > now:
                return entry[0]
        result = self._chart(symbol, {"range": period, "interval": PERIOD_INTERVALS[period], "includePrePost": "false"})
        bars = self._bars(result)
        ttl = 60.0 if period in ("1d", "5d") else 600.0
        with self._lock:
            self._history_cache[key] = (bars, time.monotonic() + ttl)
        return bars

    def daily_closes(self, symbol: str, start: str, *, timeout: float | None = None) -> tuple[dict[str, float], str]:
        """Daily closes keyed by ISO date from `start` to today, plus the currency. They value
        holdings and convert currencies, so a close that isn't above zero is left out."""
        # A day early, in UTC, so exchanges east of Greenwich keep their first session
        t0 = int(datetime.combine(date.fromisoformat(start), datetime.min.time(), tzinfo=UTC).timestamp())
        t0 -= 86400
        result = self._chart(
            symbol, {"period1": t0, "period2": int(time.time()) + 86400, "interval": "1d"}, timeout=timeout
        )
        currency = _listing_currency(_dict(result.get("meta")), symbol)[0]
        return {b.date: b.close for b in self._bars(result) if b.close > 0}, currency

    def dividends(self, symbol: str, period: str = "1y") -> list[tuple[str, float]]:
        """Per-share cash distributions within `period`, oldest first."""
        result = self._chart(symbol, {"range": period, "interval": "1d", "events": "div"})
        meta = _dict(result.get("meta"))
        scale = _MINOR_UNITS.get(_text(meta.get("currency")), ("", 1.0))[1]
        offset = _gmt_offset(meta)
        events = _dict(_dict(result.get("events")).get("dividends")).values()
        paid = ((epoch_seconds(e.get("date")), positive(e.get("amount"))) for e in map(_dict, events))
        return sorted((_exchange_date(ts, offset), a / scale) for ts, a in paid if ts is not None and a is not None)

    # ── search ────────────────────────────────────────────────────────────────

    def search(self, query: str, limit: int = 8) -> list[SearchResult]:
        if not query.strip():
            return []
        payload = self._request(
            SEARCH_URL,
            {"q": query.strip(), "quotesCount": limit, "newsCount": 0, "listsCount": 0, "enableFuzzyQuery": "true"},
        )
        found = payload.get("quotes")
        if not isinstance(found, list):  # a refusal, which isn't the same as no matches
            raise MarketError(_yahoo_error(payload, "finance")[1] or INVALID_REPLY)
        return [
            SearchResult(
                symbol=symbol.upper(),
                name=_text(q.get("longname")) or _text(q.get("shortname")) or symbol,
                exchange=_text(q.get("exchDisp")) or _text(q.get("exchange")),
                type=_text(q.get("typeDisp")) or _text(q.get("quoteType")),
            )
            for q in map(_dict, found)
            if (symbol := _text(q.get("symbol")))
        ]


class CachedMarket(MarketData):
    """The prices this computer fetched last, without a single request.

    For showing the ledger at once, before (or instead of) a refresh. A recent price reads as
    current, since it's the one already on screen; an older one is marked stale as usual. Never
    run an automation cycle on it: only prices fetched now may fire alerts or record snapshots.
    """

    offline = True

    def quotes(self, symbols: Iterable[str], *, use_cache: bool = True) -> tuple[dict[str, Quote], dict[str, str]]:
        wanted = list(dict.fromkeys(s.upper() for s in symbols if s))
        found = self.store.cached_quotes(wanted) if self.store is not None else {}
        now = time.time()
        for q in found.values():
            q.stale = not 0 <= now - q.fetched_at < SAVED_PRICE_CURRENT
            if q.stale:
                q.market_state = ""  # whether the market is open now isn't known from an old price
        return found, {s: "no saved price" for s in wanted if s not in found}

    def _chart(self, symbol: str, params: dict[str, Any], *, timeout: float | None = None) -> dict:
        raise MarketError(f"{symbol.upper()}: no request made")

    def search(self, query: str, limit: int = 8) -> list[SearchResult]:
        return []
