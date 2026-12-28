# toolkit

[![CI](https://github.com/KatharinaMoel/toolkit/actions/workflows/ci.yml/badge.svg)](https://github.com/KatharinaMoel/toolkit/actions/workflows/ci.yml)

Personal, opinionated dev & productivity tools — built for my own workflow,
shared in case they're useful. The `ai/` area holds tools that keep work with AI
agents transparent: you see what an agent is told and keep the overview.

Built and tested on **Fedora Linux**; most tools are plain Bash and should run
on any Linux. Each tool's README states its actual requirements.

## Start here

The tools do not depend on each other: pick one from the [table](#tools), its README says
how to set it up. Most of them need only a link to the program in this folder. For
example `repos`, which finds the git clones on your computer:

```bash
git clone https://github.com/KatharinaMoel/toolkit.git
cd toolkit
mkdir -p ~/.local/bin
ln -s "$PWD/dev/repos/repos" ~/.local/bin/repos
repos scan ~/src          # your folder with git clones; only lists them, changes nothing
```

- **`repos: command not found`?** Then `~/.local/bin` is not in your `PATH`. Add it in the
  settings of your shell and open a new terminal.
- **Keep the folder where it is.** The links point into it. `git pull` here updates every
  tool that you linked.

## Principles

- **Explain-then-run**: every command a tool executes is printed first, with a
  one-line explanation. No black boxes — running a tool teaches you the steps.
- **Engine/config split**: tools are generic; project- or machine-specific
  values live in local config files (`~/.config/<tool>/…`) that never enter
  this repository. Each tool ships an anonymized `example.conf` instead.
- **Fail fast, stay transparent**: `set -euo pipefail`, no silent fallbacks.

## Tools

| I want to … | Tool | Needs, besides Bash and git |
|---|---|---|
| **AI agents** | | |
| see everything Claude Code can use on one page, and how often I use it | [skill-map](ai/skill-map/) | Python 3.12 |
| read what a skill or command really tells the agent, unchanged | [skill-show](ai/skill-show/) | `jq` for plugins and claude.ai skills |
| use a second Claude account and keep my sessions | [claude-accounts](ai/claude-accounts/) | Claude Code, Python 3, `jq` |
| **Development** | | |
| review a merge or pull request without touching my main checkout | [wt](dev/wt/) | Docker or Podman only for database copies |
| read my GitLab merge requests when the server is down | [mr-export](dev/mr-export/) | Python 3.12, `glab` with a login |
| know which local git clones are out of date, and update them safely | [repos](dev/repos/) | Python 3.11 |
| find a forgotten command, procedure or prepared text with one hotkey | [recall](dev/recall/) | `fzf` 0.74, `bat`, Wayland |
| **Other** | | |
| connect to the VPN of FU Berlin with the browser login | [fu-vpn](net/fu-vpn/) | `openconnect`, `sudo`, Firefox |
| turn podcast episodes or other audio into text on my own computer | [transcribe](media/transcribe/) | Python 3.12, `ffmpeg`, `curl` |

Versions are minimum versions. The README of each tool has the full list.
`wt`, `fu-vpn` and `transcribe` print their messages in German, and the page of
`skill-map` is in German.

## Development

CI (`.github/workflows/ci.yml`) is the binding check: `bash -n`, ShellCheck and the
tests. An optional local `pre-commit` hook in [`.githooks/`](.githooks/) gives the
same early warning before a commit, plus a secret scan of the staged content:

```bash
git config core.hooksPath .githooks   # once per clone; worktrees share it
```

- **Opt-in:** git does not clone hook settings, so a fresh `git clone` has no hook
  until you run the command above. Branches created before `.githooks/` existed
  are not covered either.
- **Secret scan:** uses the author's own scanner `kios` (not published). If it is
  not found (set `KIOS_BIN` to point to it), the hook stops the commit instead of
  skipping the scan silently. Without `kios`, leave the hook off or replace the scan
  step in `.githooks/pre-commit` with your own scanner.
- **Private patterns:** strings that must never reach this public repository (your
  home folder, private project names) go one per line into
  `~/.config/toolkit/private-patterns` (or the file `TOOLKIT_PRIVATE_PATTERNS`
  names); a staged file containing one stops the commit with file and line. The
  file stays local, so the patterns themselves are never published. Without it the
  check is skipped.
- **Shell checks:** `bash -n` and `shellcheck` on the staged versions of the scripts
  that CI checks; keep the list in the hook in sync with `ci.yml`. ShellCheck runs in
  CI's version (0.9.0, `docker.io/koalaman/shellcheck:v0.9.0`) through podman or
  docker when one is installed, because a newer local ShellCheck misses findings
  that turn CI red. Without a container runtime, or when the image cannot be pulled,
  the hook falls back to the local `shellcheck`; `TOOLKIT_SHELLCHECK_IMAGE=` (empty)
  forces that, another value picks a different image.
- **Bypass once:** `git commit --no-verify`.

A second workflow (`.github/workflows/security.yml`) runs gitleaks over the whole
history and zizmor over the workflow files. Actions are pinned to a commit hash; the
comment behind the hash names the version.

## License

[MIT](LICENSE)
