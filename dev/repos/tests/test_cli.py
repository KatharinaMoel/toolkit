import json
import shutil
import subprocess

import pytest
from conftest import FAKE, LAUNCHER, LOGIN, World, git

from repos import cli, config, gitrepo


def run(capsys, *args):
    code = cli.main(list(args))
    out = capsys.readouterr()
    return code, out.out, out.err


def test_without_config_status_says_what_to_do(capsys):
    code, out, err = run(capsys, "status")
    assert code == 2 and "repos scan" in err and out == ""


def test_scan_finds_main_folders_only(world, home, capsys):
    git(world.app, "worktree", "add", "-q", "-b", "x", str(home / "src" / "app-x"))
    subprocess.run(["git", "init", "-q", str(home / "src" / "no-remote")], check=True)
    deep = home / "src" / "group" / "tool"
    subprocess.run(["git", "clone", "-q", str(world.server), str(deep)], check=True)
    hidden = home / "src" / ".cache" / "x"
    subprocess.run(["git", "clone", "-q", str(world.server), str(hidden)], check=True)
    code, out, _ = run(capsys, "scan", str(home / "src"), "--json")
    assert code == 0
    assert [r["path"] for r in json.loads(out)["found"]] == ["~/src/app", "~/src/group/tool"]
    assert not config.path().exists()


def test_scan_save_remembers_the_folder_and_hides_known_repos(world, home, capsys):
    run(capsys, "scan", str(home / "src"), "--save")
    assert json.loads(config.path().read_text())["roots"] == ["~/src"]
    run(capsys, "add", str(world.app))
    _, out, _ = run(capsys, "scan", "--json")
    assert json.loads(out)["found"] == []


def test_scan_suggests_report_for_folders_that_run_code(world, home, capsys):
    units = home / ".config" / "systemd" / "user"
    units.mkdir(parents=True)
    (units / "job.service").write_text("[Service]\nExecStart=%h/src/app/run.sh\n")
    near = home / "src" / "ap"  # the beginning of "app"
    linked = home / "src" / "linked"
    for folder in (near, linked):
        subprocess.run(["git", "clone", "-q", str(world.server), str(folder)], check=True)
    (home / ".local" / "bin").mkdir(parents=True)
    (home / ".local" / "bin" / "tool").symlink_to(linked / "a.txt")
    _, out, _ = run(capsys, "scan", str(home / "src"), "--json")
    found = {r["path"]: (r["suggested_mode"], r["why"]) for r in json.loads(out)["found"]}
    assert found["~/src/app"] == ("report", "job.service")
    assert found["~/src/ap"] == ("update", "")
    assert found["~/src/linked"] == ("report", "~/.local/bin/tool")


def test_scan_looks_inside_a_repo_without_a_server(world, home, capsys):
    outer = home / "notes"
    subprocess.run(["git", "init", "-q", str(outer)], check=True)
    subprocess.run(["git", "clone", "-q", str(world.server), str(outer / "inner")], check=True)
    _, out, _ = run(capsys, "scan", str(outer), "--json")
    assert [r["path"] for r in json.loads(out)["found"]] == ["~/notes/inner"]


def test_scan_sees_a_service_that_uses_a_link_to_the_folder(world, home, capsys):
    (home / "code").symlink_to(home / "src")
    units = home / ".config" / "systemd" / "user"
    units.mkdir(parents=True)
    (units / "job.service").write_text("[Service]\nExecStart=%h/code/app/run.sh\n")
    _, out, _ = run(capsys, "scan", str(home / "src"), "--json")
    assert json.loads(out)["found"][0]["suggested_mode"] == "report"


def test_scan_sees_a_command_when_the_remembered_folder_is_a_link(world, home, capsys):
    (home / "code").symlink_to(home / "src")
    config.path().parent.mkdir(parents=True)
    config.path().write_text('{"roots": ["~/code"]}')
    (home / ".local" / "bin").mkdir(parents=True)
    (home / ".local" / "bin" / "tool").symlink_to(world.app / "a.txt")
    _, out, _ = run(capsys, "scan", "--json")
    assert json.loads(out)["found"][0]["suggested_mode"] == "report"


def test_scan_missing_folder_is_an_error(home, capsys):
    code, _, err = run(capsys, "scan", str(home / "nope"))
    assert code == 2 and "nope" in err


def test_scan_hides_credentials(world, home, capsys):
    git(world.app, "remote", "set-url", "origin", f"https://{LOGIN}@example.org/app.git")
    _, out, _ = run(capsys, "scan", str(home / "src"), "--json")
    assert FAKE not in out and "https://example.org/app.git" in out


def test_add_changes_the_mode_and_keeps_one_entry(world, capsys):
    run(capsys, "add", str(world.app))
    run(capsys, "add", str(world.app), "--mode", "report")
    assert json.loads(config.path().read_text())["repos"] == [{"path": "~/src/app", "mode": "report"}]


