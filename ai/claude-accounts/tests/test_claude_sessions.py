"""claude-sessions in a throwaway HOME: titles, accounts, folders, filters, time."""
import importlib.machinery
import importlib.util
import json
import os
import socket
import time
from pathlib import Path

import pytest

SCRIPT = Path(__file__).resolve().parent.parent / "claude-sessions"


def load():
    loader = importlib.machinery.SourceFileLoader("claude_sessions", str(SCRIPT))
    spec = importlib.util.spec_from_loader("claude_sessions", loader)
    mod = importlib.util.module_from_spec(spec)
    loader.exec_module(mod)
    return mod


cs = load()


@pytest.fixture(autouse=True)
def no_network(monkeypatch):
    def refuse(*args, **kwargs):
        raise AssertionError("claude-sessions must never open a network connection")
    monkeypatch.setattr(socket, "socket", refuse)


@pytest.fixture
def home(tmp_path, monkeypatch):
    h = tmp_path / "home"
    (h / ".claude" / "projects").mkdir(parents=True)
    monkeypatch.setenv("HOME", str(h))
    monkeypatch.setenv("XDG_CONFIG_HOME", str(h / ".config"))
    monkeypatch.delenv("CLAUDE_CONFIG_DIR", raising=False)
    return h


def iso(seconds_ago: float) -> str:
    return time.strftime("%Y-%m-%dT%H:%M:%S.000Z", time.gmtime(time.time() - seconds_ago))


def transcript(folder: Path, sid: str, records: list) -> Path:
    folder.mkdir(parents=True, exist_ok=True)
    p = folder / f"{sid}.jsonl"
    p.write_text("".join(json.dumps(r) + "\n" for r in records))
    return p


def run(capsys, *args) -> str:
    assert cs.main(list(args)) == 0
    return capsys.readouterr().out


def test_title_account_and_resume_command(home, capsys):
    (home / ".config" / "claude-accounts").mkdir(parents=True)
    (home / ".config" / "claude-accounts" / "accounts").write_text("# comment\naaaa1111 main\n")
    transcript(home / ".claude" / "projects" / "-repo", "s1", [
        {"type": "user", "cwd": "/repo", "timestamp": iso(60), "message": {"content": "first question"}},
        {"type": "ai-title", "aiTitle": "AI title"},
        {"type": "custom-title", "customTitle": "My title"},
        {"type": "session-owner", "accountUuid": "aaaa1111-ffff"},
    ])
    out = run(capsys)
    assert "My title" in out
    assert "account: main" in out
    assert "cd /repo && claude --resume s1" in out
    assert "stored in" not in out


def test_falls_back_to_ai_title_then_first_prompt(home, capsys):
    pdir = home / ".claude" / "projects" / "-r"
    transcript(pdir, "a", [{"type": "ai-title", "aiTitle": "Only AI", "timestamp": iso(10)}])
    transcript(pdir, "b", [{"type": "user", "timestamp": iso(10),
                            "message": {"content": "hello there\nsecond line"}}])
    out = run(capsys)
    assert "Only AI" in out and "hello there" in out and "second line" not in out


def test_desktop_title_and_account(home, capsys):
    transcript(home / ".claude" / "projects" / "-r", "d1", [{"type": "user", "timestamp": iso(5),
                                                             "message": {"content": "<command>x</command>"}}])
    lst = home / ".config" / "Claude-extra" / "claude-code-sessions" / "bbbb2222-x" / "org"
    lst.mkdir(parents=True)
    (lst / "local_1.json").write_text(json.dumps({"cliSessionId": "d1", "title": "From desktop"}))
    out = run(capsys)
    assert "From desktop" in out
    assert "desktop extra, account: bbbb2222" in out


def test_other_folder_listed_once_and_marked(home, capsys):
    transcript(home / ".claude-work" / "projects" / "-r", "w1", [{"type": "user", "timestamp": iso(5),
                                                                  "message": {"content": "work"}}])
    (home / ".claude-linked").mkdir()
    os.symlink(home / ".claude" / "projects", home / ".claude-linked" / "projects")
    transcript(home / ".claude" / "projects" / "-r", "m1", [{"type": "user", "timestamp": iso(5),
                                                             "message": {"content": "main"}}])
    out = run(capsys)
    assert out.count("--resume m1") == 1
    assert "stored in" in out and "--resume w1" in out


def test_age_uses_last_record_not_mtime(home, capsys):
    transcript(home / ".claude" / "projects" / "-r", "old", [{"type": "user", "timestamp": iso(5 * 86400),
                                                              "message": {"content": "old"}}])
    assert "No sessions" in run(capsys)
    assert "--resume old" in run(capsys, "7")


def test_filter_on_title_or_folder(home, capsys):
    pdir = home / ".claude" / "projects" / "-r"
    transcript(pdir, "x", [{"type": "custom-title", "customTitle": "MR review", "timestamp": iso(5)}])
    transcript(pdir, "y", [{"type": "custom-title", "customTitle": "Other", "cwd": "/srv/review-tool",
                            "timestamp": iso(5)}])
    transcript(pdir, "z", [{"type": "custom-title", "customTitle": "Unrelated", "timestamp": iso(5)}])
    out = run(capsys, "REVIEW")
    assert "--resume x" in out and "--resume y" in out and "--resume z" not in out


def test_broken_lines_and_files_are_tolerated(home, capsys):
    pdir = home / ".claude" / "projects" / "-r"
    pdir.mkdir(parents=True)
    (pdir / "bad.jsonl").write_text('{"type": broken\n[1, "type"]\n'
                                    + json.dumps({"type": "user", "timestamp": iso(5),
                                                  "message": {"content": "still read"}}) + "\n")
    bad_list = home / ".config" / "Claude" / "claude-code-sessions" / "a" / "b"
    bad_list.mkdir(parents=True)
    (bad_list / "local_x.json").write_text("not json")
    out = run(capsys)
    assert "still read" in out and "desktop" not in out.split("\n")[1]


def test_no_sessions_message(home, capsys):
    assert "No sessions in the last 2 days." in run(capsys)
