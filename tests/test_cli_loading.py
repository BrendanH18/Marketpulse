"""The CLI loads a command's module when it's needed, so the Mac app's one-shot calls start fast."""

import subprocess
import sys

import pytest

from marketpulse.cli import main
from marketpulse.cli.root import APP_COMMANDS


def loaded_by(code: str) -> set[str]:
    script = f"import sys\nfrom marketpulse.cli import main\n{code}\nprint(*(m for m in sys.modules))"
    modules = subprocess.run([sys.executable, "-c", script], capture_output=True, text=True, check=True).stdout.split()
    return {m.removeprefix("marketpulse.cli.") for m in modules if m.startswith("marketpulse.cli.")}


@pytest.mark.parametrize("command", sorted(APP_COMMANDS))
def test_app_command_is_in_the_module_it_loads(command):
    assert main.commands[command].callback.__module__ == f"marketpulse.cli.{APP_COMMANDS[command]}"


def test_an_app_command_loads_only_its_module():
    assert loaded_by("main.get_command(None, 'desktop')") == {"base", "root", "native"}


def test_any_other_command_is_found():
    assert "reports" in loaded_by("assert main.get_command(None, 'report')")
    assert "tax_links" in loaded_by("assert 'link' in main.get_command(None, 'tax').commands")


def test_an_unknown_command_is_refused():
    assert main.get_command(None, "nonsense") is None
