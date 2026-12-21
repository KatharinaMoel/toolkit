# wt — design: `.` = here, `@` = main checkout, branch lookup, `wt setup`, ports without an MR

## Why

`wt` worked well for MR review worktrees (`wt new --mr 721 --db`, then
`wt run 721`: symlinked media, a DB copy, port 8721). It fell short in three
places:

1. **A worktree without an MR number** (a feature branch, maybe no MR yet):
   `wt run` gave up ("kein Port ableitbar") and always appended
   `RUN_SETTINGS`, whose module only exists after `--db`.
2. **A worktree not made by `wt`** (by an IDE, an agent or a plain
   `git worktree add`): no gitignored files, no symlinks, no DB copy.
   `wt link` only did the symlinks, and `wt` only found folders in
   `<repo>-worktrees/`.
3. **Remembering** the variants and the shell commands behind them, including
   `manage.py migrate` / `makemigrations` (which `wt run <x> migrate` already
   ran, but nobody knew).

Success: from any worktree, `wt setup .` once, then `wt run .` and
`wt run . migrate` — without knowing an MR number or a settings module name.

## Decisions

### Targets (every command that takes one: path, cd, ide, run, setup, drop)

| Target | Means |
|---|---|
| `.` | the worktree the shell stands in, also from a subfolder (changed: it used to mean the main checkout) |
| `@` | the main checkout, in every repo |
| main folder name, `WT_PREFIX` tag | the main checkout as before; the tag is new |
| `721`, `mr-721`, `abc-mr-721`, `feat-x` | a worktree folder as before |
| a branch name | the worktree where that branch is checked out — fallback after the folder lookup |
| a number without a folder (`938`) | the worktree where the source branch of MR/PR 938 is checked out, asked from the forge — last fallback; `path`, `cd`, `ide`, `run` only |

- **Lookup order:** folder first (as `find_wt` did), then the worktree that has
  the branch checked out (`git worktree list --porcelain`, wherever the folder
  is; unique, git never checks a branch out twice). Detached MR worktrees are
  reached by number only.
- **MR number of a branch worktree:** your own worktree is named after its
  branch (`abc-fix-login-message`), but the number you
  remember is the MR's (938). When the local chain finds nothing and the
  target is digits only, `wt` asks the forge for the MR's branch
  (GitLab `glab mr view <nr> -F json --jq .source_branch`, GitHub
  `gh pr view <nr> --json headRefName --jq .headRefName`), shown like every
  other step, and resolves it with the branch lookup above. A folder
  `mr-938` / `<tag>-mr-938` or a branch named `938` wins without network.
  No tool, no network, no login, an unknown number or an answer that is not a
  plain branch name (letters, digits, `. _ - /`) → a note plus an error that
  names the MR; a branch that no worktree has checked out → an error naming the
  MR, the branch and `wt new --branch <b>` / `wt new --mr <nr>`. The tool's own
  error message is not hidden (it goes to stderr, like in `wt run --mr`).
- **`drop` and `setup` never ask the forge.** A mistyped number (983 for 938)
  can belong to another MR whose branch is also checked out here, i.e. to
  another of your own worktrees with unpushed work. For `path`, `cd`, `ide` and
  `run` that is harmless and visible: `wt` prints MR, branch and folder before
  anything happens. `drop` removes that worktree, and `setup` writes into it
  (files, links, with `--db` a DB copy named after the wrong folder). Both also
  should not depend on the network or on the forge's current state. They stop
  with the old "not found" error plus a hint: `wt path <nr>` shows the folder,
  then pass it or the branch. The switch is opt-in (`TARGET_ASK_FORGE`, set by
  `path`/`ide`, `cd` and `run` resolve through `path`), so a new command does
  not get the lookup by accident.
  Alternatives: allow it in `drop` with a confirmation prompt — fails without
  a terminal (`!` commands, scripts), see the DB-copy stop below; allow it in
  `setup` only (it never overwrites) — one rule for both is easier to
  remember, and the folder is one `wt path` away. Price: `wt drop 938` for
  your own branch worktree needs the folder or the branch name.
- `@` rather than another symbol: zsh leaves it alone, and `resolve_slug`
  never allows it in a folder name, so it cannot collide. `..` would suggest
  the parent folder, `^` and `~` are expanded by zsh.
- `.` follows the logical `$PWD` (longest worktree path it starts with), so a
  linked folder such as `<worktree>/.reviews`, physically inside the main
  checkout, still means the worktree. `git rev-parse --show-toplevel` is the
  fallback.
- Every resolved target must be a worktree of this repo; anything else is
  refused. Resolved paths are symlink-free.
