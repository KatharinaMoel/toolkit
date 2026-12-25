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


def air_list(home: Path, sid: str, title: str) -> None:
    (home / ".air").mkdir(exist_ok=True)
    (home / ".air" / "session-lists.json").write_text(json.dumps({"version": 1, "hosts": {"h": {"sessions": {
        "local:1": {"title": title, "_meta": {"x-air-ij": {"agentSessionId": sid}}}}}}}))


def test_air_chat_marked_titled_and_forked_with_its_model(home, capsys):
    transcript(home / ".claude" / "projects" / "-repo", "c1", [
        {"type": "user", "cwd": "/repo", "entrypoint": "sdk-ts", "timestamp": iso(60),
         "message": {"content": [{"type": "text", "text": "<ide_opened_file>x</ide_opened_file>"}]}},
        {"type": "assistant", "timestamp": iso(50), "message": {"model": "claude-sonnet-5-5", "content": []}},
        {"type": "assistant", "timestamp": iso(40), "message": {"model": "<synthetic>", "content": []}},
    ])
    air_list(home, "c1", "title from Air")
    out = run(capsys)
    assert "title from Air" in out and "air chat, account" in out
    assert "cd /repo && claude --resume c1 --fork-session --model claude-sonnet-5-5" in out


def test_terminal_session_not_forked(home, capsys):
    transcript(home / ".claude" / "projects" / "-r", "t1", [
        {"type": "user", "cwd": "/r", "entrypoint": "cli", "timestamp": iso(5), "message": {"content": "hi"}},
        {"type": "assistant", "timestamp": iso(4), "message": {"model": "claude-opus-5-5", "content": []}}])
    out = run(capsys)
    assert out.rstrip().splitlines()[2].endswith("claude --resume t1")


def test_saved_only_when_last_prompt_ran_kios_shutdown(home, capsys):
    pdir = home / ".claude" / "projects" / "-r"
    transcript(pdir, "s1", [
        {"type": "user", "timestamp": iso(9), "message": {"content": "work"}},
        {"type": "user", "timestamp": iso(8), "message": {"content": [{"type": "text", "text": "ok /kios-shutdown"}]}},
        {"type": "user", "timestamp": iso(7), "message": {"content": [{"type": "tool_result", "content": "x"}]}},
        {"type": "user", "isMeta": True, "timestamp": iso(6), "message": {"content": "meta"}},
    ])
    transcript(pdir, "s2", [
        {"type": "user", "timestamp": iso(9), "message": {"content": "<command-name>/kios-shutdown</command-name>"}},
        {"type": "user", "timestamp": iso(8), "message": {"content": "one more thing"}},
    ])
    out = run(capsys)
    lines = out.splitlines()
    marked = [lines[i + 2] for i, l in enumerate(lines) if "[kios-shutdown]" in l]
    assert len(marked) == 1 and marked[0].endswith("--resume s1")


def test_pick_continues_chosen_session_in_its_folder(home, capsys, monkeypatch, tmp_path):
    repo = tmp_path / "repo"
    repo.mkdir()
    pdir = home / ".claude" / "projects" / "-repo"
    transcript(pdir, "old", [{"type": "user", "cwd": str(repo), "timestamp": iso(90), "message": {"content": "a"}}])
    transcript(pdir, "new", [{"type": "user", "cwd": str(repo), "entrypoint": "sdk-ts", "timestamp": iso(10),
                              "message": {"content": "b"}}])
    seen = {}

    def fake_run(cmd, input, stdout, text):
        seen["lines"] = input.splitlines()
        class R:
            returncode = 0
            stdout = seen["lines"][0] + "\n"  # first line = newest
        return R()

    monkeypatch.setattr(cs.shutil, "which", lambda name: "/usr/bin/fzf")
    monkeypatch.setattr(cs.subprocess, "run", fake_run)
    monkeypatch.setattr(cs.os, "execvp", lambda prog, args: seen.update(prog=prog, args=args))
    monkeypatch.chdir(tmp_path)
    cs.main(["--pick"])
    assert "air chat" in seen["lines"][0] and len(seen["lines"]) == 2
    assert seen["args"] == ["claude", "--resume", "new", "--fork-session"]
    assert Path.cwd() == repo


def test_control_characters_in_title_and_folder_stay_on_one_line(home, capsys, monkeypatch):
    transcript(home / ".claude" / "projects" / "-r", "n1", [
        {"type": "custom-title", "customTitle": "one\ntwo\tthree\x1b[31m"},
        {"type": "user", "cwd": "/no/such\nfolder", "timestamp": iso(5), "message": {"content": "x"}}])
    assert "one two three [31m" in run(capsys)
    seen = {}

    def fake_run(cmd, input, stdout, text):
        seen["input"] = input
        return type("R", (), {"returncode": 0, "stdout": input.splitlines()[-1] + "\n"})()

    monkeypatch.setattr(cs.shutil, "which", lambda name: "/usr/bin/fzf")
    monkeypatch.setattr(cs.subprocess, "run", fake_run)
    assert cs.main(["--pick"]) == 1  # the folder does not exist
    assert len(seen["input"].splitlines()) == 1 and "such folder" in seen["input"]


