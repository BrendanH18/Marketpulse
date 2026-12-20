"""Background work for the terminal app: threads that can't starve a save, and writes that report a failure."""

from __future__ import annotations

import sqlite3
import threading
from collections.abc import Callable, Iterator
from concurrent.futures import Future, ThreadPoolExecutor
from contextlib import contextmanager
from functools import partial, wraps
from queue import SimpleQueue
from typing import TYPE_CHECKING, Any, ParamSpec, TypeVar

if TYPE_CHECKING:
    from .app import MarketPulseApp

P = ParamSpec("P")
T = TypeVar("T")
SAVE_ERRORS = (ValueError, OSError, sqlite3.Error)


class BackgroundThreads(ThreadPoolExecutor):
    """The event loop's default executor, which is where Textual runs thread workers.

    The usual one has a handful of threads. Cancelling a worker doesn't stop its thread, so a few
    refreshes on a dead network fill the pool; a save then waits behind them, and is dropped if the
    app quits first. Here every job starts at once, on an idle thread or a new one.

    Quitting waits for the jobs still running, except while they are in `reading()`: a request for
    something to show can take half a minute to time out, and nobody is left to see the answer.
    """

    def __init__(self) -> None:
        super().__init__(max_workers=1)  # asyncio requires this class; its own threads are never started
        self._jobs: SimpleQueue[tuple[Future, Callable[[], Any]] | None] = SimpleQueue()
        self._changed = threading.Condition()
        self._idle = self._running = self._reading = 0
        self._closed = False

    def submit(self, fn: Callable[P, T], /, *args: P.args, **kwargs: P.kwargs) -> Future[T]:
        future: Future[T] = Future()
        future.set_running_or_notify_cancel()  # started: cancelling the worker can't drop a save any more
        with self._changed:
            self._running += 1
            reuse = self._idle > 0
            if reuse:
                self._idle -= 1
        self._jobs.put((future, partial(fn, *args, **kwargs)))
        if not reuse:
            threading.Thread(target=self._serve, name="marketpulse-background", daemon=True).start()
        return future

    def _serve(self) -> None:
        while (job := self._jobs.get()) is not None:
            future, call = job
            try:
                future.set_result(call())
            except BaseException as e:
                future.set_exception(e)
            del job, future, call  # an idle thread mustn't keep the last result alive
            with self._changed:
                self._running -= 1
                self._changed.notify_all()
                if self._closed:
                    return
                self._idle += 1

    @contextmanager
    def reading(self) -> Iterator[None]:
        """Around a job's slow reads: quitting doesn't wait for them."""
        with self._changed:
            self._reading += 1
            self._changed.notify_all()
        try:
            yield
        finally:
            with self._changed:
                self._reading -= 1

    @property
    def busy(self) -> bool:
        return self._running > 0

    def wait_until_free(self, timeout: float | None = None) -> bool:
        """Wait for every job, reads included. False if some are still running after `timeout` seconds."""
        with self._changed:
            return self._changed.wait_for(lambda: self._running == 0, timeout)

    def shutdown(self, wait: bool = True, *, cancel_futures: bool = False) -> None:
        """Called by asyncio when the app has closed, with the event loop still running."""
        with self._changed:
            self._closed = True
            idle, self._idle = self._idle, 0
        for _ in range(idle):
            self._jobs.put(None)
        if wait:
            with self._changed:
                self._changed.wait_for(lambda: self._running <= self._reading)


def reads(work: Callable[..., None]) -> Callable[..., None]:
    """A worker method of the app or one of its screens that loses nothing if quitting cuts it short."""

    @wraps(work)
    def reading(self: Any, *args: Any, **kwargs: Any) -> None:
        with self.app.threads.reading():
            work(self, *args, **kwargs)

    return reading


@contextmanager
def reporting(app: MarketPulseApp, title: str) -> Iterator[None]:
    """Around a write on the UI thread and what follows it: a locked or full disk shows a message instead
    of closing the app, and the rest of the block is skipped."""
    try:
        yield
    except SAVE_ERRORS as e:
        app.notify(str(e), title=title, severity="error")
