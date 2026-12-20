"""Saving settings while another MarketPulse process saves them too, or the disk fills up."""

from __future__ import annotations

import multiprocessing
import os
import stat
import tomllib
from dataclasses import replace

import pytest

from marketpulse.config import Config


@pytest.fixture
def path(tmp_path):
    return tmp_path / "config.toml"


def test_a_long_running_window_keeps_settings_saved_elsewhere(path):
    Config().save(path)
    tui = Config.load(path)  # open all day
    cli = Config.load(path)
    cli.quote_provider, cli.quote_api_key = "alphavantage", "FICTIONAL"
    cli.save(path)
    tui.privacy = True
    tui.save(path)
    saved = Config.load(path)
    assert (saved.quote_provider, saved.quote_api_key, saved.privacy) == ("alphavantage", "FICTIONAL", True)
    # Saving again neither drops the other window's change nor forgets this one's own.
    tui.theme = "nord"
    tui.save(path)
    tui.privacy = False
    tui.save(path)
    saved = Config.load(path)
    assert (saved.quote_api_key, saved.theme, saved.privacy) == ("FICTIONAL", "nord", False)


def test_a_copy_of_loaded_settings_saves_only_what_it_changed(path):
    Config(refresh_seconds=60).save(path)
    tui = replace(Config.load(path), theme="nord")  # `marketpulse tui --theme nord`
    path.write_text(path.read_text().replace('default_account = ""', 'default_account = "Fictional TFSA"'))
    tui.privacy = True
    tui.save(path)
    saved = Config.load(path)
    assert (saved.default_account, saved.theme, saved.privacy) == ("Fictional TFSA", "nord", True)
    assert saved.refresh_seconds == 60


def _save_one(path, start, field, value):
    config = Config.load(path)
    start.wait(30)
    setattr(config, field, value)
    config.save(path)


def test_processes_saving_at_once_all_succeed(path):
    changes = {"theme": "nord", "privacy": True, "benchmark": "VFV.TO", "chart_period": "1y"}
    Config().save(path)
    ctx = multiprocessing.get_context("spawn")
    start = ctx.Barrier(len(changes))
    workers = [ctx.Process(target=_save_one, args=(path, start, k, v)) for k, v in changes.items()]
    for w in workers:
        w.start()
    for w in workers:
        w.join(60)
    assert [w.exitcode for w in workers] == [0] * len(workers)
    saved = Config.load(path)
    assert {k: getattr(saved, k) for k in changes} == changes
    assert [p.name for p in path.parent.iterdir()] == ["config.toml"]


@pytest.mark.parametrize("step", ["fsync", "replace"])
def test_a_failed_save_leaves_the_settings_as_they_were(path, monkeypatch, step):
    Config(theme="nord").save(path)
    before = path.read_bytes()

    def full(*args):
        raise OSError(28, "No space left on device")

    config = Config.load(path)
    config.theme = "gruvbox"
    with monkeypatch.context() as patch:
        patch.setattr(f"marketpulse.config.os.{step}", full)
        with pytest.raises(OSError, match="No space left"):
            config.save(path)
    assert path.read_bytes() == before
    assert [p.name for p in path.parent.iterdir()] == ["config.toml"]
    config.save(path)  # the change is still there to save
    assert Config.load(path).theme == "gruvbox"


@pytest.mark.parametrize("broken", [b'theme = "nord\nquote_api_key = "FICTIONAL"\n', b"theme = '\xff'\n"])
def test_settings_that_cannot_be_read_are_kept_aside_before_a_save_replaces_them(path, broken, capsys):
    path.write_bytes(broken)
    config = Config.load(path)
    assert config.theme == "auto"
    assert "using default settings" in capsys.readouterr().err
    config.privacy = True
    config.save(path)
    assert Config.load(path).privacy is True
    kept = path.with_name("config.toml.invalid")
    assert kept.read_bytes() == broken
    if os.name == "posix":
        assert stat.S_IMODE(kept.stat().st_mode) == 0o600  # it may hold an API key


def test_saving_keeps_the_mode_the_user_set(path):
    Config().save(path)
    path.chmod(0o640)
    config = Config.load(path)
    config.save(path)
    assert stat.S_IMODE(path.stat().st_mode) == 0o640
    config.quote_api_key = "FICTIONAL"
    config.save(path)
    assert stat.S_IMODE(path.stat().st_mode) == 0o600
    assert tomllib.loads(path.read_text())["quote_api_key"] == "FICTIONAL"


def test_a_setting_changed_back_in_the_same_session_is_saved(path):
    """`marketpulse config set` and others save a copy of the settings, not the object they loaded."""
    Config().save(path)
    config = replace(Config.load(path), privacy=True)
    config.save(path)
    replace(config, privacy=False).save(path)
    assert Config.load(path).privacy is False
