# wt – Spickzettel

Alle Befehle auf einen Blick, dazu was `wt` dabei ausführt. Vollständige Regeln:
`wt --help`, `wt help run`. Welcher Befehl welche Bausteine nutzt:
[bausteine.svg](bausteine.svg). Einrichtung an einem Beispielprojekt: [GUIDE.md](GUIDE.md).

Die Beispielwerte stammen aus [example.conf](example.conf): Repo-Kürzel `abc`,
`manage.py` unter `app/`, Postgres-Container `my_postgres_container` mit der
Stamm-DB `my_project_db`, DB-Kopien mit dem Präfix `review_`.

## Ziele

Gelten für `path`, `cd`, `ide`, `run`. `setup` nimmt alle außer dem Hauptordner;
`drop` nur Nummer, Ordner oder Branch und nie den Worktree, in dem du stehst.

| Ziel | Bedeutung |
|---|---|
| `.` | der Worktree, in dem du stehst (auch aus einem Unterordner) |
| `@` · `abc` · Name des Hauptordners | der Hauptordner |
| `813` · `mr-813` · `abc-mr-813` · `abc-feature-x` | ein Worktree-Ordner in `<repo>-worktrees/` |
| `feature/x` | ein Branch: der Worktree, in dem er ausgecheckt ist, egal wo (auch von der IDE oder `git worktree add` angelegt); ein gleichnamiger Ordner geht vor |
| `938` ohne Ordner `mr-938` | der eigene Branch-Worktree zu MR/PR 938: `wt` fragt `glab mr view 938` bzw. `gh pr view 938` nach dem Branch (Netz nötig). Nur `path`, `cd`, `ide`, `run` (Port 8938) – `drop` und `setup` fragen nie nach, dort Ordner oder Branch angeben |
| `/absoluter/pfad` | ein Worktree dieses Repos |

## Befehle

### Anlegen und einrichten

| Befehl | Was er tut |
|---|---|
| `wt new --mr <nr> --db` | Wegwerf-Worktree vom MR-Ref, mit eigener Kopie der Stamm-DB (mit `wt.zsh` endet es im Worktree); `--pr` ist dasselbe für GitHub |
| `wt new --branch <name>` | Arbeits-Worktree von einem bestehenden (Remote-)Branch; zweigt keinen neuen Branch ab. `--db` für eine eigene DB-Kopie, `--ide` öffnet die IDE |
| `wt setup .` | bestehenden Worktree nachträglich einrichten wie `wt new`: `COPY_FILES` kopieren, `LINK_DIRS` verlinken, `requirements.txt` vergleichen. Überschreibt nie, beliebig oft lauffähig |
| `wt setup . --db` | dasselbe plus eigene DB-Kopie (`abc-feature-x` → `review_feature_x`) und Settings-Shim; mit `SETTINGS_SHIM_COOKIES=1` hängt es an einen vorhandenen Shim die fehlende Session-Cookie-Zeile an |

### Benutzen

| Befehl | Was er tut |
|---|---|
| `wt run .` | `manage.py runserver` im Worktree, in dem du stehst. Port: Hauptordner `PORT_BASE` (8000), MR-Ordner 8000 + nr mod 1000, `wt run 938` über den MR-Branch ebenso 8938, sonst fest 9xxx aus dem Ordnernamen; belegt → Abbruch. DB: Shim da → Kopie, sonst Stamm-DB (wt sagt es vorher). Linux: eigene Scope mit Speichergrenze, bei Speichermangel stirbt der Server zuerst (`RUN_GUARD=0` aus) |
| `wt run . --mr` | dasselbe, Port vom offenen MR/PR zum Branch (`glab`/`gh`-Abfrage); `--mr <nr>` ohne Netz, `--port <n>` fest, `runserver 0.0.0.0:9000` eigene Adresse |
| `wt run . migrate` | beliebiger `manage.py`-Befehl mit denselben Settings: `migrate`, `makemigrations`, `shell`, `showmigrations`, `test` … Ohne DB-Kopie warnt wt vor `migrate` auf der Stamm-DB |
| `wt run @` | Server im Hauptordner (Port 8000, Stamm-DB) |
| `wt run <nr\|ordner\|branch>` | dasselbe von überall, ohne `cd` |
| `wt help run` | alle Port- und Settings-Regeln von `wt run` mit Beispielen |

### Wechseln und finden