- `wt drop` refuses the main checkout and the worktree the shell stands in,
  judged by the resolved folder, not the typed name. A branch slug equal to
  `WT_PREFIX` is refused by `wt new --branch`, like one starting with it.

### Port for `wt run` (first match wins)

1. `--port N`
2. main checkout → `PORT_BASE`; folder `mr-<nr>` / `<tag>-mr-<nr>` →
   `PORT_BASE + nr mod 1000` (unchanged)
3. `--mr <nr>` → the same, without network
4. a number as target, resolved through the MR's branch (`wt run 938`) →
   `PORT_BASE + 938 mod 1000`. The number is known and already belongs to
   that MR, so the server gets the port a review worktree of the same MR would
   get. Detected offline in `run` (target digits only, found folder not an MR
   folder, no branch named like the number), no second forge call.
   Alternative: the folder port (9000 + cksum) as for any branch worktree —
   stable even if the same worktree is reached by branch or folder name. Price
   of the choice: `wt run 938` and `wt run fix/pdf` start the same worktree on
   different ports (8938 vs 9xxx), and a review worktree `mr-938` started next to
   it collides on 8938 (the busy-port check stops the second server).
5. `--mr` alone → ask the forge for the open MR/PR of the checked-out branch
   (GitLab `glab mr list --source-branch <b> -F json --jq '.[0].iid'`, GitHub
   `gh pr list --head <b> --json number --jq '.[0].number'`); no hit, no tool,
   no network → a note, then 6
6. otherwise a fixed port `9000 + cksum(folder name) mod 1000` — offline,
   the same on every start, apart from the MR ports

`wt` always says where the port came from. An address passed by the user
(`runserver 8001`) is used as is and skips all of this.

### `wt setup <target> [--db]`

Runs the steps `wt new` runs on an existing worktree: copy `COPY_FILES`,
symlink `LINK_DIRS`, compare `requirements.txt`, with `--db` the DB copy and
the settings shim. It is the only command for this; **`wt link` is gone**
(calling it only points to `wt setup`). Nothing is ever overwritten — a step
whose result is already there says so — so it can run again. The main
checkout is the source and is refused. `wt new` uses the same steps, so
`--db` now works for `wt new --branch` too.

### Database copies

- **Name:** `DB_COPY_PREFIX` + MR number for MR folders; otherwise + the
  folder name without the `WT_PREFIX` tag, lower case, `_` for anything but
  letters and digits (`abc-feat-x` → `review_feat_x`). From the folder, not
  the branch, so it survives a `git switch` and works for detached worktrees.
  More than 63 bytes is refused (Postgres would cut it silently).
- **Ownership:** the shim in the worktree decides. `wt setup --db` / `wt new
  --db`: copy exists and this worktree's shim points to it → "already there";
  copy exists but no shim here points to it (`feat-x` and `feat_x` give the
  same name) → abort, never share. `wt new --db` checks before it creates the
  worktree.
- **`wt drop --db`** drops the DB named in the shim, checked before the
  worktree (and the shim with it) is removed, and only if it exists. A shim
  naming `DB_TEMPLATE` or a name without `DB_COPY_PREFIX` is never treated as a
  copy. Without a shim only MR folders drop `<prefix><nr>`; for other folders
  `wt` prints the `dropdb` command instead of guessing whose copy it is.

### Own session cookie in the shim

Browsers keep cookies per host, not per port. The main checkout (main DB) and
a worktree with a copy, both on `127.0.0.1`, share Django's `sessionid`, but
each server looks the session up in its own database: logging in on one logs
you out on the other. With `SETTINGS_SHIM_COOKIES=1` the shim also sets
`SESSION_COOKIE_NAME = 'sessionid_<copy>'`. Worktrees on the main DB have no
shim and keep the shared cookie, which is correct for them. Default `0`, since
`wt` is not only for Django projects.

Only the session cookie, not the CSRF cookie: the CSRF cookie holds a secret
that does not depend on the database, so a shared one works on both servers,
and projects often read it by its default name in JavaScript (`csrftoken`).
Renamed, those requests would fail with 403 in the worktree. Side effect of the
shared CSRF cookie: logging in on one server renews it, so a form already open
on the other fails once with 403; reloading the page fixes it.

Existing shims: `wt setup <target> --db` appends the missing line to a regular
file whose DB line names this copy, and keeps the DB line and a session cookie
name already set. Not through a symlink, and not to a file `wt` did not write
(no DB line for this copy).

