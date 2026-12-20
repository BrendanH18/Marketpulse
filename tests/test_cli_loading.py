"""The CLI loads a command's module when it's needed, so a one-shot command starts fast."""

import json
import subprocess
import sys

import pytest

from marketpulse.cli import main
from marketpulse.cli.root import MODULES

# Describes commands as plain data: name, help, parameters and subcommands.
DESCRIBE = """
import json, sys
import click

def describe(command):
    params = [
        [type(p).__name__, p.name, p.opts, p.secondary_opts, p.type.to_info_dict(), p.required, p.multiple, p.nargs,
         str(p.default) if isinstance(p.default, (str, int, float)) else "", getattr(p, "help", ""),
         getattr(p, "hidden", False), getattr(p, "is_flag", False)]
        for p in command.params
    ]
    subcommands = getattr(command, "commands", {})
    return [command.name, command.help, command.hidden, params, {n: describe(c) for n, c in subcommands.items()}]

def fresh_main():
    for name in [name for name in sys.modules if name.startswith("marketpulse.cli")]:
        del sys.modules[name]
    from marketpulse.cli import main
    return main
"""


def run(code: str) -> str:
    """The last line printed by `code`, in a process that has loaded no command yet."""
    result = subprocess.run([sys.executable, "-c", DESCRIBE + code], capture_output=True, text=True)
    assert result.returncode == 0, result.stderr
    return result.stdout.splitlines()[-1]


def loaded_by(code: str) -> set[str]:
    modules = run(f"main = fresh_main()\n{code}\nprint(*sys.modules)").split()
    return {m.removeprefix("marketpulse.cli.") for m in modules if m.startswith("marketpulse.cli.")}


def test_every_command_is_complete_when_it_is_loaded_alone():
    """A module can add subcommands to another module's group, so compare the whole tree."""
    alone, together = json.loads(
        run("""
together = {name: describe(command) for name, command in fresh_main().commands.items()}
alone = {}
for name in together:
    main = fresh_main()
    command = main.get_command(None, name)
    assert name in {n for names in sys.modules["marketpulse.cli.root"].MODULES.values() for n in names}, (
        f"Add '{name}' to its module in root.MODULES."
    )
    alone[name] = describe(command)
    assert not main._loaded, f"'{name}' loaded every module."
print(json.dumps([alone, together]))
""")
    )
    assert alone == together


def test_the_module_map_names_only_real_commands():
    assert {name for names in MODULES.values() for name in names} == set(main.commands)


@pytest.mark.parametrize(
    ("command", "modules"),
    [
        ("accounts", {"accounts"}),
        ("activity", {"history"}),
        ("backfill", {"data"}),
        ("desktop", {"native"}),
        ("holdings", {"overview"}),
        ("realized", {"realized"}),
        ("tax", {"taxes", "tax_links"}),
        ("tui", set()),
    ],
)
def test_a_command_loads_only_its_own_modules(command, modules):
    assert loaded_by(f"main.get_command(None, '{command}')") == {"base", "root"} | modules


def test_a_command_missing_from_the_map_still_works_in_full():
    code = """
root = sys.modules["marketpulse.cli.root"]
root.MODULES.update(tax_links=(), taxes=(), realized=())
assert 'link' in main.get_command(None, 'tax').commands
assert main.get_command(None, 'realized')
"""
    assert {"tax_links", "taxes", "realized"} <= loaded_by(code)


def test_an_unknown_command_is_refused():
    assert main.get_command(None, "nonsense") is None


@pytest.mark.parametrize("args", [["--version"], ["desktop", "snapshot", "--cached"]])
def test_commands_that_print_no_styled_text_start_without_rich(args):
    code = f"""
main = fresh_main()
try:
    main.main({args!r}, standalone_mode=False)
except click.exceptions.Exit:
    pass
print(json.dumps([name for name in sys.modules if name.split(".")[0] == "rich"]))
"""
    assert json.loads(run(code)) == []
