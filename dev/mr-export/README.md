# mr-export — GitLab merge requests as a local, offline overview

Keep a local copy of every open merge request — description, labels, reviewers,
approvals, pipeline, comment threads, images, the diff, and whether its change is
already in the target branch — refreshed on a timer, and readable in a browser
when GitLab is down.

![The overview: ready MRs first, label filters, merge state read from Git](docs/img/overview.png)

## The problem

Your team works with merge requests on a self-hosted GitLab. When that server is
down, Git over SSH may still work, but everything that lives only in GitLab's
database is gone for the duration: what each MR is about, who reviews it, which
threads are still open, what the screenshots showed. People start merging locally,
and labels like "already deployed" stand in for facts nobody can check.

## The idea

- **A standing copy.** A systemd user timer runs `mr-export fetch` while you are
  logged in. Each run writes a new snapshot folder; `latest/` always points at the
  newest finished one; the newest 15 complete snapshots are kept.
- **Read only, checked.** Every GitLab request is a GET through `glab api`; one
  place builds those calls and refuses any option that could write.
- **Git, not labels.** Over SSH the tool fetches the target branches and every
  MR's commits into its own ref namespace (`refs/mr-export/…` — your branches and
  `origin/*` stay as they are) and records per MR whether its change is already in
  the target branch — also when it was squashed or cherry-picked — and its diff.
- **Offline pages.** `index.html` and one page per MR, no CDN, no web fonts; images
  and diffs come from the snapshot.
- **Explain-then-run.** Before the first request a header says what is read from
  where and where it goes; then it asks. Every external command is printed with a
  one-line explanation. `--quiet` (for the timer) prints only problems.

## Requirements