Alternatives: rewrite the shim from scratch with the DB name read from it —
loses lines added by hand; a new command or `--force` for the shim — one more
thing to remember for a one-line change; a separate cookie file next to the
shim — the shim would have to import it, and `wt drop` would have one more file
to own. Price: `wt setup` is no longer strictly "never changes a file" (it only
appends), a running server reloads and logs you out once in that worktree, and
project code that reads the session cookie as `sessionid` instead of
`settings.SESSION_COOKIE_NAME` sees the other server's cookie there. The
cookie name is taken from the copy name only when that has letters, digits and
`_` only.

### More lines in a new shim

`SETTINGS_SHIM_EXTRA=(...)` appends project lines to a newly written shim, one
array entry per line, e.g. a Django mail backend that prints mails in the
terminal. Reason: a review server sent mails through the real provider with a
local key that was not valid, so codes and links never arrived, and the same two
lines had to be typed into every new shim by hand.

Only new shims. An existing shim may hold lines added by hand, and an entry can
assign the same setting in a different way; deciding whether a line is "already
there" would mean parsing Python. The cookie line is different: `wt` writes it
itself and can recognise it. Alternatives: append to existing shims as well,
skipping lines already present word for word — misses `X = 1` versus `X=1` and
appends twice; a separate extra file the shim imports — one more file for
`wt drop` to own. Price: an existing worktree needs the lines by hand. The
entries are written as given, so a wrong line breaks the shim's import; `wt`
does not check them.

### Unsaved work in `wt drop`

`git worktree remove` refuses a worktree with uncommitted changes or untracked
files, but only at the end — after `wt drop` has removed the links. A refused
drop used to leave a worktree without `media`, venv and `.reviews`. Now
`wt drop` reads `git status --porcelain -z` first (unquoted paths, so link
names with spaces still match), after the server check and
before anything changes: any line aborts with the files listed and the
command to repeat (`--db` kept) or to force. The links from `LINK_DIRS` are
not counted (an untracked symlink `<dir>` appears when the ignore rule is
`<dir>/`). `--force` skips the check and is passed to `git worktree remove`.

Alternatives: keep relying on `git worktree remove` (old behaviour) — the
refusal comes last, the links are already gone and the `--force` hint drops
`--db`; put the links back after a failed remove — repairs instead of
preventing. Price: one extra `git status` per drop, and a file that appears
between the check and the remove is still caught only by Git.

### Running server in `wt drop`

`wt drop` refuses while a `manage.py` process has its working directory inside
the worktree (`/proc/<pid>/cwd`, `/proc/<pid>/cmdline`), on any port and also
with `--force`. `wt run` starts the server with `cd <worktree>`, so that is where
its own server always sits. The error names the PIDs and the command to repeat.

Cause: the check used to be "something listens on `PORT_BASE + nr`". A foreign
service on that port (a container publishing it) blocked every drop of that MR,
even with `--force`, and a server started with `--port` elsewhere was missed, so
the worktree could vanish under it.

Alternatives: keep the port check and ask `ss -p` who owns the port — still misses
`--port`, and a container shows up as `pasta`; check every process with its cwd in
the worktree — a second terminal standing there would block too; `lsof +D` —
slow on big trees and not always installed. Price: needs `/proc` (Linux) or
`lsof -d cwd` (macOS; no `+D` tree walk), without either no check; only
processes of the same user are visible, and a `manage.py` started from outside
with a path into the worktree is not found.

### DB copy left behind by `wt drop`

