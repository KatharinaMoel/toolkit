#!/usr/bin/env bash
# shellcheck disable=SC2016,SC2034  # check() evals its second argument: the quotes are on purpose
# test_claude_as.sh - checks claude-as in a throwaway HOME under mktemp, with a
# claude stub that only records its arguments and CLAUDE_CONFIG_DIR. Touches
# neither the real ~/.claude nor ~/.config, and never starts the real claude.
#
#   bash ai/claude-accounts/test_claude_as.sh
set -uo pipefail

CA="$(cd "$(dirname "$0")" && pwd)/claude-as"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home"
unset CLAUDE_CONFIG_DIR XDG_CONFIG_HOME
mkdir -p "$HOME/.claude/projects/p1" "$HOME/.claude/commands" "$HOME/bin"
echo '{}' > "$HOME/.claude/settings.json"
echo '{"oauthAccount":{"emailAddress":"a@example.org"},"mcpServers":{"x":{}}}' > "$HOME/.claude.json"
echo 'secret' > "$HOME/.claude/.credentials.json"

cat > "$HOME/bin/claude" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "CONFIG=$CLAUDE_CONFIG_DIR" "$@" > "$HOME/claude.log"
EOF
chmod +x "$HOME/bin/claude"
export PATH="$HOME/bin:$PATH"

fails=0
ok()   { printf 'ok   %s\n' "$1"; }
fail() { printf 'FAIL %s\n' "$1"; fails=$((fails + 1)); }
check() { if eval "$2"; then ok "$1"; else fail "$1"; fi; }

# ---------- usage ----------
"$CA" >/dev/null 2>&1; check "no argument: exit 2" '[ $? -eq 2 ]'
"$CA" --help >/dev/null 2>&1; check "--help: exit 0" '[ $? -eq 0 ]'
"$CA" '../x' >/dev/null 2>&1; check "path-like profile refused (exit 2)" '[ $? -eq 2 ]'
"$CA" 'Work' >/dev/null 2>&1; check "uppercase profile refused" '[ $? -eq 2 ]'
check "nothing created for refused names" '[ ! -e "$TMP/x" ] && [ "$(ls -A "$HOME" | grep -c "^.claude-")" -eq 0 ]'

# ---------- first run ----------
err=$("$CA" work --resume abc 2>&1 >/dev/null); rc=$?
check "first run: exit 0" '[ $rc -eq 0 ]'
P="$HOME/.claude-work"
check "profile folder mode 700" '[ "$(stat -c %a "$P")" = 700 ]'
check "projects is a link to ~/.claude/projects" '[ "$(readlink "$P/projects")" = "$HOME/.claude/projects" ]'
check "commands linked" '[ -L "$P/commands" ]'
check "settings.json linked" '[ -L "$P/settings.json" ]'
check "missing source entries are not linked (skills)" '[ ! -e "$P/skills" ] && [ ! -L "$P/skills" ]'
check "credentials never shared" '[ ! -e "$P/.credentials.json" ]'
check ".claude.json copied without oauthAccount" '! grep -q oauthAccount "$P/.claude.json" && grep -q mcpServers "$P/.claude.json"'
check ".claude.json mode 600" '[ "$(stat -c %a "$P/.claude.json")" = 600 ]'
check "explains each change (reason + command)" 'grep -q "share projects" <<<"$err" && grep -q "> ln -s" <<<"$err"'
check "login hint printed" 'grep -q "/login" <<<"$err"'
check "claude got CLAUDE_CONFIG_DIR" 'grep -qx "CONFIG=$P" "$HOME/claude.log"'
check "claude got the arguments" 'grep -qx -- "--resume" "$HOME/claude.log" && grep -qx abc "$HOME/claude.log"'

# ---------- second run is silent and keeps everything ----------
echo '{"mine":1}' > "$P/.claude.json"
err=$("$CA" work 2>&1 >/dev/null)
check "second run prints nothing" '[ -z "$err" ]'
check "second run keeps the profile's .claude.json" 'grep -q mine "$P/.claude.json"'

# ---------- a failed copy leaves nothing behind ----------
printf '#!/bin/sh\nexit 3\n' > "$HOME/bin/jq"; chmod +x "$HOME/bin/jq"
err=$("$CA" broken 2>&1 >/dev/null); rc=$?
check "failed copy: exit 1 with a hint" '[ $rc -eq 1 ] && grep -q "next start tries again" <<<"$err"'
check "failed copy: no .claude.json, no temp file" '! ls -A "$HOME/.claude-broken" | grep -q "^\.claude\.json"'
rm -f "$HOME/bin/jq"
"$CA" broken >/dev/null 2>&1
check "after a failed copy the next start copies" 'grep -q mcpServers "$HOME/.claude-broken/.claude.json"'

# ---------- a real folder is left alone ----------
mkdir -p "$HOME/.claude/plans"
mkdir -p "$HOME/.claude-other/plans"
err=$("$CA" other 2>&1 >/dev/null)
check "existing real folder kept, with a note" '[ ! -L "$HOME/.claude-other/plans" ] && grep -q "left unchanged" <<<"$err"'

# ---------- config ----------
mkdir -p "$HOME/.config/claude-accounts"
echo 'SHARED=(projects)' > "$HOME/.config/claude-accounts/claude-accounts.conf"
"$CA" third >/dev/null 2>&1
check "SHARED from config: only projects linked" '[ -L "$HOME/.claude-third/projects" ] && [ ! -e "$HOME/.claude-third/settings.json" ]'

echo "SOURCE_DIR=\"$HOME/.claude-same\"" > "$HOME/.config/claude-accounts/claude-accounts.conf"
"$CA" same >/dev/null 2>&1
check "profile folder equal to SOURCE_DIR refused" '[ $? -eq 2 ]'

if [ "$fails" -eq 0 ]; then echo "all tests passed"; else echo "$fails test(s) failed"; exit 1; fi
