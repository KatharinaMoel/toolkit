"""What happens to one repository. A test about moving a branch checks the branch itself, not only the report."""
import shutil
import subprocess
import time

import pytest
from conftest import FAKE, LOGIN, World, git

from repos import gitrepo


def sync(world, apply=True):
    return gitrepo.check(world.app, apply=apply)


def test_current(world):
    r = sync(world)
    assert (r.state, r.branch, r.behind) == ("current", "main", 0)


def test_checked_out_and_clean_is_forwarded_with_files(world):
    new = world.push("b.txt")
    r = sync(world)
    assert (r.state, r.behind) == ("updated", 1)
    assert world.tip() == new
    assert (world.app / "b.txt").exists()
    assert git(world.app, "status", "--porcelain") == ""


def test_status_only_reports(world):
    old = world.tip()
    world.push("b.txt")
    r = sync(world, apply=False)
    assert (r.state, r.behind) == ("behind", 1)
    assert world.tip() == old


def test_branch_not_checked_out_moves_without_touching_files(world):
    git(world.app, "checkout", "-q", "-b", "feature")
    new = world.push("b.txt")
    r = sync(world)
    assert r.state == "updated"
    assert world.tip() == new
    assert not (world.app / "b.txt").exists()
    assert git(world.app, "branch", "--show-current") == "feature"


def test_branch_checked_out_in_another_worktree(world, home):
    git(world.app, "checkout", "-q", "-b", "feature")
    other = home / "other"
    git(world.app, "worktree", "add", "-q", str(other), "main")
    world.push("b.txt")
    assert sync(world).state == "updated"
    assert (other / "b.txt").exists()
    assert git(other, "status", "--porcelain") == ""


def test_deleted_worktree_folder_blocks(world, home):
    git(world.app, "checkout", "-q", "-b", "feature")
    other = home / "other"
    git(world.app, "worktree", "add", "-q", str(other), "main")
    shutil.rmtree(other)
    old = world.tip()
    world.push("b.txt")
    r = sync(world)
    assert r.state == "blocked" and "not a worktree any more" in r.reason
    assert world.tip() == old


def test_tracked_change_blocks_and_survives(world):
    old = world.tip()
    world.push("b.txt")
    (world.app / "a.txt").write_text("mine\n")
    r = sync(world)
    assert r.state == "blocked" and "uncommitted changes" in r.reason
    assert world.tip() == old
    assert (world.app / "a.txt").read_text() == "mine\n"


def test_status_names_the_blocker_too(world):
    world.push("b.txt")
    (world.app / "a.txt").write_text("mine\n")
    assert sync(world, apply=False).state == "blocked"


def test_untracked_file_is_no_problem_unless_it_is_in_the_way(world):
    (world.app / "notes.txt").write_text("mine\n")
    world.push("b.txt")
    assert sync(world).state == "updated"
    (world.app / "c.txt").write_text("mine\n")
    old = world.tip()
    world.push("c.txt")
    r = sync(world)
    assert r.state == "blocked" and "c.txt" in r.reason
    assert world.tip() == old
    assert (world.app / "c.txt").read_text() == "mine\n"


def test_local_commit_is_reported_as_ahead(world):
    world.commit()
    mine = world.tip()
    r = sync(world)
    assert (r.state, r.ahead, r.behind) == ("ahead", 1, 0)
    assert world.tip() == mine


def test_diverged(world):
    world.commit()
    mine = world.tip()
    world.push("b.txt")
    r = sync(world)
    assert (r.state, r.ahead, r.behind) == ("diverged", 1, 1)
    assert world.tip() == mine


def test_rebase_of_the_branch_blocks(world):
    world.commit("a2.txt")
    git(world.app, "reset", "-q", "--hard", "HEAD~1")
    world.push("b.txt")
    env_editor = "sed -i -e 1ibreak"  # writes "break" into the first line of the plan: the rebase stops there
    git(world.app, "-c", f"sequence.editor={env_editor}", "rebase", "-q", "-i", "--root", check=False)
    assert (world.app / ".git" / "rebase-merge").is_dir()
    old = world.tip()
    r = sync(world)
    assert r.state == "blocked" and "rebase" in r.reason
    assert world.tip() == old


def test_bisect_of_the_branch_blocks(world):
    git(world.app, "bisect", "start", "-q")
    git(world.app, "checkout", "-q", "--detach")
    old = world.tip()
    world.push("b.txt")
    r = sync(world)
    assert r.state == "blocked" and "bisect" in r.reason
    assert world.tip() == old