Without `--db`, `wt drop` asks Postgres whether the copy the worktree owns
exists (the shim's name if it is a copy, else `<prefix><nr>` for MR folders)
and, if so, stops before anything changes, naming `--db` and `--keep-db`
(`--force` kept). The shim goes with the worktree, and with it the only record
of which copy belonged there, so this is the last moment to decide. `--keep-db`
skips the check and prints the `dropdb` command; `--db --keep-db` is refused.
If the container cannot be asked, `drop` says so and goes on — a stopped
container must not block removing a worktree.

`wt list` names copies with `DB_COPY_PREFIX` that no worktree claims (its
shim, its MR number or its folder name, the template never) and prints the
`dropdb` commands. It never drops: a copy may belong to a worktree of another
clone or be kept on purpose. Without `DB_COPY_PREFIX` there is no orphan search,
since every database would look like one.

Alternatives: ask "drop the copy too? [y/N]" — hangs or fails silently without
a terminal (`!` commands, scripts), and a default answer would either lose data
or keep orphans; drop the copy by default — a worktree is cheap to recreate,
a copy with test data may not be; only warn after the worktree is gone — the
shim is gone then, too. Price: one `psql` call per `drop` without `--db` when
`DB_CONTAINER` is set.

### Open IDE window in `wt drop`

Cause: a worktree was removed while a PyCharm window on it was still open.
PyCharm wrote `<worktree>/.idea/workspace.xml` again afterwards, and a folder
with only `.idea/` stayed behind. Closing the window after the removal most
likely does not help either, since an IDE saves its project files when a window
closes (not verified separately).

Before removing, `wt drop` warns, after all checks that can stop it:

- **JetBrains IDEs:** `recentProjects.xml` in
  `${XDG_CONFIG_HOME:-~/.config}/JetBrains/<product><version>/options/` marks
  open projects with `opened="true"` on the `RecentProjectMetaInfo` of the
  entry whose key is the path (`$USER_HOME$` stands for the home folder). The
  mark is written only when the IDE saves its settings, a few minutes after a
  window opens or closes, and it stays after the IDE quits (to reopen the
  projects on start); old versions keep their last state for good. So the file
  counts only while that IDE version runs: some process holds a file open in
  its config folder (`find /proc/*/fd -lname '<dir>/*'` on the resolved path,
about 50 ms). Checked
  read-only on PyCharm 2026.3 (Linux); other products and versions are assumed
  to use the same format.
- **Any process** whose working directory is inside the worktree (the same
  `/proc` scan as the server check): terminals, also an IDE's built-in one,
  and agents. They are named with PID and process name.

Both only warn. The JetBrains mark can be minutes late in both directions,
and the obvious way past a stop, `--force`, also deletes uncommitted work. A
stop would need a flag of its own just to get past a hint that may be stale.
What is left behind is harmless and easy to spot: a folder without `.git` that
holds nothing but `.idea/` or `.vscode/` is named with its `rm -rf` command
right after `git worktree remove`, and by `wt list` for `<repo>-worktrees/`.
If Git still lists it (deleted by hand, then recreated), `wt drop` adds
`git worktree prune`. `wt drop`
on such a folder refuses and prints the same command (before, it failed on
`git status`), and any other non-worktree folder is refused as well. `wt`
deletes none of them: like orphaned DB copies, they are reported, not removed,
and closing the window has to come first anyway.

Alternatives: abort and ask for `--force` (it also drops unsaved work); a new
`--ide-ok` flag (one more flag for a hint); ask the IDE itself (no documented
interface for open projects was found); `lsof +D` on the worktree (slow,
not always installed, and the IDE keeps no file inside it open: on the machine
checked, PyCharm held only files in its own cache folders, and its cwd was the
home folder); per-project cache files under `~/.cache/JetBrains/…/projects/<name>.<hash>/`
(the hash is internal); VS Code's window state (not verified, not detected).
Price: the JetBrains check depends on an undocumented file; a window opened in
the last minutes may go unnoticed; a closed one may still be reported; only
`.idea/` and `.vscode/` count as leftovers.

### Settings for `wt run`

Only when `SETTINGS_SHIM_PATH` is configured: shim present in the worktree →
`RUN_SETTINGS` (the copy); missing → `SETTINGS_SHIM_IMPORT` (the main DB),
with a note before the start and a clear warning before `migrate`. Without
`SETTINGS_SHIM_PATH` the old behaviour stays: `RUN_SETTINGS` is always
appended. An explicit `--settings` is never touched. No new config key.

### Memory guard for `runserver`

Context (06.12.2026): the laptop (23 GB, zram swap only) froze for minutes and
the kernel OOM killer ended a desktop app. The dev server was not the cause
(~240 MB), but it is the one process that can always be restarted, so it should
go first and never take the machine with it.

Options: (a) `choom -n 1000` only - sets the order but no limit, and acts only
after the minutes of thrashing; (b) a `ulimit -v` - counts virtual memory, which
Python and its libraries reserve far beyond what they use; (c) a systemd scope
with `MemoryMax` plus `choom` - exact cgroup limit, own scope under app.slice
(out of whatever cgroup the terminal or IDE sits in), order via oom_score_adj.
Chosen: (c), only for `runserver`, only when `systemd-run`, `choom` and the user
manager (`systemctl --user show-environment`) are there; otherwise as before with
a note. Both tools `exec` the command, so cwd, argv, Ctrl+C and output stay the
same, and the `wt drop` server check (cwd + `manage.py` in argv) still works.

Found in the hand test, not by the stubbed tests: `MemoryMax` counts RAM only,
so without `MemorySwapMax=0` the server just moved into zram; and with
`MemoryHigh` set, a process that cannot swap is throttled almost to a halt at
that line instead of being killed. Hence swap 0 and `RUN_MEMORY_HIGH` empty by
default.

From the review (devil's advocate), checked by hand: systemd-run fails hard on
a scope name that is still loaded ("already loaded", e.g. a second server on the
same port with another address, or a stale scope) and on a value it cannot parse
(`MemoryMax=1500MB`) - and then the server does not start at all. So everything
that can fail is checked before: the limits and the oom value against a pattern,
the memory controller in the user manager's `cgroup.controllers`, and the scope
name via `systemctl --user show -p LoadState` (taken → `-<pid>` appended). On a
failed check the server starts unguarded with a note: a dev server that does not
start is worse than one without a limit. On macOS the guard stays silent instead
of printing a note on every start. Price: a server above the limit dies with exit 137 instead of slowing
down; a raised oom_score_adj also makes it the first victim when something
else fills the memory.

### Locked template

Without a copy the server runs on the main DB, which is also `DB_TEMPLATE`;
while it runs, `createdb -T` fails. The main-DB note in `wt run` says so, and
the `createdb` error names a server or psql on the main DB as the usual cause.
No abort in advance.

### Smaller calls

- No `wt migrate` alias: `wt run . migrate` / `makemigrations` is enough.
- `wt new --mr` without `--db` ends with `wt run <nr>` instead of `RUN_HINT`,
  which names the shim settings that do not exist then.
- Paths from `git worktree list` may contain anything; every path in a shown
  and executed command is quoted with `printf %q`.

## Non-goals and anti-goals

- Not: zsh completion, other ports for MR worktrees, network lookups without
  `--mr` — except a number target that no folder or branch matches (`path`,
  `cd`, `ide`, `run`).
- Never: overwrite a file in a worktree; migrate the main DB silently; run a
  step without showing it first (explain-then-run stays the principle).

## Known limits

- MR 1000, 2000, … share `PORT_BASE` with the main checkout, and two non-MR
  folders can get the same 9xxx port; only the busy-port check catches that.
- A non-MR folder named only by digits gets the DB name of an MR copy.
- `shim_db` reads only the exact line `settings_shim` writes.
- The server check in `wt drop` reads `/proc` (Linux) or asks `lsof` (macOS);
  with neither it finds nothing and does not block. The same holds for the
  process warning. The IDE warning needs `/proc`.
- The open-IDE warning knows JetBrains IDEs only and lags behind the IDE by
  its save interval (minutes).
- `has_addr` does not recognise `localhost:8001` or `[::]:8000`.
  It also takes a number that belongs to an option as an address
  (`runserver --verbosity 2`) and then appends no port; found in the review of
  the memory guard, older than it, not fixed.
- The `migrate` warning only fires when `migrate` is the first argument.
- Number targets via the forge: a GitHub PR from a fork reports the fork's
  branch name (`headRefName`); a local branch with another name is not found.
  Only the remote `REMOTE` points to is asked (`cd <main checkout> && glab …`).
  A closed or merged MR still reports its branch, so an old number can lead to
  a worktree that now holds other work on that branch.
- `wt drop` on a worktree with submodules or a locked one (`git worktree
  lock`): `git status` is clean, so the links go before `git worktree remove`
  refuses (a locked one even with `--force`). `wt setup .` brings the links back.

- The memory guard needs systemd and util-linux `choom`; on macOS there is no
  limit. The tests stub both, so the real scope is checked only by hand.

## Verification

`bash dev/wt/test_wt.sh` covers targets (`.` from subfolders and linked
folders, `@`, tag, branch lookup outside the worktree folder, non-worktree
paths, a number resolved through `glab`/`gh` spy stubs — GitLab and GitHub,
local folders first without any forge call, no worktree for the branch, a
failing or missing tool, an answer with shell characters, the port of
`wt run <nr>`, and `drop`/`setup` refusing without a forge call), ports (fixed, `--mr` with and without number, glab/gh stubs and a
PATH without them), settings choice, `wt setup` (paths with spaces, no
overwrite, idempotence, DB ownership, template and prefix guards, dangling
symlink shim, session cookie line in new and existing shims), `wt drop --db`, the server check of `wt drop` (fake `manage.py`
processes via `exec -a`, a foreign listener on the MR port), the DB-copy stop
of `wt drop` with `--keep-db` and orphaned copies in `wt list` (docker stub), the
open-IDE warning (a fake `recentProjects.xml` and a `sleep` holding a file open
in its config folder; a closed project and a version that does not run stay
silent), processes inside the worktree, IDE leftovers after the removal (a `git`
stub that recreates `.idea/`), in `wt list` and as a `wt drop` target, and
the `wt link` pointer. A manual test in a
real repo: `wt run <nr>` in an MR worktree, `wt setup .` + `wt run .` in an
IDE-made worktree, `wt setup . --db` + `wt run . migrate`, `wt drop <x> --db`.
