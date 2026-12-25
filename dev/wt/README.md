# wt — disposable git worktrees, explained as they run

Review a GitLab merge request or GitHub pull request, or work on a second branch **without touching
your main checkout** — and run several in parallel.

## The problem

`glab mr checkout <nr>` switches the branch in your main working tree. That
disturbs every other session working there, and two reviews at once are
impossible. Worse: if the project uses a local database, an MR that ships
migrations mutates the shared schema for every other branch.

## The idea

- One **disposable worktree per MR**, created detached on the forge's read-only ref (GitLab `refs/merge-requests/<nr>/head`,
  GitHub `refs/pull/<nr>/head`) — no local branch, no branch collisions,
  the main tree stays untouched.
- Optionally one **database copy per MR** via Postgres template cloning
  (`createdb -T` — a fast file-level copy). Migrations hit only the copy;
  the base database stays clean.
- Every step is printed with a one-line explanation before it runs
  (*explain-then-run*), so using the tool teaches you the underlying git.

## Usage

```text
wt new --mr <nr> [--db] [--ide]      # disposable worktree from the MR/PR ref (+ DB copy, + open in IDE); --pr is an alias
wt new --branch <name> [--db] [--ide] # working worktree from a (remote) branch
wt setup <target> [--db]             # set up an existing worktree the way `wt new` would (never overwrites)
wt run <target> [args]               # manage.py in that worktree (default: runserver); `wt help run`
wt drop <target> [--db|--keep-db] [--force] # remove worktree (and its DB copy, or keep it)
wt list                              # show worktrees, review DB copies, orphaned copies and IDE leftovers
wt path <target>                     # print the path, nothing else
wt pick                              # fuzzy picker (fzf): main checkout + all worktrees -> path
wt ide [<target>]                    # open in your IDE (IDE_CMD, default `pycharm`); no arg: picker
wt cd [--ide] [<target>]             # cd there; no arg: picker (needs the shell integration)
```

Which command uses which building block — and that only `wt new` contains the
steps of `wt setup` — is shown in [bausteine.svg](bausteine.svg) (labels in German).
Every command with the shell commands it runs, on one page: [CHEATSHEET.md](CHEATSHEET.md) (German).

### Targets

| Target | Means |
|---|---|
| `.` | the worktree the shell stands in (also from a subfolder) |
| `@`, the main folder's name, the `WT_PREFIX` tag | the main checkout |
| `721`, `mr-721`, `abc-mr-721`, `feat-x` | a worktree folder in the sibling folder `<repo>-worktrees/` |
| `feat/x` | a branch: the worktree where it is checked out, wherever it lives and however its folder is named (worktrees made by an IDE or plain `git worktree add`) |
| `938` without a folder `mr-938` | your branch worktree for MR/PR 938: `wt` asks the forge for the MR's branch (`glab mr view` / `gh pr view`, needs network and login), then finds the worktree that has it checked out. `path`, `cd`, `ide` and `run` only; `wt run 938` gets port 8938 |
| `/abs/path` | a worktree of this repo |

A folder name wins over a branch of the same name, and both win over the
forge lookup: a review worktree `mr-938` is found without network. `drop` and
`setup` never ask the forge — a mistyped number could point to another of your
own worktrees — so give them the folder or the branch (`wt path 938` shows it).
Every target must be a worktree of this repo; anything else is refused. The picker lists folder
names with the branch currently checked out there in brackets, so a worktree
for the branch `main` (`wt new --branch main`) is simply `wt cd main`.
Branch and folder names typed for `wt new` may contain letters, digits and `. _ - /` only;
paths found by `git worktree list` may contain anything and are quoted with
`printf %q` in every command `wt` shows and runs.
`TARGET_BRANCH` defaults to the remote's default branch (`refs/remotes/<REMOTE>/HEAD`); `REMOTE` and `FORGE` (gitlab/github, auto-detected from the remote URL) are config variables too. The requirements check only runs when the project has a `requirements.txt`, and never aborts the run.