def test_branch_that_moves_during_the_run_is_not_overwritten(world, monkeypatch):
    git(world.app, "checkout", "-q", "-b", "feature")
    world.commit()
    mine = world.tip("feature")
    world.push("b.txt")
    real = gitrepo.run_git

    def somebody_commits(folder, *args, **kw):
        if args[0] == "update-ref":
            git(world.app, "update-ref", "refs/heads/main", mine)
        return real(folder, *args, **kw)
    monkeypatch.setattr(gitrepo, "run_git", somebody_commits)
    assert sync(world).state == "blocked"
    assert world.tip() == mine


@pytest.fixture
def submodule(world, home):
    """`deps/lib` is a submodule on the server and in the clone. Returns the repository behind it."""
    lib = home / "lib"
    git(world.pusher, "clone", "-q", str(world.server), str(lib))
    git(world.pusher, "-c", "protocol.file.allow=always", "submodule", "add", "-q", str(lib), "deps/lib")
    git(world.pusher, "commit", "-q", "-m", "add submodule")
    git(world.pusher, "push", "-q", "origin", "main")
    assert sync(world).state == "updated"
    git(world.app, "-c", "protocol.file.allow=always", "submodule", "update", "-q", "--init")
    return lib


def test_new_commit_of_a_submodule_does_not_block_the_next_run(world, submodule):
    world.commit(folder=submodule)
    git(world.pusher / "deps" / "lib", "pull", "-q")
    git(world.pusher, "commit", "-q", "-am", "newer submodule")
    git(world.pusher, "push", "-q", "origin", "main")
    assert sync(world).state == "updated"
    world.push("b.txt")
    assert sync(world).state == "updated"


def test_work_in_a_submodule_survives_when_a_file_takes_its_place(world, submodule):
    (world.app / "deps" / "lib" / "a.txt").write_text("mine\n")
    git(world.pusher, "rm", "-q", "-f", "deps/lib")
    (world.pusher / "deps").mkdir(exist_ok=True)
    world.push("deps/lib")
    r = sync(world)
    assert r.state == "blocked" and "submodule" in r.reason
    assert (world.app / "deps" / "lib" / "a.txt").read_text() == "mine\n"


def test_removed_submodule_is_seen_when_the_settings_ignore_submodules(world, submodule):
    git(world.app, "config", "submodule.deps/lib.ignore", "all")
    git(world.pusher, "rm", "-q", "-f", "deps/lib")
    shutil.rmtree(world.pusher / "deps", ignore_errors=True)
    world.push("deps")  # a file in the place of the folder above
    assert sync(world).state == "blocked"
    assert (world.app / "deps" / "lib" / "a.txt").exists()


def test_worktree_folders_that_changed_places_block(world, home):
    git(world.app, "checkout", "-q", "--detach")
    one, two = home / "one", home / "two"
    git(world.app, "worktree", "add", "-q", str(one), "main")
    git(world.app, "worktree", "add", "-q", "-b", "feature", str(two))
    one.rename(home / "tmp")
    two.rename(one)
    (home / "tmp").rename(two)
    old = world.tip()
    world.push("b.txt")
    assert sync(world).state == "blocked"
    assert (world.tip(), world.tip("feature")) == (old, old)


def test_branch_that_is_only_another_name_blocks(world):
    git(world.app, "branch", "-q", "-m", "main", "real")
    git(world.app, "symbolic-ref", "refs/heads/main", "refs/heads/real")
    old = world.tip("real")
    world.push("b.txt")
    r = sync(world)
    assert r.state == "blocked" and "another name" in r.reason
    assert world.tip("real") == old


def test_own_merge_options_cannot_turn_the_update_into_something_else(world):
    git(world.app, "config", "branch.main.mergeoptions", "--squash")
    new = world.push("b.txt")
    assert sync(world).state == "updated"
    assert world.tip() == new


def test_success_without_a_moved_branch_is_not_updated(world, monkeypatch):
    world.push("b.txt")
    monkeypatch.setattr(gitrepo, "_move", lambda *args: gitrepo.Done(0, "", ""))
    assert sync(world).state == "blocked"


def test_conflicting_names_of_other_branches_do_not_stop_the_fetch(world):
    git(world.pusher, "push", "-q", "origin", "main:feat")
    git(world.app, "fetch", "-q")
    git(world.pusher, "push", "-q", "origin", ":feat", "main:feat/x")
    assert sync(world).state == "current"


