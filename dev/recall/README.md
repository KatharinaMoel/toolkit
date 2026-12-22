# recall — one hotkey for the commands, procedures and texts you forgot

You build tools with many options, then forget how to drive them. You write
procedures down, then can't find them. Agents leave commit and merge request
texts in files, and copying them means `cat <file> | wl-copy`.

`recall` puts all of that into one list: grouped while the search is empty,
searchable as soon as you type (exact by default).

| Mark | Entry | Enter does |
|------|-------|------------|
| ✎ | prepared text from `<repo>/.reviews/` (newest first) | copies the content, shows a desktop notification, quits (`ctrl-y`: copy, stay open) |
| ⌘ | command from your Markdown command table | copies the command (no trailing newline), quits (`ctrl-y`: copy, stay open) |
| ☰ | procedure or how-to note, titled by `title:`; a `command:` in its front matter follows dimmed (`/mr-review`) | shows it rendered with `glow` (fallback `bat`); `q` returns to the list |

```
› _
  ✎ my-repo (6) ▾              open: the start repo and every repo with a text from the last 24 hours
      commit-msg-feature-x.txt
      merge-request-feature-x.txt
      commit-msg-fix-y.txt
      commit-msg-docs-z.txt
      … 2 more                 a long group shows 4 texts, enter shows all
  ✎ parked (2) ▸               texts on their way to the trash
  ⌘ git  Branches (6) ▸        one group per "## tool — subtitle" in the command file
  ☰ runbooks (10) ▸            one group per PROCEDURE_GLOBS entry
```

The cursor starts on the newest text of the open group, so the hotkey plus
`enter` copies it.
`tab` (or `enter` on a group) opens and closes a group.
At start every repo with a text from the last 24 hours is open; an open group
shows `TEXT_SHOW_MAX` texts (default 4), plus every text from the last 24 hours,
and a line `… n more` — `enter` shows all,
its preview lists all. The preview of a ⌘ group
shows all its commands at once — a cheat sheet to learn from: the command in bold
blue, its explanation below, a `Wann:` part on its own grey line. Typing switches
to a flat search over everything; an empty search brings the groups back.
The search is exact: a word must occur as written, in the command, the
explanation or the keywords. A leading `'` makes one word fuzzy again (`'gt`).
Results keep the order of the list, so the groups stay together.

When nothing fits, the assistant answers: `alt-enter` (or `enter` without a
match) sends your search text to Claude Code — read-only, inside your notes.
After the answer, `n` continues the same conversation as a normal interactive
session.

## Usage

```bash
recall          # everything
recall texts    # prepared texts only
recall --help
recall --keys   # key help only
```

In the list: `tab` fold · `enter` use · `ctrl-y` copy and stay open (or
right-click an entry) · `ctrl-o` open the file in its
application (`OPEN_CMD`, default `xdg-open`) · `ctrl-k` keep a text ·
`alt-enter` ask assistant · `f1` help · `f2` collapse the list to read only the
preview (again: expand) · `esc` quit.
In the footer, `f1 help`, `f2 list` and `ctrl-y copy` can be clicked.
The preview on the right shows the file (Markdown rendered by `glow`), or a
command's explanation and keywords; texts start with their lifecycle state,
procedures with their `updated:` date (marked when older than `STALE_DAYS`).
`f1` swaps the preview for the key help and back.

## Prepared texts clean up after themselves

Texts in `.reviews/` are written for one use. recall parks them and later moves
them to the desktop trash — never deleting them outright:

| When | State |
|---|---|
| copied less than 4 days ago, or unused and changed less than 7 days ago | active, in its repo group |
| copied 4+ days ago, or unused for 7+ days | **parked**: group "parked", still found by typing |
| 7 days parked | moved to the trash with `gio trash` at the next start of recall |

- `ctrl-k` on a text keeps it: its clock starts again.
- Lasting notes that live in `.reviews/` for good (an open-topics list, a log) go
  into `TEXT_KEEP` as file name patterns: they stay active and are never parked
  or trashed; the preview says `kept for good (TEXT_KEEP)`.
