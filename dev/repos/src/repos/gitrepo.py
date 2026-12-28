"""One repository: ask its server for the default branch, fetch, compare, and move the
local branch forward if that is safe. The only commands that change a local branch are
`git merge --ff-only` and `git update-ref <new> <old>`."""
import os
import re
import shlex
import signal
import subprocess
import sys
import threading
from dataclasses import dataclass
from pathlib import Path

TIMEOUT = 120  # seconds for each command that talks to a server
MAX_TEXT = 300  # characters of a message; a server can send any amount
stop = threading.Event()  # set by Ctrl+C: no new move starts, a move that already runs is finished

# States of a repository, in the order of the output. The README explains each one.
# OK: nothing to do. FAILED: no usable folder, or no answer from the server. Both decide the exit code.
STATES = ("unreachable", "missing", "blocked", "diverged", "ahead", "behind", "no-branch", "updated", "current", "ignored")
OK = ("updated", "current", "ignored")
FAILED = ("unreachable", "missing")


@dataclass
class Result:
    state: str  # one of STATES
    branch: str = ""
    behind: int = 0
    ahead: int = 0
    reason: str = ""
    kind: str = ""  # for unreachable: network, access, timeout or other


@dataclass
class Done:
    code: int
    out: str
    err: str
    timed_out: bool = False


class GitFailed(Exception):
    """A local git command that should always work did not."""


def _env(ssh: str | None = None) -> dict[str, str]:
    # GIT_DIR and the like would send every command to another repository.
    env = {k: v for k, v in os.environ.items()
           if k not in ("GIT_DIR", "GIT_WORK_TREE", "GIT_INDEX_FILE", "GIT_COMMON_DIR", "GIT_PREFIX", "GIT_NAMESPACE")}
    env |= {"LC_ALL": "C", "GIT_TERMINAL_PROMPT": "0", "GIT_ASKPASS": "", "SSH_ASKPASS_REQUIRE": "never",
            "GIT_OPTIONAL_LOCKS": "0"}
    if ssh:
        env["GIT_SSH_COMMAND"] = ssh
    return env


def git_command(folder: Path, *args: str) -> list[str]:
    # No hook files: a clone can keep them among its files, then a new hook would run right after it arrived.
    return ["git", "-C", str(folder), "-c", f"core.hooksPath={os.devnull}", *args]


def run_git(folder: Path, *args: str, timeout: float | None = None, ssh: str | None = None) -> Done:
    # An own session: a timeout must also end the ssh that git started, and Ctrl+C in the
    # terminal must not stop a merge halfway.
    p = subprocess.Popen(git_command(folder, *args), stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                         stderr=subprocess.PIPE, text=True, errors="replace", env=_env(ssh), start_new_session=True)
    try:
        out, err = p.communicate(timeout=timeout)
    except subprocess.TimeoutExpired:
        os.killpg(p.pid, signal.SIGTERM)  # git removes its lock files on this signal, but not on SIGKILL
        try:
            p.communicate(timeout=5)
        except subprocess.TimeoutExpired:
            os.killpg(p.pid, signal.SIGKILL)
            p.communicate()
        return Done(-1, "", f"no answer within {timeout:g} seconds", timed_out=True)
    return Done(p.returncode, out, err)


def _git(folder: Path, *args: str) -> str:
    done = run_git(folder, *args)
    if done.code != 0:
        raise GitFailed(first_message(done.err) or f"git {args[0]} failed")
    return done.out.strip()


def ssh_command(folder: Path) -> str | None:
    """The ssh command git would use here. Plain ssh gets options so that it never asks for a password,
    any other program stays as it is. None: GIT_SSH is set, and git uses that."""
    base = os.environ.get("GIT_SSH_COMMAND") or run_git(folder, "config", "core.sshCommand").out.strip()
    if not base:
        if os.environ.get("GIT_SSH"):
            return None
        base = "ssh"
    try:
        program = os.path.basename(shlex.split(base)[0])
    except (ValueError, IndexError):
        return base
    return f"{base} -o BatchMode=yes -o ConnectTimeout=10" if program == "ssh" else base


