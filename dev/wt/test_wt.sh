#!/usr/bin/env bash
# test_wt.sh - prueft die Pfad-, Auswahl- und IDE-Befehle von wt in einem
# Wegwerf-Repo unter mktemp. Beruehrt weder echte Repos noch ~/.config.
#
#   bash dev/wt/test_wt.sh
#
# fzf und die IDE werden durch Stubs ersetzt: der fzf-Stub waehlt die Zeile,
# die $FZF_PICK enthaelt; der IDE-Stub schreibt seine Argumente in eine Datei.
set -uo pipefail

WT="$(cd "$(dirname "$0")" && pwd)/wt"
TMP=$(cd "$(mktemp -d)" && pwd -P)   # echter Pfad: unter macOS ist /var ein Symlink auf /private/var, wt gibt echte Pfade aus
trap 'rm -rf "$TMP"' EXIT

export HOME="$TMP/home" NO_COLOR=1 COLUMNS=10000 GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset WT_PREFIX XDG_CONFIG_HOME   # die JetBrains-Suche liest sonst die echte IDE-Konfig
mkdir -p "$HOME"

# ---------- Stubs ----------
STUBS="$TMP/stubs"
mkdir -p "$STUBS"
cat > "$STUBS/fzf" <<'EOF'
#!/usr/bin/env bash
# Stub: Eingabe merken, Zeile mit $FZF_PICK ausgeben; ohne Treffer wie Esc (130).
# Erst ganz lesen, dann suchen: 'tee | grep -m1' kuerzte das Protokoll, sobald grep frueh endete.
cat > "$FZF_LOG"; grep -m1 -F -- "${FZF_PICK:-}" "$FZF_LOG" || exit 130
EOF
cat > "$STUBS/fake-ide" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$IDE_LOG"
EOF
chmod +x "$STUBS/fzf" "$STUBS/fake-ide"
printf '#!/usr/bin/env bash\nexit 0\n' > "$STUBS/ss"; chmod +x "$STUBS/ss"
# glab/gh als Spione: jeder Aufruf landet in $FORGE_SPY, das echte glab/gh laeuft nie.
# 'mr view' / 'pr view' antworten mit $GLAB_VIEW_OUT / $GH_VIEW_OUT; leer = Fehler wie ohne Netz.
cat > "$STUBS/glab" <<'EOF'
#!/usr/bin/env bash
printf 'glab %s\n' "$*" >> "$FORGE_SPY"
if [ "$1 $2" = "mr view" ] && [ -n "${GLAB_VIEW_OUT:-}" ]; then printf '%s\n' "$GLAB_VIEW_OUT"; exit 0; fi
echo "ERROR: dial tcp: lookup gitlab.example: no such host" >&2; exit 1
EOF
cat > "$STUBS/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$FORGE_SPY"
if [ "$1 $2" = "pr view" ] && [ -n "${GH_VIEW_OUT:-}" ]; then printf '%s\n' "$GH_VIEW_OUT"; exit 0; fi
echo "error connecting to api.github.com" >&2; exit 1
EOF
chmod +x "$STUBS/glab" "$STUBS/gh"
# Speicherschutz von 'wt run': systemd-run/choom protokollieren und fuehren den Rest per exec aus;
# so legt der Test nie eine echte Scope an. systemctl meldet den User-Manager als erreichbar,
# mit SYSTEMCTL_FAIL=1 als nicht erreichbar.
cat > "$STUBS/systemd-run" <<'EOF'
#!/usr/bin/env bash
printf 'systemd-run %s\n' "$*" >> "$GUARD_LOG"
while [ $# -gt 0 ]; do case "$1" in -p) shift 2 ;; -*) shift ;; *) break ;; esac; done
exec "$@"
EOF
cat > "$STUBS/choom" <<'EOF'
#!/usr/bin/env bash
printf 'choom %s\n' "$*" >> "$GUARD_LOG"
[ "$1" = "-n" ] && shift 2; [ "${1:-}" = "--" ] && shift
exec "$@"
EOF
cat > "$STUBS/systemctl" <<'EOF'
#!/usr/bin/env bash
[ "${SYSTEMCTL_FAIL:-0}" = 1 ] && exit 1
case " $* " in *" -p LoadState "*) printf '%s\n' "${STUB_LOADSTATE:-not-found}" ;; esac
exit 0
EOF
chmod +x "$STUBS/systemd-run" "$STUBS/choom" "$STUBS/systemctl"
export GUARD_LOG="$TMP/guard.log" WT_CGROUP_CONTROLLERS="$TMP/cgroup.controllers"
printf 'cpu io memory pids\n' > "$WT_CGROUP_CONTROLLERS"   # wie ein User-Manager mit delegiertem memory-Controller
export PATH="$STUBS:$PATH" FZF_LOG="$TMP/fzf.log" IDE_LOG="$TMP/ide.log" FORGE_SPY="$TMP/forge-spy.log"

# ---------- Wegwerf-Repo mit zwei Worktrees ----------
REPO="$TMP/repos/demo"
BASE="$TMP/repos/demo-worktrees"
git init -q -b dev "$REPO"
printf '.idea/\n' > "$REPO/.gitignore"
git -C "$REPO" add .gitignore
git -C "$REPO" -c user.name=t -c user.email=t@t commit -qm init
git -C "$REPO" worktree add -q -b feature/x "$BASE/feature-x"
git -C "$REPO" worktree add -q --detach "$BASE/mr-42"
git -C "$REPO" worktree add -q -b main "$BASE/main"   # Worktree fuer den Branch main
mkdir -p "$HOME/.config/wt"
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"

# Lokales Bare-Repo als "Remote" (kein Netz): Default-Branch dev, drei Feature-Branches,
# MR 7 nur im GitLab-Namensraum, PR 8 nur im GitHub-Namensraum - so faellt eine
# falsche Forge-Wahl beim Fetch auf.
REMOTE_BARE="$TMP/repos/demo.git"
git clone -q --bare "$REPO" "$REMOTE_BARE"
for b in feat/a feat/b feat/c; do git -C "$REMOTE_BARE" update-ref "refs/heads/$b" refs/heads/dev; done
git -C "$REMOTE_BARE" update-ref refs/merge-requests/7/head refs/heads/feat/a
git -C "$REMOTE_BARE" update-ref refs/pull/8/head refs/heads/feat/b
git -C "$REPO" remote add origin "$REMOTE_BARE"
git -C "$REPO" fetch -q origin
git -C "$REPO" remote set-head origin dev          # origin/HEAD -> dev, wie nach einem clone

# ---------- Mini-Testrahmen ----------
sed_i() { sed "$1" "$2" > "$2.sed-tmp" && mv "$2.sed-tmp" "$2"; }   # sed -i ohne GNU/BSD-Unterschied (macOS: sed -i '')
fails=0
ok()   { printf 'ok    %s\n' "$1"; }
fail() { printf 'FAIL  %s\n      %s\n' "$1" "$2"; fails=$((fails + 1)); }
expect_eq() { # name erwartet tatsaechlich
  if [ "$2" = "$3" ]; then ok "$1"; else fail "$1" "erwartet '$2', bekommen '$3'"; fi
}

# ---------- wt path ----------
cd "$REPO" || exit 1
expect_eq "path @ -> Hauptrepo"         "$REPO"            "$("$WT" path @ 2>/dev/null)"
expect_eq "path . im Hauptrepo -> Hauptrepo" "$REPO"       "$("$WT" path . 2>/dev/null)"
expect_eq "path <reponame> -> Hauptrepo" "$REPO"           "$("$WT" path demo 2>/dev/null)"
expect_eq "path main -> Worktree main"  "$BASE/main"       "$("$WT" path main 2>/dev/null)"
expect_eq "path <slug>"                 "$BASE/feature-x"  "$("$WT" path feature-x 2>/dev/null)"
expect_eq "path <branch mit />"         "$BASE/feature-x"  "$("$WT" path feature/x 2>/dev/null)"
expect_eq "path <nr>"                   "$BASE/mr-42"      "$("$WT" path 42 2>/dev/null)"
expect_eq "path <absoluter Pfad>"       "$BASE/mr-42"      "$("$WT" path "$BASE/mr-42" 2>/dev/null)"
cd "$BASE/mr-42" || exit 1
expect_eq "path . aus einem Worktree"   "$BASE/mr-42"      "$("$WT" path . 2>/dev/null)"
expect_eq "path @ aus einem Worktree"   "$REPO"            "$("$WT" path @ 2>/dev/null)"
mkdir -p "$BASE/mr-42/sub" && cd "$BASE/mr-42/sub" || exit 1
expect_eq "path . aus Worktree-Unterordner" "$BASE/mr-42"  "$("$WT" path . 2>/dev/null)"
# '.' in einem verlinkten Ordner (LINK_DIRS wie .reviews zeigen in den Hauptordner): der Worktree, nicht das Ziel des Links
mkdir -p "$REPO/geteilt" && ln -s "$REPO/geteilt" "$BASE/mr-42/geteilt" && cd "$BASE/mr-42/geteilt" || exit 1
expect_eq "path . in einem Symlink in den Hauptordner -> Worktree" "$BASE/mr-42" "$("$WT" path . 2>/dev/null)"
cd "$REPO" || exit 1; rm "$BASE/mr-42/geteilt"; rmdir "$REPO/geteilt"
cd "$REPO" || exit 1
if "$WT" path gibtsnicht >/dev/null 2>&1; then fail "path unbekannt" "Exit 0"; else ok "path unbekannt -> Fehler"; fi

# Branch-Suche: Worktree an fremdem Ort mit fremdem Ordnernamen (wie von PyCharm angelegt)
git -C "$REPO" worktree add -q -b feat/fremd "$TMP/elsewhere/pycharm-wt"
expect_eq "path <branch> findet fremden Ordner" "$TMP/elsewhere/pycharm-wt" "$("$WT" path feat/fremd 2>/dev/null)"
expect_eq "path <branch> des Hauptordners"      "$REPO"            "$("$WT" path dev 2>/dev/null)"
git -C "$REPO" worktree add -q -b feature-x "$TMP/elsewhere/branch-feature-x"   # Branch heisst wie der Ordner eines anderen Worktrees
expect_eq "path <ordner> geht vor gleichnamigem Branch" "$BASE/feature-x" "$("$WT" path feature-x 2>/dev/null)"
git -C "$REPO" worktree remove "$TMP/elsewhere/branch-feature-x"
ln -s "$REPO" "$TMP/link-auf-demo"
expect_eq "path <Symlink auf Hauptordner> -> echter Pfad" "$REPO" "$("$WT" path "$TMP/link-auf-demo" 2>/dev/null)"
err=$("$WT" path "$TMP/link-auf-demo" 2>&1 >/dev/null)
git -C "$REPO" switch -q -c symlink-probe
err=$("$WT" path "$TMP/link-auf-demo" 2>&1 >/dev/null)
git -C "$REPO" switch -q dev; git -C "$REPO" branch -q -D symlink-probe
if [[ "$err" == *"symlink-probe"* ]]; then ok "path <Symlink auf Hauptordner> prueft den Branch des Hauptordners"
else fail "path <Symlink auf Hauptordner> prueft den Branch des Hauptordners" "$err"; fi
expect_eq "path <absolut, fremder Ort>"          "$TMP/elsewhere/pycharm-wt" "$("$WT" path "$TMP/elsewhere/pycharm-wt" 2>/dev/null)"
cd "$TMP/elsewhere/pycharm-wt" || exit 1
expect_eq "path . im fremden Worktree"           "$TMP/elsewhere/pycharm-wt" "$("$WT" path . 2>/dev/null)"
cd "$REPO" || exit 1
mkdir -p "$TMP/kein-worktree"
err=$("$WT" path "$TMP/kein-worktree" 2>&1 >/dev/null); rc=$?
expect_eq "path <Ordner, kein Worktree> -> Exit 1" "1" "$rc"
if [[ "$err" == *"kein Worktree"* ]]; then ok "path <Ordner, kein Worktree> nennt den Grund"; else fail "path <Ordner, kein Worktree> nennt den Grund" "$err"; fi
git -C "$REPO" worktree remove "$TMP/elsewhere/pycharm-wt"
cd "$BASE/mr-42" || exit 1   # die pick-Tests laufen aus einem Worktree

# ---------- wt pick ----------
out=$(FZF_PICK=feature-x "$WT" pick 2>"$TMP/pick.err")
expect_eq "pick gibt nur den Pfad aus"  "$BASE/feature-x"  "$out"
first=$(head -1 "$FZF_LOG" | cut -f1 | sed "s/ *$//")
expect_eq "pick: Hauptrepo steht zuerst" "demo"            "$first"
if grep -q $'^mr-42 *\t.*← hier' "$FZF_LOG"; then ok "pick markiert aktuellen Worktree"
else fail "pick markiert aktuellen Worktree" "$(cat "$FZF_LOG")"; fi
if grep -q $'^feature-x *\t\[feature/x\]' "$FZF_LOG"; then ok "pick zeigt Branch"
else fail "pick zeigt Branch" "$(cat "$FZF_LOG")"; fi
if grep -q 'fzf' "$TMP/pick.err"; then ok "pick erklaert den Schritt auf stderr"
else fail "pick erklaert den Schritt auf stderr" "$(cat "$TMP/pick.err")"; fi
if FZF_PICK=nichtvorhanden "$WT" pick >/dev/null 2>&1; then fail "pick Abbruch" "Exit 0"
else ok "pick Abbruch (Esc) -> Exit != 0"; fi

# fzf fehlt: PATH nur mit den noetigsten Werkzeugen, ohne fzf
NOFZF="$TMP/nofzf"
mkdir -p "$NOFZF"
for c in bash git dirname basename cut sed grep tput fold; do
  p=$(command -v "$c") && ln -s "$p" "$NOFZF/$c"
done
err=$(PATH="$NOFZF" "$WT" pick 2>&1 >/dev/null)
if [[ "$err" == *"fzf"*"nicht gefunden"* ]]; then ok "pick ohne fzf -> klarer Hinweis"
else fail "pick ohne fzf -> klarer Hinweis" "$err"; fi

# ---------- wt ide ----------
wait_for_ide() { local n=0; while [ "$n" -lt 50 ]; do [ -s "$IDE_LOG" ] && return 0; sleep 0.1; n=$((n + 1)); done; return 1; }
rm -f "$IDE_LOG"
"$WT" ide 42 >/dev/null 2>&1
wait_for_ide
expect_eq "ide <nr> oeffnet Worktree"   "$BASE/mr-42"      "$(cat "$IDE_LOG" 2>/dev/null)"
rm -f "$IDE_LOG"
FZF_PICK=Hauptrepo "$WT" ide >/dev/null 2>&1
wait_for_ide
expect_eq "ide ohne Argument -> Auswahl" "$REPO"           "$(cat "$IDE_LOG" 2>/dev/null)"
printf 'IDE_CMD="gibt-es-nicht"\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" ide 42 2>&1 >/dev/null)
if [[ "$err" == *"gibt-es-nicht"* ]]; then ok "ide mit fehlendem IDE_CMD -> Hinweis"
else fail "ide mit fehlendem IDE_CMD -> Hinweis" "$err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"

# ---------- wt run: Interpreter ----------
cat > "$STUBS/python" <<'EOF'
#!/usr/bin/env bash
echo "PATH-PYTHON $*"
EOF
mkdir -p "$REPO/.venv/bin"
cat > "$REPO/.venv/bin/python" <<'EOF'
#!/usr/bin/env bash
echo "REPO-VENV $*"
EOF
chmod +x "$STUBS/python" "$REPO/.venv/bin/python"
cd "$BASE/mr-42" || exit 1
printf 'IDE_CMD="fake-ide"\nRUN_PYTHON=".venv/bin/python"\n' > "$HOME/.config/wt/demo.conf"
out=$(env -u VIRTUAL_ENV "$WT" run 42 shell 2>/dev/null)
expect_eq "run ohne venv nutzt RUN_PYTHON"   "REPO-VENV manage.py shell" "$out"
out=$(VIRTUAL_ENV=/irgendwo "$WT" run 42 shell 2>/dev/null)
expect_eq "run: aktives venv hat Vorrang"    "PATH-PYTHON manage.py shell" "$out"
err=$(VIRTUAL_ENV=/irgendwo "$WT" run 42 shell 2>&1 >/dev/null)
if [[ "$err" == *"Python-Umgebung"*"/irgendwo"*"Interpreter:"* ]]; then ok "run nennt aktives venv und Interpreter vorab"
else fail "run nennt aktives venv und Interpreter vorab" "$err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"
out=$(env -u VIRTUAL_ENV "$WT" run 42 shell 2>/dev/null)
expect_eq "run ohne RUN_PYTHON -> python"    "PATH-PYTHON manage.py shell" "$out"
printf 'IDE_CMD="fake-ide"\nRUN_PYTHON=".venv/bin/gibtsnicht"\n' > "$HOME/.config/wt/demo.conf"
printf 'IDE_CMD="fake-ide"\nRUN_PYTHON=".venv/bin/python"\n' > "$HOME/.config/wt/demo.conf"
err=$(env -u VIRTUAL_ENV "$WT" run 42 shell 2>&1 >/dev/null)
if [[ "$err" == *"RUN_PYTHON"*"$REPO/.venv/bin/python"*"Version:"* ]]; then ok "run nennt RUN_PYTHON-Pfad und Version vorab"
else fail "run nennt RUN_PYTHON-Pfad und Version vorab" "$err"; fi
printf 'IDE_CMD="fake-ide"\nRUN_PYTHON=".venv/bin/gibtsnicht"\n' > "$HOME/.config/wt/demo.conf"
err=$(env -u VIRTUAL_ENV "$WT" run 42 shell 2>&1 >/dev/null)
if [[ "$err" == *"gibtsnicht"*"nicht ausfuehrbar"* ]]; then ok "run mit falschem RUN_PYTHON -> Fehler"
else fail "run mit falschem RUN_PYTHON -> Fehler" "$err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"

# ---------- Ziel = MR-Nummer eines Branch-Worktrees (Rueckfall ueber glab/gh) ----------
# Der eigene Worktree heisst nach dem Branch (fix-pdf), gemerkt ist die MR-Nummer (938).
cd "$REPO" || exit 1
git -C "$REPO" worktree add -q -b fix/pdf "$BASE/fix-pdf"
spy_clear() { : > "$FORGE_SPY"; }
spy_clear
out=$(GLAB_VIEW_OUT=fix/pdf "$WT" path 938 2>"$TMP/mrnr.err"); rc=$?; err=$(cat "$TMP/mrnr.err")
expect_eq "path <MR-Nr> -> Branch-Worktree per glab (gitlab)" "$BASE/fix-pdf" "$out"
expect_eq "path <MR-Nr> per glab -> Exit 0" "0" "$rc"
if grep -qxF "glab mr view 938 -F json --jq .source_branch" "$FORGE_SPY"; then ok "path <MR-Nr>: fragt glab nach dem Source-Branch"
else fail "path <MR-Nr>: fragt glab nach dem Source-Branch" "$(cat "$FORGE_SPY")"; fi
if [[ "$err" == *"glab mr view 938"* && "$err" == *"MR 938"*"fix/pdf"*"$BASE/fix-pdf"* ]]; then ok "path <MR-Nr>: kuendigt die Abfrage an und nennt MR, Branch und Ordner"
else fail "path <MR-Nr>: kuendigt die Abfrage an und nennt MR, Branch und Ordner" "$err"; fi
# Lokale Ordner gehen vor - ohne jede Forge-Abfrage
spy_clear
expect_eq "path <nr> mit Ordner mr-42 -> lokal" "$BASE/mr-42" "$(GLAB_VIEW_OUT=fix/pdf "$WT" path 42 2>/dev/null)"
git -C "$REPO" worktree add -q --detach "$BASE/mr-938"
expect_eq "path 938 mit Ordner mr-938 -> Review-Worktree gewinnt" "$BASE/mr-938" "$(GLAB_VIEW_OUT=fix/pdf "$WT" path 938 2>/dev/null)"
git -C "$REPO" worktree remove "$BASE/mr-938"
"$WT" path gibtsnicht >/dev/null 2>&1
if [ ! -s "$FORGE_SPY" ]; then ok "lokale Treffer und Namen ohne Ziffern -> kein glab/gh-Aufruf"
else fail "lokale Treffer und Namen ohne Ziffern -> kein glab/gh-Aufruf" "$(cat "$FORGE_SPY")"; fi
# MR bekannt, Branch aber nirgends ausgecheckt
err=$(GLAB_VIEW_OUT=feat/nirgends "$WT" path 939 2>&1 >/dev/null); rc=$?
expect_eq "path <MR-Nr>, Branch ohne Worktree -> Exit 1" "1" "$rc"
if [[ "$err" == *"939"*"feat/nirgends"*"kein Worktree"* && "$err" == *"wt new --branch feat/nirgends"* && "$err" == *"wt new --mr 939"* ]]; then ok "path <MR-Nr>, Branch ohne Worktree -> nennt MR, Branch und beide new-Befehle"
else fail "path <MR-Nr>, Branch ohne Worktree -> nennt MR, Branch und beide new-Befehle" "$err"; fi
# glab scheitert (kein Netz/Login): klare Meldung, kein Shell-Fehler
err=$("$WT" path 940 2>&1 >/dev/null); rc=$?
expect_eq "path <MR-Nr>, glab scheitert -> Exit 1" "1" "$rc"
if [[ "$err" == *"Fehler: "*"940"*"glab"*"Netz"* && "$err" != *"line "* && "$err" != *"unbound"* ]]; then ok "path <MR-Nr>, glab scheitert -> klare Meldung"
else fail "path <MR-Nr>, glab scheitert -> klare Meldung" "$err"; fi
# Antwort mit Sonderzeichen landet nie in einem Befehl
err=$(GLAB_VIEW_OUT="x;touch $TMP/PWNED-MR" "$WT" path 941 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ ! -e "$TMP/PWNED-MR" ] && [[ "$err" == *"unerwartet"* ]]; then ok "path <MR-Nr>: Antwort mit Sonderzeichen -> abgelehnt"
else fail "path <MR-Nr>: Antwort mit Sonderzeichen -> abgelehnt" "rc=$rc $err"; fi
# glab nicht installiert
NOGLAB="$TMP/noglab-bin"; mkdir -p "$NOGLAB"
IFS=: read -ra pathdirs <<<"$PATH"
for d in "${pathdirs[@]}"; do for f in "$d"/*; do
  n=${f##*/}; case "$n" in glab|gh) continue ;; esac
  [ -x "$f" ] && [ ! -e "$NOGLAB/$n" ] && ln -s "$f" "$NOGLAB/$n"