def test_merge_in_progress_blocks(world):
    git(world.app, "checkout", "-q", "-b", "side")
    world.commit("side.txt")
    git(world.app, "checkout", "-q", "main")
    git(world.app, "merge", "-q", "--no-ff", "--no-commit", "-s", "ours", "side")
    world.push("b.txt")
    for apply in (False, True):
        r = sync(world, apply=apply)
        assert r.state == "blocked" and "a merge is in progress" in r.reason


def test_default_branch_comes_from_the_server(home):
    w = World(home, branch="trunk")
    git(w.app, "remote", "set-head", "origin", "--delete")
    w.push("b.txt")
    r = sync(w)
    assert (r.state, r.branch) == ("updated", "trunk")


def test_no_local_default_branch(world):
    git(world.app, "checkout", "-q", "-b", "feature")
    git(world.app, "branch", "-q", "-D", "main")
    r = sync(world)
    assert r.state == "no-branch"
    assert git(world.app, "branch", "--format=%(refname:short)") == "feature"


def test_unreachable_is_never_current(world):
    shutil.rmtree(world.server)
    r = sync(world)
    assert r.state == "unreachable"
    assert r.kind == "access"


def test_fetch_failure_after_a_good_answer_is_never_current(world, monkeypatch):
    world.push("b.txt")
    real = gitrepo.run_git

    def broken(folder, *args, **kw):
        if args[0] == "fetch":
            return gitrepo.Done(128, "", "fatal: unable to access: Could not resolve host: example.org")
        return real(folder, *args, **kw)
    monkeypatch.setattr(gitrepo, "run_git", broken)
    r = sync(world)
    assert (r.state, r.kind) == ("unreachable", "network")


def test_fetch_that_brings_nothing_is_never_current(world, monkeypatch):
    world.push("b.txt")
    real = gitrepo.run_git
    monkeypatch.setattr(gitrepo, "run_git", lambda folder, *args, **kw:
                        gitrepo.Done(0, "", "") if args[0] == "fetch" else real(folder, *args, **kw))
    r = sync(world)
    assert r.state == "blocked" and "origin/main" in r.reason


def test_fetch_settings_of_the_clone_cannot_change_local_branches(world):
    git(world.app, "checkout", "-q", "-b", "work")
    world.commit()
    git(world.app, "checkout", "-q", "--detach")
    mine, old = world.tip("work"), world.tip()
    git(world.pusher, "push", "-q", "origin", "main:work")
    git(world.app, "config", "remote.origin.fetch", "+refs/heads/*:refs/heads/*")
    world.push("b.txt")
    assert sync(world, apply=False).state == "behind"
    assert (world.tip("work"), world.tip()) == (mine, old)


def test_folder_at_the_place_of_a_deleted_worktree_blocks(world):
    git(world.app, "checkout", "-q", "-b", "feature")
    inside = world.app / ".wt" / "main"
    git(world.app, "worktree", "add", "-q", str(inside), "main")
    shutil.rmtree(inside)
    inside.mkdir()
    old, feature = world.tip(), world.tip("feature")
    world.push("b.txt")
    assert sync(world).state == "blocked"
    assert (world.tip(), world.tip("feature")) == (old, feature)


def test_ignored_file_in_the_way_survives(world):
    (world.app / ".git" / "info" / "exclude").write_text("settings.local\n")
    (world.app / "settings.local").write_text("mine\n")
    world.push("settings.local")
    r = sync(world)
    assert r.state == "blocked" and "settings.local" in r.reason
    assert (world.app / "settings.local").read_text() == "mine\n"


@pytest.mark.parametrize("checked_out", [True, False])
def test_required_signature_is_respected(world, checked_out):
    git(world.app, "config", "merge.verifySignatures", "true")
    if not checked_out:
        git(world.app, "checkout", "-q", "-b", "feature")
    old = world.tip()
    world.push("b.txt")
    r = sync(world)
    assert r.state == "blocked" and "signature" in r.reason
    assert world.tip() == old


def test_hooks_do_not_run(world, capsys):
    hook = world.app / ".git" / "hooks" / "post-merge"
    hook.write_text("#!/bin/sh\ntouch hook-ran\n")
    hook.chmod(0o755)
    world.push("b.txt")
    assert sync(world).state == "updated"
    assert not (world.app / "hook-ran").exists()
    assert "core.hooksPath=/dev/null" in capsys.readouterr().err  # the shown command is the one that ran


def test_missing_folder_and_plain_folder(home):
    assert gitrepo.check(home / "gone", apply=True).state == "missing"
    (home / "plain").mkdir()
    assert gitrepo.check(home / "plain", apply=True).state == "missing"


def test_plain_folder_inside_a_repo_does_not_reach_the_outer_repo(world):
    (world.app / "sub").mkdir()
    assert gitrepo.check(world.app / "sub", apply=True).state == "missing"