def clean(text: str) -> str:
    """Short, without credentials in URLs and without characters that could control the terminal."""
    text = re.sub(r"://[^/\s]*@", "://", text[:10 * MAX_TEXT])
    text = re.sub(r"(://[^?#\s'\"]*)[?#][^\s'\"]*", r"\1", text)
    text = "".join(c for c in text if c.isprintable()).strip()
    return text if len(text) <= MAX_TEXT else text[:MAX_TEXT] + "…"


def first_message(err: str) -> str:
    lines = [c for line in err.splitlines() if (c := clean(line))]
    errors = [c for c in lines if re.match(r"(fatal|error|ssh|ERROR)\b", c) or "denied" in c]
    return (errors or lines or [""])[0]


def failure_kind(err: str) -> str:
    if re.search(r"Could not resolve host|timed out|Failed to connect|Connection refused|(Network|Host) is unreachable|No route to host",
                 err, re.IGNORECASE):
        return "network"
    if re.search(r"Permission denied|could not read (Username|Password)|Authentication failed|not found|"
                 r"Host key verification failed|does not appear to be a git repository|"
                 r"returned error: 40[13]", err, re.IGNORECASE):
        return "access"
    return "other"


def _unreachable(done: Done, branch: str = "") -> Result:
    kind = "timeout" if done.timed_out else failure_kind(done.err)
    return Result("unreachable", branch, reason=first_message(done.err) or "git gave no reason", kind=kind)


def is_main_folder(folder: Path) -> bool:
    """A normal clone. Worktrees and submodules have a file named .git, not a folder."""
    return (folder / ".git").is_dir()


def origin_url(folder: Path) -> str:
    return run_git(folder, "config", "remote.origin.url").out.strip()


def main_folder_of(folder: Path) -> Path | None:
    """The main folder that a worktree belongs to."""
    done = run_git(folder, "rev-parse", "--path-format=absolute", "--git-common-dir")
    common = Path(done.out.strip())
    return common.parent if done.code == 0 and common.name == ".git" else None


def _git_file(worktree: Path, name: str) -> Path:
    return Path(_git(worktree, "rev-parse", "--path-format=absolute", "--git-path", name))


def _worktrees(folder: Path) -> list[tuple[Path, str]]:
    """Every worktree with the full name of its branch, '' if it has none."""
    found: list[tuple[Path, str]] = []
    for line in _git(folder, "worktree", "list", "--porcelain").splitlines():
        if line.startswith("worktree "):
            found.append((Path(line.removeprefix("worktree ")), ""))
        elif line.startswith("branch "):
            found[-1] = (found[-1][0], line.removeprefix("branch "))
    return found


def _in_progress(tree: Path, ref: str) -> str:
    """A rebase or bisect in this worktree. The branch is not "checked out" then, but git comes back to it."""
    for name in ("rebase-merge/head-name", "rebase-apply/head-name", "BISECT_START"):
        f = _git_file(tree, name)
        if f.is_file() and f.read_text(errors="replace").strip() in (ref, ref.removeprefix("refs/heads/")):
            return f"a {'bisect' if name == 'BISECT_START' else 'rebase'} of this branch is in progress in {tree}"
    return ""


def _why_not(folder: Path, worktrees: list[tuple[Path, str]], home: Path | None, ref: str, old: str, new: str) -> str:
    """Why the branch must not move from `old` to `new` now, '' if it may. `home` is the worktree where it is checked out."""
    if other := run_git(folder, "symbolic-ref", "--quiet", ref).out.strip():
        return f"it is only another name for {other}"
    for tree, _ in worktrees:
        # A deleted worktree stays in the list. In a new folder at the same place, git would work on another repository.
        if not (tree / ".git").exists() or main_folder_of(tree) != folder.resolve():
            if tree == home:
                return f"checked out in {tree}, which is not a worktree any more (see: git worktree prune)"
            continue
        if why := _in_progress(tree, ref):
            return why
    if not home:
        if run_git(folder, "config", "--type=bool", "merge.verifySignatures").out.strip() == "true":
            return "merge.verifySignatures is on, and git checks signatures only where the branch is checked out"
        return ""
    if _git_file(home, "MERGE_HEAD").is_file():
        return f"a merge is in progress in {home}"
    # Two worktree folders can have changed places. Then git would move the branch of the other one.
    if run_git(home, "symbolic-ref", "--quiet", "HEAD").out.strip() != ref:
        return f"{home} has another branch checked out than git worktree list says"
    # If the new commits replace a submodule with a file, the merge deletes its folder and your work in it.
    if re.search(r"^:160000 (?!160000)", _git(folder, "diff-tree", "-r", "--ignore-submodules=none", old, new), re.MULTILINE):
        return "the new commits remove a submodule. Copy your work out of its folder first, then run git pull"
    # Submodules do not count here: after a merge they still have the old commit, which looks like a change.
    if _git(home, "status", "--porcelain", "--untracked-files=no", "--ignore-submodules=all"):
        return f"uncommitted changes in {home}"
    return ""


