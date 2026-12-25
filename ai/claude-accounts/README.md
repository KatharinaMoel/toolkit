# claude-accounts — a second Claude account without losing your sessions

When the usage limit of one Claude account is reached, you may want to go on
with a second one (e.g. a work or backup account) and later switch back. Claude
Code keeps the login in its config folder, so `/login` with the other account
logs every session out of the first. These two tools keep both logins side by
side and share everything else:

| Tool | What it does |
|---|---|
| `claude-as <profile>` | runs `claude` with its own login in `~/.claude-<profile>`; sessions, memory, commands, skills, settings and plugins are links to `~/.claude` |
| `claude-sessions` | lists the recent sessions of every account and app (terminal and desktop app), with title, account and the command to resume each one |

Session transcripts are plain files on your disk and do not belong to an
account. A session started with one account can be resumed with the other.

```
$ claude-sessions 1 review
06.12. 15:42  MR review
         desktop, account: work
         cd /home/me/src/app && claude --resume 0f3c…
```

## Usage

```bash
claude-as work                 # start claude with the "work" account
claude-as work --resume <id>   # continue a session with that account
claude-as work auth status     # which account the profile is logged in with

claude-sessions                # sessions of the last 2 days
claude-sessions 7              # last 7 days
claude-sessions 7 review       # only those with "review" in title or folder
claude-sessions --pick         # choose one with the arrow keys and continue it (needs fzf)
```

Profile names: lowercase letters, digits, `_` and `-`, up to 32 characters.

### First run of a profile

`claude-as work` creates `~/.claude-work` (mode 700), links the shared entries
and copies `~/.claude.json` once without its `oauthAccount` entry (MCP servers
and per-project settings stay). Every step is printed with its reason before it
runs. Then, inside claude:

1. `/login` → Claude account.
2. **Close the browser tab that opens by itself** if your browser is logged in
   to claude.ai with the other account: approving there logs the profile in
   with the wrong account. Copy the login link from the terminal instead and
   open it in a private window.
3. Check with `claude-as work auth status`.

Plugin logins (MCP OAuth tokens) live in each folder's `.credentials.json`, so
the profile asks for them again when a plugin needs one.

### A short command per profile

A two-line wrapper keeps the habit of typing one word:

```bash
printf '#!/bin/sh\nexec claude-as work "$@"\n' > ~/.local/bin/claude-w
chmod +x ~/.local/bin/claude-w
```

## Running and resuming at the same time

Two claude processes on the same session both append to its transcript without
seeing each other's messages, so the conversation can fork. Rule of thumb:

| Way | What happens | Safe? |
|---|---|---|
| Opening a running terminal session in the desktop app via Remote Control | one process, a second window on it | yes |
| `claude --resume`, `claude-as … --resume`, *Resume a session* in the app | a second process with the same transcript | only when the session runs nowhere else |

Before switching accounts, `/exit` the session, then resume it with the other.
This is a precaution derived from the file format, not a tested failure.

## What stays with each account

Shared through the links: transcripts and memory (`projects`), commands,
skills, plans, agents, `CLAUDE.md`, `settings.json`, plugins. Leave an entry out
of `SHARED` to keep it per profile.

Not shared, because it belongs to the claude.ai account: connectors, chats,
projects, artifacts, cloud sessions and scheduled cloud tasks.

## Where claude-sessions looks

| What | Where |
|---|---|
| transcripts | `~/.claude/projects/*/*.jsonl`, every other `~/.claude*/projects` that is not a link to it, and `$CLAUDE_CONFIG_DIR/projects` |
| title | `custom-title`, then `ai-title` record of the transcript; then the desktop app's list `~/.config/Claude*/claude-code-sessions/<account>/<org>/local_*.json` (field `cliSessionId`); then the first prompt |
| account | `session-owner` record (`accountUuid`), else the desktop list's folder name; shown by its name from `~/.config/claude-accounts/accounts` |
| time | the last `timestamp` in the transcript — a file's mtime jumps when folders are copied |
| air chat | `"entrypoint":"sdk-ts"` (JetBrains Air in chat mode, Claude Agent SDK); title from `~/.air/session-lists.json`, field `_meta.x-air-ij.agentSessionId` — Air's own ids (`local:…`) do **not** work with `--resume` |
| saved | the last prompt ran `/kios-shutdown`, shown as `[kios-shutdown]` |

`claude-sessions --pick` lists the sessions newest first in `fzf`: type to filter,
arrow keys and Enter continue the chosen one in its start folder. Air chats are
continued with `--fork-session` (Air still appends to its own file after a chat
ends, so the CLI writes a new one) and with `--model <the model they ran on>`.

The transcript format is internal to Claude Code. Observed with Claude Code
2.1.337 and the Linux desktop app on 2026-12-06, not documented; fields that are
missing are left out, never guessed. Read-only, standard library only, no
network.

## Configuration

Both files are optional and stay outside this repository.

- `~/.config/claude-accounts/claude-accounts.conf` for `claude-as`:
  `SOURCE_DIR`, `SHARED`, `CLAUDE_BIN` — see [example.conf](example.conf).
- `~/.config/claude-accounts/accounts` for `claude-sessions`: one line
  `<first 8 characters of the account id> <name>` — see
  [example.accounts](example.accounts). Ids only, no e-mail addresses.

## Install

```bash
ln -s "$PWD/ai/claude-accounts/claude-as" ~/.local/bin/claude-as
ln -s "$PWD/ai/claude-accounts/claude-sessions" ~/.local/bin/claude-sessions
```

Requires Bash, `jq` (only for the first run of a profile) and Python 3 (tested with 3.12).

## Rollback

`rm -r ~/.claude-<profile>` removes a profile with its login. The links point
into `~/.claude`, so nothing there is touched; check with `ls -la` first that no
entry in the profile folder is a real folder you want to keep.

## Tests

```bash
bash ai/claude-accounts/test_claude_as.sh
python -m pytest -q ai/claude-accounts/tests
```

Both run in a throwaway HOME; the real claude is never started.
