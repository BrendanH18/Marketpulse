"""MarketPulse command line. Run with no arguments to open the TUI.

`main` is the root Click group. Each module in `root.MODULES` adds one area's commands to it,
loaded when a command or a listing first needs them.
"""

from .base import App, fail, pass_app
from .root import main

__all__ = ["App", "fail", "main", "pass_app"]
