"""`marketpulse tui --theme/--refresh` apply to that session; saving another setting in it doesn't keep them."""

import asyncio

import pytest
from click.testing import CliRunner

from marketpulse import tui
from marketpulse.cli import main
from marketpulse.config import Config
from marketpulse.tui.app import MarketPulseApp


@pytest.fixture
def opened(monkeypatch):
    """The settings the TUI starts with when it's run with some options."""
    started = []
    monkeypatch.setattr(tui, "run", started.append)

    def open_with(*args: str) -> Config:
        assert CliRunner().invoke(main, ["tui", *args]).exit_code == 0
        return started.pop()

    Config(theme="nord", refresh_seconds=60).save()
    return open_with


def saved() -> tuple[str, int, bool]:
    config = Config.load()
    return config.theme, config.refresh_seconds, config.privacy


def test_saving_another_setting_in_the_tui_leaves_the_session_options_out(opened, tracker):
    config = opened("--theme", "gruvbox", "--refresh", "10")
    assert (config.theme, config.refresh_seconds) == ("gruvbox", 10)

    async def scenario():
        app = MarketPulseApp(config, tracker=tracker)
        async with app.run_test() as pilot:
            await app.workers.wait_for_complete()
            assert app.theme == "gruvbox"
            for privacy in (True, False):
                app.action_privacy()
                await pilot.pause()
                assert saved() == ("nord", 60, privacy)
            assert (config.theme, config.refresh_seconds) == ("gruvbox", 10)

    asyncio.run(scenario())


def test_a_theme_chosen_in_the_session_is_saved(opened):
    config = opened("--theme", "gruvbox")
    for theme in ("dracula", "gruvbox", "auto"):
        config.theme = theme
        config.save()
        assert saved() == (theme, 60, False)


def test_choosing_the_session_theme_again_saves_it(opened):
    config = opened("--theme", "auto")
    config.theme = "auto"
    config.save()
    assert saved() == ("auto", 60, False)