- A text new to recall starts its clock when recall first sees it, not at its
  file date. On the very first start nothing is trashed; old texts are parked a
  week later. A text restored from the trash gets a fresh clock the same way.
- Copy and keep times belong to the file path: renaming a repo folder restarts them.
- A file rewritten in place (new modification time) counts as fresh.
- recall stores only copy, keep and first-seen times, in `~/.local/state/recall/texts.tsv`;
  `trash.log` next to it lists what went to the trash, and `f1` shows the last ones.
- Get one back with `gio trash --list` and `gio trash --restore <trash:///...>`,
  or from the trash in the file manager.
- Without `gio` nothing is deleted; due texts stay listed as parked. The days are
  `TEXT_*_DAYS` in the config.

## Requirements

- Bash, `fzf` 0.74 or newer (the `wait` action; also `--footer`, `--id-nth`, `bg-transform`, `click-footer`, `trigger` and `change-preview-window`), `bat`, `wl-copy` (Wayland), optional `notify-send`
- `gio` (GLib, on any GNOME desktop) to move old texts to the trash
- Optional `glow` to render Markdown notes (headings, tables, bold) instead of
  showing their source; `GLOW_STYLE` picks its style
- The list uses calm 256-colour accents per kind (`COLOR_*`, `FZF_COLORS` in the config);
  `NO_COLOR=1` turns them off
- For the assistant: [Claude Code](https://code.claude.com) (`claude`) and `jq`

Fedora: `sudo dnf install fzf bat wl-clipboard jq libnotify glow`

## Setup

```bash
ln -s "$PWD/dev/recall/recall" ~/.local/bin/recall
mkdir -p ~/.config/recall
cp dev/recall/example.conf ~/.config/recall/recall.conf   # then edit paths
```

Bind a hotkey (GNOME: Settings → Keyboard → Custom Shortcuts), for example:

```bash
ptyxis -s --new-window --maximize -T recall -- recall
```

recall cannot size its own window; `--maximize` asks the terminal to (Ptyxis
50.1 lists the option). recall itself does not care which terminal opens it.
Started from a terminal inside a repo, recall opens that repo's texts first.

## Command table format

```markdown
## git — Branches

| Command | Explanation | Keywords |
|---|---|---|
| `git log --oneline \| head` | last commits, short | history |
```

Rows with exactly three cells count; header and separator rows are skipped,
surrounding backticks are removed, `\|` becomes `|`, and the tool name of the
`##` heading is added to the keywords. Text after ` — ` (or ` - `) in the heading
is the group's subtitle. Keywords are shown dimmed so fzf can search them.
`<br>` in an explanation starts a new line in the preview (one shell command
per line, for example) and shows as ` · ` in the list line; spaces around it
and empty parts are dropped. Only the exact spelling `<br>` counts.

## The assistant

```
claude -p "<question>" --session-id <uuid> --model sonnet --safe-mode \
  --tools Read,Grep,Glob --permission-mode dontAsk --add-dir <VAULT> ...
```

- runs in `VAULT`, can only read and search files, never asks for permissions;
  without `VAULT` (or when the folder is missing) it is not started at all
- `--safe-mode` skips your hooks, plugins and CLAUDE.md
- `ANTHROPIC_API_KEY` and `ANTHROPIC_AUTH_TOKEN` are removed for the call, so it
  uses your Claude Code login instead of switching to API billing
- `ASSIST_MODEL` (default `sonnet`) picks the model; empty uses Claude Code's default
- `n` resumes the session interactively with your normal settings

## Tests

```bash
bash dev/recall/test_recall.sh
```

Runs in a throwaway `HOME` with stubs for `fzf`, `bat`, `glow`, `wl-copy`,
`notify-send`, `gio` and `claude`, and a fixed "now" (`RECALL_NOW`) for the
lifecycle; needs `jq` and `git`. DESIGN.md explains the grouped list.