- Python 3.12 (standard library only), Git ≥ 2.38 (`git merge-tree --write-tree`)
- [`glab`](https://gitlab.com/gitlab-org/cli), logged in to your GitLab host
  (`glab auth status`). `mr-export` uses glab's login; it never sees a token.
- For the timer: systemd (user instance). For screenshots of the demo: Firefox.

## Setup

```bash
ln -s "$PWD/dev/mr-export/mr-export" ~/.local/bin/mr-export   # once
cd ~/code/your-app                                           # a clone whose origin is on GitLab
mr-export fetch                                              # shows what it will do, asks, reads
mr-export open                                               # opens latest/index.html
```

## Keep it current

```bash
mr-export schedule --every 1h     # shows both unit files, asks, then enables the timer
mr-export schedule --status       # next run, last run, the last 20 journal lines, mr-export check
mr-export schedule --off          # stop and remove
mr-export check                   # is the local copy complete and current? exit code 0 or 1
```

- The timer runs `mr-export fetch --yes --quiet --repo <clone>` only while you are
  logged in, so glab's keyring and your SSH agent are available. If timer runs
  cannot see the agent, `schedule` says so and names the fix
  (`systemctl --user import-environment SSH_AUTH_SOCK`).
- Two fetches never run at once for the same repository; the second one stops
  with a message.
- When GitLab does not answer, no folder is made and `latest` stays where it was.
  When it stops answering during a run (three requests in a row time out after
  180 s each), the run stops: its folder stays unfinished, `latest` does not move,
  the exit code is 1 and the message says "GitLab does not answer". As a second
  net, systemd stops a timer run after 30 minutes (`TimeoutStartSec`); the timer
  still plans the next run.
- Every attempt writes `last-run.json` next to the snapshots: time, status
  (`complete`, `partial`, `aborted` or `unreachable`), number of MRs, number of gaps
  and the reason. After an attempt that left no usable snapshot, the overview of
  `latest` is written again and says on top that the last attempt failed and which
  snapshot it shows instead. `mr-export check` prints the latest snapshot, the last
  complete one, the last attempt and the gaps; exit code 0 only when `latest` is
  complete, the last attempt was complete and the read is younger than
  `stale_after_hours`. Run it before relying on the copy.
  A run that finishes with gaps (say the API answered but SSH did not, or one image
  failed) is marked **partial**: it becomes `latest` when it is the newest run. The
  newest `keep` complete snapshots always stay; partial runs newer than them are kept
  up to the same number, older partial runs are removed once a complete one exists.
- Each run reads every MR again, but stores what did not change only once: images
  already in the previous complete snapshot are hard-linked from there instead of
  downloaded, and unchanged data files (`.json`, `.ndjson`, `.diff`) become hard links
  too. Pages (`.html`) and `meta.json` are always separate files. Every snapshot is
  still a complete folder; deleting an old one does not touch the newer ones. Do not
  edit files inside a snapshot by hand - a shared file changes in all snapshots.

Snapshot layout:

```
<out_dir>/<repo>/
  latest -> 2026-01-14_1100/              newest finished snapshot
  last-run.json                           outcome of the newest attempt
  2026-01-14_1100/
    meta.json  mrs.ndjson  members.ndjson  labels.json  git.json  index.html
    mr/<iid>.json  mr/<iid>-discussions.ndjson  mr/<iid>-approvals.json
    mr/<iid>.diff  mr/<iid>.html
    uploads/<secret>/<file>
```

## Wenn GitLab nicht erreichbar ist

Scheitert Git über SSH (Zweige auflisten, Commits holen), ordnet mr-export die
Ursache ein und schreibt den Fall in die Meldung und in die Lücken des Laufs
(`last-run.json`, `mr-export check`). Im Normalfall läuft keine dieser Proben.

- **Proben:** `timeout 10 glab api --hostname <host> version` (HTTPS) und
  `timeout 10 ssh -T -o BatchMode=yes -o ConnectTimeout=5 git@<host>` (SSH, mit
  `GIT_SSH_COMMAND`, wenn gesetzt). Nur wenn beide keine Verbindung bekommen,
  prüft `curl https://github.com`, ob das Internet geht. Der Host kommt aus der
  Remote-URL von `origin`; ist sie keine SSH-URL, gibt es keine Probe.
- **Fälle:** `ok`, `https-only` (SSH-Port zu, HTTPS geht – oft nur mit VPN),
  `ssh-key` (SSH-Anmeldung abgelehnt), `gitlab-down` (Serverfehler wie HTTP 502
  oder „Internal API unreachable“), `fu-unreachable` (GitLab weg, Internet da),
  `offline`, `unknown`.
- **Ausweg über HTTPS:** nur bei `https-only` und `ssh-key` wiederholt mr-export
  die Git-Schritte einmal über HTTPS, angemeldet über glab
  (`git -c credential.helper=… -c url.https://<host>/.insteadOf=…`,
  `GIT_TERMINAL_PROMPT=0`). Das gilt nur für diese Aufrufe; keine Konfig-Datei
  wird geändert. In allen anderen Fällen fehlt Git im Lauf (Lauf `partial`).
- Nicht abgedeckt: ein SSH-Port in der Remote-URL (`ssh://git@host:2222/…`).

## Open it

`mr-export open` opens `latest/index.html` with your default browser, or open that
file by hand (bookmark it). **Browsers installed as a Flatpak** (Chrome or Chromium
from Flathub, for example) only see the single file they were handed; the overview
shows, but every link from it fails. `open` detects this and prints the one-time
fix, which you run yourself:

```bash
flatpak override --user --filesystem=~/mr-export:ro com.google.Chrome
flatpak override --user --reset com.google.Chrome     # to take it back
```

## What the overview shows

- **Order** (like GitLab's *Sort by: Label priority*, with the priorities set in
  GitLab on the project's Labels page): non-drafts before drafts; then the smallest
  priority among an MR's labels (MRs without a prioritized label last); then the
  earliest milestone due date (MRs without one last); then the most recently
  updated. GitLab does not document how it breaks ties, so this order may differ
  from GitLab's within one priority. Snapshots without `labels.json` (older ones, or
  when the labels could not be read) put MRs with a label from `top_labels` first
  instead. A switch sorts by *Milestone due date* (earliest first, MRs without one last,
  the order above within one date) or by *Updated* only.
- **Filters:** author and reviewer selects; a chip per label with its count, in
  priority order, plus *drafts*, *already merged* and *open threads*; the text box
  also finds milestones. All filters combine, and the page keeps them in the URL
  hash (`index.html#reviewer=alice&f=label%3AHot`), so a bookmark brings the same
  view back.
- **Milestone** with its due date, on the overview and on each MR page.
- **In target**, read from Git: `yes` (the MR's commits are in the target branch),
  `yes (squashed)` (the target already holds the same changes), `in notfall/dev`
  (not in the target, but in its emergency branch), `no`, `unclear (conflict)`, or
  `?` (not readable). *unclear* means merging the MR into its target would conflict:
  usually it is not merged yet, but a change that was squashed and then edited again
  on the target looks the same.
- **Age:** "read 40 min ago", computed in the browser when you open the page; red
  after `stale_after_hours` — set it to about three times your timer interval. Gaps of a partial run are listed on top,
  with the number of incomplete MRs; a failed newer attempt is named on top as well.

Each MR page has the description with its images, the threads (with file and
line), the system activity, the `git` commands to look at the code without GitLab
(on the refs under `refs/mr-export/` of the clone the timer reads: they work while
GitLab is down and hold the state of the last run that read Git; `git switch -c mr-<iid>`
makes a new branch, so a local branch of the MR's name is never reused by accident),
and the diff — one block per file; long files, very long lines and very large MRs
are cut (the rest of the files stay listed with their counts) next to the full
`git diff` command.

![An MR page: metadata, git commands, diff, description, threads](docs/img/mr-page.png)

## Config

Optional, TOML, at `~/.config/mr-export/mr-export.conf` — see
[`example.conf`](example.conf). Global keys at the top; a `[repo."<clone folder
name>"]` table overrides them for one repository.

| Key | Default | Meaning |
|---|---|---|
| `out_dir` | `~/mr-export` | where snapshots go |
| `state` | `opened` | which MRs to read (`opened`, `merged`, `closed`, `locked`, `all`) |
| `images` | `true` | download files uploaded to texts |
| `keep` | `15` | complete snapshots kept (and at most as many newer partial ones) |
| `top_labels` | `["Approval ready"]` | labels sorted to the top, only for snapshots without label priorities |
| `emergency_branches` | `{ dev = "notfall/dev", main = "notfall/main" }` | also checked for "in target" |
| `stale_after_hours` | `3` | when the age turns red |

## Commands

```
mr-export fetch [--state …] [--no-images] [--no-render] [--yes] [--quiet] [--repo DIR]
mr-export render [SNAPSHOT_DIR] [--repo DIR]
mr-export open [--repo DIR]
mr-export schedule --every 30min|1h|2h [--yes] [--repo DIR] | --off | --status
mr-export check [--repo DIR]
```

`fetch` prints the path of `index.html` on stdout; exit code 1 when anything could
not be read. `check` reads only local files and prints its findings on stdout. `render` also reads a flat folder made by hand with plain `glab api`
calls (`mrs-list.ndjson`, `mr-<iid>.json`, `mr-<iid>-discussions.ndjson`).

## Limits

- A snapshot, not a mirror: changes on GitLab after the read are not in it.
- Markdown is shown as text with a small subset turned into markup (code blocks,
  inline code, images, links, bold, headings); tables and lists stay plain text.
- Snapshots contain your project's texts and images. Keep `out_dir` outside any
  repository and treat it like the project itself.

## Demo and tests

```bash
python3 dev/mr-export/demo/make_demo.py /tmp/mr-demo                 # invented data, rendered
python3 dev/mr-export/demo/make_demo.py /tmp/mr-demo --screenshots dev/mr-export/docs/img
python3 -m pytest -q dev/mr-export/tests
```

The tests need no network, no `glab` and no `systemctl`: fakes answer those and
record every call. Git state is tested against real throwaway repositories.