def _move(folder: Path, home: Path | None, ref: str, old: str, new: str) -> Done:
    """Move the branch from `old` to `new`, and show the command first."""
    if home:
        args = ["merge", "--ff-only", "--no-squash", "--no-overwrite-ignore", "--quiet", new]
        why = "fast-forward the checked-out branch, stop if a file is in the way"
    else:
        args = ["update-ref", "-m", "repos sync: fast-forward", ref, new, old]
        why = "the branch is not checked out: move only its pointer, and only if nobody else moved it"
    where = home or folder
    print(f"# {why}\n> {clean(shlex.join(git_command(where, *args)))}", file=sys.stderr)
    # No timeout: stopping a merge halfway would leave half-written files.
    return run_git(where, *args)


def check(folder: Path, apply: bool) -> Result:
    """Compare the default branch with the server; with `apply`, also move it forward."""
    if not is_main_folder(folder):
        return Result("missing", reason="no git repository in this folder")
    try:
        return _check(folder, apply)
    except (GitFailed, OSError) as e:
        return Result("blocked", reason=clean(str(e)))


def _check(folder: Path, apply: bool) -> Result:
    ssh = ssh_command(folder)
    asked = run_git(folder, "ls-remote", "--symref", "origin", "HEAD", timeout=TIMEOUT, ssh=ssh)
    if asked.code != 0:
        return _unreachable(asked)
    name = re.search(r"^ref: refs/heads/(\S+)\tHEAD$", asked.out, re.MULTILINE)
    commit = re.search(r"^([0-9a-f]{40,64})\tHEAD$", asked.out, re.MULTILINE)
    if not name or not commit:
        return Result("blocked", reason="the server names no default branch (is the repository empty?)")
    branch, on_server = clean(name[1]), commit[1]
    ref, remote_ref = f"refs/heads/{name[1]}", f"refs/remotes/origin/{name[1]}"

    # Only this branch, and only to origin/<branch>: the fetch settings of a clone can overwrite local branches.
    fetched = run_git(folder, "fetch", "--quiet", "--no-recurse-submodules", "--refmap=", "origin",
                      f"+{ref}:{remote_ref}", timeout=TIMEOUT, ssh=ssh)
    if fetched.code != 0:
        return _unreachable(fetched, branch)
    old = run_git(folder, "rev-parse", "--verify", "--quiet", f"{ref}^{{commit}}").out.strip()
    if not old:
        return Result("no-branch", branch, reason=f"there is no local branch {branch}")
    # The proof for "current": the commit that the server named is really here.
    if run_git(folder, "merge-base", "--is-ancestor", on_server, remote_ref).code != 0:
        return Result("blocked", branch,
                      reason=f"origin/{branch} does not have the newest commit of the server after the fetch, try again")
    new = _git(folder, "rev-parse", "--verify", f"{remote_ref}^{{commit}}")
    ahead, behind = map(int, _git(folder, "rev-list", "--left-right", "--count", f"{old}...{new}").split())
    if ahead:
        return Result("diverged" if behind else "ahead", branch, behind, ahead)
    if not behind:
        return Result("current", branch)

    worktrees = _worktrees(folder)
    home = next((tree for tree, checked_out in worktrees if checked_out == ref), None)
    if why := _why_not(folder, worktrees, home, ref, old, new):
        return Result("blocked", branch, behind, reason=clean(why))
    if not apply or stop.is_set():
        return Result("behind", branch, behind)
    moved = _move(folder, home, ref, old, new)
    if moved.code != 0:
        return Result("blocked", branch, behind, reason=clean(" ".join(moved.err.splitlines()[:4])))
    if _git(folder, "rev-parse", "--verify", ref) != new:
        return Result("blocked", branch, behind, reason="git reported success, but the branch did not move")
    return Result("updated", branch, behind)
