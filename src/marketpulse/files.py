"""Owner-only output files for exports of financial records."""

from __future__ import annotations

import errno
import os
import stat
from pathlib import Path
from typing import TextIO


def open_private_text(path: Path, *, exclusive: bool = False) -> TextIO:
    """Open `path` for writing as owner read/write (0600), refusing symlinks and anything not a regular file.

    `exclusive` fails with FileExistsError if anything (even a dangling symlink) is there;
    otherwise an existing regular file is tightened to 0600 before truncation. If it can't be
    tightened, the open fails and the file is left unchanged. Opening non-blocking keeps a named
    pipe from stalling the open; it is then refused like any other non-regular file.
    """
    flags = os.O_WRONLY | os.O_CREAT | os.O_NONBLOCK | getattr(os, "O_NOFOLLOW", 0) | (os.O_EXCL if exclusive else 0)
    fd = os.open(path, flags, 0o600)
    try:
        if not stat.S_ISREG(os.fstat(fd).st_mode):
            raise OSError(errno.EINVAL, "Not a regular file", str(path))
        os.set_blocking(fd, True)
        os.fchmod(fd, 0o600)
        os.ftruncate(fd, 0)
        return os.fdopen(fd, "w", newline="", encoding="utf-8")
    except BaseException:
        os.close(fd)
        raise