def test_wrong_types_do_not_break_the_list(home, capsys):
    pdir = home / ".claude" / "projects" / "-r"
    ok = {"type": "user", "cwd": "/r", "timestamp": iso(5), "message": {"content": "good prompt"}}
    odd = [{"type": "assistant", "message": "text"}, {"type": "user", "message": ["x"]},
           {"type": "user", "message": {"content": [{"type": "text", "text": None}]}},
           {"type": "custom-title", "customTitle": ["a"]}, {"type": "custom-title", "customTitle": 7},
           {"type": "ai-title", "aiTitle": {"a": 1}}]
    for i, rec in enumerate(odd):
        transcript(pdir, f"odd{i}", [rec, ok])
    transcript(pdir, "surrogate", [{"type": "custom-title", "customTitle": "half \ud800 char"}, ok])
    (home / ".air").mkdir()
    (home / ".air" / "session-lists.json").write_text(json.dumps({"hosts": {"h": {"sessions": {
        "1": {"title": "t", "_meta": "text"}, "2": {"title": "t", "_meta": {"x-air-ij": {"agentSessionId": ["l"]}}}}}}}))
    out = run(capsys)
    assert out.count("good prompt") == len(odd) and "half ? char" in out


def test_air_chat_continued_in_the_terminal_is_not_forked_again(home, capsys):
    transcript(home / ".claude" / "projects" / "-r", "m1", [
        {"type": "user", "cwd": "/r", "entrypoint": "sdk-ts", "timestamp": iso(9), "message": {"content": "a"}},
        {"type": "user", "cwd": "/r", "entrypoint": "cli", "timestamp": iso(5), "message": {"content": "b"}}])
    out = run(capsys)
    assert "terminal, account" in out and "--fork-session" not in out


def test_mentioning_kios_shutdown_is_not_saved(home, capsys):
    transcript(home / ".claude" / "projects" / "-r", "q", [
        {"type": "user", "timestamp": iso(5), "message": {"content": "what does /kios-shutdown do?"}}])
    assert "[kios-shutdown]" not in run(capsys)


def test_pick_refuses_other_storage_and_missing_claude(home, capsys, monkeypatch, tmp_path):
    rec = [{"type": "user", "cwd": str(tmp_path), "timestamp": iso(5), "message": {"content": "x"}}]
    monkeypatch.setattr(cs.subprocess, "run", lambda cmd, input, **k: type(
        "R", (), {"returncode": 0, "stdout": input.splitlines()[0] + "\n"})())
    monkeypatch.setattr(cs.os, "execvp", lambda *a: pytest.fail("must not start"))
    monkeypatch.setattr(cs.shutil, "which", lambda name: "/usr/bin/fzf" if name == "fzf" else None)
    transcript(home / ".claude" / "projects" / "-r", "here", rec)
    assert cs.main(["--pick"]) == 1 and "claude not found" in capsys.readouterr().err
    (home / ".claude" / "projects" / "-r" / "here.jsonl").unlink()
    monkeypatch.setattr(cs.shutil, "which", lambda name: f"/usr/bin/{name}")
    transcript(home / ".claude-other" / "projects" / "-r", "there", rec)
    assert cs.main(["--pick"]) == 1 and "claude-as" in capsys.readouterr().err


def test_pick_without_fzf_or_choice(home, capsys, monkeypatch):
    transcript(home / ".claude" / "projects" / "-r", "x", [{"type": "user", "timestamp": iso(5),
                                                            "message": {"content": "x"}}])
    monkeypatch.setattr(cs.shutil, "which", lambda name: None)
    assert cs.main(["--pick"]) == 1 and "needs fzf" in capsys.readouterr().err
    monkeypatch.setattr(cs.shutil, "which", lambda name: "/usr/bin/fzf")
    monkeypatch.setattr(cs.subprocess, "run", lambda *a, **k: type("R", (), {"returncode": 130, "stdout": ""})())
    assert cs.main(["--pick"]) == 1 and "Nothing chosen" in capsys.readouterr().err


def test_unknown_option_is_refused_not_searched(home, capsys):
    with pytest.raises(SystemExit) as e:
        cs.main(["--pik"])
    assert e.value.code == 2
    assert "Unknown option --pik" in capsys.readouterr().err


def test_folder_with_space_is_quoted_in_the_cd_line(home, capsys):
    transcript(home / ".claude" / "projects" / "-my-repo", "q1", [
        {"type": "user", "cwd": "/my repo", "timestamp": iso(60), "message": {"content": "x"}}])
    assert "cd '/my repo' && claude --resume q1" in run(capsys)
