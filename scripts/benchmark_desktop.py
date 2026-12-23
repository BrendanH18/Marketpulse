"""Offline desktop latency benchmark; always creates and removes its own fictional ledger.

Run with: uv run --locked python scripts/benchmark_desktop.py > /tmp/desktop-benchmark.json
No production code is patched outside the worker processes. See docs/performance.md.
"""

from __future__ import annotations

import argparse
import json
import os
import platform
import runpy
import shutil
import statistics
import subprocess
import sys
import tempfile
import time
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

ROWS = 5000
SYMBOLS = {f"BENCH{i:02}": "CAD" if i % 2 == 0 else "USD" for i in range(12)}


def seed(root: Path) -> None:
    from marketpulse.config import Config
    from marketpulse.db import Store
    from marketpulse.models import Account, AccountType, Transaction, TxnType

    (root / "data").mkdir(parents=True)
    Config(theme="studio", market_strip=[]).save(root / "config.toml")
    store = Store(root / "data" / "marketpulse.db")
    try:
        accounts = [
            store.add_account(
                Account(
                    name=f"Fictional {i}",
                    type=AccountType.TFSA if i < 2 else AccountType.NONREG,
                    currency="CAD" if i % 2 == 0 else "USD",
                    track_cash=True,
                )
            )
            for i in range(4)
        ]
        rows = []
        for i in range(ROWS // 4):
            symbol = list(SYMBOLS)[i % len(SYMBOLS)]
            common = {
                "account_id": accounts[i % len(accounts)].saved_id,
                "date": (date(2020, 1, 1) + timedelta(days=i)).isoformat(),
                "currency": SYMBOLS[symbol],
            }
            rows.extend(
                [
                    Transaction(**common, type=TxnType.DEPOSIT, amount=1000),
                    Transaction(**common, type=TxnType.BUY, symbol=symbol, quantity=10, price=20),
                    Transaction(**common, type=TxnType.SELL, symbol=symbol, quantity=2, price=21),
                    Transaction(**common, type=TxnType.DIVIDEND, symbol=symbol, amount=2),
                ]
            )
        store.add_transactions(rows)
        if len(store.transactions()) != ROWS or store.ledger().issues:
            raise RuntimeError("Invalid fictional benchmark ledger")
    finally:
        store.close()


class FixtureTransport:
    """Fixed spark responses, optionally delayed per request. Unexpected URLs fail closed.

    Each request is counted in `metrics` at once: the CLI ends the process without returning here."""

    def __init__(self, delay_ms: float, metrics: Path):
        self.delay_ms = delay_ms
        self.metrics = metrics
        self.record(0)

    def record(self, calls: int, **measured: float) -> None:
        self.calls = calls
        self.metrics.write_text(json.dumps({"requests": calls, **measured}), encoding="utf-8")

    def get_json(self, url: str, params: dict) -> dict:
        from marketpulse.market import SPARK_URL

        if url != SPARK_URL:
            raise AssertionError(f"Benchmark has no fixture for {url}")
        self.record(self.calls + 1)
        time.sleep(self.delay_ms / 1000)
        result = []
        for symbol in params["symbols"].split(","):
            currency = "CAD" if symbol == "USDCAD=X" else SYMBOLS[symbol]
            price = 1.35 if symbol == "USDCAD=X" else 25.0
            result.append(
                {
                    "symbol": symbol,
                    "response": [
                        {
                            "meta": {
                                "symbol": symbol,
                                "currency": currency,
                                "regularMarketPrice": price,
                                "previousClose": price,
                                "longName": f"Fictional {symbol}",
                            },
                            "indicators": {"quote": [{"close": [price]}]},
                        }
                    ],
                }
            )
        return {"spark": {"result": result, "error": None}}


def worker(root: Path, delay_ms: float, operation: str, revision: str = "") -> None:
    # Override inherited paths before importing the application. No user ledger or config is read.
    os.environ["MARKETPULSE_DATA"] = str(root / "data")
    os.environ["MARKETPULSE_CONFIG"] = str(root / "config.toml")
    if not (root / "config.toml").is_file() or not (root / "data" / "marketpulse.db").is_file():
        raise RuntimeError("Worker requires a seeded scratch ledger")
    from marketpulse.market import CurlTransport

    fixture = FixtureTransport(delay_ms, root / "worker-metrics.json")
    CurlTransport.get_json = lambda self, url, params: fixture.get_json(url, params)
    if operation.startswith("reused_"):
        from marketpulse.desktop import snapshot
        from marketpulse.services import Tracker

        tracker = Tracker.open()
        try:
            snapshot(tracker)  # untimed warm-up, including the 15-second in-memory quote cache
            fixture.record(0)
            start = time.perf_counter()
            payload = json.dumps(snapshot(tracker, fresh=operation == "reused_fresh"), allow_nan=False)
            fixture.record(fixture.calls, body_ms=(time.perf_counter() - start) * 1000)
            print(payload)
        finally:
            tracker.store.close()
    else:
        commands = {
            # Opens the normal CLI context/Tracker/SQLite, without ledger replay or market requests.
            "startup": ["desktop", "transaction-status", "00000000-0000-0000-0000-000000000000"],
            "refresh": ["desktop", "snapshot"],
            # What the app waits for at launch and after a save: the ledger with saved prices.
            "cached": ["desktop", "snapshot", "--cached"],
            # The same two once the app holds this ledger's transactions, as after any refresh.
            "refresh_known": ["desktop", "snapshot", "--known-revision", revision],
            "cached_known": ["desktop", "snapshot", "--cached", "--known-revision", revision],
            # Edit a price, exercising the real replay validation without changing the row count.
            "edit": ["txn", "edit", "2", "--price", "21"],
        }
        # As the app's bundled backend runs it, `python -m marketpulse`, up to the end of the process.
        sys.argv = ["marketpulse", *commands[operation]]
        runpy.run_module("marketpulse", run_name="__main__")


def invoke(root: Path, delay_ms: float, operation: str, revision: str = "") -> tuple[dict, bytes]:
    start = time.perf_counter()
    result = subprocess.run(
        [sys.executable, str(Path(__file__).resolve()), "--worker", str(root), str(delay_ms), operation, revision],
        capture_output=True,
        check=True,
        timeout=120,
    )
    elapsed = (time.perf_counter() - start) * 1000
    metrics = json.loads((root / "worker-metrics.json").read_text(encoding="utf-8"))
    return {**metrics, "process_ms": elapsed, "stdout_bytes": len(result.stdout)}, result.stdout


def validate_snapshot(output: bytes, *, cached: bool = False, known: bool = False) -> dict:
    payload = json.loads(output)
    if (
        len(payload["activity"]) != (0 if known else ROWS)
        or payload["activity_unchanged"] is not known
        or len(payload["positions"]) != 12
        or payload["warnings"]
        or payload["automation"]["errors"]
        or payload["automation"]["quote_errors"]
        # A long run outlives the ten minutes a saved price counts as current.
        or (payload["status"]["stale"] and not cached)
        or payload["cached"] is not cached
    ):
        raise RuntimeError("Benchmark snapshot is incomplete")
    return payload


def summarize(samples: list[dict], key: str = "process_ms") -> dict:
    values = [s[key] for s in samples]
    return {"median_ms": statistics.median(values), "min_ms": min(values), "max_ms": max(values), "samples": samples}


def benchmark(samples: int, delay_ms: float) -> dict:
    repo = Path(__file__).resolve().parents[1]
    commit = subprocess.check_output(["git", "rev-parse", "HEAD"], cwd=repo, text=True).strip()
    dirty = subprocess.check_output(["git", "status", "--porcelain", "--untracked-files=no"], cwd=repo, text=True)
    report = {
        "schema_version": 1,
        "source": {"commit": commit, "tracked_changes": bool(dirty)},
        "run": {
            "started_at": datetime.now(UTC).isoformat(),
            "url": os.environ.get("BENCHMARK_RUN_URL"),
            "samples_per_case": samples,
        },
        "environment": {
            "platform": platform.platform(),
            "machine": platform.machine(),
            "python": sys.version,
            "runner": os.environ.get("BENCHMARK_RUNNER"),
        },
        "workload": {"transactions": ROWS, "accounts": 4, "positions": 12, "currencies": ["CAD", "USD"]},
        "scenarios": {},
    }
    with tempfile.TemporaryDirectory(prefix="marketpulse-benchmark-") as folder:
        root = Path(folder)
        baseline, work = root / "baseline", root / "work"
        seed(baseline)
        # Record a fresh backup and today's snapshot once; routine samples retain those real paths.
        _, output = invoke(baseline, 0, "refresh")
        revision = validate_snapshot(output)["ledger_revision"]
        for delay in dict.fromkeys((0.0, delay_ms)):
            measurements: dict[str, list[dict]] = {
                name: []
                for name in (
                    "startup",
                    "refresh",
                    "cached",
                    "refresh_known",
                    "cached_known",
                    "edit",
                    "edit_refresh",
                    "edit_cached",
                    "reused_fresh",
                    "reused_cached",
                )
            }
            for _ in range(samples):
                for operation in (
                    "startup",
                    "refresh",
                    "cached",
                    "refresh_known",
                    "cached_known",
                    "edit_refresh",
                    "edit_cached",
                    "reused_fresh",
                    "reused_cached",
                ):
                    if work.exists():
                        shutil.rmtree(work)
                    shutil.copytree(baseline, work)
                    if operation in ("edit_refresh", "edit_cached"):
                        edit, _ = invoke(work, delay, "edit")
                        refresh, output = invoke(work, delay, operation.removeprefix("edit_"))
                        payload = validate_snapshot(output, cached=operation == "edit_cached")
                        if next(t for t in payload["activity"] if t["id"] == 2)["price"] != 21:
                            raise RuntimeError("Benchmark edit was not saved")
                        measurements["edit"].append(edit)
                        measurements[operation].append(
                            {
                                "process_ms": edit["process_ms"] + refresh["process_ms"],
                                "requests": edit["requests"] + refresh["requests"],
                            }
                        )
                    else:
                        measured, output = invoke(work, delay, operation, revision)
                        if operation != "startup":
                            known = operation.endswith("_known")
                            validate_snapshot(output, cached=operation.startswith("cached"), known=known)
                        measurements[operation].append(measured)
            report["scenarios"][str(delay)] = {
                "delay_per_request_ms": delay,
                "timings": {
                    name: summarize(values, "body_ms" if name.startswith("reused_") else "process_ms")
                    for name, values in measurements.items()
                },
            }
    return report


def main() -> None:
    if len(sys.argv) == 6 and sys.argv[1] == "--worker":
        worker(Path(sys.argv[2]).resolve(), float(sys.argv[3]), *sys.argv[4:])
        return
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=7, help="Measured repetitions per case (default: 7).")
    parser.add_argument("--delay-ms", type=float, default=100, help="Simulated wait per request (default: 100 ms).")
    parser.add_argument("--output", type=Path, help="Write UTF-8 JSON to this file instead of standard output.")
    args = parser.parse_args()
    if args.samples < 1 or not 0 <= args.delay_ms <= 1000:
        parser.error("samples must be positive and delay-ms must be between 0 and 1000")
    output = json.dumps(benchmark(args.samples, args.delay_ms), indent=2, allow_nan=False) + "\n"
    if args.output:
        args.output.write_text(output, encoding="utf-8")
    else:
        print(output, end="")


if __name__ == "__main__":
    main()