If the main checkout is not on `TARGET_BRANCH` (and that branch exists
locally), `wt` prints a hint whenever you switch there; it never switches
branches itself. `wt drop` refuses the main checkout and the worktree the
shell stands in, however they are named (`.`, folder or branch), and a
worktree with uncommitted changes or untracked files — before it removes
anything, listing the files; `--force` removes them too. A `manage.py` still
running inside the worktree (any port) stops it even with `--force` (Linux:
read from `/proc`; macOS: from `lsof`). Before removing, it warns when a JetBrains IDE still has
the worktree open or other processes (terminals, agents) still work inside it,
see [PyCharm](#pycharm-and-other-ides).

### Setting up an existing worktree

`wt setup <target> [--db]` runs the same steps as `wt new` on a worktree that
already exists — one made by PyCharm, Claude Code or a colleague's `git
worktree add`: copy `COPY_FILES`, symlink `LINK_DIRS`, compare
`requirements.txt`, and with `--db` create a DB copy plus the settings shim.
Every step that finds its result already there says so and does nothing, so
it is safe to run again; a file in the worktree is never overwritten. The
main checkout is the source of all of it and is refused.

DB copies are named `DB_COPY_PREFIX` + MR number for `mr-<nr>` folders, and
`DB_COPY_PREFIX` + the folder name without the `WT_PREFIX` tag otherwise
(`abc-feat-x` -> `review_feat_x`; lower case, `_` for anything but letters and
digits; more than 63 bytes is refused). The shim in a worktree is what ties a
copy to it: `wt setup --db` and `wt new --db` refuse a copy of that name that
no shim here points to (it belongs to another worktree), and `wt drop --db`
drops the DB the shim names — checked before the worktree goes, and never the
template or a name without `DB_COPY_PREFIX`. Without a shim, `wt drop --db`
drops `<prefix><nr>` for MR folders only; for other folders it prints the
`dropdb` command instead of guessing. Without `--db`, `wt drop` stops before
anything changes when the copy the worktree owns (shim, else `<prefix><nr>`)
exists, and names both commands: `--db` drops it, `--keep-db` keeps it on
purpose. `wt list` names copies that no worktree claims any more (orphaned)
and prints the `dropdb` commands; it never drops anything.

### Keeping the main branches current

`git fetch` only moves `origin/*`; a local `dev` checked out in the main
folder silently falls behind, so merged changes seem to be missing.
`wt sync` fetches and fast-forwards `TARGET_BRANCH` and `main` (or the list in
`SYNC_BRANCHES`). A branch that no worktree has checked out is moved with
`git update-ref <new> <old>`, which only succeeds if it still points at the
old commit. A checked-out branch is fast-forwarded with `git merge --ff-only`
only when its worktree has no tracked changes and runs no `manage.py`;
untracked files are fine unless the incoming commits add one of the same name,
in which case git stops without changing anything. Local commits, diverged
history or a rebase in progress make sync skip the branch and say why. When
the new commits touch a `migrations/` folder, sync says so.
A `<repo>/.worktree.conf` that you have not approved is not loaded by `sync`:
sync runs unattended and fast-forwards that very file, so it would execute
code from the remote unreviewed. Put values for sync in `~/.config/wt/<repo>.conf`.

`wt sync --install-timer [--every 30min]` writes a systemd user service and
timer (`~/.config/systemd/user/wt-sync-<repo>-<hash>.*`) that run
`wt sync --notify` two minutes after boot and then every interval;
`--notify` sends a desktop notification only for skipped branches and new
migrations. The service sets `GIT_SSH_COMMAND="ssh -o BatchMode=yes"` so a
locked SSH key fails instead of hanging; sync then compares against the last
fetched state. `--uninstall-timer` removes both files.

#### Wenn GitLab nicht erreichbar ist

Scheitert der Fetch über SSH, ordnet `wt sync` die Ursache ein und nennt den Fall
in der Meldung (auch im Journal des Timers). Im Normalfall läuft keine dieser Proben.

- **Proben:** `timeout 10 glab api --hostname <host> version` (HTTPS) und
  `timeout 10 ssh -T -o BatchMode=yes -o ConnectTimeout=5 git@<host>` (SSH, mit
  `GIT_SSH_COMMAND`, wenn gesetzt, wie git selbst). Nur wenn beide keine Verbindung
  bekommen, prüft `curl https://github.com`, ob das Internet geht. Den Host liest
  wt aus der Remote-URL (`git@host:…` oder `ssh://…`); bei anderen URLs gibt es
  keine Probe.
- **Fälle:** `ok` (GitLab erreichbar), `https-only` (SSH-Port zu, HTTPS geht –
  oft nur mit VPN), `ssh-key` (SSH-Anmeldung abgelehnt), `gitlab-down`
  (Serverfehler wie HTTP 502 oder „Internal API unreachable“), `fu-unreachable`
  (GitLab weg, Internet da – VPN einschalten?), `offline`, `unknown`.
- **Ausweg über HTTPS:** nur bei `https-only` und `ssh-key` holt wt einmal über
  HTTPS, angemeldet über glab. Die Einstellungen gelten nur für diesen einen
  git-Aufruf (`git -c credential.helper=… -c url.https://<host>/.insteadOf=…`,
  `GIT_TERMINAL_PROMPT=0`); keine Konfig-Datei wird geändert. Bei allen anderen
  Fällen vergleicht sync mit dem zuletzt geholten Stand.
- Nicht abgedeckt: ein SSH-Port in der Remote-URL (`ssh://git@host:2222/…`) –
  die Probe prüft dann Port 22, und der HTTPS-Ausweg schreibt die URL nicht um.

### Ports and settings for `wt run`

For `runserver`, the first match wins: `--port N`; the main checkout gets
`PORT_BASE` (8000); an `mr-<nr>` folder gets `PORT_BASE + nr mod 1000`;
`--mr <nr>` gives the same without network; a number as target that was
resolved through the MR's branch (`wt run 938`) gives the same for that
number; plain `--mr` asks `glab`
(GitLab) or `gh` (GitHub) for the open MR/PR of the checked-out branch;
otherwise a fixed port 9000-9999 from the folder name — the same on every
start. A lookup that finds nothing, or a missing tool, is a note, never an
abort. An address you pass yourself (`runserver 8001`) is used as is.

With `SETTINGS_SHIM_PATH` configured, the shim decides the database: present
in the worktree -> `RUN_SETTINGS` (the copy); missing -> `SETTINGS_SHIM_IMPORT`
(the main DB), with a note — a server on the main DB keeps `createdb -T` from
copying it, and `migrate` there changes it for every branch. Without
`SETTINGS_SHIM_PATH`, `RUN_SETTINGS` is always appended. An explicit
`--settings` is left alone.

Browsers keep cookies per host, not per port: the main checkout on
`127.0.0.1:8000` and a worktree with a DB copy on `127.0.0.1:8042` share
Django's session cookie, but each server finds the session only in its own
database, so logging in on one logs you out on the other.
`SETTINGS_SHIM_COOKIES=1` writes `SESSION_COOKIE_NAME = 'sessionid_<copy>'` into
the shim. The CSRF cookie stays shared: it does not depend on the database, and
JavaScript often reads it as `csrftoken`. Worktrees without a copy use the main
DB and keep the shared session cookie, which is right there. For an existing
shim, `wt setup <target> --db` appends the line and keeps the DB line and a
session cookie name already set; this is the one change `wt setup` makes to a
file in the worktree. A running server reloads, and you log in once more in
that worktree. Code that reads the session cookie as `sessionid` sees the other
server's cookie there; it should read `settings.SESSION_COOKIE_NAME`. Logging in
on one server renews the shared CSRF cookie, so a form already open on the other
fails once with 403; reloading the page fixes it. Default `0`: cookies are left
alone.

`SETTINGS_SHIM_EXTRA=(...)` appends more lines to a new shim, one array entry
per line, e.g. a Django mail backend that prints mails in the terminal. A shim
that already exists stays as it is, also with `wt setup <target> --db`; add the
lines there by hand.

`wt run` uses the active venv (`python`); without one it falls back to `RUN_PYTHON`
from the config (relative to the main checkout, e.g. its venv), then to `python` from PATH.

On Linux, `wt run … runserver` starts the server in its own systemd scope
`wt-runserver-<port>` with a memory limit (`RUN_MEMORY_MAX`, default 1500M, no
swap) and `oom_score_adj` 1000: a leaking dev server ends alone, and on a full
machine it goes first instead of the IDE or the desktop. Restart it with the same
command. Without `systemd-run`, `choom` or a reachable user manager (macOS, ssh)
it starts as before and says so (on macOS silently); `RUN_GUARD=0` turns it off.
An invalid limit in the config or a scope name already in use never blocks the
start: the first starts unguarded with a note, the second gets a unique name.
The start command that `wt new` prints as a hint calls `manage.py` directly and
has no guard; `wt run <nr>` has.

Explanations go to **stderr**, results to **stdout** — so `cd "$(wt path 42)"`
and other substitutions stay clean.

## What it looks like

Every step prints the exact command plus one line of *why* — using the tool
teaches the underlying git:

```text
$ wt new --mr 42 --db

* Konfig geladen: ~/.config/wt/myproject.conf

* vorhandene Datenbanken abfragen
  > docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database"
  ┄┄┄

* Forge: gitlab (aus der URL von 'origin'; FORGE in der Konfig setzen, falls falsch)

* MR-Stand unter benanntem Ref holen (ohne Checkout; + erlaubt Force-Push-Updates)
  > git -C ~/repos/myproject fetch origin +refs/merge-requests/42/head:refs/mr/42
  ┄┄┄

* Wegwerf-Worktree detached anlegen - kein lokaler Branch, keine Branch-Kollision
  > git -C ~/repos/myproject worktree add --detach ~/repos/myproject-worktrees/abc-mr-42 refs/mr/42
  ┄┄┄

* gitignorte Datei '.env' in den Worktree kopieren (Inhalt wird nie angezeigt)
  > cp ~/repos/myproject/.env ~/repos/myproject-worktrees/abc-mr-42/.env
  ┄┄┄

* Zielbranch aktualisieren, damit der requirements-Vergleich stimmt
  > git -C ~/repos/myproject fetch -q origin dev
  ┄┄┄

* requirements.txt unveraendert gegenueber origin/dev -> Haupt-venv mitnutzen ist ok.

* vorhandene Datenbanken abfragen
  > docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database"
  ┄┄┄

* DB-Kopie 'review_42' per Postgres-Template anlegen (dateiweise Kopie, fast sofort)
  > docker exec my_postgres_container createdb -U postgres -T my_project_db review_42
  ┄┄┄

* Shim in .git/info/exclude eintragen (lokal ignoriert, gilt fuer alle Worktrees, blockiert 'worktree remove' nicht)
  > echo app/settings_review.py >> ~/repos/myproject/.git/info/exclude
  ┄┄┄

* Settings-Shim erzeugen: app/settings_review.py (gitignored; fixe 2-Zeilen-Vorlage, zeigt nur auf die DB-Kopie)
  > cat > ~/repos/myproject-worktrees/abc-mr-42/app/settings_review.py
    | from app.settings_local import *  # noqa: F401,F403
    | DATABASES['default']['NAME'] = 'review_42'

* Fertig. Naechste Schritte von Hand:
  cd ~/repos/myproject-worktrees/abc-mr-42
  python app/manage.py runserver 127.0.0.1:8042 --settings=app.settings_review
  wt run 42   (Server starten; wt run 42 migrate fuer manage.py-Befehle)
```

Git's own progress lines are left out. The first `psql` lookup checks before
anything is created that `review_42` does not exist yet. The `.git/info/exclude`
step runs once per repo. With the shell integration below, the `cd` line is
replaced by the `cd` itself (`* Wechseln nach abc-mr-42 [detached]`).

## Shell integration (zsh)

A script runs as a child process and can never change its parent shell's
directory — that is why tools like `nvm` or `z` are shell functions. `wt.zsh`
wraps the script in a small function: it asks the script for the path
(`wt path` or `wt pick`) and does the `cd` itself, shown like every other step.

```bash
echo 'source /path/to/toolkit/dev/wt/wt.zsh' >> ~/.zshrc
```

With it loaded:

- `wt new …` ends inside the new worktree (`cd -` takes you back)
- `wt cd <target>` jumps into an existing worktree, `wt cd @` back to the
  main checkout, `wt cd .` to the root of the worktree you are in, plain
  `wt cd` opens the picker (Esc leaves you where you are)
- `wt cd --ide …` additionally opens the target in your IDE
- everything else passes through unchanged
- non-interactive shells (agents, scripts, hooks) never get their cwd moved

## PyCharm (and other IDEs)

`wt ide <x>` runs `IDE_CMD <path>` detached from the terminal. Whether that
opens a new window or replaces the current one is PyCharm's setting
*Settings | Appearance & Behavior | System Settings | Open project in*.
Notes from setting this up with PyCharm 2026.2 (verify against your version):

- **One window per worktree** works best: each window has exactly one Git root,
  so the commit tool commits to that worktree's branch. All windows share one
  IDE process and memory; close a worktree's window when you're done
  (`wt drop` reminds you).
- There is **no documented command-line flag to *attach*** a directory to an
  open project — attaching is only a button in the "open project" dialog.
- **Close the window before `wt drop`.** An IDE window left open on a removed
  worktree writes its project files again later, for example when you close
  it, and so recreates the folder with only `.idea/` inside. `wt drop` warns
  beforehand when a JetBrains IDE lists the worktree as an open project: its
  `recentProjects.xml` (under `~/.config/JetBrains/<product><version>/options/`)
  marks it `opened="true"`, and a process of that IDE version is running. This
  is a hint, not proof: the IDE writes the file only every few minutes, so a
  window opened or closed just now can be missed or still be reported. That is
  why `wt drop` only warns and never stops for it. Other IDEs are not detected,
  but their terminals are: `wt drop` names every process whose working directory
  is inside the worktree.
- **Leftovers.** A folder that is no worktree and holds only `.idea/` or
  `.vscode/` is reported right after `wt drop` (if the IDE was quick) and, in
  `<repo>-worktrees/`, by `wt list`, each with the `rm -rf` command; `wt drop` on such a
  folder refuses and prints the same command. `wt` never deletes it itself.
- PyCharm's own **Git | Worktrees** tab (switch by double-click) only works for
  projects with a single Git root. Attached worktrees or leftover entries under
  *Settings | Version Control | Directory Mappings* turn the project into a
  multi-root project and hide the tab. *Remove from Project View* removes the
  folder but **not** its VCS mapping — remove that one separately.

## Configuration

`wt` works with zero config (worktree + file copies only). Project specifics
come from these files, both read if present, the later one winning:

1. `<repo>/.worktree.conf` — committed, if a team shares the flow
2. `~/.config/wt/<reponame>.conf` — personal, keeps the repo clean

Both files are sourced as shell code. The `.worktree.conf` in the repo can
arrive from the remote, so `wt` loads it only after you approved its exact
content, whether git tracks it or not:
in a terminal it shows the file (or the diff since your last approval) and
asks once; the approval is stored as `<blob hash> <repo>` in
`~/.config/wt/trusted`. Any change to the file asks again. Without a terminal
(script, pipe, timer) `wt` stops with an error until the file is approved —
it does not fall back to defaults, because a run without the team values
could use the wrong port or database. `wt help` needs no approval; `sync`
skips an unapproved file and carries on. The personal config needs no approval.

Details of the check: the hash is taken over the raw bytes (no git filters);
`wt` copies the file once and shows, hashes and sources that same copy, so
swapping the file during the prompt changes nothing; a file with control
characters (escape, carriage return) is not offered for approval, because a
terminal could hide what it does; and the prompt prints the file through
`cat -v`, so bytes outside ASCII show up as `M-…` instead of reaching the
terminal.

What this does not stop: a program that may write to your home directory can
add a line to `~/.config/wt/trusted` itself, and one that opens a
pseudo-terminal can answer the prompt. The check guards against code that
arrives with a pull and would otherwise run unseen; it is not a sandbox.
An approved config that itself sources other files from the repo pulls in
their later changes unchecked.

See [example.conf](example.conf) for all variables, and [GUIDE.md](GUIDE.md) for
a worked example that derives a config step by step from a real project. Forge, remote and target branch are auto-detected; override them with `FORGE`, `REMOTE`, `TARGET_BRANCH`. Real config files contain
internal names (containers, databases, paths) — keep them local.

### Folder prefix

`WT_PREFIX` (repo config only; an exported environment variable is ignored) puts a short tag in front of every worktree folder: `WT_PREFIX="abc"` gives `abc-mr-721` and `abc-feat-x`. That keeps folders recognisable outside the repo (IDE recent projects, window titles, `wt pick`) when several repos have worktrees like `mr-3`. Letters and digits only, taken literally (no case change); anything else aborts. Only the folder name changes: DB copies (`<DB_COPY_PREFIX><nr>`), ports and branch names stay as they are.

Lookup (`wt path/cd/ide/setup/run/drop`) finds the same folder for `721`, `mr-721` and `abc-mr-721`: first `<prefix>-<slug>`, then the slug without the tag (`5` finds a folder `mr-5`). A tag is never stripped, so `wt new --branch` refuses a branch whose slug starts with the tag (`wt path abc-fix` could not tell branch `abc-fix` from the folder `abc-fix` of branch `fix`) and a branch whose slug is `mr-<digits>` (branch `123` or `mr/123` would share its folder with MR 123). `wt drop` and `wt run` derive the MR number (port, DB copy) from the folder name that was found (`mr-721` or `abc-mr-721`), never from what was typed.

Folders created before the tag was set are still found; `wt` shows the `git worktree move <old> <new>` command to rename them but never runs it (close the IDE window on the folder first). `wt new` refuses to create a second folder next to such an old one for the same MR/branch.

If `WT_PREFIX` is unset in every config, `wt` uses plain folder names and `wt new` ends with a reminder to pick a tag. `WT_PREFIX=""` means plain names on purpose and silences the reminder.

## Requirements

- Bash ≥ 3.2, Git ≥ 2.31 (`wt` uses `git rev-parse --path-format`)
- The process checks of `wt drop` (running server, other processes) read `/proc`
  on Linux and ask `lsof` elsewhere; with neither they find nothing and do not
  block. The open-IDE warning needs `/proc` (Linux only)
- Optional on Linux: the memory guard of `wt run … runserver` needs `systemd-run`
  with a running user manager and `choom` (util-linux); without them the server
  starts unguarded with a note
- `wt pick` and argument-less `wt cd` / `wt ide` need [fzf](https://github.com/junegunn/fzf)
- `--db` steps additionally need Docker **or** Podman (docker CLI emulation)
  with a running Postgres container
- Tested on Fedora Linux 44 against a self-hosted GitLab; the GitHub path (`--pr`) is covered by offline tests;
  `refs/merge-requests/<nr>/head` (GitLab) and `refs/pull/<nr>/head` (GitHub) are standard server-side refs

## Install

```bash
ln -s "$(pwd)/wt" ~/.local/bin/wt                  # from this directory; ~/.local/bin on PATH
echo "source $(pwd)/wt.zsh" >> ~/.zshrc            # optional: auto-cd + `wt cd`
sudo dnf install fzf                               # optional: the picker
```

## macOS

`wt` runs with the stock macOS tools: Apple's `/bin/bash` 3.2, BSD `realpath`,
`sed`, `grep`, and no GNU coreutils. **Not yet tested on real Mac hardware** —
the stand-ins below are covered by `test_wt.sh`, which simulates a Mac `PATH`
on Linux, and the test suite also passes under bash 3.2. Steps for a first
check on a Mac: [MACOS-TEST.md](./MACOS-TEST.md).

Where Linux and macOS differ, `wt` uses the Linux tool when it is there and
the stand-in only when the tool or option is missing — on Linux nothing changes:

| Linux | macOS stand-in | Used for |
|---|---|---|
| `realpath -e` | `cd -P` + `pwd -P` | resolving symlinks in targets |
| `setsid -f` | `nohup … &` | `wt ide`: start the IDE in the background |
| `ss -tln` | `lsof -nP -iTCP:<port> -sTCP:LISTEN` | `wt run`: is the port taken? |
| `/proc/<pid>/cwd` | `lsof -d cwd` + `ps -o args=` | `wt drop`: processes inside the worktree |
| `systemd-run` + `choom` | none, silently skipped | `wt run`: memory guard for `runserver` |

Requirements on a Mac:

- Git ≥ 2.31 (the Xcode command line tools or Homebrew `git`); `lsof` ships
  with macOS
- bash: the stock 3.2 is enough; a newer one from Homebrew (`brew install bash`)
  works too and is picked when it comes first on `PATH` (`#!/usr/bin/env bash`)
- zsh is the default login shell, so `wt.zsh` works as described above
- optional: `brew install fzf`; Docker Desktop or Podman for `--db`
- `~/.local/bin` is not on `PATH` by default: link `wt` into a directory that
  is, or add it in `~/.zshrc`

Known gaps on macOS (untested unless stated otherwise):

- The open-IDE warning of `wt drop` is off: it reads `/proc`, and JetBrains keeps
  its config under `~/Library/Application Support/JetBrains/` there.
- `wt ide`: `IDE_CMD="pycharm"` needs the launcher script from JetBrains Toolbox
  (*Settings | Tools | Shell scripts*). Without it, `IDE_CMD="open -a PyCharm"`
  should work — check the app name in `/Applications`.
- `lsof` as a normal user only sees your own processes — the same limit as `/proc`
  on Linux.
- `--db` with Docker Desktop and the real `glab`/`gh` calls were not tried.
