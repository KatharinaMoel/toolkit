"""Find repositories, and guess which of them run code straight from their folder."""
import os
import re
from pathlib import Path

from . import gitrepo
from .config import config_home, short

DEPTH = 3  # folders below a root
SKIP = {"node_modules", "venv", "__pycache__"}


def find(root: Path, depth: int = DEPTH) -> list[Path]:
    """Main folders with a server, at most `depth` folders below root. Looks inside a repository
    only if that one has no server, for example a folder of notes with other clones in it."""
    if gitrepo.is_main_folder(root):
        if gitrepo.origin_url(root):
            return [root]
    elif (root / ".git").exists():
        return []
    if depth == 0:
        return []
    try:
        inside = sorted(e.path for e in os.scandir(root)
                        if e.is_dir(follow_symlinks=False) and not e.name.startswith(".") and e.name not in SKIP)
    except PermissionError:
        return []
    return [repo for folder in inside for repo in find(Path(folder), depth - 1)]


def runs_code(repo: Path) -> str:
    """What starts code from this folder: a systemd user service or a link in ~/.local/bin. '' if nothing was found.
    It cannot see everything, for example cron jobs or an editable install of a Python package."""
    home, real = Path.home(), repo.resolve()
    units = config_home() / "systemd" / "user"
    inside = re.compile(re.escape(str(repo)) + r"(?![\w.-])")
    for unit in sorted(units.rglob("*.service")) + sorted(units.rglob("*.service.d/*.conf")):
        try:
            text = unit.read_text(encoding="utf-8", errors="replace")
        except OSError:
            continue
        text = text.replace("%h", str(home))
        # The second check is for paths that go through a link.
        if inside.search(text) or any(Path(p).resolve().is_relative_to(real) for p in re.findall(r"/[^\s\"';:]+", text)):
            return unit.name
    links = home / ".local" / "bin"
    for link in sorted(links.iterdir()) if links.is_dir() else []:
        if link.is_symlink() and link.resolve().is_relative_to(real):
            return short(link)
    return ""
