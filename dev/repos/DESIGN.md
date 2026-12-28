# repos — design

**Why:** with agents in the cloud, merges happen away from the computer. A `git fetch`
only moves `origin/*`, so the local `main` stays old without a sign.

**Goal:** one command that shows the state of all chosen clones and moves default branches
forward. Usable by hand, by a script (`--json`, exit codes) and by an AI agent.
**Not a goal now:** a timer, a search for repositories that exist only on GitHub, a user
interface. Decide after some weeks of use.

## Other ways that were considered

| Way | Why not |
|---|---|
| [gitup](https://github.com/earwig/git-repo-updater) | according to its README it moves all branches with an upstream, and describes no "only report" per repository. Not tried out |
| run `wt sync` in each folder | after a failed fetch it compares with the old state, and it explains errors only for GitLab |

The safety rules come from `wt sync` (`sync_branch` in [`dev/wt/wt`](../wt/wt)), the code
is new. `wt sync` stays the tool for one repository with several long-lived branches.

## Decisions

- **The server names the default branch** (`git ls-remote --symref origin HEAD`). The local
  `origin/HEAD` can be missing or old.
- **Fetch only the default branch, into `origin/<branch>`** (`--refmap=`). The fetch settings
  of a clone can overwrite local branches, then even `status` would lose commits.
- **"Current" needs a proof:** after the fetch, `origin/<branch>` must contain the commit
  that the server named before.
- **Two ways to move a branch:** `git merge --ff-only` where it is checked out, otherwise
  `git update-ref <new> <old>`, which fails if the branch moved in the meantime.
- **Timeouts only for network commands.** A merge that is stopped halfway leaves
  half-written files. Git runs in its own session, so Ctrl+C does not stop it either.
- **No hook files.** They can be files of the clone, then new code from the server would run
  right after it arrived, in many clones at once.
- **Only commands that move a branch are printed.** The principle "explain-then-run" of this
  repository says every command. With 20 clones that would be over 100 lines that move nothing.
- **The settings are JSON and are never executed.** So the example is `example.json`, not
  `example.conf` as in the other tools.
- **The text of an error can come from a server.** It is shown short, without control
  characters and without credentials in URLs.