| Befehl | Was er tut |
|---|---|
| `wt cd` | in einen Worktree wechseln (Auswahlliste), braucht `wt.zsh`; `wt cd --ide <ziel>` öffnet zusätzlich die IDE |
| `wt cd @` | zurück in den Hauptordner |
| `wt path <ziel>` | nur den Pfad ausgeben, z. B. `cd "$(wt path feature/x)"` – geht in jeder Shell |
| `wt pick` | Hauptordner oder Worktree aus einer Liste (fzf) wählen, Pfad ausgeben |
| `wt ide <ziel>` | Worktree in der IDE öffnen (`IDE_CMD`, Standard `pycharm`) |
| `wt list` | Worktrees und vorhandene DB-Kopien zeigen; verwaiste Kopien (kein Worktree dazu) mit `dropdb`-Befehl und Ordner, in denen nur noch `.idea/` oder `.vscode/` liegt, mit `rm -rf`-Befehl. Löscht nie selbst |

### Aufräumen

| Befehl | Was er tut |
|---|---|
| `wt drop <nr\|ordner\|branch> --db` | Worktree entfernen, DB-Kopie löschen (Name aus dem Shim; ohne Shim nur bei MR-Ordnern); nie `.` oder `@`; `--force` bei uncommitteten Änderungen. Läuft dort noch `manage.py`: Abbruch, auch mit `--force` |
| `wt drop <nr\|ordner\|branch> --keep-db` | Worktree entfernen, DB-Kopie bewusst behalten. Ohne `--db`/`--keep-db` bricht `drop` ab, wenn es eine Kopie gibt, und nennt beide Befehle |

**Vor `wt drop` das IDE-Fenster schließen**, sonst legt die IDE den Ordner später mit `.idea/` neu an.
`drop` warnt vorher (bricht nicht ab), wenn eine laufende JetBrains-IDE das Projekt als offen führt
oder Prozesse im Worktree stehen; einen neu angelegten Ordner nennen `drop` und `wt list` mit `rm -rf`-Befehl.

### Hauptbranches aktuell halten

Ein `git fetch` holt nur `origin/dev`, nie dein lokales `dev`. Darum fehlen im Hauptordner
oft Änderungen, die längst gemergt sind. `wt sync` spult `dev` und `main` vor.

| Befehl | Was er tut |
|---|---|
| `wt sync` | holt `origin` und spult `TARGET_BRANCH` und `main` vor (oder `SYNC_BRANCHES`), nur per Fast-Forward. Ein ausgecheckter Branch wird nur vorgespult, wenn es keine getrackten Änderungen gibt (ungetrackte Dateien stören nicht) und dort kein `manage.py` läuft. Sonst wird er übersprungen, mit Grund. Bei neuen Migrationen ein Hinweis |
| `wt sync --install-timer` | systemd-User-Timer: `wt sync --notify` 2 min nach dem Start, dann alle 30 min (`--every 1h` ändert das). Eine Desktop-Meldung kommt nur bei Übersprungenem oder neuen Migrationen |
| `wt sync --uninstall-timer` | Timer wieder entfernen |

Prüfen: `git -C "$(wt path @)" status -sb` zeigt `## dev...origin/dev` ohne `[behind N]`.
Timer: `systemctl --user list-timers 'wt-sync-*'`, Protokoll: `journalctl --user -u 'wt-sync-*' -n 20`.

### Konfiguration

| Eintrag | Bedeutung |
|---|---|
| `<repo>/.worktree.conf` | Werte fürs ganze Team; wird zuerst gelesen. `wt` zeigt sie im Terminal und fragt je Inhalt einmal, ohne Terminal bricht es ab (`sync` überspringt sie nur) |
| `~/.config/wt/<repo>.conf` | persönliche Werte; überschreibt die Team-Datei. Listen mit `+=` ergänzen, z. B. `LINK_DIRS+=(".notizen")` |
| `SETTINGS_SHIM_COOKIES=1` | Shim setzt ein eigenes Session-Cookie (`sessionid_<kopie>`). Browser trennen Cookies nach Host, nicht nach Port – sonst loggen sich Hauptordner und Worktree mit DB-Kopie auf `127.0.0.1` gegenseitig aus. Das CSRF-Cookie bleibt gemeinsam. `wt setup <x> --db` ergänzt einen vorhandenen Shim. Standard `0` |
| `SETTINGS_SHIM_EXTRA=(...)` | weitere Zeilen am Ende eines **neuen** Shims, je Eintrag eine Zeile (z.B. Mails in die Konsole). Ein vorhandener Shim bleibt, auch bei `wt setup <x> --db`. Standard leer |
| `WT_PREFIX="abc"` | Repo-Kürzel vor jedem Worktree-Ordner (`abc-mr-721`); `721`, `mr-721` und `abc-mr-721` finden denselben Ordner; `abc` allein ist der Hauptordner; `""` = bewusst ohne |

## Von Hand – was wt ausführt

Dieselben Schritte ohne wt. wt zeigt die Befehle, die etwas verändern oder abfragen,
selbst an, bevor sie laufen; Port-Berechnung, Port-Prüfung und das Lesen des Shims laufen still.

