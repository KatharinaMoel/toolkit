"""The settings file: which folders to search, and what to do with each repository.
It is plain JSON, so loading it never runs code."""
import json
import os
import tempfile
from dataclasses import dataclass, field
from pathlib import Path

MODES = ("update", "report", "ignore")


class ConfigError(Exception):
    pass


@dataclass
class Repo:
    path: Path
    mode: str


@dataclass
class Config:
    roots: list[Path] = field(default_factory=list)
    repos: list[Repo] = field(default_factory=list)


def config_home() -> Path:
    return Path(os.environ.get("XDG_CONFIG_HOME") or Path.home() / ".config")


def path() -> Path:
    return config_home() / "repos" / "config.json"


def short(p: Path) -> str:
    """The path with ~ for the home folder, so the file also fits another user name."""
    try:
        rest = p.relative_to(Path.home())
    except ValueError:
        return str(p)
    return "~" if rest == Path(".") else f"~/{rest}"


def _folder(value, where: str) -> Path:
    if not isinstance(value, str) or not value:
        raise ConfigError(f"{path()}: {where} must be a folder")
    p = Path(value).expanduser()
    if not p.is_absolute():
        raise ConfigError(f"{path()}: {where} must start with / or ~/, not {value!r}")
    return p


def load() -> Config | None:
    """The settings, or None if there is no file yet."""
    try:
        data = json.loads(path().read_text(encoding="utf-8"))
    except FileNotFoundError:
        return None
    except (OSError, ValueError) as e:
        raise ConfigError(f"{path()}: cannot be read ({e})") from e
    if not isinstance(data, dict):
        raise ConfigError(f"{path()}: must be an object with 'roots' and 'repos'")
    if unknown := set(data) - {"roots", "repos"}:
        raise ConfigError(f"{path()}: unknown key {', '.join(sorted(unknown))}")
    roots, repos = data.get("roots", []), data.get("repos", [])
    if not isinstance(roots, list) or not isinstance(repos, list):
        raise ConfigError(f"{path()}: 'roots' and 'repos' must be lists")
    cfg = Config([_folder(r, "each entry of 'roots'") for r in roots])
    for entry in repos:
        if not isinstance(entry, dict) or set(entry) != {"path", "mode"}:
            raise ConfigError(f"{path()}: each entry of 'repos' needs exactly 'path' and 'mode'")
        if entry["mode"] not in MODES:
            raise ConfigError(f"{path()}: mode must be one of {', '.join(MODES)}, not {entry['mode']!r}")
        cfg.repos.append(Repo(_folder(entry["path"], "'path'"), entry["mode"]))
    return cfg


def save(cfg: Config) -> None:
    """Replace the file in one step, so an interrupted run never leaves half a file."""
    data = {"roots": [short(r) for r in cfg.roots],
            "repos": [{"path": short(r.path), "mode": r.mode} for r in sorted(cfg.repos, key=lambda r: str(r.path))]}
    target = path().resolve()  # if config.json is a link, replace the file behind it, not the link
    target.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=target.parent, prefix=".config-")
    try:
        with os.fdopen(fd, "w", encoding="utf-8") as f:
            f.write(json.dumps(data, indent=2, ensure_ascii=False) + "\n")
        os.replace(tmp, target)
    except BaseException:
        os.unlink(tmp)
        raise