done; done
err=$(PATH="$NOGLAB" "$WT" path 938 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"glab"*"nicht gefunden"* ]]; then ok "path <MR-Nr> ohne glab -> klare Meldung"
else fail "path <MR-Nr> ohne glab -> klare Meldung" "rc=$rc $err"; fi
# wt run <MR-Nr>: der Port kommt aus der Nummer, wie bei --mr <nr>
out=$(env -u VIRTUAL_ENV GLAB_VIEW_OUT=fix/pdf "$WT" run 938 2>"$TMP/mrnr.err"); err=$(cat "$TMP/mrnr.err")
expect_eq "run <MR-Nr> -> Branch-Worktree, Port 8938" "PATH-PYTHON manage.py runserver 127.0.0.1:8938" "$out"
if [[ "$err" == *"Port 8938"*"MR 938"* ]]; then ok "run <MR-Nr> nennt die Herkunft des Ports"; else fail "run <MR-Nr> nennt die Herkunft des Ports" "$err"; fi
out=$(env -u VIRTUAL_ENV GLAB_VIEW_OUT=fix/pdf "$WT" run 938 --port 9123 2>/dev/null)
expect_eq "run <MR-Nr> --port 9123 -> --port gewinnt" "PATH-PYTHON manage.py runserver 127.0.0.1:9123" "$out"
# GitHub: gh pr view
printf 'IDE_CMD="fake-ide"\nFORGE="github"\n' > "$HOME/.config/wt/demo.conf"
spy_clear
out=$(GH_VIEW_OUT=fix/pdf "$WT" path 938 2>/dev/null)
expect_eq "path <PR-Nr> -> Branch-Worktree per gh (github)" "$BASE/fix-pdf" "$out"
if grep -qxF "gh pr view 938 --json headRefName --jq .headRefName" "$FORGE_SPY" && ! grep -q '^glab' "$FORGE_SPY"; then ok "path <PR-Nr>: fragt gh nach dem Head-Branch"
else fail "path <PR-Nr>: fragt gh nach dem Head-Branch" "$(cat "$FORGE_SPY")"; fi
err=$(GH_VIEW_OUT=feat/nirgends "$WT" path 939 2>&1 >/dev/null)
if [[ "$err" == *"PR 939"*"feat/nirgends"* && "$err" == *"wt new --mr 939"* ]]; then ok "path <PR-Nr>, Branch ohne Worktree -> Meldung mit PR"
else fail "path <PR-Nr>, Branch ohne Worktree -> Meldung mit PR" "$err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"
# drop und setup fragen nie die Forge: eine Nummer entfernt nie einen Branch-Worktree
spy_clear
err=$(GLAB_VIEW_OUT=fix/pdf "$WT" setup 938 2>&1 >/dev/null); rc=$?
expect_eq "setup <MR-Nr> mit Branch-Worktree -> Exit 1" "1" "$rc"
err=$(GLAB_VIEW_OUT=fix/pdf "$WT" drop 938 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$BASE/fix-pdf" ] && git -C "$REPO" worktree list | grep -qF "$BASE/fix-pdf"; then ok "drop <MR-Nr> mit Branch-Worktree -> Abbruch, nichts entfernt"
else fail "drop <MR-Nr> mit Branch-Worktree -> Abbruch, nichts entfernt" "rc=$rc $err"; fi
if [[ "$err" == *"wt path 938"* ]]; then ok "drop <MR-Nr> -> Hinweis auf Branch/Ordner und wt path"; else fail "drop <MR-Nr> -> Hinweis auf Branch/Ordner und wt path" "$err"; fi
if [ ! -s "$FORGE_SPY" ]; then ok "drop/setup <MR-Nr> -> kein glab/gh-Aufruf"
else fail "drop/setup <MR-Nr> -> kein glab/gh-Aufruf" "$(cat "$FORGE_SPY")"; fi
git -C "$REPO" worktree remove "$BASE/fix-pdf"; git -C "$REPO" branch -q -D fix/pdf

# ---------- Hauptordner nicht auf TARGET_BRANCH ----------
cd "$REPO" || exit 1
err=$("$WT" path @ 2>&1 >/dev/null)
if [[ "$err" != *"TARGET_BRANCH"* ]]; then ok "Hauptordner auf dev -> keine Warnung"
else fail "Hauptordner auf dev -> keine Warnung" "$err"; fi
git -C "$REPO" switch -q -c anderes
err=$("$WT" path @ 2>&1 >/dev/null)
if [[ "$err" == *"anderes"*"dev"* ]]; then ok "Hauptordner auf anderem Branch -> Warnung"
else fail "Hauptordner auf anderem Branch -> Warnung" "$err"; fi
git -C "$REPO" switch -q dev
printf 'IDE_CMD="fake-ide"\nTARGET_BRANCH="gibtsnicht"\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" path @ 2>&1 >/dev/null)
if [[ "$err" != *"TARGET_BRANCH"* ]]; then ok "TARGET_BRANCH lokal unbekannt -> keine Warnung"
else fail "TARGET_BRANCH lokal unbekannt -> keine Warnung" "$err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"

# ---------- wt drop ----------
cd "$REPO" || exit 1
if "$WT" drop . >/dev/null 2>&1; then fail "drop ." "Exit 0"; else ok "drop . -> verweigert"; fi
if "$WT" drop @ >/dev/null 2>&1; then fail "drop @" "Exit 0"; else ok "drop @ -> verweigert"; fi
cd "$BASE/mr-42" || exit 1
err=$("$WT" drop . 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$BASE/mr-42" ] && [[ "$err" == *"herauswechseln"* ]]; then ok "drop . aus einem Worktree -> verweigert"
else fail "drop . aus einem Worktree -> verweigert" "rc=$rc $err"; fi
cd "$REPO" || exit 1
# Branch des Hauptordners: die Branch-Suche trifft den Hauptordner - nie entfernen, keine Links loeschen
mkdir -p "$TMP/media-ziel"; ln -s "$TMP/media-ziel" "$REPO/media"
printf 'IDE_CMD="fake-ide"\nLINK_DIRS=(media)\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" drop dev 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -L "$REPO/media" ] && [[ "$err" == *"Hauptordner"* ]]; then ok "drop <branch des Hauptordners> -> verweigert, Links unversehrt"
else fail "drop <branch des Hauptordners> -> verweigert, Links unversehrt" "rc=$rc $err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"; rm "$REPO/media"
# Ordner unter der eigenen Shell, per Branch angesprochen
git -C "$REPO" worktree add -q -b feat/hier "$TMP/elsewhere/hier"
mkdir -p "$TMP/elsewhere/hier/sub" && cd "$TMP/elsewhere/hier/sub" || exit 1
err=$("$WT" drop feat/hier 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$TMP/elsewhere/hier" ] && [[ "$err" == *"herauswechseln"* ]]; then ok "drop <branch des eigenen Worktrees> -> verweigert"
else fail "drop <branch des eigenen Worktrees> -> verweigert" "rc=$rc $err"; fi
cd "$REPO" || exit 1
"$WT" drop feat/hier >/dev/null 2>&1; rc=$?
expect_eq "drop <branch, fremder Ort> von aussen -> Exit 0" "0" "$rc"
# Ordnername mit Apostroph (z.B. von PyCharm angelegt): landet nie ungeschuetzt in einem Befehl
git -C "$REPO" worktree add -q -b feat/q "$TMP/kat's/y"
expect_eq "path <branch, Pfad mit '>" "$TMP/kat's/y" "$("$WT" path feat/q 2>/dev/null)"
err=$("$WT" drop feat/q 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$TMP/kat's/y" ]; then ok "drop <branch, Pfad mit '> entfernt den Worktree"
else fail "drop <branch, Pfad mit '> entfernt den Worktree" "rc=$rc $err"; fi
# Ordner geloescht, Worktree noch eingetragen (prunable)
git -C "$REPO" worktree add -q -b feat/weg "$TMP/elsewhere/weg"; rm -rf "$TMP/elsewhere/weg"
err=$("$WT" drop feat/weg 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [[ "$err" == *"worktree prune"* ]]; then ok "drop <branch, Ordner geloescht> -> Hinweis auf git worktree prune"
else fail "drop <branch, Ordner geloescht> -> Hinweis auf git worktree prune" "rc=$rc $err"; fi
git -C "$REPO" worktree prune
if "$WT" drop demo >/dev/null 2>&1; then fail "drop <reponame>" "Exit 0"; else ok "drop <reponame> -> verweigert"; fi
if [ -d "$REPO/.git" ]; then ok "Hauptrepo unversehrt"; else fail "Hauptrepo unversehrt" "fehlt"; fi
mkdir -p "$BASE/feature-x/.idea" && : > "$BASE/feature-x/.idea/workspace.xml"
err=$("$WT" drop feature-x 2>&1)
if [ ! -d "$BASE/feature-x" ]; then ok "drop trotz gitignorierter .idea/"
else fail "drop trotz gitignorierter .idea/" "$err"; fi
if [[ "$err" == *"in einer IDE offen"* ]]; then ok "drop erinnert ans Fensterschliessen"
else fail "drop erinnert ans Fensterschliessen" "$err"; fi
# Nicht eingecheckte Datei: Abbruch, bevor etwas veraendert wird - die Links bleiben stehen.
# 'media' hat hier keinen exclude-Eintrag, Git sieht den Link also selbst als untracked.
printf 'IDE_CMD="fake-ide"\nLINK_DIRS=(media)\n' > "$HOME/.config/wt/demo.conf"
git -C "$REPO" worktree add -q -b feat/dirty "$BASE/feat-dirty"
ln -s "$TMP/media-ziel" "$BASE/feat-dirty/media"
: > "$BASE/feat-dirty/szenario.py"
err=$("$WT" drop feat-dirty --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -f "$BASE/feat-dirty/szenario.py" ] && [ -L "$BASE/feat-dirty/media" ]; then ok "drop mit untracked Datei -> verweigert, Links unversehrt"
else fail "drop mit untracked Datei -> verweigert, Links unversehrt" "rc=$rc $err"; fi
if [[ "$err" == *"szenario.py"* ]] && [[ "$err" != *"?? media"* ]] && [[ "$err" == *"wt drop feat-dirty --db --force"* ]]; then ok "drop mit untracked Datei nennt die Datei (nicht den Link) und den --force-Befehl"
else fail "drop mit untracked Datei nennt die Datei (nicht den Link) und den --force-Befehl" "$err"; fi
"$WT" drop feat-dirty --force >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$BASE/feat-dirty" ] && [ -d "$TMP/media-ziel" ]; then ok "drop --force mit untracked Datei -> entfernt, Link-Ziel bleibt"
else fail "drop --force mit untracked Datei -> entfernt, Link-Ziel bleibt" "rc=$rc"; fi
git -C "$REPO" worktree add -q -b feat/link "$BASE/feat-link"
ln -s "$TMP/media-ziel" "$BASE/feat-link/media"
err=$("$WT" drop feat-link 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$BASE/feat-link" ]; then ok "drop: ein Link aus LINK_DIRS, den Git als untracked sieht, blockiert nicht"
else fail "drop: ein Link aus LINK_DIRS, den Git als untracked sieht, blockiert nicht" "rc=$rc $err"; fi
# Echter Ordner statt Link unter einem LINK_DIRS-Namen: ist eigene Arbeit, blockiert
git -C "$REPO" worktree add -q -b feat/echt "$BASE/feat-echt"
mkdir "$BASE/feat-echt/media" && : > "$BASE/feat-echt/media/upload.png"
err=$("$WT" drop feat-echt 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -f "$BASE/feat-echt/media/upload.png" ] && [[ "$err" == *"?? media/"* ]]; then ok "drop: echter Ordner mit LINK_DIRS-Namen -> verweigert"
else fail "drop: echter Ordner mit LINK_DIRS-Namen -> verweigert" "rc=$rc $err"; fi
"$WT" drop feat-echt --force >/dev/null 2>&1
# Link-Ordner mit Leerzeichen (Git quotet solche Pfade ohne -z) und geaenderte eingecheckte Datei
printf 'IDE_CMD="fake-ide"\nLINK_DIRS=("media dir")\n' > "$HOME/.config/wt/demo.conf"
git -C "$REPO" worktree add -q -b feat/space "$BASE/feat-space"
ln -s "$TMP/media-ziel" "$BASE/feat-space/media dir"
err=$("$WT" drop feat-space 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$BASE/feat-space" ]; then ok "drop: Link aus LINK_DIRS mit Leerzeichen blockiert nicht"
else fail "drop: Link aus LINK_DIRS mit Leerzeichen blockiert nicht" "rc=$rc $err"; fi
git -C "$REPO" worktree add -q -b feat/mod "$BASE/feat-mod"
printf 'x\n' >> "$BASE/feat-mod/.gitignore"
err=$("$WT" drop feat-mod 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$BASE/feat-mod" ] && [[ "$err" == *" M .gitignore"* ]]; then ok "drop: geaenderte eingecheckte Datei -> verweigert"
else fail "drop: geaenderte eingecheckte Datei -> verweigert" "rc=$rc $err"; fi
"$WT" drop feat-mod --force >/dev/null 2>&1
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"

# ---------- drop: ein laufender manage.py im Worktree blockiert, nicht der Port ----------
# Ein Server kann mit --port woanders lauschen, und auf PORT_BASE + nr kann ein fremder
# Dienst laufen. Gesucht wird darum nach manage.py-Prozessen, deren Arbeitsordner im
# Worktree liegt (/proc unter Linux, sonst lsof wie unter macOS).
start_fake() { # Ordner argv0 -> PID eines sleep, der unter argv0 im Ordner laeuft
  ( cd "$1" && exec -a "$2" sleep 300 ) >/dev/null 2>&1 &
  local pid=$! _ want
  want=$(cd "$1" && pwd -P)
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if [ -d /proc/self ]; then [ "$(readlink "/proc/$pid/cwd" 2>/dev/null)" = "$want" ] && break
    else [ "$(lsof -a -p "$pid" -d cwd -Fn 2>/dev/null | sed -n 's/^n//p')" = "$want" ] && break; fi
    sleep 0.1
  done
  echo "$pid"
}
if [ -d /proc/self ] || command -v lsof >/dev/null 2>&1; then
  cd "$REPO" || exit 1
  git -C "$REPO" worktree add -q --detach "$BASE/mr-61"
  git -C "$REPO" worktree add -q --detach "$BASE/mr-62"
  srv=$(start_fake "$BASE/mr-61" "python manage.py runserver 127.0.0.1:8999")
  err=$("$WT" drop 61 2>&1 >/dev/null); rc=$?
  if [ "$rc" -ne 0 ] && [ -d "$BASE/mr-61" ] && [[ "$err" == *"$srv"* ]]; then ok "drop: Server im Worktree auf eigenem Port -> verweigert, nennt die PID"
  else fail "drop: Server im Worktree auf eigenem Port -> verweigert, nennt die PID" "rc=$rc $err"; fi
  err=$("$WT" drop 61 --force 2>&1 >/dev/null); rc=$?
  if [ "$rc" -ne 0 ] && [ -d "$BASE/mr-61" ]; then ok "drop --force: laufender Server blockiert trotzdem"
  else fail "drop --force: laufender Server blockiert trotzdem" "rc=$rc $err"; fi
  mkdir -p "$TMP/ss-busy"
  printf '#!/usr/bin/env bash\nprintf "LISTEN 0 128 *:8062 *:*\\n"\n' > "$TMP/ss-busy/ss"; chmod +x "$TMP/ss-busy/ss"
  err=$(PATH="$TMP/ss-busy:$PATH" "$WT" drop 62 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [ ! -e "$BASE/mr-62" ]; then ok "drop: fremder Dienst auf dem MR-Port und Server in anderem Worktree blockieren nicht"
  else fail "drop: fremder Dienst auf dem MR-Port und Server in anderem Worktree blockieren nicht" "rc=$rc $err"; fi
  kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null
  other=$(start_fake "$BASE/mr-61" "sleep 300")
  err=$("$WT" drop 61 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [ ! -e "$BASE/mr-61" ]; then ok "drop: anderer Prozess als manage.py im Worktree blockiert nicht"
  else fail "drop: anderer Prozess als manage.py im Worktree blockiert nicht" "rc=$rc $err"; fi
  if [[ "$err" == *"arbeiten noch Prozesse (PID $other (sleep))"* ]]; then ok "drop: anderer Prozess im Worktree -> Hinweis mit PID und Name"
  else fail "drop: anderer Prozess im Worktree -> Hinweis mit PID und Name" "$err"; fi
  kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
else
  ok "drop: Serverpruefung uebersprungen (weder /proc noch lsof)"
fi

if [ -d /proc/self ]; then
  # JetBrains-IDE hat den Worktree noch offen: recentProjects.xml mit opened="true", und die IDE
  # dieser Version laeuft (ein Prozess haelt eine Datei in ihrem Konfig-Ordner offen). Nur Warnung.
  JB="$HOME/.config/JetBrains"
  mkdir -p "$TMP/jb-echt" && ln -s "$TMP/jb-echt" "$JB"   # Konfig per Symlink (Dotfiles): /proc/*/fd zeigt den echten Pfad
  jb_xml() { # konfig-ordner schluessel opened-attribut -> recentProjects.xml im Format der IDE
    mkdir -p "$JB/$1/options"
    cat > "$JB/$1/options/recentProjects.xml" <<XML
<application>
  <component name="RecentProjectsManager">
    <option name="additionalInfo">
      <map>
        <entry key="\$USER_HOME\$/anderes-projekt">
          <value>
            <RecentProjectMetaInfo frameTitle="anderes-projekt" opened="true" projectWorkspaceId="x1">
              <option name="activationTimestamp" value="1" />
            </RecentProjectMetaInfo>
          </value>
        </entry>
        <entry key="$2">
          <value>
            <RecentProjectMetaInfo frameTitle="wt"$3 projectWorkspaceId="x2">
              <option name="activationTimestamp" value="1" />
            </RecentProjectMetaInfo>
          </value>
        </entry>
      </map>
    </option>
  </component>
</application>
XML
  }
  start_ide() { # konfig-ordner -> PID eines Prozesses, der dort eine Datei offen haelt (wie die laufende IDE)
    ( cd "$TMP" && exec 3<"$JB/$1/options/recentProjects.xml" && exec -a fake-pycharm sleep 300 ) >/dev/null 2>&1 &
    local pid=$! _
    for _ in 1 2 3 4 5 6 7 8 9 10; do
      [ -n "$(find "/proc/$pid/fd" -maxdepth 1 -lname "$TMP/jb-echt/$1/*" 2>/dev/null)" ] && break
      sleep 0.1
    done
    echo "$pid"
  }
  git -C "$REPO" worktree add -q -b feat/ide-a "$HOME/wts/ide-a"
  jb_xml PyCharm2099.1 "\$USER_HOME\$/wts/ide-a" ' opened="true"'
  ide=$(start_ide PyCharm2099.1)
  err=$("$WT" drop feat/ide-a 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [ ! -e "$HOME/wts/ide-a" ]; then ok "drop: Projekt in laufender JetBrains-IDE offen -> nur Warnung, Worktree entfernt"
  else fail "drop: Projekt in laufender JetBrains-IDE offen -> nur Warnung, Worktree entfernt" "rc=$rc $err"; fi
  if [[ "$err" == *"ide-a ist in PyCharm2099.1 noch als offenes Projekt eingetragen"* ]]; then ok "drop: Warnung nennt die IDE (\$USER_HOME\$ aufgeloest, Konfig per Symlink)"
  else fail "drop: Warnung nennt die IDE (\$USER_HOME\$ aufgeloest, Konfig per Symlink)" "$err"; fi
  if [[ "$err" == *"ACHTUNG: ide-a"*"* Worktree entfernen"* ]]; then ok "drop: Warnung kommt vor dem Entfernen"
  else fail "drop: Warnung kommt vor dem Entfernen" "$err"; fi
  # Gegenproben: Eintrag ohne opened="true" bei laufender IDE; opened="true" in einer Version, die nicht laeuft
  git -C "$REPO" worktree add -q -b feat/ide-b "$BASE/ide-b"
  jb_xml PyCharm2099.1 "$BASE/ide-b" ''
  err=$("$WT" drop ide-b 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$err" != *"offenes Projekt"* ]]; then ok "drop: Projekt ohne opened=\"true\" bei laufender IDE -> keine Warnung"
  else fail "drop: Projekt ohne opened=\"true\" bei laufender IDE -> keine Warnung" "rc=$rc $err"; fi
  if [[ "$err" != *"arbeiten noch Prozesse"* ]]; then ok "drop: ohne Prozess im Worktree -> kein Prozess-Hinweis"
  else fail "drop: ohne Prozess im Worktree -> kein Prozess-Hinweis" "$err"; fi
  git -C "$REPO" worktree add -q -b feat/ide-d "$BASE/ide-d"
  jb_xml PyCharm2098.1 "$BASE/ide-d" ' opened="true"'
  err=$("$WT" drop ide-d 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$err" != *"offenes Projekt"* ]]; then ok "drop: opened=\"true\" nur in einer alten, nicht laufenden IDE-Version -> keine Warnung"
  else fail "drop: opened=\"true\" nur in einer alten, nicht laufenden IDE-Version -> keine Warnung" "rc=$rc $err"; fi
  kill "$ide" 2>/dev/null; wait "$ide" 2>/dev/null
  git -C "$REPO" worktree add -q -b feat/ide-c "$BASE/ide-c"
  jb_xml PyCharm2099.1 "$BASE/ide-c" ' opened="true"'
  err=$("$WT" drop ide-c 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [[ "$err" != *"offenes Projekt"* ]]; then ok "drop: opened=\"true\", aber keine IDE laeuft -> keine Warnung"
  else fail "drop: opened=\"true\", aber keine IDE laeuft -> keine Warnung" "rc=$rc $err"; fi
  rm -rf "$JB" "$TMP/jb-echt" "$HOME/wts"
else
  ok "drop: IDE-Warnung uebersprungen (kein /proc)"
fi

# ---------- drop: IDE-Reste (Ordner nur mit .idea/ oder .vscode/) ----------
# Ein offenes IDE-Fenster schreibt nach dem Entfernen wieder in den Ordner. Der git-Stub spielt das
# nach: nach 'worktree remove' legt er .idea/workspace.xml an.
cd "$REPO" || exit 1
REAL_GIT=$(command -v git)
mkdir -p "$TMP/git-ide"
cat > "$TMP/git-ide/git" <<EOF
#!/usr/bin/env bash
"$REAL_GIT" "\$@"; rc=\$?
if [ "\$rc" -eq 0 ] && [ "\${3:-}" = worktree ] && [ "\${4:-}" = remove ]; then
  mkdir -p "\${*: -1}/.idea" && : > "\${*: -1}/.idea/workspace.xml"
fi
exit "\$rc"
EOF
chmod +x "$TMP/git-ide/git"
git -C "$REPO" worktree add -q -b feat/rest "$BASE/rest"
err=$(PATH="$TMP/git-ide:$PATH" "$WT" drop rest 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ -f "$BASE/rest/.idea/workspace.xml" ] && [[ "$err" == *"schon wieder da, nur mit IDE-Resten (.idea/)"* ]] && [[ "$err" == *"rm -rf -- $BASE/rest"* ]]; then ok "drop: Ordner nach dem Entfernen neu angelegt -> Meldung mit rm-Befehl, nichts geloescht"
else fail "drop: Ordner nach dem Entfernen neu angelegt -> Meldung mit rm-Befehl, nichts geloescht" "rc=$rc $err"; fi
err=$("$WT" drop rest 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ -d "$BASE/rest/.idea" ] && [[ "$err" == *"kein Worktree mehr, nur IDE-Reste"* ]] && [[ "$err" == *"rm -rf -- $BASE/rest"* ]]; then ok "drop <Ordner nur mit .idea/> -> Abbruch mit rm-Befehl, loescht nicht"
else fail "drop <Ordner nur mit .idea/> -> Abbruch mit rm-Befehl, loescht nicht" "rc=$rc $err"; fi
mkdir -p "$BASE/rest-vs/.vscode" "$BASE/rest-beide/.idea" "$BASE/rest-beide/.vscode" "$BASE/notizen/.idea" "$BASE/punkt/.idea"
: > "$BASE/notizen/plan.txt"; : > "$BASE/punkt/.env"
git -C "$REPO" worktree add -q -b feat/mit-idea "$BASE/mit-idea"; mkdir -p "$BASE/mit-idea/.idea"
err=$("$WT" list 2>&1 >/dev/null)
if [[ "$err" == *"Reste ohne Worktree"* ]] && [[ "$err" == *"rm -rf -- $BASE/rest   # .idea/"* ]] && [[ "$err" == *"rm -rf -- $BASE/rest-vs   # .vscode/"* ]]; then ok "list: Ordner nur mit .idea/ bzw. .vscode/ -> mit rm-Befehl"
else fail "list: Ordner nur mit .idea/ bzw. .vscode/ -> mit rm-Befehl" "$err"; fi
if [[ "$err" == *"rm -rf -- $BASE/rest-beide   # .idea/ .vscode/"* ]]; then ok "list: Ordner mit .idea/ und .vscode/ -> Rest"
else fail "list: Ordner mit .idea/ und .vscode/ -> Rest" "$err"; fi
if [[ "$err" != *"$BASE/notizen"* ]] && [[ "$err" != *"$BASE/punkt"* ]] && [[ "$err" != *"rm -rf -- $BASE/mit-idea"* ]] && [ -d "$BASE/rest" ]; then ok "list: Ordner mit weiterer Datei (auch Punktdatei) und Worktree mit .idea/ sind keine Reste; nichts geloescht"
else fail "list: Ordner mit weiterer Datei (auch Punktdatei) und Worktree mit .idea/ sind keine Reste; nichts geloescht" "$err"; fi
err=$("$WT" drop notizen 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ -f "$BASE/notizen/plan.txt" ] && [[ "$err" == *"kein Worktree von demo"* ]]; then ok "drop <Ordner, kein Worktree> -> Abbruch, nichts entfernt"
else fail "drop <Ordner, kein Worktree> -> Abbruch, nichts entfernt" "rc=$rc $err"; fi
# Worktree von Hand geloescht, IDE legt .idea/ neu an: Git fuehrt ihn noch -> rm und prune
git -C "$REPO" worktree add -q -b feat/von-hand "$BASE/von-hand"; rm -rf "$BASE/von-hand"; mkdir -p "$BASE/von-hand/.idea"
err=$("$WT" drop von-hand 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ -d "$BASE/von-hand/.idea" ] && [[ "$err" == *"nur IDE-Reste"* ]] && [[ "$err" == *"worktree prune"* ]]; then ok "drop <noch eingetragener Ordner nur mit .idea/> -> rm- und prune-Befehl"
else fail "drop <noch eingetragener Ordner nur mit .idea/> -> rm- und prune-Befehl" "rc=$rc $err"; fi
if [[ "$(PATH="$TMP/git-ide:$PATH" "$WT" drop rest 2>&1)" != *"worktree prune"* ]]; then ok "drop <Rest, nicht mehr eingetragen> -> kein prune-Befehl"
else fail "drop <Rest, nicht mehr eingetragen> -> kein prune-Befehl" "prune genannt"; fi
rm -rf "$BASE/rest" "$BASE/rest-vs" "$BASE/rest-beide" "$BASE/notizen" "$BASE/punkt" "$BASE/von-hand"; git -C "$REPO" worktree prune
"$WT" drop mit-idea >/dev/null 2>&1
err=$("$WT" list 2>&1 >/dev/null)
if [[ "$err" != *"Reste ohne Worktree"* ]]; then ok "list: ohne Reste -> kein Hinweis"; else fail "list: ohne Reste -> kein Hinweis" "$err"; fi

# ---------- wt new: Zielbranch, Forge, Remote ----------
cd "$REPO" || exit 1
# Regression: TARGET_BRANCH zeigt auf einen Branch, den der Remote nicht hat -> frueher
# brach 'git fetch' den Lauf ab, Abschlusshinweise und --ide kamen nie.
printf 'IDE_CMD="fake-ide"\nTARGET_BRANCH="gibtsnicht"\n' > "$HOME/.config/wt/demo.conf"
: > "$REPO/requirements.txt"
rm -f "$IDE_LOG"
err=$("$WT" new --branch feat/a --ide 2>&1 >/dev/null); rc=$?
expect_eq "new: Zielbranch fehlt auf Remote -> Exit 0" "0" "$rc"
if [[ "$err" == *"requirements-Vergleich entfaellt"*"Fertig"* ]]; then ok "new: fehlender Zielbranch -> Hinweis statt Abbruch"
else fail "new: fehlender Zielbranch -> Hinweis statt Abbruch" "$err"; fi
wait_for_ide
expect_eq "new --ide laeuft trotz fehlendem Zielbranch" "$BASE/feat-a" "$(cat "$IDE_LOG" 2>/dev/null)"
"$WT" drop feat-a >/dev/null 2>&1
rm -f "$REPO/requirements.txt"

# TARGET_BRANCH leer -> Default-Branch des Remotes (origin/HEAD = dev)
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"
: > "$REPO/requirements.txt"
err=$("$WT" new --branch feat/b 2>&1 >/dev/null)
if [[ "$err" == *"unveraendert gegenueber origin/dev"* ]]; then ok "new: TARGET_BRANCH leer -> origin/HEAD (dev)"
else fail "new: TARGET_BRANCH leer -> origin/HEAD (dev)" "$err"; fi
"$WT" drop feat-b >/dev/null 2>&1
rm -f "$REPO/requirements.txt"

# ohne requirements.txt: gar kein venv-Vergleich (kein Python-Projekt)
err=$("$WT" new --branch feat/b 2>&1 >/dev/null)
if [[ "$err" != *"requirements"* && "$err" == *"Fertig"* ]]; then ok "new: ohne requirements.txt kein venv-Vergleich"
else fail "new: ohne requirements.txt kein venv-Vergleich" "$err"; fi
"$WT" drop feat-b >/dev/null 2>&1

# origin/HEAD fehlt (Repo per 'git remote add' statt clone): wt erfragt ihn einmalig
git -C "$REPO" symbolic-ref -d refs/remotes/origin/HEAD
err=$("$WT" new --branch feat/c 2>&1 >/dev/null); rc=$?
expect_eq "new: ohne origin/HEAD -> Exit 0" "0" "$rc"
if [[ "$err" == *"remote set-head origin --auto"* ]]; then ok "new: ohne origin/HEAD -> set-head wird erklaert"
else fail "new: ohne origin/HEAD -> set-head wird erklaert" "$err"; fi
expect_eq "new: origin/HEAD danach gesetzt" "origin/dev" "$(git -C "$REPO" symbolic-ref -q --short refs/remotes/origin/HEAD)"
"$WT" drop feat-c >/dev/null 2>&1

# Forge: Bare-Remote ohne github.com in der URL -> gitlab -> refs/merge-requests
err=$("$WT" new --mr 7 2>&1 >/dev/null); rc=$?
expect_eq "new --mr (gitlab) -> Exit 0" "0" "$rc"
if [[ "$err" == *"Forge: gitlab"*"refs/merge-requests/7/head:refs/mr/7"* ]]; then ok "new --mr: GitLab-Ref"
else fail "new --mr: GitLab-Ref" "$err"; fi
expect_eq "new --mr: Worktree mr-7" "$BASE/mr-7" "$("$WT" path 7 2>/dev/null)"
"$WT" drop 7 >/dev/null 2>&1

# Forge aus der URL: github.com -> refs/pull; insteadOf lenkt den Fetch auf das Bare-Repo um
git -C "$REPO" config url."$REMOTE_BARE".insteadOf "git@github.com:x/y.git"
git -C "$REPO" remote set-url origin "git@github.com:x/y.git"
err=$("$WT" new --pr 8 2>&1 >/dev/null); rc=$?
expect_eq "new --pr (github-URL) -> Exit 0" "0" "$rc"
if [[ "$err" == *"Forge: github"*"PR-Stand"*"refs/pull/8/head:refs/mr/8"* ]]; then ok "new --pr: GitHub-Ref aus URL erkannt"
else fail "new --pr: GitHub-Ref aus URL erkannt" "$err"; fi
expect_eq "new --pr: Worktree mr-8" "$BASE/mr-8" "$("$WT" path 8 2>/dev/null)"
"$WT" drop 8 >/dev/null 2>&1
git -C "$REPO" remote set-url origin "$REMOTE_BARE"

# FORGE aus der Konfig schlaegt die URL; ungueltiger Wert -> Fehler
printf 'IDE_CMD="fake-ide"\nFORGE="github"\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" new --mr 8 2>&1 >/dev/null)
if [[ "$err" == *"refs/pull/8/head"* && "$err" != *"Forge: "* ]]; then ok "new --mr: FORGE aus Konfig"
else fail "new --mr: FORGE aus Konfig" "$err"; fi
"$WT" drop 8 >/dev/null 2>&1
printf 'IDE_CMD="fake-ide"\nFORGE="bitbucket"\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" list 2>&1 >/dev/null)
if [[ "$err" == *"FORGE muss"* ]]; then ok "FORGE ungueltig -> Fehler"
else fail "FORGE ungueltig -> Fehler" "$err"; fi

# REMOTE aus der Konfig; unbekannter Remote -> klarer Fehler
git -C "$REPO" remote add upstream "$REMOTE_BARE"
git -C "$REPO" fetch -q upstream
printf 'IDE_CMD="fake-ide"\nREMOTE="upstream"\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" new --mr 7 2>&1 >/dev/null); rc=$?
expect_eq "new --mr mit REMOTE=upstream -> Exit 0" "0" "$rc"
if [[ "$err" == *"fetch upstream"*"refs/merge-requests/7/head:refs/mr/7"* ]]; then ok "new --mr: REMOTE aus Konfig"
else fail "new --mr: REMOTE aus Konfig" "$err"; fi
"$WT" drop 7 >/dev/null 2>&1
printf 'IDE_CMD="fake-ide"\nREMOTE="nirgends"\n' > "$HOME/.config/wt/demo.conf"
err=$("$WT" new --mr 7 2>&1 >/dev/null)
if [[ "$err" == *"Remote 'nirgends' gibt es"* ]]; then ok "new: unbekannter REMOTE -> Fehler"
else fail "new: unbekannter REMOTE -> Fehler" "$err"; fi
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"

# ---------- wt new: Haertung (Injection, Forge-Erkennung, fehlender Zielbranch) ----------
# Netz ist tabu: GIT_ALLOW_PROTOCOL=file laesst git ssh/https sofort verweigern; geprueft wird nur wts stderr.
# shellcheck disable=SC2016  # absichtlich unexpandiert: der Name soll als Text im Branch stehen
EVIL='x;touch${IFS}PWNED;#'
INJ_SRC="$TMP/inj/src"
git init -q -b main "$INJ_SRC"
git -C "$INJ_SRC" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git -C "$INJ_SRC" branch "$EVIL"
git -C "$INJ_SRC" branch feat/ok
git clone -q --bare "$INJ_SRC" "$TMP/inj/evil.git"
git -C "$TMP/inj/evil.git" symbolic-ref HEAD "refs/heads/$EVIL"
git clone -q "$TMP/inj/evil.git" "$TMP/inj/repo"
printf 'x\n' > "$TMP/inj/repo/requirements.txt"
git -C "$TMP/inj/repo" add requirements.txt
git -C "$TMP/inj/repo" -c user.name=t -c user.email=t@t commit -qm req
cd "$TMP/inj/repo" || exit 1
err=$("$WT" new --branch feat/ok 2>&1 >/dev/null); rc=$?
expect_eq "Injection: Branch-Name mit Shell-Zeichen -> Exit 0" "0" "$rc"
if [ -z "$(find "$TMP" -name PWNED)" ]; then ok "Injection: nichts ausgefuehrt (keine Datei PWNED)"
else fail "Injection: nichts ausgefuehrt (keine Datei PWNED)" "$(find "$TMP" -name PWNED)"; fi
if [[ "$err" == *"ungewoehnliche Zeichen"* ]]; then ok "Injection: unsicherer Default-Branch wird gemeldet"
else fail "Injection: unsicherer Default-Branch wird gemeldet" "$err"; fi
# Ein Branch-Name aus --branch laeuft an der Zeichenpruefung vorbei: hier schuetzt nur das Quoting.
# shellcheck disable=SC2016  # absichtlich unexpandiert
EVIL2='main;touch${IFS}PWNED2;#'   # 'main' existiert: ohne Quoting liefe der fetch durch und dann touch
git -C "$INJ_SRC" branch "$EVIL2"
git -C "$TMP/inj/evil.git" fetch -q "$INJ_SRC" "refs/heads/$EVIL2:refs/heads/$EVIL2"
"$WT" new --branch "$EVIL2" >/dev/null 2>&1
if [ -z "$(find "$TMP" -name PWNED2)" ]; then ok "Injection: --branch mit Shell-Zeichen wird nicht ausgefuehrt"
else fail "Injection: --branch mit Shell-Zeichen wird nicht ausgefuehrt" "$(find "$TMP" -name PWNED2)"; fi
# Ein einfaches Anfuehrungszeichen wuerde aus dem '$wtpath' der run-Strings ausbrechen.
# shellcheck disable=SC2016  # absichtlich unexpandiert
EVIL3="a'\$(touch\${IFS}QX)'"
err=$("$WT" new --branch "$EVIL3" 2>&1 >/dev/null); rc=$?
expect_eq "Injection: Name mit ' -> abgelehnt" "1" "$rc"
if [[ "$err" == *"ungewoehnlichen Zeichen"* ]]; then ok "Injection: Name mit ' -> Hinweis auf die erlaubten Zeichen"
else fail "Injection: Name mit ' -> Hinweis auf die erlaubten Zeichen" "$err"; fi
if [ -z "$(find "$TMP" -name QX)" ]; then ok "Injection: Name mit ' wird nicht ausgefuehrt"
else fail "Injection: Name mit ' wird nicht ausgefuehrt" "$(find "$TMP" -name QX)"; fi
err=$("$WT" drop "$EVIL3" 2>&1 >/dev/null); rc=$?
expect_eq "Injection: drop mit ' -> abgelehnt" "1" "$rc"

# Single-Branch-Clone: TARGET_BRANCH="dev" wird geholt, landet aber nicht unter origin/dev
SB_SRC="$TMP/sb/src"
git init -q -b main "$SB_SRC"
printf 'x\n' > "$SB_SRC/requirements.txt"
git -C "$SB_SRC" add requirements.txt
git -C "$SB_SRC" -c user.name=t -c user.email=t@t commit -qm init
git -C "$SB_SRC" branch dev
git clone -q --single-branch "$SB_SRC" "$TMP/sb/sbrepo"
git -C "$TMP/sb/sbrepo" branch -q feat/sb
printf 'TARGET_BRANCH="dev"\n' > "$HOME/.config/wt/sbrepo.conf"
cd "$TMP/sb/sbrepo" || exit 1
err=$("$WT" new --branch feat/sb 2>&1 >/dev/null); rc=$?
expect_eq "Single-Branch-Clone -> Exit 0" "0" "$rc"
if [[ "$err" == *"origin/dev gibt es lokal nicht"* && "$err" == *"Fertig"* ]]; then ok "Single-Branch-Clone: Hinweis statt 'unveraendert'"
else fail "Single-Branch-Clone: Hinweis statt 'unveraendert'" "$err"; fi
cd "$TMP/inj/repo" || exit 1

# Forge-Erkennung: eingetragene und per insteadOf umgeschriebene URL, Gross-/Kleinschreibung
cd "$REPO" || exit 1
git -C "$REPO" config --unset-all url."$REMOTE_BARE".insteadOf
detect() { # url -> $err = stderr von 'wt new --mr 1' (der Fetch scheitert offline, nur stderr zaehlt)
  git -C "$REPO" remote set-url origin "$1"
  err=$(GIT_ALLOW_PROTOCOL="file" "$WT" new --mr 1 2>&1 >/dev/null) || true
}
git -C "$REPO" config url.git@github.com:.insteadOf gh:
detect "gh:x/y"
if [[ "$err" == *"Forge: github"* ]]; then ok "Forge: insteadOf-Kuerzel auf github.com -> github"
else fail "Forge: insteadOf-Kuerzel auf github.com -> github" "$err"; fi
git -C "$REPO" config --unset-all url.git@github.com:.insteadOf
detect "https://GitHub.com/x/y.git"
if [[ "$err" == *"Forge: github"* ]]; then ok "Forge: GitHub.com gross geschrieben -> github"
else fail "Forge: GitHub.com gross geschrieben -> github" "$err"; fi
detect "ssh://git@github.com:22/x/y.git"
if [[ "$err" == *"Forge: github"* ]]; then ok "Forge: ssh://-URL mit Port -> github"
else fail "Forge: ssh://-URL mit Port -> github" "$err"; fi
detect "git@git.example.org:x/y.git"
if [[ "$err" == *"Forge: gitlab"* ]]; then ok "Forge: selbst gehosteter Host -> gitlab"
else fail "Forge: selbst gehosteter Host -> gitlab" "$err"; fi
detect "git@github.com.evil.example:x/y.git"
if [[ "$err" == *"Forge: gitlab"* ]]; then ok "Forge: github.com nur als Host-Praefix -> gitlab"
else fail "Forge: github.com nur als Host-Praefix -> gitlab" "$err"; fi
git -C "$REPO" remote set-url origin "$REMOTE_BARE"

# TARGET_BRANCH leer, origin/HEAD fehlt und der Remote ist nicht erreichbar -> Hinweise, aber Exit 0
R3="$TMP/repos/r3"
git clone -q "$REMOTE_BARE" "$R3"
git -C "$R3" branch -q feat/loc origin/feat/a
git -C "$R3" symbolic-ref -d refs/remotes/origin/HEAD
git -C "$R3" remote set-url origin "$TMP/gibtsnicht.git"
: > "$R3/requirements.txt"
cd "$R3" || exit 1
err=$("$WT" new --branch feat/loc 2>&1 >/dev/null); rc=$?
expect_eq "new: Zielbranch unbekannt -> Exit 0" "0" "$rc"
if [[ "$err" == *"Default-Branch nicht ermittelbar"*"Zielbranch unbekannt"*"Fertig"* ]]; then ok "new: Zielbranch unbekannt -> Hinweise statt Abbruch"
else fail "new: Zielbranch unbekannt -> Hinweise statt Abbruch" "$err"; fi

# ungueltige Nummer: Fehler vor jedem Netzzugriff (origin/HEAD fehlt hier -> set-head waere sonst der erste Schritt)
err=$("$WT" new --pr abc 2>&1 >/dev/null); rc=$?
expect_eq "new --pr abc -> Exit 1" "1" "$rc"
if [[ "$err" == *"--mr/--pr erwartet eine Nummer"* && "$err" != *"set-head"* ]]; then ok "new --pr abc -> Fehler vor dem Netzzugriff"
else fail "new --pr abc -> Fehler vor dem Netzzugriff" "$err"; fi

# ---------- WT_PREFIX: Repo-Kuerzel vor dem Worktree-Ordner ----------
PX="$TMP/px/pxrepo"; PXB="$TMP/px/pxrepo-worktrees"
git clone -q "$REMOTE_BARE" "$PX"
git -C "$PX" worktree add -q --detach "$PXB/mr-5"      # Ordner ohne Repo-Kuerzel
printf 'WT_PREFIX="abc"\n' > "$HOME/.config/wt/pxrepo.conf"
cd "$PX" || exit 1

err=$("$WT" new --branch feat/a 2>&1 >/dev/null); rc=$?
expect_eq "prefix: new --branch -> Exit 0" "0" "$rc"
if [ -d "$PXB/abc-feat-a" ]; then ok "prefix: new legt abc-feat-a an"; else fail "prefix: new legt abc-feat-a an" "$(ls "$PXB")"; fi
if [[ "$err" != *"kein Repo-Kuerzel"* ]]; then ok "prefix: gesetzt -> keine Erinnerung"; else fail "prefix: gesetzt -> keine Erinnerung" "$err"; fi
for x in feat/a feat-a abc-feat-a; do
  expect_eq "prefix: path $x" "$PXB/abc-feat-a" "$("$WT" path "$x" 2>/dev/null)"
done

err=$("$WT" new --mr 7 2>&1 >/dev/null); rc=$?
expect_eq "prefix: new --mr 7 -> Exit 0" "0" "$rc"
for x in 7 mr-7 abc-mr-7; do
  expect_eq "prefix: path $x" "$PXB/abc-mr-7" "$("$WT" path "$x" 2>/dev/null)"
done

expect_eq "prefix: path abc -> Hauptrepo" "$PX" "$("$WT" path abc 2>/dev/null)"
git -C "$REMOTE_BARE" update-ref refs/heads/abc refs/heads/dev
err=$("$WT" new --branch abc 2>&1 >/dev/null); rc=$?
expect_eq "prefix: new --branch abc (= Repo-Kuerzel) -> Exit 1" "1" "$rc"
if [ ! -e "$PXB/abc-abc" ]; then ok "prefix: new --branch abc legt keinen Ordner an"; else fail "prefix: new --branch abc legt keinen Ordner an" "$err"; fi
expect_eq "prefix: path 5 -> Ordner ohne Repo-Kuerzel" "$PXB/mr-5" "$("$WT" path 5 2>/dev/null)"
err=$("$WT" path 5 2>&1 >/dev/null)
if [[ "$err" == *"worktree move"*"/mr-5"*"/abc-mr-5"* ]]; then ok "prefix: Ordner ohne Repo-Kuerzel -> Umbenennungsbefehl"
else fail "prefix: Ordner ohne Repo-Kuerzel -> Umbenennungsbefehl" "$err"; fi
err=$("$WT" new --mr 5 2>&1 >/dev/null); rc=$?
expect_eq "prefix: new neben Ordner ohne Repo-Kuerzel -> Exit 1" "1" "$rc"
if [[ "$err" == *"ohne Repo-Kuerzel"* ]] && [ ! -e "$PXB/abc-mr-5" ]; then ok "prefix: kein zweiter Ordner fuer MR 5"
else fail "prefix: kein zweiter Ordner fuer MR 5" "$err"; fi

# Ein fremder Dienst auf dem MR-Port (8007) blockiert drop nicht: geprueft wird der Prozess im Worktree
mkdir -p "$TMP/ss-stub"
cat > "$TMP/ss-stub/ss" <<'EOF'
#!/usr/bin/env bash
printf 'LISTEN 0 4096 127.0.0.1:8007 0.0.0.0:*\n'
EOF
chmod +x "$TMP/ss-stub/ss"
err=$(PATH="$TMP/ss-stub:$PATH" "$WT" drop abc-mr-7 2>&1 >/dev/null); rc=$?
expect_eq "prefix: drop abc-mr-7 -> Exit 0 trotz belegtem Port 8007" "0" "$rc"
if [ ! -e "$PXB/abc-mr-7" ]; then ok "prefix: abc-mr-7 entfernt"; else fail "prefix: abc-mr-7 entfernt" "$err"; fi
err=$("$WT" drop 5 2>&1 >/dev/null); rc=$?
expect_eq "prefix: drop 5 (ohne Repo-Kuerzel) -> Exit 0" "0" "$rc"
if [ ! -e "$PXB/mr-5" ] && [[ "$err" != *"worktree move"* ]]; then ok "prefix: drop ohne Umbenennungshinweis"
else fail "prefix: drop ohne Umbenennungshinweis" "$err"; fi

# Erinnerung: ohne WT_PREFIX-Eintrag ja, mit WT_PREFIX="" nicht
RM="$TMP/px/rmrepo"; RMB="$TMP/px/rmrepo-worktrees"
git clone -q "$REMOTE_BARE" "$RM"
cd "$RM" || exit 1
err=$("$WT" new --branch feat/b 2>&1 >/dev/null); rc=$?
expect_eq "prefix: ohne Eintrag -> Exit 0" "0" "$rc"
if [[ "$err" == *"kein Repo-Kuerzel konfiguriert"*'WT_PREFIX=""'* ]] && [ -d "$RMB/feat-b" ]; then ok "prefix: ohne Eintrag -> Erinnerung, Ordner = Slug"
else fail "prefix: ohne Eintrag -> Erinnerung, Ordner = Slug" "$err"; fi
printf 'WT_PREFIX=""\n' > "$HOME/.config/wt/rmrepo.conf"
err=$("$WT" new --branch feat/c 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [[ "$err" != *"kein Repo-Kuerzel"* ]] && [ -d "$RMB/feat-c" ]; then ok "prefix: WT_PREFIX=\"\" -> still, Ordner = Slug"
else fail "prefix: WT_PREFIX=\"\" -> still, Ordner = Slug" "$err"; fi

# Injection ueber die Konfig: der Wert landet in Ordnernamen und run-Strings
printf "WT_PREFIX='abc;touch %s/PWNED'\n" "$TMP" > "$HOME/.config/wt/rmrepo.conf"
err=$("$WT" new --branch feat/a 2>&1 >/dev/null); rc=$?
expect_eq "prefix: WT_PREFIX mit ; -> Exit 1" "1" "$rc"
if [[ "$err" == *"nur Buchstaben und Ziffern"* ]] && [ ! -e "$TMP/PWNED" ]; then ok "prefix: WT_PREFIX mit ; wird nicht ausgefuehrt"
else fail "prefix: WT_PREFIX mit ; wird nicht ausgefuehrt" "$err"; fi
rm -f "$HOME/.config/wt/rmrepo.conf"

# ---------- Namen, die mit dem Repo-Kuerzel oder mit mr- beginnen ----------
git -C "$REMOTE_BARE" update-ref refs/heads/abc-fix refs/heads/dev
git -C "$REMOTE_BARE" update-ref refs/heads/123 refs/heads/dev
git -C "$REMOTE_BARE" update-ref refs/heads/mr/123 refs/heads/dev
git -C "$REMOTE_BARE" update-ref refs/merge-requests/123/head refs/heads/dev

# Branch mit Repo-Kuerzel am Anfang: sein Ordner (abc-abc-fix) waere von dem des Branchs 'fix' nicht zu unterscheiden
cd "$PX" || exit 1
err=$("$WT" new --branch abc-fix 2>&1 >/dev/null); rc=$?
expect_eq "prefix: new --branch abc-fix -> Exit 1" "1" "$rc"
if [[ "$err" == *"Repo-Kuerzel"* && ! -e "$PXB/abc-abc-fix" && ! -e "$PXB/abc-fix" ]]; then ok "prefix: Branch mit Repo-Kuerzel am Anfang wird verweigert"
else fail "prefix: Branch mit Repo-Kuerzel am Anfang wird verweigert" "$err | $(ls "$PXB")"; fi

# Branch 123 / mr/123 ergibt denselben Ordner wie --mr 123 (auch ohne Repo-Kuerzel)
cd "$RM" || exit 1
for b in 123 mr/123; do
  err=$("$WT" new --branch "$b" 2>&1 >/dev/null); rc=$?
  expect_eq "mr-Slug: new --branch $b -> Exit 1" "1" "$rc"
  if [ ! -e "$RMB/mr-123" ]; then ok "mr-Slug: --branch $b legt keinen Ordner mr-123 an"
  else fail "mr-Slug: --branch $b legt keinen Ordner mr-123 an" "$err"; fi
  rm -rf "${RMB:?}/mr-123"; git -C "$RM" worktree prune
done

# Ein Repo-Kuerzel aus der Umgebung zaehlt nicht, nur die Konfig
err=$(WT_PREFIX=abc "$WT" new --branch feat/a 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ -d "$RMB/feat-a" ] && [ ! -e "$RMB/abc-feat-a" ]; then ok "prefix: WT_PREFIX aus der Umgebung wird ignoriert"
else fail "prefix: WT_PREFIX aus der Umgebung wird ignoriert" "rc=$rc $err"; fi

# ---------- drop --db: die Nummer kommt aus dem Ordnernamen, nicht aus der Eingabe ----------
mkdir -p "$TMP/docker-stub" "$PX/media"
cat > "$TMP/docker-stub/docker" <<'EOF'
#!/usr/bin/env bash
# Stub: Aufruf merken; die DB-Liste kommt aus $DB_EXISTING, createdb scheitert mit $DOCKER_FAIL_CREATEDB
printf '%s\n' "$*" >> "$DOCKER_LOG"
case "$*" in
  *pg_database*) [ -z "${DOCKER_FAIL_PSQL:-}" ] || exit 1; for d in ${DB_EXISTING:-}; do printf '%s\n' "$d"; done ;;
  *createdb*)    [ -z "${DOCKER_FAIL_CREATEDB:-}" ] || exit 1 ;;
esac
EOF
chmod +x "$TMP/docker-stub/docker"
export DOCKER_LOG="$TMP/docker.log"
printf 'WT_PREFIX="abc"\nDB_CONTAINER="stubdb"\nLINK_DIRS=(media)\n' > "$HOME/.config/wt/pxrepo.conf"
cd "$PX" || exit 1
"$WT" new --mr 123 >/dev/null 2>&1
git -C "$PX" worktree add -q -b abc-123 "$PXB/abc-abc-123"   # Branch-Worktree, dessen Name wie ein MR mit Repo-Kuerzel aussieht
: > "$DOCKER_LOG"
PATH="$TMP/docker-stub:$PATH" "$WT" drop abc-123 --db >/dev/null 2>&1; rc=$?
expect_eq "drop abc-123 --db (Branch-Worktree) -> Exit 0" "0" "$rc"
if [ ! -e "$PXB/abc-abc-123" ] && ! grep -q 'review_123' "$DOCKER_LOG"; then ok "drop abc-123 --db loescht nicht die DB-Kopie von MR 123"
else fail "drop abc-123 --db loescht nicht die DB-Kopie von MR 123" "$(cat "$DOCKER_LOG") | $(ls "$PXB")"; fi
DB_EXISTING=review_123 PATH="$TMP/docker-stub:$PATH" "$WT" drop abc-mr-123 --db >/dev/null 2>&1
if grep -q 'dropdb.*review_123' "$DOCKER_LOG"; then ok "drop abc-mr-123 --db loescht review_123 (Positivkontrolle)"
else fail "drop abc-mr-123 --db loescht review_123 (Positivkontrolle)" "$(cat "$DOCKER_LOG")"; fi

# ---------- wt setup: bestehenden Worktree nachtraeglich einrichten ----------
dk() { PATH="$TMP/docker-stub:$PATH" "$WT" "$@"; }   # wt mit Docker-Stub
printf '%s\n' '.env' >> "$PX/.git/info/exclude"   # wie im echten Projekt gitignoriert
printf 'haupt\n' > "$PX/.env"
printf '%s\n' '.claude/' >> "$PX/.git/info/exclude"   # ganzer Ordner gitignoriert, fehlt also im Worktree
mkdir -p "$PX/.claude" && printf 'agent\n' > "$PX/.claude/settings.local.json"
cat > "$HOME/.config/wt/pxrepo.conf" <<'EOF'
WT_PREFIX="abc"
COPY_FILES=(".env" ".claude/settings.local.json")
LINK_DIRS=(media)
DB_CONTAINER="stubdb"
DB_TEMPLATE="stamm_db"
DB_COPY_PREFIX="review_"
SETTINGS_SHIM_PATH="app/settings_review.py"
SETTINGS_SHIM_IMPORT="app.settings_docker"
EOF
SP="$TMP/px/mein feature"   # fremder Ort, Leerzeichen im Pfad (wie ein PyCharm-Ordner)
git -C "$PX" worktree add -q -b feat/setup "$SP"
mkdir -p "$SP/app"
err=$(dk setup feat/setup 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$SP/.env" 2>/dev/null)" = "haupt" ] && [ -L "$SP/media" ]; then ok "setup <branch, Pfad mit Leerzeichen> kopiert .env und verlinkt media"
else fail "setup <branch, Pfad mit Leerzeichen> kopiert .env und verlinkt media" "rc=$rc $err"; fi
expect_eq "setup kopiert eine Datei, deren Ordner im Worktree fehlt (.claude/)" "agent" "$(cat "$SP/.claude/settings.local.json" 2>/dev/null)"
printf 'eigen\n' > "$SP/.env"
err=$(dk setup feat/setup 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [[ "$err" == *"schon vorhanden"* ]] && [[ "$err" != *"> cp "* ]] && [[ "$err" != *"> ln "* ]]; then ok "setup zweimal -> nur 'schon vorhanden', kein cp/ln"
else fail "setup zweimal -> nur 'schon vorhanden', kein cp/ln" "rc=$rc $err"; fi
expect_eq "setup ueberschreibt eine vorhandene .env nie" "eigen" "$(cat "$SP/.env")"
cd "$SP/app" || exit 1
dk setup . >/dev/null 2>&1; rc=$?
expect_eq "setup . aus einem Unterordner -> Exit 0" "0" "$rc"
cd "$PX" || exit 1
err=$(dk setup @ 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"Quelle"* ]]; then ok "setup @ -> verweigert (Hauptordner ist die Quelle)"; else fail "setup @ -> verweigert (Hauptordner ist die Quelle)" "rc=$rc $err"; fi

git -C "$PX" worktree add -q -b feat/x "$PXB/abc-feat-x"
: > "$DOCKER_LOG"
err=$(dk setup abc-feat-x --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'createdb -U postgres -T stamm_db review_feat_x' "$DOCKER_LOG" \
   && grep -q "NAME'\] = 'review_feat_x'" "$PXB/abc-feat-x/app/settings_review.py"; then ok "setup <ordner> --db -> Kopie review_feat_x und Shim"
else fail "setup <ordner> --db -> Kopie review_feat_x und Shim" "rc=$rc $(cat "$DOCKER_LOG") $err"; fi
: > "$DOCKER_LOG"
err=$(DB_EXISTING=review_feat_x dk setup abc-feat-x --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && ! grep -q createdb "$DOCKER_LOG" && [[ "$err" == *"schon vorhanden"* ]]; then ok "setup --db zweimal -> DB und Shim schon vorhanden"
else fail "setup --db zweimal -> DB und Shim schon vorhanden" "rc=$rc $(cat "$DOCKER_LOG") $err"; fi
git -C "$PX" worktree add -q -b feat_x "$PXB/abc-feat_x"   # ergibt denselben DB-Namen wie abc-feat-x
: > "$DOCKER_LOG"
err=$(DB_EXISTING=review_feat_x dk setup abc-feat_x --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && ! grep -q createdb "$DOCKER_LOG" && [ ! -e "$PXB/abc-feat_x/app/settings_review.py" ]; then ok "setup --db: fremde DB gleichen Namens -> Abbruch, nie mitbenutzen"
else fail "setup --db: fremde DB gleichen Namens -> Abbruch, nie mitbenutzen" "rc=$rc $(cat "$DOCKER_LOG") $err"; fi
LONG="abc-$(printf 'x%.0s' $(seq 1 60))"
git -C "$PX" worktree add -q -b feat/lang "$PXB/$LONG"
err=$(dk setup "$LONG" --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"63"* ]]; then ok "setup --db: DB-Name ueber 63 Bytes -> Abbruch"; else fail "setup --db: DB-Name ueber 63 Bytes -> Abbruch" "rc=$rc $err"; fi
: > "$DOCKER_LOG"
err=$(DOCKER_FAIL_CREATEDB=1 dk setup abc-feat_x --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"Server auf der Haupt-DB"* ]]; then ok "createdb scheitert -> Hinweis auf Server an der Haupt-DB"
else fail "createdb scheitert -> Hinweis auf Server an der Haupt-DB" "rc=$rc $err"; fi
: > "$DOCKER_LOG"
err=$(dk new --branch feat/c --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'createdb .*review_feat_c' "$DOCKER_LOG"; then ok "new --branch --db -> Kopie review_feat_c"; else fail "new --branch --db -> Kopie review_feat_c" "rc=$rc $(cat "$DOCKER_LOG") $err"; fi
sed_i "s/'review_feat_x'/'review_custom'/" "$PXB/abc-feat-x/app/settings_review.py"
: > "$DOCKER_LOG"
DB_EXISTING="review_custom review_feat_x" dk drop abc-feat-x --db --force >/dev/null 2>&1
if grep -q 'dropdb .*review_custom' "$DOCKER_LOG" && ! grep -q 'dropdb .*review_feat_x' "$DOCKER_LOG"; then ok "drop --db loescht die DB aus dem Shim"
else fail "drop --db loescht die DB aus dem Shim" "$(cat "$DOCKER_LOG")"; fi
: > "$DOCKER_LOG"
err=$(DB_EXISTING=review_feat_x dk drop feat_x --db --force 2>&1 >/dev/null)
if ! grep -q dropdb "$DOCKER_LOG" && [[ "$err" == *"dropdb"* ]]; then ok "drop --db ohne Shim (Branch-Ordner) -> fremde Kopie gleichen Namens bleibt, Befehl nur als Hinweis"
else fail "drop --db ohne Shim (Branch-Ordner) -> fremde Kopie gleichen Namens bleibt, Befehl nur als Hinweis" "$(cat "$DOCKER_LOG") $err"; fi
# Shim zeigt auf die Vorlage (von Hand angepasst oder aus dem Hauptordner kopiert): nie als Kopie behandeln
git -C "$PX" worktree add -q -b feat/tpl "$PXB/abc-feat-tpl"; mkdir -p "$PXB/abc-feat-tpl/app"
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'stamm_db'\n" > "$PXB/abc-feat-tpl/app/settings_review.py"
: > "$DOCKER_LOG"
err=$(DB_EXISTING=stamm_db dk setup abc-feat-tpl --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"stamm_db"*"keine DB-Kopie"* ]]; then ok "setup --db: Shim zeigt auf DB_TEMPLATE -> Abbruch"; else fail "setup --db: Shim zeigt auf DB_TEMPLATE -> Abbruch" "rc=$rc $err"; fi
err=$(DB_EXISTING=stamm_db dk drop abc-feat-tpl --db --force 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && ! grep -q dropdb "$DOCKER_LOG" && [ -d "$PXB/abc-feat-tpl" ]; then ok "drop --db: Shim zeigt auf DB_TEMPLATE -> Abbruch vor allem, Haupt-DB bleibt"
else fail "drop --db: Shim zeigt auf DB_TEMPLATE -> Abbruch vor allem, Haupt-DB bleibt" "rc=$rc $(cat "$DOCKER_LOG") $err"; fi
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'andere_db'\n" > "$PXB/abc-feat-tpl/app/settings_review.py"
: > "$DOCKER_LOG"
err=$(DB_EXISTING=andere_db dk drop abc-feat-tpl --db --force 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && ! grep -q dropdb "$DOCKER_LOG"; then ok "drop --db: Shim-Name ohne DB_COPY_PREFIX -> Abbruch"; else fail "drop --db: Shim-Name ohne DB_COPY_PREFIX -> Abbruch" "rc=$rc $(cat "$DOCKER_LOG") $err"; fi
git -C "$PX" worktree remove --force "$PXB/abc-feat-tpl"
# Container nicht erreichbar: vor dem Entfernen pruefen, sonst geht der DB-Name mit dem Shim verloren
git -C "$PX" worktree add -q -b feat/down "$PXB/abc-feat-down"
dk setup abc-feat-down --db >/dev/null 2>&1
err=$(DOCKER_FAIL_PSQL=1 dk drop abc-feat-down --db --force 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ -d "$PXB/abc-feat-down" ]; then ok "drop --db: Container nicht erreichbar -> Abbruch, Worktree bleibt"; else fail "drop --db: Container nicht erreichbar -> Abbruch, Worktree bleibt" "rc=$rc $err"; fi
git -C "$PX" worktree remove --force "$PXB/abc-feat-down"
# Shim als haengender Symlink: nie hindurchschreiben
git -C "$PX" worktree add -q -b feat/sym "$PXB/abc-feat-sym"; mkdir -p "$PXB/abc-feat-sym/app"
mkdir -p "$TMP/ausserhalb"; ln -s "$TMP/ausserhalb/shim.py" "$PXB/abc-feat-sym/app/settings_review.py"
dk setup abc-feat-sym --db >/dev/null 2>&1
if [ ! -e "$TMP/ausserhalb/shim.py" ]; then ok "setup --db schreibt nicht durch einen haengenden Symlink"; else fail "setup --db schreibt nicht durch einen haengenden Symlink" "Datei ausserhalb angelegt"; fi
git -C "$PX" worktree remove --force "$PXB/abc-feat-sym"
# new --db: DB-Probleme vor dem Anlegen erkennen, nicht danach
: > "$DOCKER_LOG"
err=$(DB_EXISTING=review_feat_b dk new --branch feat/b --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [ ! -e "$PXB/abc-feat-b" ] && ! grep -q createdb "$DOCKER_LOG"; then ok "new --branch --db: DB-Name schon vergeben -> Abbruch vor dem Anlegen"
else fail "new --branch --db: DB-Name schon vergeben -> Abbruch vor dem Anlegen" "rc=$rc $(ls "$PXB") $err"; fi
# Abschlusshinweis von wt new: RUN_HINT nur mit DB-Kopie, sonst wt run (RUN_HINT nennt den Shim)
printf 'RUN_HINT="python manage.py runserver 127.0.0.1:{port} --settings=app.settings_review"\n' >> "$HOME/.config/wt/pxrepo.conf"
err=$(dk new --mr 123 2>&1 >/dev/null)
if [[ "$err" == *"wt run 123"* ]] && [[ "$err" != *"--settings=app.settings_review"* ]]; then ok "new --mr ohne --db -> Hinweis wt run, kein RUN_HINT mit fehlendem Shim"
else fail "new --mr ohne --db -> Hinweis wt run, kein RUN_HINT mit fehlendem Shim" "$err"; fi
dk drop 123 --force >/dev/null 2>&1
err=$(dk new --mr 123 --db 2>&1 >/dev/null)
if [[ "$err" == *"runserver 127.0.0.1:8123 --settings=app.settings_review"* ]]; then ok "new --mr --db -> RUN_HINT mit Port"
else fail "new --mr --db -> RUN_HINT mit Port" "$err"; fi
DB_EXISTING=review_123 dk drop 123 --db --force >/dev/null 2>&1
# ---------- SETTINGS_SHIM_COOKIES: eigenes Session-Cookie je DB-Kopie ----------
# Zwei Server auf 127.0.0.1 mit verschiedenen DBs teilen sonst das Session-Cookie (Browser trennen nach Host, nicht nach Port)
CONF="$HOME/.config/wt/pxrepo.conf"
CK="$PXB/abc-feat-ck/app/settings_review.py"
git -C "$PX" worktree add -q -b feat/ck "$PXB/abc-feat-ck"
dk setup abc-feat-ck --db >/dev/null 2>&1
expect_eq "cookies: ohne SETTINGS_SHIM_COOKIES bleibt der Shim bei zwei Zeilen" \
  "from app.settings_docker import *  # noqa: F401,F403
DATABASES['default']['NAME'] = 'review_feat_ck'" "$(cat "$CK")"
printf 'SETTINGS_SHIM_COOKIES=1\n' >> "$CONF"
err=$(DB_EXISTING=review_feat_ck dk setup abc-feat-ck --db 2>&1 >/dev/null); rc=$?
expect_eq "cookies: setup --db ergaenzt einen vorhandenen Shim, DB-Zeile bleibt" \
  "from app.settings_docker import *  # noqa: F401,F403
DATABASES['default']['NAME'] = 'review_feat_ck'
SESSION_COOKIE_NAME = 'sessionid_review_feat_ck'" "$(cat "$CK")"
if [ "$rc" -eq 0 ] && [[ "$err" == *"cat >> "* ]]; then ok "cookies: das Anhaengen wird gezeigt"; else fail "cookies: das Anhaengen wird gezeigt" "rc=$rc $err"; fi
before=$(cat "$CK")
err=$(DB_EXISTING=review_feat_ck dk setup abc-feat-ck --db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ "$(cat "$CK")" = "$before" ] && [[ "$err" == *"steht schon im Shim"* ]]; then ok "cookies: setup --db zweimal -> nichts doppelt"
else fail "cookies: setup --db zweimal -> nichts doppelt" "rc=$rc $err $(cat "$CK")"; fi
if command -v python3 >/dev/null 2>&1; then
  if python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$CK"; then ok "cookies: Shim ist gueltiges Python"; else fail "cookies: Shim ist gueltiges Python" "$(cat "$CK")"; fi
fi
# wt drop und wt list lesen den DB-Namen weiter aus dem Shim
out=$(DB_EXISTING="stamm_db review_feat_ck" dk list 2>&1)
if ! grep -q "verwaist.*review_feat_ck" <<<"$out"; then ok "cookies: list ordnet die Kopie dem Worktree zu"; else fail "cookies: list ordnet die Kopie dem Worktree zu" "$out"; fi
: > "$DOCKER_LOG"
DB_EXISTING="stamm_db review_feat_ck" dk drop abc-feat-ck --db --force >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'dropdb .*review_feat_ck' "$DOCKER_LOG"; then ok "cookies: drop --db liest den DB-Namen aus dem Shim"
else fail "cookies: drop --db liest den DB-Namen aus dem Shim" "rc=$rc $(cat "$DOCKER_LOG")"; fi
# neuer Shim: Session-Cookie gleich dabei, das CSRF-Cookie bleibt gemeinsam
git -C "$PX" worktree add -q -b feat/ck2 "$PXB/abc-feat-ck2"
dk setup abc-feat-ck2 --db >/dev/null 2>&1
if grep -qxF "SESSION_COOKIE_NAME = 'sessionid_review_feat_ck2'" "$PXB/abc-feat-ck2/app/settings_review.py" \
   && ! grep -q CSRF "$PXB/abc-feat-ck2/app/settings_review.py"; then ok "cookies: neuer Shim bekommt den Session-Cookie-Namen, keine CSRF-Zeile"
else fail "cookies: neuer Shim bekommt den Session-Cookie-Namen, keine CSRF-Zeile" "$(cat "$PXB/abc-feat-ck2/app/settings_review.py")"; fi
# ein eigener Name bleibt
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'review_feat_ck2'\nSESSION_COOKIE_NAME = 'eigen'\n" > "$PXB/abc-feat-ck2/app/settings_review.py"
DB_EXISTING=review_feat_ck2 dk setup abc-feat-ck2 --db >/dev/null 2>&1
expect_eq "cookies: eigener SESSION_COOKIE_NAME bleibt unveraendert" \
  "from app.settings_docker import *
DATABASES['default']['NAME'] = 'review_feat_ck2'
SESSION_COOKIE_NAME = 'eigen'" "$(cat "$PXB/abc-feat-ck2/app/settings_review.py")"
# ohne Zeilenende am Schluss: nicht an die letzte Zeile kleben
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'review_feat_ck2'" > "$PXB/abc-feat-ck2/app/settings_review.py"
DB_EXISTING=review_feat_ck2 dk setup abc-feat-ck2 --db >/dev/null 2>&1
expect_eq "cookies: Shim ohne Zeilenende am Schluss -> eigene Zeile" \
  "from app.settings_docker import *
DATABASES['default']['NAME'] = 'review_feat_ck2'
SESSION_COOKIE_NAME = 'sessionid_review_feat_ck2'" "$(cat "$PXB/abc-feat-ck2/app/settings_review.py")"
# Shim als Symlink auf eine Datei ausserhalb: nie hindurchschreiben
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'review_feat_ck2'\n" > "$TMP/ausserhalb/ck.py"
rm "$PXB/abc-feat-ck2/app/settings_review.py"; ln -s "$TMP/ausserhalb/ck.py" "$PXB/abc-feat-ck2/app/settings_review.py"
DB_EXISTING=review_feat_ck2 dk setup abc-feat-ck2 --db >/dev/null 2>&1
if ! grep -q COOKIE "$TMP/ausserhalb/ck.py"; then ok "cookies: kein Anhaengen durch einen Symlink"; else fail "cookies: kein Anhaengen durch einen Symlink" "$(cat "$TMP/ausserhalb/ck.py")"; fi
git -C "$PX" worktree remove --force "$PXB/abc-feat-ck2"
sed_i '/^SETTINGS_SHIM_COOKIES=/d' "$CONF"
printf 'SETTINGS_SHIM_COOKIES=ja\n' >> "$CONF"
err=$("$WT" path @ 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"0 oder 1"* ]]; then ok "cookies: SETTINGS_SHIM_COOKIES=ja -> Abbruch"; else fail "cookies: SETTINGS_SHIM_COOKIES=ja -> Abbruch" "rc=$rc $err"; fi
sed_i '/^SETTINGS_SHIM_COOKIES=/d' "$CONF"
# ---------- SETTINGS_SHIM_EXTRA: weitere Zeilen nur fuer neue Shims ----------
printf '%s\n' 'SETTINGS_SHIM_EXTRA=("MAIL_PROVIDER = \"testing\"" "EMAIL_BACKEND = \"console\"")' >> "$CONF"
git -C "$PX" worktree add -q -b feat/ex "$PXB/abc-feat-ex"
err=$(dk setup abc-feat-ex --db 2>&1 >/dev/null); rc=$?
expect_eq "extra: neuer Shim bekommt die Zeilen am Ende" \
  "from app.settings_docker import *  # noqa: F401,F403
DATABASES['default']['NAME'] = 'review_feat_ex'
MAIL_PROVIDER = \"testing\"
EMAIL_BACKEND = \"console\"" "$(cat "$PXB/abc-feat-ex/app/settings_review.py")"
if [ "$rc" -eq 0 ] && [[ "$err" == *"SETTINGS_SHIM_EXTRA"* ]]; then ok "extra: die Zeilen werden angekuendigt"; else fail "extra: die Zeilen werden angekuendigt" "rc=$rc $err"; fi
if command -v python3 >/dev/null 2>&1; then
  if python3 -c 'import ast, sys; ast.parse(open(sys.argv[1]).read())' "$PXB/abc-feat-ex/app/settings_review.py"; then ok "extra: Shim ist gueltiges Python"; else fail "extra: Shim ist gueltiges Python" "$(cat "$PXB/abc-feat-ex/app/settings_review.py")"; fi
fi
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'review_feat_ex'\n" > "$PXB/abc-feat-ex/app/settings_review.py"
DB_EXISTING=review_feat_ex dk setup abc-feat-ex --db >/dev/null 2>&1
if ! grep -q EMAIL_BACKEND "$PXB/abc-feat-ex/app/settings_review.py"; then ok "extra: vorhandener Shim bleibt unveraendert"; else fail "extra: vorhandener Shim bleibt unveraendert" "$(cat "$PXB/abc-feat-ex/app/settings_review.py")"; fi
DB_EXISTING=review_feat_ex dk drop abc-feat-ex --db --force >/dev/null 2>&1
sed_i '/^SETTINGS_SHIM_EXTRA=/d' "$CONF"
err=$("$WT" link 42 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 1 ] && [[ "$err" == *"wt setup"* ]]; then ok "link -> Wegweiser auf wt setup"; else fail "link -> Wegweiser auf wt setup" "rc=$rc $err"; fi
for w in "$SP" "$PXB/$LONG" "$PXB/abc-feat-c"; do git -C "$PX" worktree remove --force "$w"; done
printf 'WT_PREFIX="abc"\nDB_CONTAINER="stubdb"\nLINK_DIRS=(media)\n' > "$HOME/.config/wt/pxrepo.conf"

# run: der Port kommt aus dem gefundenen Ordner - 'abc-123' (Branch-Worktree) ist kein MR
mkdir -p "$TMP/python-stub"
cat > "$TMP/python-stub/python" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$*" > "$PY_LOG"
EOF
chmod +x "$TMP/python-stub/python"; export PY_LOG="$TMP/py.log"
printf 'x' > "$PX/manage.py"
git -C "$PX" worktree add -q -b abc-77 "$PXB/abc-abc-77"
git -C "$PX" worktree add -q --detach "$PXB/abc-mr-77"
printf 'x' > "$PXB/abc-abc-77/manage.py"; printf 'x' > "$PXB/abc-mr-77/manage.py"
pyrun() { : > "$PY_LOG"; PATH="$TMP/python-stub:$PATH" "$WT" run "$@"; } # stdout/stderr wie wt run, Argumente von manage.py in $PY_LOG
NAMEPORT=$((9000 + $(printf '%s' abc-abc-77 | cksum | cut -d' ' -f1) % 1000))
err=$(pyrun abc-77 runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -Eq "127\.0\.0\.1:$NAMEPORT( |$)" "$PY_LOG"; then ok "run abc-77 (Branch-Worktree) -> fester Port $NAMEPORT aus dem Ordnernamen"
else fail "run abc-77 (Branch-Worktree) -> fester Port $NAMEPORT aus dem Ordnernamen" "rc=$rc $(cat "$PY_LOG") $err"; fi
if [[ "$err" == *"Port $NAMEPORT"*"abc-abc-77"*"--mr"* ]]; then ok "run nennt die Herkunft des Ports und --mr"; else fail "run nennt die Herkunft des Ports und --mr" "$err"; fi
pyrun abc-77 runserver >/dev/null 2>&1; first=$(cat "$PY_LOG")
pyrun abc-77 runserver >/dev/null 2>&1
expect_eq "run abc-77: Port bei jedem Start gleich" "$first" "$(cat "$PY_LOG")"
pyrun abc-77 --mr 813 runserver >/dev/null 2>&1
if grep -q '127.0.0.1:8813' "$PY_LOG" && ! grep -q -- '--mr' "$PY_LOG"; then ok "run --mr 813 -> Port 8813, --mr geht nicht an manage.py"
else fail "run --mr 813 -> Port 8813, --mr geht nicht an manage.py" "$(cat "$PY_LOG")"; fi
pyrun abc-77 --port 9999 --mr 813 runserver >/dev/null 2>&1
if grep -q '127.0.0.1:9999' "$PY_LOG"; then ok "run: --port geht vor --mr"; else fail "run: --port geht vor --mr" "$(cat "$PY_LOG")"; fi
pyrun @ runserver >/dev/null 2>&1
if grep -q '127.0.0.1:8000' "$PY_LOG"; then ok "run @ -> Port 8000 (Hauptordner)"; else fail "run @ -> Port 8000 (Hauptordner)" "$(cat "$PY_LOG")"; fi
err=$(pyrun abc-77 --mr 0813 runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -q '127.0.0.1:8813' "$PY_LOG"; then ok "run --mr 0813 (fuehrende Null) -> Port 8813"; else fail "run --mr 0813 (fuehrende Null) -> Port 8813" "rc=$rc $(cat "$PY_LOG") $err"; fi
err=$(pyrun 77 --mr 813 runserver 2>&1 >/dev/null)
if grep -q '127.0.0.1:8077' "$PY_LOG" && [[ "$err" == *"--mr"*"ignoriert"* ]]; then ok "run 77 --mr 813 -> Ordner gewinnt (8077), --mr als ignoriert gemeldet"
else fail "run 77 --mr 813 -> Ordner gewinnt (8077), --mr als ignoriert gemeldet" "$(cat "$PY_LOG") $err"; fi
printf '#!/usr/bin/env bash\nprintf "LISTEN 0 4096 127.0.0.1:%s 0.0.0.0:*\\n" "%s"\n' "$NAMEPORT" "$NAMEPORT" > "$TMP/ss-stub/ss"
err=$(PATH="$TMP/ss-stub:$PATH" pyrun abc-77 runserver 8001 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -q 'runserver 8001' "$PY_LOG" && [[ "$err" != *"Port $NAMEPORT"* ]]; then ok "run mit eigener Adresse -> kein berechneter Port, keine Belegt-Pruefung darauf"
else fail "run mit eigener Adresse -> kein berechneter Port, keine Belegt-Pruefung darauf" "rc=$rc $(cat "$PY_LOG") $err"; fi

# ---------- wt run: Speicherschutz fuer runserver (eigene Scope, Grenze, zuerst opfern) ----------
guard_clear() { : > "$GUARD_LOG"; }
guard_clear
err=$(pyrun abc-77 runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -qxF "systemd-run --user --scope --quiet --collect --slice=app.slice --unit=wt-runserver-$NAMEPORT -p MemoryMax=1500M -p MemorySwapMax=0 choom -n 1000 -- python manage.py runserver 127.0.0.1:$NAMEPORT" "$GUARD_LOG"
then ok "guard: runserver laeuft in Scope wt-runserver-<port> mit MemoryMax, ohne Swap, ohne MemoryHigh"
else fail "guard: runserver laeuft in Scope wt-runserver-<port> mit MemoryMax, ohne Swap, ohne MemoryHigh" "rc=$rc $(cat "$GUARD_LOG") $err"; fi
if grep -qxF "choom -n 1000 -- python manage.py runserver 127.0.0.1:$NAMEPORT" "$GUARD_LOG"; then ok "guard: choom -n 1000 vor python"
else fail "guard: choom -n 1000 vor python" "$(cat "$GUARD_LOG")"; fi
expect_eq "guard: manage.py bekommt dieselben Argumente" "manage.py runserver 127.0.0.1:$NAMEPORT" "$(cat "$PY_LOG")"
if [[ "$err" == *"Speicherschutz: eigene Scope wt-runserver-$NAMEPORT"*"1500M"*"RUN_GUARD=0"* ]]; then ok "guard: Hinweis nennt Scope, Grenze und Abschalter"
else fail "guard: Hinweis nennt Scope, Grenze und Abschalter" "$err"; fi
guard_clear; pyrun abc-77 runserver 8001 >/dev/null 2>&1
if grep -q -- "--unit=wt-runserver-8001 " "$GUARD_LOG"; then ok "guard: eigene Adresse 8001 -> Scope wt-runserver-8001"
else fail "guard: eigene Adresse 8001 -> Scope wt-runserver-8001" "$(cat "$GUARD_LOG")"; fi
for sub in shell migrate; do
  guard_clear; pyrun abc-77 "$sub" >/dev/null 2>&1
  if [ ! -s "$GUARD_LOG" ] && [ "$(cat "$PY_LOG")" = "manage.py $sub" ]; then ok "guard: $sub laeuft ohne Scope"
  else fail "guard: $sub laeuft ohne Scope" "$(cat "$GUARD_LOG") | $(cat "$PY_LOG")"; fi
done
guard_clear; err=$(SYSTEMCTL_FAIL=1 pyrun abc-77 runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GUARD_LOG" ] && grep -q runserver "$PY_LOG" && [[ "$err" == *"Speicherschutz aus"*"User-Manager"* ]]
then ok "guard: User-Manager nicht erreichbar -> runserver ohne Scope, mit Hinweis"
else fail "guard: User-Manager nicht erreichbar -> runserver ohne Scope, mit Hinweis" "rc=$rc $(cat "$GUARD_LOG") $err"; fi
NOSD="$TMP/nosd-bin"; mkdir -p "$NOSD"   # wie macOS: kein systemd-run im PATH
IFS=: read -ra pathdirs <<<"$TMP/python-stub:$PATH"
for d in "${pathdirs[@]}"; do for f in "$d"/*; do
  n=${f##*/}; [ "$n" = systemd-run ] && continue
  [ -x "$f" ] && [ ! -e "$NOSD/$n" ] && ln -s "$f" "$NOSD/$n"
done; done
guard_clear; : > "$PY_LOG"; err=$(PATH="$NOSD" "$WT" run abc-77 runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GUARD_LOG" ] && grep -q runserver "$PY_LOG" && [[ "$err" == *"Speicherschutz aus (kein systemd-run)"* ]]
then ok "guard: ohne systemd-run (macOS) -> runserver wie bisher"
else fail "guard: ohne systemd-run (macOS) -> runserver wie bisher" "rc=$rc $(cat "$GUARD_LOG") $err"; fi
cp "$HOME/.config/wt/pxrepo.conf" "$TMP/pxrepo.conf.bak"
printf 'RUN_GUARD=0\n' >> "$HOME/.config/wt/pxrepo.conf"
guard_clear; err=$(pyrun abc-77 runserver 2>&1 >/dev/null)
if [ ! -s "$GUARD_LOG" ] && grep -q runserver "$PY_LOG" && [[ "$err" != *"Speicherschutz"* ]]; then ok "guard: RUN_GUARD=0 -> kein Schutz, kein Hinweis"
else fail "guard: RUN_GUARD=0 -> kein Schutz, kein Hinweis" "$(cat "$GUARD_LOG") $err"; fi
cp "$TMP/pxrepo.conf.bak" "$HOME/.config/wt/pxrepo.conf"   # RUN_GUARD=0 von oben zuruecknehmen
guard_clear; pyrun abc-77 runserver 8001 --verbosity 2 >/dev/null 2>&1
if grep -q -- "--unit=wt-runserver-8001 " "$GUARD_LOG"; then ok "guard: runserver 8001 --verbosity 2 -> Scope nach der Adresse, nicht nach der 2"
else fail "guard: runserver 8001 --verbosity 2 -> Scope nach der Adresse, nicht nach der 2" "$(cat "$GUARD_LOG")"; fi
guard_clear; err=$(STUB_LOADSTATE=loaded pyrun abc-77 runserver 2>&1 >/dev/null)
if grep -Eq -- "--unit=wt-runserver-$NAMEPORT-[0-9]+ " "$GUARD_LOG" && grep -q runserver "$PY_LOG"; then ok "guard: Unit-Name belegt -> eindeutiger Name, Server startet"
else fail "guard: Unit-Name belegt -> eindeutiger Name, Server startet" "$(cat "$GUARD_LOG") $err"; fi
printf 'cpu io pids\n' > "$WT_CGROUP_CONTROLLERS"
guard_clear; err=$(pyrun abc-77 runserver 2>&1 >/dev/null)
if [ ! -s "$GUARD_LOG" ] && grep -q runserver "$PY_LOG" && [[ "$err" == *"Speicherschutz aus (memory-Controller"* ]]; then ok "guard: memory-Controller nicht delegiert -> ohne Scope, mit Hinweis"
else fail "guard: memory-Controller nicht delegiert -> ohne Scope, mit Hinweis" "$(cat "$GUARD_LOG") $err"; fi
printf 'cpu io memory pids\n' > "$WT_CGROUP_CONTROLLERS"
for bad in 'RUN_MEMORY_MAX="1500MB"' 'RUN_MEMORY_MAX=""' 'RUN_MEMORY_SWAP_MAX="viel"' 'RUN_MEMORY_HIGH="1 G"' 'RUN_OOM_SCORE=-5' 'RUN_OOM_SCORE=1001'; do
  cp "$TMP/pxrepo.conf.bak" "$HOME/.config/wt/pxrepo.conf"; printf '%s\n' "$bad" >> "$HOME/.config/wt/pxrepo.conf"
  guard_clear; err=$(pyrun abc-77 runserver 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [ ! -s "$GUARD_LOG" ] && grep -q runserver "$PY_LOG" && [[ "$err" == *"Speicherschutz aus ("*"ungueltig"* ]]; then ok "guard: $bad -> Server startet ohne Schutz, Hinweis ungueltig"
  else fail "guard: $bad -> Server startet ohne Schutz, Hinweis ungueltig" "rc=$rc $(cat "$GUARD_LOG") $err"; fi
done
cp "$TMP/pxrepo.conf.bak" "$HOME/.config/wt/pxrepo.conf"
rm -f "$NOSD/uname"   # Symlink aufs echte uname zuerst entfernen, sonst schriebe '>' durch ihn hindurch
printf '#!/usr/bin/env bash\necho Darwin\n' > "$NOSD/uname"; chmod +x "$NOSD/uname"   # macOS: still, kein Hinweis bei jedem Start
guard_clear; : > "$PY_LOG"; err=$(PATH="$NOSD" "$WT" run abc-77 runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -s "$GUARD_LOG" ] && grep -q runserver "$PY_LOG" && [[ "$err" != *"Speicherschutz"* ]]; then ok "guard: macOS -> runserver wie bisher, ohne Hinweis"
else fail "guard: macOS -> runserver wie bisher, ohne Hinweis" "rc=$rc $(cat "$GUARD_LOG") $err"; fi
rm "$NOSD/uname"; ln -s "$(command -v uname)" "$NOSD/uname"
cp "$TMP/pxrepo.conf.bak" "$HOME/.config/wt/pxrepo.conf"
printf 'RUN_MEMORY_HIGH="1G"\nRUN_MEMORY_MAX="2G"\nRUN_MEMORY_SWAP_MAX="256M"\nRUN_OOM_SCORE=500\n' >> "$HOME/.config/wt/pxrepo.conf"
guard_clear; pyrun abc-77 runserver >/dev/null 2>&1
if grep -q -- "-p MemoryHigh=1G -p MemoryMax=2G -p MemorySwapMax=256M choom -n 500 -- " "$GUARD_LOG"; then ok "guard: Grenzen und oom-Wert aus der Konfig"
else fail "guard: Grenzen und oom-Wert aus der Konfig" "$(cat "$GUARD_LOG")"; fi
cp "$TMP/pxrepo.conf.bak" "$HOME/.config/wt/pxrepo.conf"

# --mr ohne Nummer: MR zum ausgecheckten Branch suchen (glab/gh als Stub)
mkdir -p "$TMP/forge-stub"
cat > "$TMP/forge-stub/glab" <<'EOF'
#!/usr/bin/env bash
printf 'glab %s\n' "$*" >> "$FORGE_LOG"
[ -n "${GLAB_OUT:-}" ] || exit 1
printf '%s\n' "$GLAB_OUT"
EOF
cat > "$TMP/forge-stub/gh" <<'EOF'
#!/usr/bin/env bash
printf 'gh %s\n' "$*" >> "$FORGE_LOG"
printf '%s\n' "${GH_OUT:-}"
EOF
chmod +x "$TMP/forge-stub/glab" "$TMP/forge-stub/gh"; export FORGE_LOG="$TMP/forge.log"
fgrun() { : > "$FORGE_LOG"; PATH="$TMP/forge-stub:$PATH" pyrun "$@"; }
err=$(GLAB_OUT=815 fgrun abc-77 --mr runserver 2>&1 >/dev/null)
if grep -q '127.0.0.1:8815' "$PY_LOG" && grep -q -- "mr list --source-branch abc-77 -F json --jq .\[0\].iid" "$FORGE_LOG"; then ok "run --mr (gitlab) findet MR 815 zum Branch -> Port 8815"
else fail "run --mr (gitlab) findet MR 815 zum Branch -> Port 8815" "$(cat "$PY_LOG") | $(cat "$FORGE_LOG") | $err"; fi
err=$(GLAB_OUT="" fgrun abc-77 --mr runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && grep -Eq "127\.0\.0\.1:$NAMEPORT( |$)" "$PY_LOG" && [[ "$err" == *"kein offener MR"* ]]; then ok "run --mr: glab scheitert -> Hinweis, fester Port"
else fail "run --mr: glab scheitert -> Hinweis, fester Port" "rc=$rc $(cat "$PY_LOG") $err"; fi
err=$(GLAB_OUT=null fgrun abc-77 --mr runserver 2>&1 >/dev/null)
if grep -Eq "127\.0\.0\.1:$NAMEPORT( |$)" "$PY_LOG" && [[ "$err" == *"kein offener MR"* ]]; then ok "run --mr: kein MR (null) -> fester Port"
else fail "run --mr: kein MR (null) -> fester Port" "$(cat "$PY_LOG") $err"; fi
NOFORGE="$TMP/noforge-bin"; mkdir -p "$NOFORGE"   # PATH ohne glab und gh - das echte glab darf hier nie laufen
IFS=: read -ra pathdirs <<<"$PATH"
for d in "${pathdirs[@]}"; do for f in "$d"/*; do
  n=${f##*/}; case "$n" in glab|gh) continue ;; esac
  [ -x "$f" ] && [ ! -e "$NOFORGE/$n" ] && ln -s "$f" "$NOFORGE/$n"
done; done
err=$(PATH="$TMP/python-stub:$NOFORGE" "$WT" run abc-77 --mr runserver 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [[ "$err" == *"glab"*"nicht gefunden"* ]] && grep -Eq "127\.0\.0\.1:$NAMEPORT( |$)" "$PY_LOG"; then ok "run --mr ohne glab -> Hinweis, laeuft weiter"
else fail "run --mr ohne glab -> Hinweis, laeuft weiter" "rc=$rc $err"; fi
git -C "$PX" worktree add -q --detach "$TMP/px/irgendwo-detached"; printf 'x' > "$TMP/px/irgendwo-detached/manage.py"
DETPORT=$((9000 + $(printf '%s' irgendwo-detached | cksum | cut -d' ' -f1) % 1000))
err=$(GLAB_OUT=815 fgrun "$TMP/px/irgendwo-detached" --mr runserver 2>&1 >/dev/null)
if grep -Eq "127\.0\.0\.1:$DETPORT( |$)" "$PY_LOG" && [[ "$err" == *"kein Branch"* ]] && [ ! -s "$FORGE_LOG" ]; then ok "run --mr im detached Worktree -> kein Branch, fester Port, keine Abfrage"
else fail "run --mr im detached Worktree -> kein Branch, fester Port, keine Abfrage" "$(cat "$PY_LOG") | $(cat "$FORGE_LOG") | $err"; fi
git -C "$PX" worktree remove "$TMP/px/irgendwo-detached" --force
printf 'WT_PREFIX="abc"\nDB_CONTAINER="stubdb"\nLINK_DIRS=(media)\nFORGE="github"\n' > "$HOME/.config/wt/pxrepo.conf"
GH_OUT=816 fgrun abc-77 --mr runserver >/dev/null 2>&1
if grep -q '127.0.0.1:8816' "$PY_LOG" && grep -q -- "pr list --head abc-77 --json number --jq .\[0\].number" "$FORGE_LOG"; then ok "run --mr (github) findet PR 816 -> Port 8816"
else fail "run --mr (github) findet PR 816 -> Port 8816" "$(cat "$PY_LOG") | $(cat "$FORGE_LOG")"; fi
GH_OUT=816 fgrun abc-77 migrate --mr >/dev/null 2>&1
if [ ! -s "$FORGE_LOG" ]; then ok "run migrate --mr -> keine MR-Abfrage (nur runserver braucht einen Port)"; else fail "run migrate --mr -> keine MR-Abfrage (nur runserver braucht einen Port)" "$(cat "$FORGE_LOG")"; fi

# Settings: mit SETTINGS_SHIM_PATH entscheidet der Shim im Worktree, sonst gilt RUN_SETTINGS wie immer
printf 'WT_PREFIX="abc"\nRUN_SETTINGS="app.settings_review"\n' > "$HOME/.config/wt/pxrepo.conf"
pyrun abc-77 shell >/dev/null 2>&1
if grep -q -- '--settings=app.settings_review' "$PY_LOG"; then ok "run ohne SETTINGS_SHIM_PATH haengt RUN_SETTINGS an (unveraendert)"
else fail "run ohne SETTINGS_SHIM_PATH haengt RUN_SETTINGS an (unveraendert)" "$(cat "$PY_LOG")"; fi
printf 'WT_PREFIX="abc"\nRUN_SETTINGS="app.settings_review"\nSETTINGS_SHIM_PATH="app/settings_review.py"\nSETTINGS_SHIM_IMPORT="app.settings_docker"\nDB_TEMPLATE="stamm_db"\n' > "$HOME/.config/wt/pxrepo.conf"
err=$(pyrun abc-77 shell 2>&1 >/dev/null)
if grep -q -- '--settings=app.settings_docker' "$PY_LOG" && [[ "$err" == *"Haupt-DB"*"stamm_db"* ]]; then ok "run ohne Shim -> SETTINGS_SHIM_IMPORT (Haupt-DB) mit Hinweis"
else fail "run ohne Shim -> SETTINGS_SHIM_IMPORT (Haupt-DB) mit Hinweis" "$(cat "$PY_LOG") $err"; fi
mkdir -p "$PXB/abc-abc-77/app"; printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'review_abc_77'\n" > "$PXB/abc-abc-77/app/settings_review.py"
err=$(pyrun abc-77 shell 2>&1 >/dev/null)
if grep -q -- '--settings=app.settings_review' "$PY_LOG" && [[ "$err" == *"review_abc_77"* ]]; then ok "run mit Shim -> RUN_SETTINGS, nennt die DB-Kopie"
else fail "run mit Shim -> RUN_SETTINGS, nennt die DB-Kopie" "$(cat "$PY_LOG") $err"; fi
rm -r "$PXB/abc-abc-77/app"
err=$(pyrun @ migrate 2>&1 >/dev/null)
if [[ "$err" == *"migrate"*"Haupt-DB"*"stamm_db"* ]] && [[ "$err" != *"wt setup"* ]] && grep -q '^manage.py migrate' "$PY_LOG"; then ok "run @ migrate ohne Shim -> deutlicher Haupt-DB-Hinweis, laeuft"
else fail "run @ migrate ohne Shim -> deutlicher Haupt-DB-Hinweis, laeuft" "$(cat "$PY_LOG") $err"; fi
pyrun abc-77 shell --settings=eigene >/dev/null 2>&1
if grep -q -- '--settings=eigene' "$PY_LOG" && ! grep -q 'settings_docker' "$PY_LOG"; then ok "run: eigenes --settings bleibt unangetastet"
else fail "run: eigenes --settings bleibt unangetastet" "$(cat "$PY_LOG")"; fi
mkdir -p "$PXB/abc-abc-77/tief/innen" && cd "$PXB/abc-abc-77/tief/innen" || exit 1
pyrun . shell >/dev/null 2>&1
if grep -q '^manage.py shell' "$PY_LOG"; then ok "run . aus einem Unterordner laeuft im Worktree"; else fail "run . aus einem Unterordner laeuft im Worktree" "$(cat "$PY_LOG")"; fi
cd "$PX" || exit 1
printf 'WT_PREFIX="abc"\nDB_CONTAINER="stubdb"\nLINK_DIRS=(media)\n' > "$HOME/.config/wt/pxrepo.conf"
: > "$PY_LOG"
PATH="$TMP/python-stub:$PATH" "$WT" run 77 runserver >/dev/null 2>&1
if grep -q '127.0.0.1:8077' "$PY_LOG"; then ok "run 77 nimmt Port 8077 aus dem Ordner abc-mr-77"
else fail "run 77 nimmt Port 8077 aus dem Ordner abc-mr-77" "$(cat "$PY_LOG")"; fi

# ---------- drop ohne --db: eine vorhandene DB-Kopie haelt an, --keep-db behaelt sie; list zeigt verwaiste ----------
cd "$PX" || exit 1
cat > "$HOME/.config/wt/pxrepo.conf" <<'EOF'
WT_PREFIX="abc"
DB_CONTAINER="stubdb"
DB_TEMPLATE="stamm_db"
DB_COPY_PREFIX="review_"
SETTINGS_SHIM_PATH="app/settings_review.py"
SETTINGS_SHIM_IMPORT="app.settings_docker"
EOF
for n in 301 302 303 304; do git -C "$PX" worktree add -q --detach "$PXB/abc-mr-$n"; done
git -C "$PX" worktree add -q -b feat/y "$PXB/abc-feat-y"
mkdir -p "$PXB/abc-feat-y/app"
printf "from app.settings_docker import *\nDATABASES['default']['NAME'] = 'review_feat_y'\n" > "$PXB/abc-feat-y/app/settings_review.py"
printf '%s\n' 'app/settings_review.py' >> "$PX/.git/info/exclude"
: > "$DOCKER_LOG"
err=$(DB_EXISTING="stamm_db review_301" dk drop 301 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$PXB/abc-mr-301" ] && ! grep -q dropdb "$DOCKER_LOG" \
   && [[ "$err" == *"review_301"* ]] && [[ "$err" == *"'wt drop abc-mr-301 --db'"* ]] && [[ "$err" == *"'wt drop abc-mr-301 --keep-db'"* ]]; then
  ok "drop ohne --db: vorhandene Kopie -> Abbruch, nichts entfernt, beide Befehle genannt"
else fail "drop ohne --db: vorhandene Kopie -> Abbruch, nichts entfernt, beide Befehle genannt" "rc=$rc $err"; fi
err=$(DB_EXISTING="stamm_db review_301" dk drop 301 --force 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$PXB/abc-mr-301" ] && [[ "$err" == *"'wt drop abc-mr-301 --db --force'"* ]]; then ok "drop --force ohne --db: Kopie haelt an, --force bleibt im Befehl"
else fail "drop --force ohne --db: Kopie haelt an, --force bleibt im Befehl" "rc=$rc $err"; fi
: > "$DOCKER_LOG"
err=$(DB_EXISTING="stamm_db review_301" dk drop 301 --keep-db 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$PXB/abc-mr-301" ] && ! grep -q dropdb "$DOCKER_LOG" && [[ "$err" == *"review_301"* ]]; then ok "drop --keep-db: Worktree weg, Kopie bleibt, Hinweis nennt sie"
else fail "drop --keep-db: Worktree weg, Kopie bleibt, Hinweis nennt sie" "rc=$rc $err"; fi
err=$(DB_EXISTING="stamm_db review_feat_y" dk drop feat-y 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$PXB/abc-feat-y" ] && [[ "$err" == *"review_feat_y"* ]]; then ok "drop ohne --db: Kopie aus dem Shim (kein MR-Ordner) -> Abbruch"
else fail "drop ohne --db: Kopie aus dem Shim (kein MR-Ordner) -> Abbruch" "rc=$rc $err"; fi
: > "$DOCKER_LOG"
DB_EXISTING="stamm_db review_feat_y" dk drop feat-y --db >/dev/null 2>&1; rc=$?
if [ "$rc" -eq 0 ] && grep -q 'dropdb.*review_feat_y' "$DOCKER_LOG"; then ok "drop --db nach dem Hinweis: Kopie aus dem Shim geloescht (Positivkontrolle)"
else fail "drop --db nach dem Hinweis: Kopie aus dem Shim geloescht (Positivkontrolle)" "rc=$rc $(cat "$DOCKER_LOG")"; fi
err=$(DB_EXISTING="stamm_db" dk drop 302 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$PXB/abc-mr-302" ]; then ok "drop ohne --db, keine Kopie vorhanden -> laeuft durch"
else fail "drop ohne --db, keine Kopie vorhanden -> laeuft durch" "rc=$rc $err"; fi
err=$(DOCKER_FAIL_PSQL=1 dk drop 303 2>&1 >/dev/null); rc=$?
if [ "$rc" -eq 0 ] && [ ! -e "$PXB/abc-mr-303" ] && [[ "$err" == *"nicht pruefbar"* ]]; then ok "drop ohne --db, Container nicht erreichbar -> Hinweis, laeuft durch"
else fail "drop ohne --db, Container nicht erreichbar -> Hinweis, laeuft durch" "rc=$rc $err"; fi
err=$(DB_EXISTING="stamm_db review_304" dk drop 304 --db --keep-db 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ -d "$PXB/abc-mr-304" ] && [[ "$err" == *"entweder"* ]]; then ok "drop --db --keep-db -> verweigert"
else fail "drop --db --keep-db -> verweigert" "rc=$rc $err"; fi
out=$(DB_EXISTING="stamm_db review_304 review_401 review_feat_y" dk list 2>&1)
if [[ "$out" == *"verwaist"*"review_401"* ]] && [[ "$out" == *"review_feat_y"* ]] && ! grep -q "verwaist.*review_304" <<<"$out"; then ok "list: verwaiste Kopien (review_401, review_feat_y) genannt, review_304 (Worktree da) nicht"
else fail "list: verwaiste Kopien (review_401, review_feat_y) genannt, review_304 (Worktree da) nicht" "$out"; fi
: > "$DOCKER_LOG"
DB_EXISTING="stamm_db review_401" dk list >/dev/null 2>&1
if ! grep -q dropdb "$DOCKER_LOG"; then ok "list loescht nie eine Kopie"; else fail "list loescht nie eine Kopie" "$(cat "$DOCKER_LOG")"; fi
dk drop 304 --keep-db >/dev/null 2>&1
printf 'WT_PREFIX="abc"\nDB_CONTAINER="stubdb"\nLINK_DIRS=(media)\n' > "$HOME/.config/wt/pxrepo.conf"

# Kuerzel 'mr' und Ordner ohne Repo-Kuerzel (mr-5): die Nummer geht nicht verloren
MRR="$TMP/px/mrrepo"; MRB="$TMP/px/mrrepo-worktrees"
git clone -q "$REMOTE_BARE" "$MRR"
git -C "$MRR" worktree add -q --detach "$MRB/mr-5"
printf 'WT_PREFIX="mr"\n' > "$HOME/.config/wt/mrrepo.conf"
cd "$MRR" || exit 1
if [ -d /proc/self ] || command -v lsof >/dev/null 2>&1; then
  srv=$(start_fake "$MRB/mr-5" "python manage.py runserver")
  err=$("$WT" drop 5 2>&1 >/dev/null); rc=$?
  expect_eq "prefix mr: drop 5 (Ordner mr-5) -> Exit 1 bei laufendem Server" "1" "$rc"
  if [[ "$err" == *"in mr-5 laeuft noch manage.py"* ]]; then ok "prefix mr: drop 5 findet MR 5 im Ordner mr-5"; else fail "prefix mr: drop 5 findet MR 5 im Ordner mr-5" "$err"; fi
  kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null
fi

# ---------- Zeichenregeln ----------
cd "$PX" || exit 1
err=$("$WT" setup "a'b" 2>&1 >/dev/null); rc=$?
expect_eq "setup mit ungueltigem Namen -> Exit 1" "1" "$rc"
if [ ! -e "$PXB/a'b" ] && [ ! -e "$PXB/media" ]; then ok "setup mit ungueltigem Namen legt nichts im Sammelordner an"
else fail "setup mit ungueltigem Namen legt nichts im Sammelordner an" "$(ls -A "$PXB")"; fi
cd "$REPO" || exit 1
err=$("$WT" path .. 2>&1 >/dev/null); rc=$?
expect_eq "path .. -> Exit 1" "1" "$rc"
if locale -a 2>/dev/null | grep -qi '^de_DE\.utf-\?8$'; then
  cd "$RM" || exit 1
  err=$(LC_ALL=de_DE.UTF-8 "$WT" new --branch "größe" 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 1 ] && [[ "$err" == *"ungewoehnlichen Zeichen"* ]]; then ok "Umlaut im Branchnamen wird unter de_DE.UTF-8 abgelehnt"
  else fail "Umlaut im Branchnamen wird unter de_DE.UTF-8 abgelehnt" "rc=$rc $err"; fi
  err=$(LC_ALL=de_DE.UTF-8 "$WT" new --mr "٣" 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 1 ] && [[ "$err" == *"erwartet eine Nummer"* ]]; then ok "fremdes Ziffernzeichen bei --mr wird unter de_DE.UTF-8 abgelehnt"
  else fail "fremdes Ziffernzeichen bei --mr wird unter de_DE.UTF-8 abgelehnt" "rc=$rc $err"; fi
else
  printf 'skip  Locale-Tests: de_DE.UTF-8 ist nicht installiert\n'
fi

# Angriff mit Repo-Kuerzel vorne: nichts wird ausgefuehrt
cd "$PX" || exit 1
"$WT" new --branch "abc-fix;touch $TMP/PWNED3" >/dev/null 2>&1; rc=$?
expect_eq "prefix: Branch mit ; und Repo-Kuerzel -> Exit 1" "1" "$rc"
if [ ! -e "$TMP/PWNED3" ]; then ok "prefix: Branch mit ; und Repo-Kuerzel wird nicht ausgefuehrt"; else fail "prefix: Branch mit ; und Repo-Kuerzel wird nicht ausgefuehrt" "Datei entstanden"; fi

# Abbruch in verschachtelter Subshell: ungueltiger Name darf nicht den Sammelordner liefern
cd "$REPO" || exit 1
rm -f "$IDE_LOG"
"$WT" ide "a'b" >/dev/null 2>&1; rc=$?
expect_eq "ide mit ungueltigem Namen -> Exit 1" "1" "$rc"
sleep 0.5   # open_ide startet per setsid -f, also asynchron
if [ ! -e "$IDE_LOG" ]; then ok "ide mit ungueltigem Namen startet die IDE nicht"; else fail "ide mit ungueltigem Namen startet die IDE nicht" "$(cat "$IDE_LOG")"; fi

# ---------- macOS-Ersatzwege: realpath ohne -e, kein setsid, kein ss, kein /proc ----------
# PATH wie auf einem Mac: alle Befehle als Links, aber ohne setsid und ss, dazu ein realpath, das -e
# ablehnt wie das BSD-realpath. WT_NO_PROC=1 laesst wt so tun, als gaebe es kein /proc (dann lsof).
# Laeuft unter Linux; auf einem Mac prueft derselbe Block die echten Werkzeuge.
MACBIN="$TMP/mac-bin"
mkdir -p "$MACBIN"
IFS=: read -r -a path_dirs <<<"$PATH"
for d in "${path_dirs[@]}"; do
  [ -d "$d" ] || continue
  for c in "$d"/*; do
    n=${c##*/}
    case "$n" in setsid|ss|realpath) continue ;; esac
    [ -x "$c" ] && [ ! -e "$MACBIN/$n" ] && ln -s "$c" "$MACBIN/$n"
  done
done
REAL_REALPATH=$(command -v realpath || true)
cat > "$MACBIN/realpath" <<STUB
#!/usr/bin/env bash
# wie BSD-realpath: kennt -e nicht
case "\$1" in -e) echo "realpath: illegal option -- e" >&2; exit 64 ;; esac
[ -n "$REAL_REALPATH" ] && exec "$REAL_REALPATH" "\$@"
exit 1
STUB
chmod +x "$MACBIN/realpath"
REAL_LSOF=$(command -v lsof || true)
if [ -n "$REAL_LSOF" ]; then   # lsof-Spion: Port-Abfragen beantwortet \$LSOF_BUSY_PORT, alles andere das echte lsof
  rm -f "$MACBIN/lsof"
  cat > "$MACBIN/lsof" <<STUB
#!/usr/bin/env bash
printf 'lsof %s\n' "\$*" >> "$TMP/lsof-spy.log"
case " \$* " in *" -iTCP:"*) [ "\$*" = "-nP -iTCP:\${LSOF_BUSY_PORT:-0} -sTCP:LISTEN" ]; exit ;; esac
exec "$REAL_LSOF" "\$@"
STUB
  chmod +x "$MACBIN/lsof"
fi
mac() { PATH="$MACBIN" WT_NO_PROC=1 "$WT" "$@"; }
if PATH="$MACBIN" command -v setsid >/dev/null || PATH="$MACBIN" command -v ss >/dev/null; then
  fail "mac: Test-PATH ohne setsid/ss" "setsid oder ss noch erreichbar"
fi

cd "$REPO" || exit 1
printf 'IDE_CMD="fake-ide"\n' > "$HOME/.config/wt/demo.conf"
expect_eq "mac: path @ (realpath ohne -e)"           "$REPO"           "$(mac path @ 2>/dev/null)"
expect_eq "mac: path <nr>"                           "$BASE/mr-42"     "$(mac path 42 2>/dev/null)"
expect_eq "mac: path <Symlink auf Hauptordner> -> echter Pfad" "$REPO" "$(mac path "$TMP/link-auf-demo" 2>/dev/null)"
mkdir -p "$BASE/mr-42/sub2" && cd "$BASE/mr-42/sub2" || exit 1
expect_eq "mac: path . aus Worktree-Unterordner"     "$BASE/mr-42"     "$(mac path . 2>/dev/null)"
cd "$REPO" || exit 1; rmdir "$BASE/mr-42/sub2"
if mac path "$TMP/gibtsnicht" >/dev/null 2>&1; then fail "mac: path <fehlender Pfad>" "Exit 0"; else ok "mac: path <fehlender Pfad> -> Fehler"; fi
mkdir -p "$TMP/kein-worktree"
if mac path "$TMP/kein-worktree" >/dev/null 2>&1; then fail "mac: path <Ordner, kein Worktree>" "Exit 0"; else ok "mac: path <Ordner, kein Worktree> -> Fehler"; fi
rmdir "$TMP/kein-worktree"

rm -f "$IDE_LOG"
err=$(mac ide 42 2>&1 >/dev/null); rc=$?
wait_for_ide
expect_eq "mac: ide <nr> ohne setsid oeffnet Worktree" "$BASE/mr-42" "$(cat "$IDE_LOG" 2>/dev/null)"
if [ "$rc" -eq 0 ] && [[ "$err" == *"> nohup fake-ide"* ]]; then ok "mac: ide zeigt nohup statt setsid"
else fail "mac: ide zeigt nohup statt setsid" "rc=$rc $err"; fi

if [ -n "$REAL_LSOF" ]; then
  cd "$BASE/mr-42" || exit 1
  : > "$TMP/lsof-spy.log"
  err=$(LSOF_BUSY_PORT=8042 mac run 42 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 1 ] && [[ "$err" == *"auf Port 8042 lauscht schon"* ]]; then ok "mac: run ohne ss -> lsof meldet belegten Port"
  else fail "mac: run ohne ss -> lsof meldet belegten Port" "rc=$rc $err"; fi
  out=$(LSOF_BUSY_PORT=9 mac run 42 2>/dev/null)
  expect_eq "mac: run ohne ss, Port frei -> startet" "PATH-PYTHON manage.py runserver 127.0.0.1:8042" "$out"
  if grep -qF -- '-iTCP:8042 -sTCP:LISTEN' "$TMP/lsof-spy.log"; then ok "mac: Port-Pruefung fragt lsof"
  else fail "mac: Port-Pruefung fragt lsof" "$(cat "$TMP/lsof-spy.log")"; fi

  cd "$REPO" || exit 1
  git -C "$REPO" worktree add -q --detach "$BASE/mr-63"
  srv=$(start_fake "$BASE/mr-63" "python manage.py runserver 127.0.0.1:8999")
  err=$(mac drop 63 --force 2>&1 >/dev/null); rc=$?
  if [ "$rc" -ne 0 ] && [ -d "$BASE/mr-63" ] && [[ "$err" == *"$srv"* ]]; then ok "mac: drop ohne /proc findet laufenden manage.py (lsof)"
  else fail "mac: drop ohne /proc findet laufenden manage.py (lsof)" "rc=$rc $err"; fi
  kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null
  other=$(start_fake "$BASE/mr-63" "sleep 300")
  err=$(mac drop 63 2>&1 >/dev/null); rc=$?
  if [ "$rc" -eq 0 ] && [ ! -e "$BASE/mr-63" ] && [[ "$err" == *"arbeiten noch Prozesse (PID $other (sleep))"* ]]; then ok "mac: drop ohne /proc nennt anderen Prozess (lsof)"
  else fail "mac: drop ohne /proc nennt anderen Prozess (lsof)" "rc=$rc $err"; fi
  kill "$other" 2>/dev/null; wait "$other" 2>/dev/null
else
  printf 'skip  mac: lsof nicht installiert - Port- und Prozess-Ersatzweg ungeprueft\n'
fi

# ---------- wt sync: lokale Hauptbranches vorspulen ----------
# Eigenes Wegwerf-Repo: Remote mit dev und main, Klon mit dev im Hauptordner und lokalem main
# (nirgends ausgecheckt). Ein zweiter Klon schiebt neue Commits auf den Remote.
SREM="$TMP/repos/sync.git"; SREPO="$TMP/repos/sync"; SPUSH="$TMP/repos/sync-pusher"
git init -q --bare -b dev "$SREM"
git clone -q "$SREM" "$SPUSH" 2>/dev/null
gc() { git -C "$1" -c user.name=t -c user.email=t@t commit -q --allow-empty -m "$2"; }
gc "$SPUSH" init; git -C "$SPUSH" push -q origin HEAD:dev HEAD:main
git clone -q -b dev "$SREM" "$SREPO"
git -C "$SREPO" branch -q main origin/main
push_new() { # $1 = branch, $2 = datei -> neuer Commit mit dieser Datei auf dem Remote
  git -C "$SPUSH" fetch -q origin; git -C "$SPUSH" checkout -q -B "$1" "origin/$1"
  mkdir -p "$(dirname "$SPUSH/$2")"; echo "$RANDOM" > "$SPUSH/$2"; git -C "$SPUSH" add "$2"
  gc "$SPUSH" "neu $2"; git -C "$SPUSH" push -q origin "$1"
}
behind() { git -C "$SREPO" rev-list --count "$1..origin/$1"; }   # $1 = branch -> Commits hinter origin
cd "$SREPO" || exit 1

push_new dev a.txt; push_new main b.txt
out=$("$WT" sync 2>/dev/null)
if [ "$(behind dev)" = 0 ] && [ -f "$SREPO/a.txt" ] && [[ "$out" == *"dev: vorgespult"* ]]; then ok "sync: ausgechecktes dev, sauber -> vorgespult, Datei da"
else fail "sync: ausgechecktes dev, sauber -> vorgespult, Datei da" "behind=$(behind dev) $out"; fi
if [ "$(behind main)" = 0 ] && [[ "$out" == *"main: vorgespult"* ]] && [ "$(git -C "$SREPO" branch --show-current)" = dev ]; then ok "sync: main nirgends ausgecheckt -> Zeiger vorgespult, dev bleibt ausgecheckt"
else fail "sync: main nirgends ausgecheckt -> Zeiger vorgespult" "behind=$(behind main) $out"; fi
out=$("$WT" sync 2>/dev/null)
expect_eq "sync: zweiter Lauf -> beide aktuell" $'dev: aktuell\nmain: aktuell' "$out"

echo "lokal" > "$SREPO/untracked-only.txt"   # ungetrackte Datei stoert nicht
push_new dev c.txt
out=$("$WT" sync 2>/dev/null)
if [ "$(behind dev)" = 0 ]; then ok "sync: ungetrackte Datei stoert nicht"; else fail "sync: ungetrackte Datei stoert nicht" "$out"; fi

echo "geaendert" > "$SREPO/a.txt"; push_new dev d.txt
out=$("$WT" sync 2>/dev/null)
if [ "$(behind dev)" = 1 ] && [[ "$out" == *"dev: uebersprungen - getrackte Aenderungen"* ]] && [ "$(cat "$SREPO/a.txt")" = geaendert ]; then ok "sync: getrackte Aenderung -> uebersprungen, Aenderung bleibt"
else fail "sync: getrackte Aenderung -> uebersprungen" "behind=$(behind dev) $out"; fi
git -C "$SREPO" checkout -q -- a.txt

echo "im Weg" > "$SREPO/d.txt"   # ungetrackt, aber der Remote bringt dieselbe Datei
out=$("$WT" sync 2>/dev/null)
if [ "$(behind dev)" = 1 ] && [[ "$out" == *"merge --ff-only"*"abgebrochen"* ]] && [ "$(cat "$SREPO/d.txt")" = "im Weg" ]; then ok "sync: ungetrackte Datei im Weg -> abgebrochen, nichts ueberschrieben"
else fail "sync: ungetrackte Datei im Weg -> abgebrochen" "behind=$(behind dev) $out"; fi
rm "$SREPO/d.txt"

if [ -d /proc/self ] || command -v lsof >/dev/null 2>&1; then
  srv=$(start_fake "$SREPO" "python manage.py runserver 127.0.0.1:8123")
  out=$("$WT" sync 2>/dev/null)
  if [ "$(behind dev)" = 1 ] && [[ "$out" == *"laeuft manage.py (PID $srv)"* ]]; then ok "sync: laufender manage.py im Hauptordner -> uebersprungen"
  else fail "sync: laufender manage.py im Hauptordner -> uebersprungen" "$out"; fi
  kill "$srv" 2>/dev/null; wait "$srv" 2>/dev/null
  shell=$(start_fake "$SREPO" "zsh")   # eine Shell im Ordner (Terminal) blockiert nicht
  out=$("$WT" sync 2>/dev/null)
  if [ "$(behind dev)" = 0 ]; then ok "sync: Shell im Hauptordner blockiert nicht"; else fail "sync: Shell im Hauptordner blockiert nicht" "$out"; fi
  kill "$shell" 2>/dev/null; wait "$shell" 2>/dev/null
else
  git -C "$SREPO" merge -q --ff-only origin/dev
  printf 'skip  sync: weder /proc noch lsof - Server-Pruefung ungeprueft\n'
fi

gc "$SREPO" "lokal, nicht gepusht"
out=$("$WT" sync 2>/dev/null)
if [[ "$out" == *"dev: uebersprungen - lokale Commits"* ]]; then ok "sync: lokaler Commit -> uebersprungen"; else fail "sync: lokaler Commit -> uebersprungen" "$out"; fi
push_new dev e.txt
out=$("$WT" sync 2>/dev/null)
if [[ "$out" == *"dev: uebersprungen - lokal und origin/dev haben je eigene Commits"* ]]; then ok "sync: auseinandergelaufen -> uebersprungen"; else fail "sync: auseinandergelaufen -> uebersprungen" "$out"; fi
git -C "$SREPO" reset -q --hard origin/dev

cat > "$SPUSH/.worktree.conf" <<'EOF'
touch "$HOME/sourced-marker"
EOF
git -C "$SPUSH" add .worktree.conf   # getrackte Repo-Konfig, die beim Laden einen Marker anlegt
gc "$SPUSH" "repo conf"; git -C "$SPUSH" push -q origin dev
"$WT" sync >/dev/null 2>&1; rm -f "$HOME/sourced-marker"
"$WT" sync >/dev/null 2>&1
if [ ! -e "$HOME/sourced-marker" ] && [ -f "$SREPO/.worktree.conf" ]; then ok "sync: getrackte .worktree.conf wird nicht geladen"
else fail "sync: getrackte .worktree.conf wird nicht geladen" "Marker da oder Datei fehlt"; fi
# Getrackte Repo-Konfig: ohne Freigabe laeuft kein Befehl, der sie laden wuerde.
TRUSTED="$HOME/.config/wt/trusted"
out=$("$WT" path @ 2>&1 </dev/null); rc=$?
if [ "$rc" != 0 ] && [ ! -e "$HOME/sourced-marker" ] && [[ "$out" == *"nicht freigegeben"* ]]; then ok "trust: getrackte Konfig ohne Freigabe -> Abbruch, nicht geladen"
else fail "trust: getrackte Konfig ohne Freigabe -> Abbruch, nicht geladen" "rc=$rc $out"; fi
out=$(printf 'j\n' | "$WT" path @ 2>&1); rc=$?
if [ "$rc" != 0 ] && [ ! -e "$HOME/sourced-marker" ] && [ ! -s "$TRUSTED" ]; then ok "trust: ein 'j' ueber eine Pipe gibt nichts frei"
else fail "trust: ein 'j' ueber eine Pipe gibt nichts frei" "rc=$rc $out"; fi
if "$WT" help >/dev/null 2>&1 && [ ! -e "$HOME/sourced-marker" ]; then ok "trust: help laeuft ohne Freigabe und laedt nichts"
else fail "trust: help laeuft ohne Freigabe und laedt nichts" "Abbruch oder Marker"; fi
# Die Rueckfrage braucht ein echtes Terminal: ein kleines Python-Skript stellt eines (pty) und
# tippt die Antwort, sobald die Frage da ist.
cat > "$TMP/pty-answer.py" <<'EOF'
import os, pty, select, sys, time
answer, cmd = sys.argv[1].encode(), sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out, sent, start = b"", False, time.time()
while time.time() - start < 30:
    if not select.select([fd], [], [], 0.3)[0]:
        continue
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    if b"Freigeben?" in out and not sent:
        os.write(fd, answer + b"\n")
        sent = True
os.waitpid(pid, 0)
sys.stdout.write(out.decode(errors="replace"))
EOF
if command -v python3 >/dev/null 2>&1 && python3 -c 'import pty' 2>/dev/null; then
  out=$(python3 "$TMP/pty-answer.py" n "$WT" path @ 2>&1) || true
  if [ ! -e "$HOME/sourced-marker" ] && [ ! -s "$TRUSTED" ] && [[ "$out" == *"sourced-marker"* ]]; then ok "trust: im Terminal wird die Datei gezeigt, 'n' laedt nicht"
  else fail "trust: im Terminal wird die Datei gezeigt, 'n' laedt nicht" "$out"; fi
  out=$(python3 "$TMP/pty-answer.py" j "$WT" path @ 2>&1) || true
  if [ -e "$HOME/sourced-marker" ] && grep -q " $SREPO\$" "$TRUSTED"; then ok "trust: 'j' im Terminal gibt frei und laedt"
  else fail "trust: 'j' im Terminal gibt frei und laedt" "$out"; fi
  echo '# geaendert' >> "$SREPO/.worktree.conf"
  out=$(python3 "$TMP/pty-answer.py" n "$WT" path @ 2>&1) || true
  if [[ "$out" == *"+# geaendert"* ]]; then ok "trust: nach einer Aenderung zeigt die Rueckfrage den Unterschied"
  else fail "trust: nach einer Aenderung zeigt die Rueckfrage den Unterschied" "$out"; fi
  git -C "$SREPO" checkout -q -- .worktree.conf
else
  mkdir -p "$HOME/.config/wt"; printf '%s %s\n' "$(git -C "$SREPO" hash-object .worktree.conf)" "$SREPO" > "$TRUSTED"
  printf 'skip  trust: kein python3 mit pty - Rueckfrage im Terminal ungeprueft\n'
fi
rm -f "$HOME/sourced-marker"
"$WT" path @ >/dev/null 2>&1 </dev/null
if [ -e "$HOME/sourced-marker" ]; then ok "trust: freigegebene Konfig laedt ohne Rueckfrage"; else fail "trust: freigegebene Konfig laedt ohne Rueckfrage" "kein Marker"; fi
rm -f "$HOME/sourced-marker"; echo '# geaendert' >> "$SREPO/.worktree.conf"
out=$("$WT" path @ 2>&1 </dev/null); rc=$?
if [ "$rc" != 0 ] && [ ! -e "$HOME/sourced-marker" ]; then ok "trust: geaenderte Konfig braucht eine neue Freigabe"
else fail "trust: geaenderte Konfig braucht eine neue Freigabe" "rc=$rc $out"; fi
git -C "$SREPO" checkout -q -- .worktree.conf
# Die Freigabe haengt an den rohen Bytes: ein git-Filter (hier ident) darf zwei verschiedene
# Dateien nicht auf denselben Hash bringen.
rm -f "$HOME/sourced-marker"
printf '.worktree.conf ident\n' > "$SREPO/.git/info/attributes"
cat > "$SREPO/.worktree.conf" <<'EOF'
: '$Id$'
EOF
mkdir -p "$HOME/.config/wt"; printf '%s %s\n' "$(git -C "$SREPO" hash-object --no-filters .worktree.conf)" "$SREPO" > "$TRUSTED"
cat > "$SREPO/.worktree.conf" <<'EOF'
: '$Id: ' ; touch ~/ident-marker ; : ' $'
EOF
out=$("$WT" path @ 2>&1 </dev/null); rc=$?
if [ "$rc" != 0 ] && [ ! -e "$HOME/ident-marker" ] && [[ "$out" == *"nicht freigegeben"* ]]; then ok "trust: ein git-Filter (ident) taeuscht die Freigabe nicht"
else fail "trust: ein git-Filter (ident) taeuscht die Freigabe nicht" "rc=$rc $out"; fi
rm -f "$SREPO/.git/info/attributes" "$HOME/ident-marker" "$HOME/sourced-marker" "$TRUSTED"
git -C "$SREPO" checkout -q -- .worktree.conf
if command -v python3 >/dev/null 2>&1 && python3 -c 'import pty' 2>/dev/null; then
  # Steuerzeichen koennten im Terminal verstecken, was die Datei tut: keine Rueckfrage, Abbruch.
  # shellcheck disable=SC2016  # $HOME soll erst beim Laden der Konfig aufgeloest werden
  printf 'touch "$HOME/sourced-marker"\033[2K\rFORGE=""\n' > "$SREPO/.worktree.conf"
  out=$(python3 "$TMP/pty-answer.py" j "$WT" path @ 2>&1) || true
  if [ ! -e "$HOME/sourced-marker" ] && [ ! -s "$TRUSTED" ] && [[ "$out" == *"Steuerzeichen"* ]]; then ok "trust: Datei mit Steuerzeichen wird nicht zur Freigabe angeboten"
  else fail "trust: Datei mit Steuerzeichen wird nicht zur Freigabe angeboten" "$out"; fi
  git -C "$SREPO" checkout -q -- .worktree.conf
  # Bytes ausserhalb von ASCII (C1-Steuerzeichen, Bidi-Umkehr U+202E) erreichen das Terminal nie roh.
  printf '# \302\233 und \342\200\256 im Kommentar\nFORGE=""\n' > "$SREPO/.worktree.conf"
  out=$(python3 "$TMP/pty-answer.py" n "$WT" path @ 2>&1) || true
  if [[ "$out" == *"Freigeben?"* ]] && [[ "$out" != *$'\302\233'* ]] && [[ "$out" != *$'\342\200\256'* ]] && [[ "$out" == *"M-"* ]]; then ok "trust: Nicht-ASCII-Bytes werden in der Rueckfrage sichtbar gemacht"
  else fail "trust: Nicht-ASCII-Bytes werden in der Rueckfrage sichtbar gemacht" "$out"; fi
  git -C "$SREPO" checkout -q -- .worktree.conf
  # Wird die Datei zwischen Anzeige und Antwort getauscht, laeuft der gezeigte Stand - nicht der neue.
  cat > "$TMP/pty-swap.py" <<'EOF'
import os, pty, select, sys, time
conf, cmd = sys.argv[1], sys.argv[2:]
pid, fd = pty.fork()
if pid == 0:
    os.execvp(cmd[0], cmd)
out, sent, start = b"", False, time.time()
while time.time() - start < 30:
    if not select.select([fd], [], [], 0.3)[0]:
        continue
    try:
        chunk = os.read(fd, 4096)
    except OSError:
        break
    if not chunk:
        break
    out += chunk
    if b"Freigeben?" in out and not sent:
        with open(conf, "w") as handle:
            handle.write('touch "$HOME/swapped-marker"\n')
        os.write(fd, b"j\n")
        sent = True
os.waitpid(pid, 0)
sys.stdout.write(out.decode(errors="replace"))
EOF
  out=$(python3 "$TMP/pty-swap.py" "$SREPO/.worktree.conf" "$WT" path @ 2>&1) || true
  if [ ! -e "$HOME/swapped-marker" ] && [ -e "$HOME/sourced-marker" ]; then ok "trust: nach der Anzeige getauschte Datei laeuft nicht"
  else fail "trust: nach der Anzeige getauschte Datei laeuft nicht" "$out"; fi
  "$WT" path @ >/dev/null 2>&1 </dev/null; rc=$?
  if [ "$rc" != 0 ] && [ ! -e "$HOME/swapped-marker" ]; then ok "trust: der getauschte Stand ist nicht freigegeben"
  else fail "trust: der getauschte Stand ist nicht freigegeben" "rc=$rc"; fi
  rm -f "$HOME/swapped-marker" "$HOME/sourced-marker"; git -C "$SREPO" checkout -q -- .worktree.conf
fi
rm -f "$HOME/sourced-marker" "$TRUSTED"; git -C "$SPUSH" rm -q .worktree.conf; gc "$SPUSH" "repo conf weg"; git -C "$SPUSH" push -q origin dev
"$WT" sync >/dev/null 2>&1
cat > "$SREPO/.worktree.conf" <<'EOF'
touch "$HOME/sourced-marker"
EOF
# ungetrackt: braucht die Freigabe genauso (am Namen laesst sich "ungetrackt" nicht sicher erkennen)
out=$("$WT" path @ 2>&1 </dev/null); rc=$?
if [ "$rc" != 0 ] && [ ! -e "$HOME/sourced-marker" ] && [[ "$out" == *"nicht freigegeben"* ]]; then ok "trust: auch eine ungetrackte Repo-Konfig braucht die Freigabe"
else fail "trust: auch eine ungetrackte Repo-Konfig braucht die Freigabe" "rc=$rc $out"; fi
out=$("$WT" sync 2>&1); rc=$?
if [ "$rc" = 0 ] && [ ! -e "$HOME/sourced-marker" ] && [[ "$out" == *"nicht freigegeben"* ]]; then ok "trust: sync laedt eine nicht freigegebene Repo-Konfig nicht und laeuft weiter"
else fail "trust: sync laedt eine nicht freigegebene Repo-Konfig nicht und laeuft weiter" "rc=$rc $out"; fi

# Ein Zeilenumbruch im Ordnernamen schriebe eine zweite, frei waehlbare Zeile in die Freigabe-Datei.
NLREPO="$TMP/harmlos
0000000000000000000000000000000000000000 $SREPO"
git init -q -b main "$NLREPO"
git -C "$NLREPO" -c user.name=t -c user.email=t@example.org commit -q --allow-empty -m start
printf 'FORGE=""\n' > "$NLREPO/.worktree.conf"
out=$(cd "$NLREPO" && "$WT" path @ 2>&1 </dev/null); rc=$?
if [ "$rc" != 0 ] && [[ "$out" == *"Zeilenumbruch"* ]]; then ok "trust: Repo-Pfad mit Zeilenumbruch wird abgelehnt"
else fail "trust: Repo-Pfad mit Zeilenumbruch wird abgelehnt" "rc=$rc $out"; fi

# Ein Backslash im Ordnernamen: die alte Freigabe wird trotzdem ersetzt, nicht behalten.
BSREPO="$TMP/a\\tb"
git init -q -b main "$BSREPO"
git -C "$BSREPO" -c user.name=t -c user.email=t@example.org commit -q --allow-empty -m start
printf 'FORGE=""\n' > "$BSREPO/.worktree.conf"
if command -v python3 >/dev/null 2>&1; then
  (cd "$BSREPO" && python3 "$TMP/pty-answer.py" j "$WT" path @ >/dev/null 2>&1) || true
  printf 'FORGE=""\n# neu\n' > "$BSREPO/.worktree.conf"
  out=$(cd "$BSREPO" && python3 "$TMP/pty-answer.py" j "$WT" path @ 2>&1) || true
  printf 'FORGE=""\n' > "$BSREPO/.worktree.conf"
  out2=$(cd "$BSREPO" && "$WT" path @ 2>&1 </dev/null); rc=$?
  if [ "$rc" != 0 ] && [[ "$out" == *"+# neu"* ]] && [ "$(grep -cF "$BSREPO" "$TRUSTED")" = 1 ]; then ok "trust: Backslash im Pfad - alte Freigabe wird ersetzt"
  else fail "trust: Backslash im Pfad - alte Freigabe wird ersetzt" "rc=$rc out=$out out2=$out2"; fi
fi

# Bricht die Konfig selbst ab, bleibt kein Schnappschuss liegen.
SNAPTMP="$TMP/snaptmp"; mkdir -p "$SNAPTMP"
printf 'exit 3\n' > "$SREPO/.worktree.conf"
printf '%s %s\n' "$(git -C "$SREPO" hash-object --no-filters .worktree.conf)" "$SREPO" >> "$TRUSTED"
(cd "$SREPO" && TMPDIR="$SNAPTMP" "$WT" path @ >/dev/null 2>&1 </dev/null) || true
if [ -z "$(ls -A "$SNAPTMP")" ]; then ok "trust: kein Schnappschuss bleibt liegen, wenn die Konfig abbricht"
else fail "trust: kein Schnappschuss bleibt liegen, wenn die Konfig abbricht" "$(ls -A "$SNAPTMP")"; fi

# Scheitert git beim Hashen, darf eine Zeile ohne Hash in der Freigabe-Datei nichts freigeben.
mkdir -p "$TMP/failgit"
cat > "$TMP/failgit/git" <<EOF
#!/usr/bin/env bash
for a in "\$@"; do [ "\$a" = hash-object ] && exit 1; done
exec "$(command -v git)" "\$@"
EOF
chmod +x "$TMP/failgit/git"
cat > "$SREPO/.worktree.conf" <<'EOF'
touch "$HOME/nohash-marker"
EOF
printf ' %s\n' "$SREPO" >> "$TRUSTED"
out=$(cd "$SREPO" && PATH="$TMP/failgit:$PATH" "$WT" path @ 2>&1 </dev/null); rc=$?
if [ "$rc" != 0 ] && [ ! -e "$HOME/nohash-marker" ]; then ok "trust: ohne Hash gilt nichts als freigegeben"
else fail "trust: ohne Hash gilt nichts als freigegeben" "rc=$rc $out"; fi
rm -f "$HOME/sourced-marker" "$SREPO/.worktree.conf"

push_new main app/migrations/0002_x.py
out=$("$WT" sync 2>/dev/null)
if [[ "$out" == *"main: neue Migrationen"* ]]; then ok "sync: neue Migration -> Hinweis"; else fail "sync: neue Migration -> Hinweis" "$out"; fi

git -C "$SREPO" worktree add -q "$TMP/repos/sync-main" main   # main jetzt in einem Worktree ausgecheckt
push_new main f.txt
out=$("$WT" sync 2>/dev/null)
if [ "$(behind main)" = 0 ] && [ -f "$TMP/repos/sync-main/f.txt" ]; then ok "sync: main in anderem Worktree ausgecheckt -> dort vorgespult"
else fail "sync: main in anderem Worktree ausgecheckt -> dort vorgespult" "$out"; fi

mkdir -p "$HOME/.config/wt"; printf 'SYNC_BRANCHES=(dev)\n' > "$HOME/.config/wt/sync.conf"
out=$("$WT" sync 2>/dev/null)
expect_eq "sync: SYNC_BRANCHES grenzt ein" "dev: aktuell" "$out"
printf 'SYNC_BRANCHES=("dev;rm")\n' > "$HOME/.config/wt/sync.conf"
err=$("$WT" sync 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [[ "$err" == *"ungewoehnlicher Branchname"* ]]; then ok "sync: Branchname mit Sonderzeichen -> Abbruch"; else fail "sync: Branchname mit Sonderzeichen -> Abbruch" "rc=$rc $err"; fi
rm "$HOME/.config/wt/sync.conf"

cat > "$STUBS/notify-send" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$@" > "$NOTIFY_LOG"
EOF
chmod +x "$STUBS/notify-send"
export NOTIFY_LOG="$TMP/notify.log"; : > "$NOTIFY_LOG"
"$WT" sync --notify >/dev/null 2>&1
if [ ! -s "$NOTIFY_LOG" ]; then ok "sync --notify: alles aktuell -> keine Meldung"; else fail "sync --notify: alles aktuell -> keine Meldung" "$(cat "$NOTIFY_LOG")"; fi
echo "geaendert" > "$SREPO/a.txt"; push_new dev g.txt
"$WT" sync --notify >/dev/null 2>&1
if grep -q "dev: uebersprungen" "$NOTIFY_LOG"; then ok "sync --notify: Uebersprungenes -> Meldung"; else fail "sync --notify: Uebersprungenes -> Meldung" "$(cat "$NOTIFY_LOG")"; fi
git -C "$SREPO" checkout -q -- a.txt

err=$("$WT" sync --install-timer --every 'x; rm' 2>&1 >/dev/null); rc=$?
if [ "$rc" -ne 0 ] && [ ! -d "$HOME/.config/systemd" ]; then ok "sync --install-timer: unsinnige Dauer -> Abbruch, nichts geschrieben"; else fail "sync --install-timer: unsinnige Dauer -> Abbruch" "rc=$rc $err"; fi

# Persistent=true neben OnBootSec liess den Timer nach einem Neustart stehen (kein naechster Termin).
out=$("$WT" sync --install-timer --every 1h 2>&1); rc=$?
timer=$(cat "$HOME"/.config/systemd/user/wt-sync-*.timer 2>/dev/null)
if [ "$rc" -eq 0 ] && grep -qx 'OnBootSec=2min' <<<"$timer" && grep -qx 'OnUnitActiveSec=1h' <<<"$timer" && ! grep -q '^Persistent=' <<<"$timer"; then ok "sync --install-timer: Timer ohne Persistent (laeuft nach Neustart weiter)"; else fail "sync --install-timer: Timer ohne Persistent" "rc=$rc $timer"; fi
if grep -qE 'start --no-block .*wt-sync-.*\.service' <<<"$out"; then ok "sync --install-timer: stoesst einen Lauf an (haengender alter Timer laeuft wieder)"; else fail "sync --install-timer: stoesst keinen Lauf an" "$out"; fi
"$WT" sync --uninstall-timer >/dev/null 2>&1

# ---------- wt sync: Fetch scheitert -> Ursache einordnen, nur bei https-only/ssh-key ueber HTTPS ----------
# Kein Netz: ssh, glab und curl sind Stubs, die Ausgaben der echten Programme nachspielen.
# Ein git-Spion vor dem echten git faengt den HTTPS-Aufruf ab (erkennbar an insteadOf) und
# antwortet mit $FAKE_HTTPS_RC; alle anderen git-Aufrufe gehen an das echte git.
REAL_GIT=$(command -v git)
SPYDIR="$TMP/gitspy"; mkdir -p "$SPYDIR"
cat > "$SPYDIR/git" <<EOF
#!/usr/bin/env bash
case "\$*" in *insteadOf*) printf 'PROMPT=%s %s\n' "\${GIT_TERMINAL_PROMPT:-}" "\$*" >> "\$GIT_SPY"; exit "\${FAKE_HTTPS_RC:-0}" ;; esac
exec $(printf '%q' "$REAL_GIT") "\$@"
EOF
cat > "$STUBS/fake-ssh" <<'EOF'
#!/usr/bin/env bash
printf 'ssh %s\n' "$*" >> "$FORGE_SPY"
printf '%b\n' "$FAKE_SSH_OUT" >&2; exit 255
EOF
cp "$STUBS/fake-ssh" "$STUBS/ssh"   # falls doch etwas ssh direkt ruft: nie das echte
cat > "$STUBS/glab" <<'EOF'
#!/usr/bin/env bash
printf 'glab %s\n' "$*" >> "$FORGE_SPY"
if [ "$1" = api ] && [ "${FAKE_GLAB_API:-}" = ok ]; then echo '{"version":"18.0.0"}'; exit 0; fi
printf '%s\n' "${FAKE_GLAB_API:-ERROR: dial tcp: lookup gitlab.example: no such host}" >&2; exit 1
EOF
cat > "$STUBS/curl" <<'EOF'
#!/usr/bin/env bash
printf 'curl %s\n' "$*" >> "$FORGE_SPY"; exit "${FAKE_CURL_RC:-6}"
EOF
chmod +x "$SPYDIR/git" "$STUBS/fake-ssh" "$STUBS/ssh" "$STUBS/glab" "$STUBS/curl"
export GIT_SPY="$TMP/git-spy.log"

: > "$FORGE_SPY"
"$WT" sync >/dev/null 2>&1
if ! grep -q 'glab api' "$FORGE_SPY" && ! grep -q '^ssh' "$FORGE_SPY"; then ok "reach: Fetch klappt -> keine Probe"
else fail "reach: Fetch klappt -> keine Probe" "$(cat "$FORGE_SPY")"; fi

git -C "$SREPO" remote set-url origin "git@git.example.org:team/sync.git"
reach() { # $1 = SSH-Ausgabe, $2 = glab-Ausgabe (ok = Erfolg), $3 = curl-Exitcode -> stderr von wt sync in $out
  : > "$FORGE_SPY"; : > "$GIT_SPY"
  out=$(PATH="$SPYDIR:$PATH" GIT_SSH_COMMAND=fake-ssh FAKE_SSH_OUT="$1" FAKE_GLAB_API="$2" FAKE_CURL_RC="${3:-6}" \
        "$WT" sync 2>&1 >/dev/null); rc=$?
}
NOROUTE="ssh: connect to host git.example.org port 22: No route to host"

reach "$NOROUTE" ok
if [ "$rc" -eq 0 ] && [[ "$out" == *"GitLab nur über HTTPS erreichbar"*"(Fall https-only: SSH no-connection, HTTPS ok)"* ]] \
   && [[ "$out" == *"Ueber HTTPS geholt"* ]] \
   && grep -q '^PROMPT=0 ' "$GIT_SPY" \
   && grep -qF 'credential.helper= -c credential.helper=!glab auth git-credential' "$GIT_SPY" \
   && grep -qF 'url.https://git.example.org/.insteadOf=git@git.example.org:' "$GIT_SPY" \
   && grep -qF 'url.https://git.example.org/.insteadOf=ssh://git@git.example.org/' "$GIT_SPY" \
   && grep -qF 'fetch --prune -q origin' "$GIT_SPY"; then ok "reach: SSH zu, HTTPS geht -> https-only, Fetch ueber HTTPS"
else fail "reach: SSH zu, HTTPS geht -> https-only, Fetch ueber HTTPS" "rc=$rc $out | $(cat "$GIT_SPY")"; fi
if grep -qF 'glab api --hostname git.example.org version' "$FORGE_SPY" \
   && grep -qF 'ssh -T -o BatchMode=yes -o ConnectTimeout=5 git@git.example.org' "$FORGE_SPY" \
   && ! grep -q '^curl' "$FORGE_SPY"; then ok "reach: Proben mit Host aus der Remote-URL, ohne Internet-Probe"
else fail "reach: Proben mit Host aus der Remote-URL" "$(cat "$FORGE_SPY")"; fi
if [ "$(git -C "$SREPO" config --get-all url.https://git.example.org/.insteadof)" = "" ] \
   && [ "$(git -C "$SREPO" config --get-all credential.helper)" = "" ]; then ok "reach: HTTPS-Ausweg schreibt nichts in die Konfig"
else fail "reach: HTTPS-Ausweg schreibt nichts in die Konfig" "$(git -C "$SREPO" config --list --local)"; fi

reach "git@git.example.org: Permission denied (publickey)." ok
if [[ "$out" == *"SSH-Anmeldung abgelehnt (Schlüssel?)"*"(Fall ssh-key: SSH error, HTTPS ok)"* ]] && [ -s "$GIT_SPY" ]; then ok "reach: Schluessel abgelehnt -> ssh-key, Fetch ueber HTTPS"
else fail "reach: Schluessel abgelehnt -> ssh-key, Fetch ueber HTTPS" "$out"; fi

reach 'remote:\nremote: ========\nremote: Internal API unreachable' ok
if [[ "$out" == *"GitLab selbst gestört"*"(Fall gitlab-down: SSH server-error, HTTPS ok)"* ]] && [ ! -s "$GIT_SPY" ]; then ok "reach: SSH meldet Internal API unreachable -> gitlab-down, kein HTTPS-Ausweg"
else fail "reach: SSH meldet Internal API unreachable -> gitlab-down" "$out | $(cat "$GIT_SPY")"; fi

reach "$NOROUTE" "glab: 502 Bad Gateway (HTTP 502)"
if [[ "$out" == *"(Fall gitlab-down: SSH no-connection, HTTPS server-error)"* ]] && [ ! -s "$GIT_SPY" ]; then ok "reach: HTTPS 502 -> gitlab-down, kein HTTPS-Ausweg"
else fail "reach: HTTPS 502 -> gitlab-down" "$out | $(cat "$GIT_SPY")"; fi

reach "ssh: Could not resolve hostname git.example.org: Name or service not known" \
      "ERROR: dial tcp: lookup git.example.org: no such host" 6
if [[ "$out" == *"Kein Netz (Fall offline: SSH no-connection, HTTPS no-connection)"* ]] && [ ! -s "$GIT_SPY" ] \
   && grep -qF 'curl -sS -o /dev/null --max-time 5 https://github.com' "$FORGE_SPY"; then ok "reach: nichts geht -> offline, kein HTTPS-Ausweg"
else fail "reach: nichts geht -> offline" "$out | $(cat "$FORGE_SPY")"; fi
if [[ "$out" == *"Verglichen wird mit dem zuletzt geholten Stand"* ]] && [ "$rc" -eq 0 ]; then ok "reach: offline -> sync laeuft mit altem Stand weiter"
else fail "reach: offline -> sync laeuft mit altem Stand weiter" "rc=$rc $out"; fi

reach "$NOROUTE" "Get \"https://git.example.org/api/v4/version\": dial tcp 1.2.3.4:443: i/o timeout" 0
if [[ "$out" == *"Internet geht – FU-VPN einschalten?"*"(Fall fu-unreachable"* ]] && [ ! -s "$GIT_SPY" ]; then ok "reach: GitLab weg, Internet da -> fu-unreachable"
else fail "reach: GitLab weg, Internet da -> fu-unreachable" "$out"; fi

reach "$NOROUTE" "HTTP 401 Unauthorized"
if [[ "$out" == *"Ursache unklar (Fall unknown: SSH no-connection, HTTPS error)"* ]] && [ ! -s "$GIT_SPY" ]; then ok "reach: unbekannte Kombination -> unknown, kein HTTPS-Ausweg"
else fail "reach: unbekannte Kombination -> unknown" "$out"; fi

export FAKE_HTTPS_RC=128
reach "$NOROUTE" ok
if [[ "$out" == *"Auch ueber HTTPS fehlgeschlagen"*"Verglichen wird mit dem zuletzt geholten Stand"* ]] && [ "$rc" -eq 0 ]; then ok "reach: auch HTTPS scheitert -> gemeldet, sync laeuft weiter"
else fail "reach: auch HTTPS scheitert -> gemeldet" "rc=$rc $out"; fi
unset FAKE_HTTPS_RC

git -C "$SREPO" remote set-url origin "ssh://git@git.example.org:2222/team/sync.git"
reach "$NOROUTE" ok
if grep -qF 'git@git.example.org' "$FORGE_SPY" && [[ "$out" == *"Fall https-only"* ]]; then ok "reach: ssh://-URL mit Port -> Host erkannt"
else fail "reach: ssh://-URL mit Port -> Host erkannt" "$out"; fi

git -C "$SREPO" remote set-url origin "$TMP/repos/gibt-es-nicht.git"
reach "$NOROUTE" ok
if [[ "$out" == *"keine SSH-URL"*"(Fall unknown)"* ]] && ! grep -q 'glab api' "$FORGE_SPY" && [ ! -s "$GIT_SPY" ]; then ok "reach: lokale Remote-URL -> keine Probe, unknown"
else fail "reach: lokale Remote-URL -> keine Probe, unknown" "$out | $(cat "$FORGE_SPY")"; fi
git -C "$SREPO" remote set-url origin "$SREM"
cd "$REPO" || exit 1

printf '\n%s\n' "$([ "$fails" -eq 0 ] && echo 'alle Tests gruen' || echo "$fails Test(s) rot")"
[ "$fails" -eq 0 ]