def test_empty_server(home):
    subprocess.run(["git", "init", "-q", "--bare", str(home / "empty.git")], check=True)
    subprocess.run(["git", "clone", "-q", str(home / "empty.git"), str(home / "c")], check=True, capture_output=True)
    r = gitrepo.check(home / "c", apply=True)
    assert r.state == "blocked" and "default branch" in r.reason


def test_git_variables_of_the_caller_do_not_redirect(world, home, monkeypatch):
    subprocess.run(["git", "init", "-q", str(home / "victim")], check=True)
    monkeypatch.setenv("GIT_DIR", str(home / "victim" / ".git"))
    assert sync(world).state == "current"


@pytest.mark.parametrize("text, kind", [
    ("ssh: Could not resolve hostname github.com: Name or service not known", "network"),
    ("ssh: connect to host x port 22: Connection timed out", "network"),
    ("fatal: unable to access 'https://x/': Failed to connect to x port 443", "network"),
    ("git@github.com: Permission denied (publickey).", "access"),
    ("fatal: could not read Username for 'https://github.com': terminal prompts disabled", "access"),
    ("ERROR: Repository not found.", "access"),
    ("Host key verification failed.", "access"),
    ("something new", "other"),
])
def test_kind_of_failure(text, kind):
    assert gitrepo.failure_kind(text) == kind


def test_message_hides_credentials_and_control_characters():
    msg = gitrepo.first_message(f"remote: \x1b[31mhello\nfatal: unable to access 'https://{LOGIN}@example.org/x.git/': no\n")
    assert msg == "fatal: unable to access 'https://example.org/x.git/': no"
    assert "\x1b" not in gitrepo.first_message("\x1b[31mred")
    assert gitrepo.clean(f"https://{LOGIN}@{FAKE}@example.org/x") == "https://example.org/x"
    assert gitrepo.clean(f"https://example.org/x?key={FAKE}' failed") == "https://example.org/x' failed"
    assert gitrepo.clean(f"https://example.org/x#{FAKE}") == "https://example.org/x"


def test_long_message_of_a_server_is_cut():
    assert len(gitrepo.first_message("ERROR: " + "x" * 100_000)) <= gitrepo.MAX_TEXT + 1


def test_timeout_also_ends_child_processes(world):
    git(world.app, "config", "alias.hang", "!sleep 30 & sleep 30")
    start = time.monotonic()
    done = gitrepo.run_git(world.app, "hang", timeout=0.5)
    assert done.timed_out and time.monotonic() - start < 5


def test_ssh_never_asks_and_keeps_the_own_ssh_command(world, monkeypatch):
    assert gitrepo.ssh_command(world.app) == "ssh -o BatchMode=yes -o ConnectTimeout=10"
    git(world.app, "config", "core.sshCommand", "ssh -i ~/.ssh/work")
    assert gitrepo.ssh_command(world.app).startswith("ssh -i ~/.ssh/work -o BatchMode=yes")
    monkeypatch.setenv("GIT_SSH_COMMAND", "plink -batch")
    assert gitrepo.ssh_command(world.app) == "plink -batch"


def test_timeout_lets_git_clean_up_first(world, home):
    git(world.app, "config", "alias.hang", f"!trap 'touch {home}/cleaned; exit' TERM; sleep 30 & wait")
    gitrepo.run_git(world.app, "hang", timeout=0.5)
    assert (home / "cleaned").exists()


def test_commands_to_the_server_never_ask_and_have_a_time_limit(world, monkeypatch):
    real, asked = gitrepo.run_git, {}

    def record(folder, *args, **kw):
        asked[args[0]] = kw
        return real(folder, *args, **kw)
    monkeypatch.setattr(gitrepo, "run_git", record)
    sync(world)
    for command in ("ls-remote", "fetch"):
        assert asked[command]["timeout"] == gitrepo.TIMEOUT and "BatchMode=yes" in asked[command]["ssh"]


def test_git_never_asks_in_the_terminal_or_a_window(monkeypatch):
    monkeypatch.setenv("GIT_ASKPASS", "/usr/bin/some-window")
    env = gitrepo._env()
    assert (env["GIT_TERMINAL_PROMPT"], env["GIT_ASKPASS"], env["SSH_ASKPASS_REQUIRE"]) == ("0", "", "never")


def test_own_ssh_program_is_left_alone(world, monkeypatch):
    monkeypatch.setenv("GIT_SSH", "/opt/my-ssh")
    assert gitrepo.ssh_command(world.app) is None