- `H` = Hauptordner, z. B. `~/src/myproject`
- `W` = der Worktree, z. B. `~/src/myproject-worktrees/abc-mr-813`
- `P` = `python` des aktiven venv, sonst `RUN_PYTHON`, z. B. `H/.venv/bin/python`
- `G` = Speicherschutz, steht nur vor `runserver` (nur Linux, abschaltbar mit `RUN_GUARD=0`, unter macOS leer):
  `systemd-run --user --scope --quiet --collect --slice=app.slice --unit=wt-runserver-<port> -p MemoryMax=1500M -p MemorySwapMax=0 choom -n 1000 --`.
  Bei Speichermangel stirbt der Server zuerst, über 1500M nur er. Neu starten mit demselben Befehl.
  Ist der Unit-Name belegt, hängt wt `-<pid>` an; ist ein Wert in der Konfig ungültig, startet der Server ohne Schutz.

**Faustregel Datenbank:** Liegt der Shim `app/settings_review.py` im Worktree, läuft alles mit
`--settings=app.settings_review` auf der DB-Kopie, sonst mit `--settings=app.settings_local`
auf der Stamm-DB.

### `wt new --mr 813`

```bash
git -C H fetch origin '+refs/merge-requests/813/head:refs/mr/813'    # GitHub: refs/pull/813/head
git -C H worktree add --detach W refs/mr/813
# dann die Schritte von wt setup (Dateien, Links, requirements-Vergleich)
```

### `wt new --mr 813 --db`

```bash
# vorher: gibt es review_813 schon? (dann Abbruch)
docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database"
# dann wie wt new --mr 813, danach:
docker exec my_postgres_container createdb -U postgres -T my_project_db review_813
echo app/settings_review.py >> H/.git/info/exclude                   # nur beim ersten Mal
# W/app/settings_review.py schreiben:
#   from app.settings_local import *
#   DATABASES['default']['NAME'] = 'review_813'
#   SESSION_COOKIE_NAME = 'sessionid_review_813'                     # nur mit SETTINGS_SHIM_COOKIES=1
```

### `wt new --branch feature/x`

```bash
# mit --db vorher: gibt es review_feature_x schon? (dann Abbruch, auch wenn ein Shim darauf zeigt)
# Branch lokal vorhanden:
git -C H worktree add ~/src/myproject-worktrees/abc-feature-x feature/x
# sonst vom Remote, mit lokalem Tracking-Branch:
git -C H fetch -q origin feature/x
git -C H worktree add --track -b feature/x ~/src/myproject-worktrees/abc-feature-x origin/feature/x
# dann die Schritte von wt setup; mit --db wie wt setup . --db; mit --ide am Ende: setsid -f pycharm W (macOS: nohup pycharm W &)
```

### `wt setup .`

```bash
# Dateien kopieren (COPY_FILES; nur wenn im Worktree noch nicht da; fehlt der Ordner, vorher mkdir -p)
cp H/.env W/.env
cp H/app/settings_local.py W/app/settings_local.py
# Ordner verlinken (LINK_DIRS; nur wenn noch nicht da; erst Eintrag in H/.git/info/exclude)
ln -s H/app/media W/app/media
ln -s H/.venv W/.venv
# requirements prüfen (TARGET_BRANCH, z. B. dev)
git -C H fetch -q origin dev
git -C H diff --stat origin/dev...<commit von W> -- requirements.txt    # leer = Haupt-venv passt
```

### `wt setup . --db`

```bash
# wie wt setup ., dann (Name aus dem Ordner: abc-feature-x -> review_feature_x)
docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database"
#   gibt es den Namen schon und zeigt kein Shim in W darauf: Abbruch
docker exec my_postgres_container createdb -U postgres -T my_project_db review_feature_x
echo app/settings_review.py >> H/.git/info/exclude                   # nur beim ersten Mal
# W/app/settings_review.py mit DATABASES['default']['NAME'] = 'review_feature_x'
# mit SETTINGS_SHIM_COOKIES=1 zusätzlich (bei vorhandenem Shim angehängt, wenn sie fehlt):
#   SESSION_COOKIE_NAME = 'sessionid_review_feature_x'
```

### `wt run .`

```bash
# Port ausrechnen (Ordner ohne MR-Nummer):
echo $((9000 + $(printf '%s' abc-feature-x | cksum | cut -d' ' -f1) % 1000))
ss -tln | grep ':<port> '                                            # belegt: wt bricht ab
# ohne DB-Kopie (Stamm-DB):
cd W && G P app/manage.py runserver 127.0.0.1:<port> --settings=app.settings_local
# mit DB-Kopie (Shim in W):
cd W && G P app/manage.py runserver 127.0.0.1:<port> --settings=app.settings_review
```

### `wt run @`

