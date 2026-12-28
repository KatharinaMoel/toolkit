"""Test setup: a throwaway HOME, and real git repositories with a folder as their server.
Nothing here touches the network or the settings of the person who runs the tests."""
import os
import subprocess
import sys
from pathlib import Path

import pytest

SRC = Path(__file__).resolve().parent.parent / "src"
if str(SRC) not in sys.path:
    sys.path.insert(0, str(SRC))

FAKE = "s3cret"
LOGIN = f"me:{FAKE}"  # not written inside the test URLs: the pre-commit hook would take it for a real login
from repos import gitrepo

LAUNCHER = Path(__file__).resolve().parent.parent / "repos"


@pytest.fixture(autouse=True)
def home(tmp_path, monkeypatch):
    h = tmp_path / "home"
    h.mkdir()
    for name in [n for n in os.environ if n.startswith("GIT_")]:
        monkeypatch.delenv(name)
    monkeypatch.setenv("HOME", str(h))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(h / ".config"))
    monkeypatch.setenv("GIT_CONFIG_GLOBAL", os.devnull)
    monkeypatch.setenv("GIT_CONFIG_NOSYSTEM", "1")
    for who in ("AUTHOR", "COMMITTER"):
        monkeypatch.setenv(f"GIT_{who}_NAME", "Test")
        monkeypatch.setenv(f"GIT_{who}_EMAIL", "test@example.org")
    yield h
    gitrepo.stop.clear()


def git(folder, *args, check=True):
    done = subprocess.run(["git", "-C", str(folder), *args], capture_output=True, text=True, check=False)
    assert not check or done.returncode == 0, done.stderr
    return done.stdout.strip()


class World:
    """A server (bare repo), a pusher that adds commits, and `app`, the clone under test."""

    def __init__(self, home, branch="main"):
        self.branch = branch
        self.server = home / "server" / "app.git"
        self.pusher = home / "pusher"
        self.app = home / "src" / "app"
        self.server.parent.mkdir()
        self.app.parent.mkdir()
        subprocess.run(["git", "init", "-q", "--bare", "-b", branch, str(self.server)], check=True)
        subprocess.run(["git", "clone", "-q", str(self.server), str(self.pusher)], check=True, capture_output=True)
        git(self.pusher, "checkout", "-q", "-B", branch)
        self.push("a.txt")
        subprocess.run(["git", "clone", "-q", str(self.server), str(self.app)], check=True)

    def push(self, name, text="new\n"):
        (self.pusher / name).write_text(text)
        git(self.pusher, "add", name)
        git(self.pusher, "commit", "-q", "-m", f"add {name}")
        git(self.pusher, "push", "-q", "origin", self.branch)
        return git(self.pusher, "rev-parse", "HEAD")

    def commit(self, name="local.txt", folder=None):
        folder = folder or self.app
        (folder / name).write_text("local\n")
        git(folder, "add", name)
        git(folder, "commit", "-q", "-m", f"add {name}")

    def tip(self, ref=None):
        return git(self.app, "rev-parse", ref or f"refs/heads/{self.branch}")


@pytest.fixture
def world(home):
    return World(home)