def test_add_again_keeps_the_mode(world, capsys):
    run(capsys, "add", str(world.app), "--mode", "report")
    run(capsys, "add", str(world.app))
    assert [r.mode for r in config.load().repos] == ["report"]


def test_settings_that_cannot_be_written_are_named(world, home, capsys):
    (home / ".config").write_text("a file, not a folder")
    code, _, err = run(capsys, "add", str(world.app))
    assert code == 2 and ".config" in err


def test_add_refuses_worktree_and_plain_folder(world, home, capsys):
    other = home / "other"
    git(world.app, "worktree", "add", "-q", "-b", "x", str(other))
    code, _, err = run(capsys, "add", str(other))
    assert code == 2 and "~/src/app" in err
    assert run(capsys, "add", str(home))[0] == 2
    assert not config.path().exists()


def test_sync_updates_and_exit_code_is_0(world, capsys):
    run(capsys, "add", str(world.app))
    new = world.push("b.txt")
    code, out, err = run(capsys, "sync")
    assert code == 0 and "updated" in out and "~/src/app" in out
    assert "merge --ff-only" in err  # the command is shown, apart from the result
    assert world.tip() == new


@pytest.mark.parametrize("args", [("status",), ("sync", "--dry-run")])
def test_commands_that_only_look(world, capsys, args):
    run(capsys, "add", str(world.app))
    old = world.tip()
    world.push("b.txt")
    code, out, _ = run(capsys, *args)
    assert code == 1 and "behind" in out
    assert world.tip() == old


def test_mode_report_is_never_forwarded(world, capsys):
    run(capsys, "add", str(world.app), "--mode", "report")
    old = world.tip()
    world.push("b.txt")
    code, out, _ = run(capsys, "sync", "--json")
    repo = json.loads(out)["repos"][0]
    assert code == 1 and repo["state"] == "behind" and repo["mode"] == "report"
    assert world.tip() == old


def test_mode_ignore_is_not_contacted(world, capsys):
    run(capsys, "add", str(world.app), "--mode", "ignore")
    shutil.rmtree(world.server)
    code, out, _ = run(capsys, "sync", "--json")
    assert code == 0 and json.loads(out)["repos"][0]["state"] == "ignored"


def test_unreachable_gives_2_and_the_others_still_run(world, home, capsys):
    second = home / "second"
    second.mkdir()
    w2 = World(second)
    run(capsys, "add", str(world.app))
    run(capsys, "add", str(w2.app))
    shutil.rmtree(world.server)
    new = w2.push("b.txt")
    code, out, _ = run(capsys, "sync")
    assert code == 2 and "unreachable" in out
    assert w2.tip() == new


def test_ctrl_c_moves_nothing_more(world, capsys, monkeypatch):
    run(capsys, "add", str(world.app))
    old = world.tip()
    world.push("b.txt")
    real, reached = gitrepo.check, []

    # Ctrl+C arrives while the checks run. The replaced shutdown() runs one more check, like a thread
    # that is not finished yet.
    def interrupted(self, function, items):
        def pressed(*_):
            raise KeyboardInterrupt
        monkeypatch.setattr(self, "shutdown", lambda **_: reached.append(real(world.app, apply=True).state))
        return map(pressed, items)
    monkeypatch.setattr(cli.ThreadPoolExecutor, "map", interrupted)
    monkeypatch.setattr(cli.ThreadPoolExecutor, "__exit__", lambda *_: None)
    code, _, err = run(capsys, "sync")
    assert code == 130 and "stopping" in err
    assert reached == ["behind"] and world.tip() == old


@pytest.mark.parametrize("text", [
    "{", "[]", '{"repos": [{"path": "~/x", "mode": "push"}]}', '{"repos": [{"mode": "update"}]}', '{"repo": []}',
    '{"repos": [{"path": "relative", "mode": "update"}]}',
])
def test_broken_config_is_named_and_kept(home, capsys, text):
    config.path().parent.mkdir(parents=True)
    config.path().write_text(text)
    code, _, err = run(capsys, "sync")
    assert code == 2 and "config.json" in err
    assert run(capsys, "add", str(home))[0] == 2
    assert config.path().read_text() == text


def test_example_config_is_valid(home):
    config.path().parent.mkdir(parents=True)
    shutil.copy(LAUNCHER.parent / "example.json", config.path())
    assert {r.mode for r in config.load().repos} == {"update", "report", "ignore"}


def test_launcher_works_through_a_link(home):
    link = home / "repos"
    link.symlink_to(LAUNCHER)
    done = subprocess.run([str(link), "--help"], capture_output=True, text=True, check=False)
    assert done.returncode == 0 and "sync" in done.stdout