```bash
cd H && G P app/manage.py runserver 127.0.0.1:8000 --settings=app.settings_local
```

### `wt run . --mr`

```bash
# offenen MR/PR zum Branch suchen, dann wie wt run . mit Port 8000 + nr mod 1000
cd H && glab mr list --source-branch <branch> -F json --jq '.[0].iid'
cd H && gh pr list --head <branch> --json number --jq '.[0].number'   # GitHub
# --mr 813 ohne Abfrage: Port 8813; --port 9123: Port 9123; eigene Adresse: kein Port von wt
```

### `wt path 938` ohne Ordner `mr-938` (auch `wt cd`, `wt ide`, `wt run`)

```bash
# erst lokal: Ordner abc-mr-938, mr-938, ein Branch namens 938 - Treffer: keine Abfrage
cd H && glab mr view 938 -F json --jq .source_branch                  # -> fix/pdf
cd H && gh pr view 938 --json headRefName --jq .headRefName           # GitHub
git -C H worktree list --porcelain                                   # Worktree mit Branch fix/pdf
# kein Worktree damit: wt nennt 'wt new --branch fix/pdf' und 'wt new --mr 938'
# wt run 938 auf diesem Weg: Port 8938; wt drop 938 / wt setup 938 fragen nie nach
```

### `wt run 813`, `wt run . migrate`, `wt run . shell`

```bash
# nach wt new --mr 813 --db (Shim da):
cd ~/src/myproject-worktrees/abc-mr-813 && G P app/manage.py runserver 127.0.0.1:8813 --settings=app.settings_review
# jeder andere manage.py-Befehl mit denselben Settings (ohne Shim: app.settings_local, verändert die Stamm-DB):
cd W && P app/manage.py migrate --settings=app.settings_review
cd W && P app/manage.py makemigrations --settings=app.settings_review   # schreibt Migrationsdateien in W
cd W && P app/manage.py shell --settings=app.settings_review
```

### `wt drop 813`

```bash
readlink /proc/*/cwd                                                 # läuft manage.py mit Arbeitsordner in W? dann Abbruch (jeder Port)
git -C W status --porcelain                                          # Ausgabe (außer den Links)? dann Abbruch, nichts entfernt
docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database"  # gehört W eine Kopie? dann Abbruch: --db oder --keep-db
grep -A2 'key="$USER_HOME$/src/myproject-worktrees/abc-mr-813"' ~/.config/JetBrains/*/options/recentProjects.xml  # opened="true"?
find /proc/*/fd -lname "$HOME/.config/JetBrains/PyCharm2026.3/*" -print -quit 2>/dev/null   # und läuft diese IDE-Version? dann nur Warnung
readlink /proc/*/cwd                                                 # andere Prozesse in W (Terminal, Agent)? dann nur Hinweis
rm W/app/media W/.venv                                               # nur die Links, nie das Ziel
git -C H worktree remove W                                           # mit --force: nicht Eingechecktes geht mit
ls -A W                                                              # wieder da, nur .idea/? Fenster schließen, dann: rm -rf -- W
```

`wt drop 813 --force` überspringt die Statusprüfung und löscht nicht eingecheckte Dateien mit. Ein laufender Server blockiert auch mit `--force`; ein fremder Dienst auf Port 8813 blockiert nie.

### `wt drop 813 --db`

```bash
# vorher: DB-Name aus W/app/settings_review.py lesen (ohne Shim nur bei MR-Ordnern: review_813),
# nie die Stamm-DB, prüfen, dass es ihn gibt
docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database"
# dann wie wt drop 813, danach:
docker exec my_postgres_container dropdb -U postgres review_813
```

### Wechseln, finden, anzeigen

```bash
cd ~/src/myproject-worktrees/abc-mr-813                              # wt cd 813 (Pfad wie wt path 813)
cd ~/src/myproject                                                   # wt cd @
git -C H worktree list --porcelain                                   # wt path feature/x: erst der Ordner
                                                                     #   abc-feature-x, dann feature-x (ohne
                                                                     #   Kürzel), sonst die worktree-Zeile
                                                                     #   über "branch refs/heads/feature/x"
git -C H worktree list --porcelain | fzf                             # wt pick
git -C H worktree list                                               # wt list, dazu:
docker exec my_postgres_container psql -U postgres -Atc "SELECT datname FROM pg_database WHERE datname LIKE 'review_%'"
                                                                     # Kopien ohne Worktree (Shim, MR-Nummer, Ordnername) -> "verwaist"
ls -A ~/src/myproject-worktrees/*/                                   # Ordner ohne .git, nur mit .idea/ oder .vscode/ -> "Reste ohne Worktree"
setsid -f pycharm ~/src/myproject-worktrees/abc-mr-813               # wt ide 813
```
