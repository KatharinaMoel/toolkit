"""Command line of repos."""
import argparse
import json
import sys
from concurrent.futures import ThreadPoolExecutor
from dataclasses import asdict
from pathlib import Path

from . import config, gitrepo, scan
from .config import short

PARALLEL = 6


def parser() -> argparse.ArgumentParser:
    p = argparse.ArgumentParser(prog="repos", description="See which local git repositories are out of date, and move "
                                "their default branches forward. Never pushes and never changes your own work.")
    sub = p.add_subparsers(dest="command", required=True)
    c = sub.add_parser("scan", help="list repositories that are not in the settings yet")
    c.add_argument("folders", nargs="*", metavar="folder", help="where to search (default: the remembered folders)")
    c.add_argument("--save", action="store_true", help="remember these folders for the next scan")
    c.add_argument("--json", action="store_true")
    c = sub.add_parser("add", help="add a repository, or change its mode")
    c.add_argument("folder")
    c.add_argument("--mode", choices=config.MODES,
                   help="update: move forward; report: only tell; ignore: leave alone (default: the mode it has, or update)")
    c = sub.add_parser("status", help="fetch and compare, change no local branch")
    c.add_argument("--json", action="store_true")
    c = sub.add_parser("sync", help="fetch, and move the default branch forward where that is safe")
    c.add_argument("--dry-run", action="store_true", help="the same as status")
    c.add_argument("--json", action="store_true")
    return p


def fail(message: str) -> int:
    print(f"repos: {message}", file=sys.stderr)
    return 2


def cmd_scan(args) -> int:
    cfg = config.load() or config.Config()
    folders = [Path(f).expanduser().resolve() for f in args.folders] or cfg.roots
    if not folders:
        return fail("where should I search? For example: repos scan ~/src --save")
    for f in folders:
        if not f.is_dir():
            return fail(f"no such folder: {f}")
    known = {r.path.resolve() for r in cfg.repos}
    found = []
    for repo in sorted({r for f in folders for r in scan.find(f)} - known):
        why = scan.runs_code(repo)
        found.append({"path": short(repo), "url": gitrepo.clean(gitrepo.origin_url(repo)),
                      "suggested_mode": "report" if why else "update", "why": why})
    if args.save:
        cfg.roots += [f for f in folders if f not in cfg.roots]
        config.save(cfg)
    if args.json:
        print(json.dumps({"searched": [short(f) for f in folders], "found": found}, indent=2, ensure_ascii=False))
        return 0
    for r in found:
        note = f"   (used by {r['why']})" if r["why"] else ""
        print(f"{r['suggested_mode']:<7} {gitrepo.clean(r['path'])}  {r['url']}{note}")
    print(f"{len(found)} not in the settings yet." + (" Add one with: repos add <folder> --mode <mode>" if found else ""))
    return 0


def cmd_add(args) -> int:
    folder = Path(args.folder).expanduser().resolve()
    cfg = config.load() or config.Config()
    if not gitrepo.is_main_folder(folder):
        main = gitrepo.main_folder_of(folder) if (folder / ".git").is_file() else None
        return fail(f"{folder} is a worktree, add its main folder: {short(main)}" if main
                    else f"no git repository in {folder}")
    if not gitrepo.origin_url(folder):
        return fail(f"{folder} has no remote named origin")
    mode = args.mode or next((r.mode for r in cfg.repos if r.path.resolve() == folder), "update")
    cfg.repos = [r for r in cfg.repos if r.path.resolve() != folder] + [config.Repo(folder, mode)]
    config.save(cfg)
    print(f"{short(folder)}: {mode}   (saved in {short(config.path())})")
    return 0


def describe(r: gitrepo.Result, mode: str) -> str:
    commits = f"{r.behind} commit{'s' if r.behind != 1 else ''}"
    if r.state == "updated":
        return f"{commits} new"
    if r.state == "ahead":
        return f"{r.ahead} local, not pushed"
    if r.state == "diverged":
        return f"{commits} behind, {r.ahead} local"
    if r.state == "behind":
        return f"{commits} behind" + (", mode report" if mode == "report" else "")
    if r.state == "blocked" and r.behind:
        return f"{commits} behind: {r.reason}"
    return f"{r.kind}: {r.reason}" if r.kind else r.reason


def cmd_check(args, apply: bool) -> int:
    cfg = config.load()
    if not cfg or not cfg.repos:
        return fail("no repositories in the settings yet. Start with: repos scan <folder> --save, then repos add <folder>")

    def one(repo: config.Repo) -> gitrepo.Result:
        if repo.mode == "ignore":
            return gitrepo.Result("ignored")
        return gitrepo.check(repo.path, apply=apply and repo.mode == "update")
    gitrepo.stop.clear()
    with ThreadPoolExecutor(PARALLEL) as pool:
        try:
            results = list(pool.map(one, cfg.repos))
        except KeyboardInterrupt:
            gitrepo.stop.set()
            print("repos: stopping. No new branch is moved, the checks that already run may take a few minutes to end", file=sys.stderr)
            pool.shutdown(cancel_futures=True)
            raise
    rows = sorted(zip(cfg.repos, results), key=lambda x: (gitrepo.STATES.index(x[1].state), str(x[0].path)))

    if args.json:
        print(json.dumps({"repos": [{"path": short(c.path), "mode": c.mode, **asdict(r)} for c, r in rows]},
                         indent=2, ensure_ascii=False))
    else:
        width = max(len(short(c.path)) for c, _ in rows)
        for c, r in rows:
            if r.state != "ignored":
                print(f"{r.state:<11} {short(c.path):<{width}}  {r.branch:<8} {describe(r, c.mode)}".rstrip())
        count = {s: n for s in gitrepo.STATES if (n := sum(r.state == s for _, r in rows))}
        print("\n" + ", ".join(f"{n} {s}" for s, n in count.items()))
    states = {r.state for _, r in rows}
    return 2 if states & set(gitrepo.FAILED) else 1 if states - set(gitrepo.OK) else 0


def main(argv: list[str] | None = None) -> int:
    args = parser().parse_args(argv)
    try:
        if args.command == "scan":
            return cmd_scan(args)
        if args.command == "add":
            return cmd_add(args)
        return cmd_check(args, apply=args.command == "sync" and not args.dry_run)
    except (config.ConfigError, OSError) as e:
        return fail(str(e))
    except KeyboardInterrupt:
        return 130
