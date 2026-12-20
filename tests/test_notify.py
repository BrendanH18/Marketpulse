"""Desktop notifications are best effort: a missing, failing or hung notifier never holds up a refresh."""

from __future__ import annotations

import importlib.util
import subprocess

import pytest


@pytest.fixture
def notify():
    """A fresh copy of the module: the suite replaces `alerts.notify`, and this starts with no hung notifier."""
    spec = importlib.util.find_spec("marketpulse.alerts")
    assert spec is not None and spec.loader is not None
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def test_a_hung_notifier_costs_one_timeout_not_one_per_alert(notify, monkeypatch):
    calls = []
    now = [1000.0]

    def hang(command, *, timeout, **options):
        calls.append(command)
        now[0] += timeout
        raise subprocess.TimeoutExpired(command, timeout)

    monkeypatch.setattr(notify.sys, "platform", "linux")
    monkeypatch.setattr(notify.shutil, "which", lambda name: f"/usr/bin/{name}")
    monkeypatch.setattr(notify.subprocess, "run", hang)
    monkeypatch.setattr(notify, "monotonic", lambda: now[0])
    assert [notify.notify("MarketPulse alert", f"S{i}") for i in range(20)] == [False] * 20
    assert len(calls) == 1 and now[0] <= 1005
    now[0] += 120  # tried again later
    notify.notify("MarketPulse alert", "later")
    assert len(calls) == 2


def test_a_note_that_looks_like_an_option_is_still_shown(notify, monkeypatch):
    calls = []
    monkeypatch.setattr(notify.sys, "platform", "linux")
    monkeypatch.setattr(notify.shutil, "which", lambda name: f"/usr/bin/{name}")
    monkeypatch.setattr(notify.subprocess, "run", lambda command, **options: calls.append(command))
    assert notify.notify("MarketPulse alert", "XEQT.TO 30.00", subtitle="-5%: buy more") is True
    assert calls == [["notify-send", "--", "MarketPulse alert", "-5%: buy more\nXEQT.TO 30.00"]]


def test_a_missing_or_failing_notifier_is_ignored(notify, monkeypatch):
    monkeypatch.setattr(notify.sys, "platform", "linux")
    monkeypatch.setattr(notify.shutil, "which", lambda name: None)
    assert notify.notify("MarketPulse alert", "x") is False
    monkeypatch.setattr(notify.shutil, "which", lambda name: f"/usr/bin/{name}")

    def refuse(command, **options):
        raise PermissionError(13, "Permission denied")

    monkeypatch.setattr(notify.subprocess, "run", refuse)
    assert notify.notify("MarketPulse alert", "x") is False
