"""Offline HTML overview of a snapshot: index.html plus one page per merge request.
No network: no web fonts, no scripts from elsewhere; images come from uploads/.
Every text from GitLab is escaped; only a small subset of Markdown is turned into
markup (code blocks, inline code, images, links, bold, headings)."""
import html
import re
import shlex
from datetime import datetime
from pathlib import Path
from urllib.parse import quote

from . import diffview, gitstate, lastrun
from .snapshot import UPLOAD_RE, MergeRequest, Snapshot, file_name, keep_locally, safe_upload

CSS = """
:root { --add-bg:#e3f4e8; --del-bg:#fbe6e4; --bg:#f7f8fa; --surface:#fff; --fg:#1c2230; --muted:#5d6676; --line:#dde2ea;
  --accent:#2d5db0; --code:#eef1f6; --ok:#2c7a4b; --warn:#9a6510; --bad:#b3362c; }
@media (prefers-color-scheme: dark) { :root { --bg:#12151b; --surface:#1a1f28; --fg:#e2e6ed;
  --muted:#9aa3b3; --line:#2d3543; --accent:#80a7ec; --code:#232a36; --ok:#6cc394; --warn:#e2b45c;
  --bad:#ef8a80; --add-bg:#1f3a2a; --del-bg:#45221f; color-scheme: dark; } }
* { box-sizing: border-box; }
body { margin:0; background:var(--bg); color:var(--fg);
  font:15px/1.55 system-ui, -apple-system, "Segoe UI", Roboto, sans-serif; }
main { max-width:76rem; margin:0 auto; padding:1.5rem 16px 4rem; display:grid; gap:1.25rem; }
a { color:var(--accent); }
h1 { font-size:1.45rem; line-height:1.3; margin:0; }
h2 { font-size:1.1rem; margin:0; }
.muted { color:var(--muted); }
.small { font-size:.85rem; }
code, pre { font-family: ui-monospace, "SFMono-Regular", Menlo, Consolas, monospace; font-size:.85rem; }
code { background:var(--code); padding:.05em .3em; border-radius:3px; }
pre { background:var(--code); padding:.7rem .9rem; border-radius:4px; overflow-x:auto; margin:.4rem 0; }
pre code { background:none; padding:0; }
.panel { background:var(--surface); border:1px solid var(--line); border-radius:6px; padding:1rem 1.1rem;
  display:grid; gap:.6rem; min-width:0; }
.tablewrap { overflow-x:auto; background:var(--surface); border:1px solid var(--line); border-radius:6px; }
table { border-collapse:collapse; width:100%; }
th, td { text-align:left; padding:.45rem .6rem; border-bottom:1px solid var(--line); vertical-align:top; }
th { font-size:.8rem; color:var(--muted); font-weight:600; white-space:nowrap; }
td.num { font-variant-numeric:tabular-nums; white-space:nowrap; }
tr:last-child td { border-bottom:none; }
.pill { display:inline-block; font-size:.75rem; line-height:1.4; padding:0 .45rem; border-radius:999px;
  border:1px solid var(--line); white-space:nowrap; margin:0 .15rem .15rem 0; }
.ok { color:var(--ok); border-color:var(--ok); } .warn { color:var(--warn); border-color:var(--warn); }
.bad { color:var(--bad); border-color:var(--bad); }
.md { white-space:pre-wrap; overflow-wrap:anywhere; }
.md img { max-width:100%; display:block; margin:.5rem 0; border:1px solid var(--line); }
.md-h { font-weight:700; }
dl.meta { display:grid; grid-template-columns:max-content minmax(0,1fr); gap:.3rem 1rem; margin:0; }
dl.meta dt { color:var(--muted); font-size:.85rem; }
dl.meta dd { margin:0; min-width:0; }
.thread { border-left:3px solid var(--line); padding-left:.8rem; display:grid; gap:.6rem; }
.thread.open { border-left-color:var(--warn); }
.note-head { font-size:.85rem; color:var(--muted); }
details summary { cursor:pointer; color:var(--muted); }
.chips { display:flex; flex-wrap:wrap; gap:.35rem; }
.chip { font:inherit; font-size:.8rem; padding:.15rem .6rem; border-radius:999px; border:1px solid var(--line);
  background:var(--surface); color:var(--fg); cursor:pointer; }
.chip[aria-pressed=true] { background:var(--accent); border-color:var(--accent); color:var(--bg); }
.chip .count { color:var(--muted); }
.chip[aria-pressed=true] .count { color:inherit; }
.chip:focus-visible { outline:2px solid var(--accent); outline-offset:2px; }
#age.stale { color:var(--bad); font-weight:600; }
pre.diff { padding:.4rem 0; }
pre.diff span { display:block; padding:0 .9rem; white-space:pre; }
pre.diff .add { background:var(--add-bg); }
pre.diff .del { background:var(--del-bg); }
pre.diff .hunk { color:var(--muted); }
details.file { border-top:1px solid var(--line); padding-top:.4rem; }
details.file summary { cursor:pointer; color:var(--fg); }
ul.files { margin:0; padding-left:1.1rem; columns:2 18rem; }
.controls { display:flex; flex-wrap:wrap; gap:.5rem 1rem; align-items:center; }
.controls label { font-size:.85rem; color:var(--muted); display:flex; gap:.35rem; align-items:center; }
select { font:inherit; font-size:.85rem; padding:.3rem .4rem; border:1px solid var(--line); border-radius:4px;
  background:var(--surface); color:var(--fg); max-width:14rem; }
input[type=search] { font:inherit; padding:.4rem .6rem; border:1px solid var(--line); border-radius:4px;
  background:var(--surface); color:var(--fg); width:min(28rem,100%); }
"""

FILTER_JS = """
(function () {
  var input = document.getElementById('filter'), tbody = document.querySelector('tbody');
  var sel = { sort: document.getElementById('sort'), author: document.getElementById('author'),
              reviewer: document.getElementById('reviewer') };
  var chips = Array.prototype.slice.call(document.querySelectorAll('.chip'));
  function has(list, value) { return list.split('|').indexOf(value) >= 0; }
  function pressed() { return chips.filter(function (b) { return b.getAttribute('aria-pressed') === 'true'; }); }
  function matches(tr, key) {
    if (key === 'draft') return tr.dataset.draft === '1';
    if (key === 'intarget') return tr.dataset.intarget === '1';
    if (key === 'threads') return tr.dataset.threads !== '0';
    return has(tr.dataset.labels, key.slice(6));
  }
  function save() {   // the state goes into the URL hash, so a bookmark brings it back
    var p = new URLSearchParams();
    if (sel.sort.value !== 'priority') p.set('sort', sel.sort.value);
    if (sel.author.value) p.set('author', sel.author.value);
    if (sel.reviewer.value) p.set('reviewer', sel.reviewer.value);
    if (input.value) p.set('q', input.value);
    pressed().forEach(function (b) { p.append('f', b.dataset.filter); });
    var hash = p.toString();
    if (hash === location.hash.slice(1)) return;
    try { history.replaceState(null, '', hash ? '#' + hash : location.pathname + location.search); }
    catch (e) { location.replace('#' + hash); }
  }
  function apply() {
    var rows = Array.prototype.slice.call(tbody.rows), order = sel.sort.value;
    rows.sort(function (a, b) {
      if (order === 'updated') return b.dataset.updated - a.dataset.updated;
      if (order === 'due') {   // earliest milestone due date first, none last; then the usual order
        var x = a.dataset.due, y = b.dataset.due;
        if (x !== y) return !x ? 1 : !y ? -1 : x < y ? -1 : 1;
      }
      return a.dataset.rank - b.dataset.rank;
    });
    var q = input.value.toLowerCase(), au = sel.author.value, rv = sel.reviewer.value, keys = pressed();
    rows.forEach(function (tr) {
      tbody.appendChild(tr);
      tr.hidden = !((!q || tr.textContent.toLowerCase().indexOf(q) >= 0)
        && (!au || tr.dataset.author === au) && (!rv || has(tr.dataset.reviewers, rv))
        && keys.every(function (b) { return matches(tr, b.dataset.filter); }));
    });
    save();
  }
  function choose(select, value) {   // a value that is not in this snapshot falls back to the first
    select.value = value;
    if (select.selectedIndex < 0) select.selectedIndex = 0;
  }
  function restore() {
    var p = new URLSearchParams(location.hash.slice(1)), on = p.getAll('f');
    choose(sel.sort, p.get('sort') || 'priority');
    choose(sel.author, p.get('author') || '');
    choose(sel.reviewer, p.get('reviewer') || '');
    input.value = p.get('q') || '';
    chips.forEach(function (b) { b.setAttribute('aria-pressed', on.indexOf(b.dataset.filter) >= 0 ? 'true' : 'false'); });
    apply();
  }
  input.addEventListener('input', apply);
  [sel.sort, sel.author, sel.reviewer].forEach(function (s) { s.addEventListener('change', apply); });
  chips.forEach(function (b) {
    b.addEventListener('click', function () {
      b.setAttribute('aria-pressed', b.getAttribute('aria-pressed') === 'true' ? 'false' : 'true');
      apply();
    });
  });
  window.addEventListener('hashchange', restore);
  restore();
  var age = document.getElementById('age');
  if (age) {
    var then = new Date(age.dataset.fetched), hours = (Date.now() - then) / 36e5;
    var text = hours < 1 ? Math.max(1, Math.round(hours * 60)) + ' min ago'
             : hours < 48 ? Math.round(hours) + ' h ago' : Math.round(hours / 24) + ' days ago';
    age.textContent = 'read ' + text;
    if (hours > Number(age.dataset.staleHours)) age.classList.add('stale');
  }
})();
"""


def esc(text) -> str:
    return html.escape(str(text if text is not None else ""), quote=True)


def when(iso: str | None) -> str:
    if not iso:
        return ""
    try:
        return datetime.fromisoformat(iso.replace("Z", "+00:00")).astimezone().strftime("%Y-%m-%d %H:%M")
    except ValueError:
        return iso


def page(title: str, body: str, script: str = "") -> str:
    js = f"<script>{script}</script>" if script else ""
    return (f'<!doctype html>\n<html lang="en"><head><meta charset="utf-8">'
            f'<meta name="viewport" content="width=device-width, initial-scale=1">'
            f"<title>{esc(title)}</title><style>{CSS}</style></head>"
            f"<body><main>{body}</main>{js}</body></html>\n")


class Markdown:
    """Turns GitLab Markdown into safe HTML. `prefix` leads from the page to the
    snapshot folder ('' for index.html, '../' for mr/<iid>.html)."""

    INLINE = re.compile(r"`([^`\n]+)`|!\[([^\]\n]*)\]\(([^)\s]+)\)|\[([^\]\n]+)\]\(([^)\s]+)\)|\*\*([^*\n]+)\*\*")

    def __init__(self, snap: Snapshot, prefix: str):
        self.snap = snap
        self.prefix = prefix

    def url(self, raw: str) -> str | None:
        """A link target that is safe to put into href/src, or None."""
        if raw.startswith(("https://", "http://")):
            return raw
        if raw.startswith("/") and not raw.startswith("//") and self.snap.web_url:
            return "/".join(self.snap.web_url.split("/")[:3]) + raw   # https://host + /path
        return None

    def upload(self, raw: str) -> tuple[str, str | None, bool] | None:
        """For a link to this project's uploads: (file name, href, is local) - the copy in
        the snapshot when there is one, else the file on GitLab. None for other links."""
        m = UPLOAD_RE.fullmatch(raw)
        if not m or not safe_upload(m.group(1), m.group(2)):
            return None
        name = file_name(m.group(2))
        if keep_locally(name) and self.snap.upload_path(m.group(1), name).is_file():
            return name, f"{self.prefix}uploads/{m.group(1)}/{quote(name)}", True
        online = self.url(f"{self.snap.web_url}/uploads/{m.group(1)}/{quote(name)}") if self.snap.web_url else None
        return name, online, False

    def image(self, alt: str, raw: str) -> str:
        up = self.upload(raw)
        if up:
            name, href, local = up
            if local:
                return f'<a href="{esc(href)}"><img src="{esc(href)}" alt="{esc(alt)}"></a>'
            label = f"[image not in snapshot: {esc(name)}]"
            return f'<a href="{esc(href)}">{label}</a>' if href else label
        target = self.url(raw)
        return f'<a href="{esc(target)}">[image: {esc(alt or raw)}]</a>' if target else esc(f"![{alt}]({raw})")

    def inline(self, text: str) -> str:
        out, pos = [], 0
        for m in self.INLINE.finditer(text):
            out.append(esc(text[pos:m.start()]))
            code, img_alt, img_url, link_text, link_url, bold = m.groups()
            if code is not None:
                out.append(f"<code>{esc(code)}</code>")
            elif img_url is not None:
                out.append(self.image(img_alt, img_url))
            elif link_url is not None:
                up = self.upload(link_url)
                target = up[1] if up else self.url(link_url)
                out.append(f'<a href="{esc(target)}">{esc(link_text)}</a>' if target else esc(m.group(0)))
            else:
                out.append(f"<strong>{esc(bold)}</strong>")
            pos = m.end()
        out.append(esc(text[pos:]))
        return "".join(out)

    def block(self, text: str | None) -> str:
        if not text:
            return '<div class="md muted">(empty)</div>'
        parts = re.split(r"^```[^\n]*\n(.*?)^```[ \t]*$", text, flags=re.M | re.S)
        out = []
        for i, part in enumerate(parts):
            if i % 2:
                out.append(f"<pre><code>{esc(part.rstrip())}</code></pre>")
                continue
            lines = []
            for line in part.strip("\n").split("\n"):
                h = re.match(r"#{1,6}\s+(.*)", line)
                lines.append(f'<span class="md-h">{self.inline(h.group(1))}</span>' if h else self.inline(line))
            if any(line.strip() for line in lines):
                out.append(f'<div class="md">{chr(10).join(lines)}</div>')
        return "".join(out)


def pipeline_pill(mr: MergeRequest) -> str:
    p = mr.data.get("head_pipeline") or mr.data.get("pipeline")
    if not p:
        return '<span class="muted small">—</span>'
    status = p.get("status", "?")
    cls = {"success": "ok", "failed": "bad", "canceled": "warn", "running": "warn", "pending": "warn"}.get(status, "")
    return f'<span class="pill {cls}">{esc(status)}</span>'


def approval_text(mr: MergeRequest) -> tuple[str, str]:
    """(short text, css class) - 'unknown' when the snapshot has no approvals file."""
    a = mr.approvals
    if a is None:
        return "unknown", ""
    by = [str((x.get("user") or {}).get("username") or "?") for x in a.get("approved_by") or [] if x]
    left = a.get("approvals_left", 0) or 0
    if left == 0 and (by or a.get("approved")):
        return f"approved ({', '.join(by)})" if by else "approved", "ok"
    return (f"{len(by)}/{a.get('approvals_required', '?')}" + (f" ({', '.join(by)})" if by else "")), "warn"


def open_threads(mr: MergeRequest) -> int:
    return sum(1 for d in mr.discussions
               if any(n.get("resolvable") and not n.get("resolved") for n in d.get("notes", [])[:1]))


def users(items) -> str:
    return ", ".join(esc((u or {}).get("username", "")) for u in items or [])


def username(person) -> str:
    return esc((person or {}).get("username"))


def link(snap: Snapshot, raw, text: str) -> str:
    """A link to GitLab, only when the address is a plain http(s) URL."""
    target = Markdown(snap, "").url(raw or "")
    return f'<a href="{esc(target)}">{text}</a>' if target else ""


IN_TARGET = {"yes": ("yes", "ok"), "content": ("yes (squashed)", "ok"), "no": ("no", ""),
             "conflict": ("unclear (conflict)", "muted"), "unknown": ("?", "muted")}


def in_target_html(mr: MergeRequest) -> tuple[str, bool]:
    """Cell content and whether the MR's change is already merged somewhere."""
    st = mr.git_state
    if not st:
        return '<span class="muted">?</span>', False
    if st.get("target") in ("no", "conflict") and st.get("emergency") in ("yes", "content"):
        return f'<span class="pill warn">in {esc(st.get("emergency_branch"))}</span>', True
    text, cls = IN_TARGET.get(st.get("target"), ("?", "muted"))
    if cls == "muted":
        return f'<span class="muted">{text}</span>', False
    return (f'<span class="pill {cls}">{text}</span>' if cls else text), cls == "ok"


def updated_ts(mr: MergeRequest) -> float:
    try:
        return datetime.fromisoformat((mr.data.get("updated_at") or "").replace("Z", "+00:00")).timestamp()
    except ValueError:
        return 0.0


def mr_priority(mr: MergeRequest, priorities: dict[str, int]) -> int | None:
    """The smallest priority among the MR's labels, None when none of them has one."""
    return min((priorities[lb] for lb in mr.data.get("labels") or [] if lb in priorities), default=None)


def milestone(mr: MergeRequest) -> tuple[str, str]:
    """(title, due date as YYYY-MM-DD) of the MR's milestone; empty strings when absent."""
    m = mr.data.get("milestone") or {}
    return str(m.get("title") or ""), str(m.get("due_date") or "")


def sort_key(mr: MergeRequest, top_labels: list[str], priorities: dict[str, int] | None = None) -> tuple:
    """Non-drafts first; then the smallest label priority (MRs without a prioritized label
    last), or - for snapshots without label priorities - MRs with a top label first; then
    the earliest milestone due date (none last); then the most recently updated."""
    labels = mr.data.get("labels") or []
    if priorities is not None:
        prio = mr_priority(mr, priorities)
        rank = (prio is None, prio or 0)
    else:
        rank = (not any(lb in top_labels for lb in labels), 0)
    due = milestone(mr)[1]
    return (bool(mr.data.get("draft")), rank, (not due, due), -updated_ts(mr))


def chips_html(mrs: list[MergeRequest], priorities: dict[str, int] | None = None) -> str:
    """Filter chips; labels in GitLab's priority order, the rest by how often they occur."""
    counts: dict[str, int] = {}
    for mr in mrs:
        for lb in mr.data.get("labels") or []:
            counts[lb] = counts.get(lb, 0) + 1
    prio = priorities or {}
    order = sorted(counts.items(), key=lambda x: (x[0] not in prio, prio.get(x[0], 0), -x[1], x[0]))
    special = [("draft", "drafts"), ("intarget", "already merged"), ("threads", "open threads")]
    buttons = [f'<button type="button" class="chip" data-filter="{f}">{t}</button>' for f, t in special]
    buttons += [f'<button type="button" class="chip" data-filter="label:{esc(lb)}">{esc(lb)} '
                f'<span class="count">{n}</span></button>' for lb, n in order]
    return f'<div class="chips" role="group" aria-label="Filter">{"".join(buttons)}</div>'


def select_html(sid: str, label: str, options: list[tuple[str, str]]) -> str:
    opts = "".join(f'<option value="{esc(v)}">{esc(t)}</option>' for v, t in options)
    return f'<label for="{sid}">{esc(label)} <select id="{sid}">{opts}</select></label>'


def controls_html(snap: Snapshot) -> str:
    """Text filter, sort order, author and reviewer; the script keeps them in the URL hash."""
    authors = sorted({str((m.data.get("author") or {}).get("username") or "") for m in snap.mrs} - {""})
    reviewers = sorted({str((r or {}).get("username") or "") for m in snap.mrs
                        for r in m.data.get("reviewers") or []} - {""})
    first = "Label priority" if snap.label_priorities is not None else "Top labels"
    return ('<div class="controls">'
            '<input type="search" id="filter" placeholder="Filter: title, branch, person, label, milestone …" '
            'aria-label="Filter">'
            + select_html("sort", "Sort", [("priority", first), ("due", "Milestone due date"),
                                          ("updated", "Updated")])
            + select_html("author", "Author", [("", "anyone")] + [(a, a) for a in authors])
            + select_html("reviewer", "Reviewer", [("", "anyone")] + [(r, r) for r in reviewers])
            + "</div>")


def attempt_banner(snap: Snapshot, last: dict | None) -> str:
    """A warning on top when the newest fetch attempt is not the snapshot shown here
    and did not finish: the page would otherwise look current while it is not."""
    if not last or last.get("snapshot") == snap.path.name or last.get("status") in ("complete", "partial"):
        return ""
    what = {"aborted": "stopped before it finished", "unreachable": "could not reach GitLab"}[last["status"]]
    reason = f": {esc(last['reason'])}" if last.get("reason") else ""
    shown = when(snap.meta.get("fetched_at")) or snap.path.name
    return (f'<div class="panel attempt"><strong class="bad">The last attempt ({esc(when(last.get("time")))}) '
            f"{what}{reason}.</strong>"
            f'<div class="small">Shown here is the snapshot read {esc(shown)}. '
            "Check with: mr-export check</div></div>")


def render_index(snap: Snapshot, top_labels: list[str] | None = None, stale_after_hours: int = 3,
                 last_run: dict | None = None) -> str:
    top_labels = ["Approval ready"] if top_labels is None else top_labels
    md = Markdown(snap, "")
    rows = []
    prios = snap.label_priorities
    for rank, mr in enumerate(sorted(snap.mrs, key=lambda m: sort_key(m, top_labels, prios))):
        d = mr.data
        appr, appr_cls = approval_text(mr)
        labels = "".join(f'<span class="pill">{esc(lb)}</span>' for lb in d.get("labels") or [])
        draft = '<span class="pill warn">draft</span> ' if d.get("draft") else ""
        threads = open_threads(mr)
        threads_html = f'<span class="pill warn">{threads}</span>' if threads else "0"
        target_html, merged = in_target_html(mr)
        ms_title, due = milestone(mr)
        prio = mr_priority(mr, prios) if prios is not None else None
        reviewers = "|".join(str((r or {}).get("username") or "") for r in d.get("reviewers") or [])
        data = (f'data-iid="{mr.iid}" data-rank="{rank}" data-labels="{esc("|".join(d.get("labels") or []))}" '
                f'data-draft="{int(bool(d.get("draft")))}" data-intarget="{int(merged)}" data-threads="{threads}" '
                f'data-author="{username(d.get("author"))}" data-reviewers="{esc(reviewers)}" '
                f'data-prio="{"" if prio is None else prio}" data-due="{esc(due)}" '
                f'data-updated="{int(updated_ts(mr))}"')
        ms_html = (f'{esc(ms_title)}<div class="small muted">{esc(due)}</div>' if ms_title
                   else '<span class="muted">—</span>')
        rows.append(
            f'<tr {data}><td class="num"><a href="mr/{mr.iid}.html">!{mr.iid}</a></td>'
            f'<td>{draft}<a href="mr/{mr.iid}.html">{md.inline(d.get("title") or "")}</a>'
            f'<div class="small muted">{esc(d.get("source_branch"))} → {esc(d.get("target_branch"))}</div></td>'
            f'<td>{username(d.get("author"))}</td>'
            f'<td>{users(d.get("reviewers"))}</td>'
            f'<td>{labels}</td>'
            f'<td>{ms_html}</td>'
            f'<td><span class="pill {appr_cls}">{esc(appr)}</span></td>'
            f"<td>{pipeline_pill(mr)}</td>"
            f'<td class="intarget">{target_html}</td>'
            f'<td class="num">{threads_html}</td>'
            f'<td class="num small">{esc(when(d.get("updated_at"))[:10])}</td></tr>')
    meta = snap.meta
    fetched = meta.get("fetched_at")
    age = (f'<span id="age" data-fetched="{esc(fetched)}" data-stale-hours="{stale_after_hours}">'
           f"read {esc(when(fetched))}</span>") if fetched else f"snapshot {esc(snap.path.name)}"
    head = (f"<h1>Merge requests · {esc(meta.get('project', snap.path.name))}</h1>"
            f'<p class="muted small">{len(snap.mrs)} merge requests'
            + (f" with state {esc(meta['state'])}" if meta.get("state") else "")
            + f" · {age}"
            + (f" · {link(snap, snap.web_url + '/-/merge_requests', 'open in GitLab')}" if snap.web_url else "")
            + " · a snapshot: changes made on GitLab after the read are not in here</p>")
    failures = meta.get("failures") or []
    failed = len(meta.get("failed_iids") or [])
    missing = f" ({failed} of {meta.get('count', len(snap.mrs))} merge requests incomplete)" if failed else ""
    warn = (f'<div class="panel"><strong class="bad">Some data could not be read{missing}:</strong>'
            f'<div class="small">{"<br>".join(esc(f) for f in failures)}</div></div>') if failures else ""
    if snap.complete is False:
        warn = ('<div class="panel"><strong class="bad">This read did not finish.</strong>'
                '<div class="small">It was interrupted; merge requests without their own data show only '
                "what the list had. Run mr-export fetch again for a full snapshot.</div></div>") + warn
    table = ('<div class="tablewrap"><table><thead><tr><th>MR</th><th>Title · branches</th><th>Author</th>'
             "<th>Reviewers</th><th>Labels</th><th>Milestone</th><th>Approvals</th><th>Pipeline</th>"
             '<th title="Is the change already in the target branch on the server? Read from Git, not from labels.">In target</th>'
             "<th>Open threads</th>"
             f'<th>Updated</th></tr></thead><tbody>{"".join(rows)}</tbody></table></div>')
    if prios is None:
        warn += ('<p class="small muted">No label priorities in this snapshot: MRs with a label from '
                 "top_labels come first.</p>")
    warn = attempt_banner(snap, last_run) + warn
    return page(f"MRs {meta.get('project', '')}", head + warn + controls_html(snap) + chips_html(snap.mrs, prios) + table, FILTER_JS)


def milestone_text(mr: MergeRequest) -> str:
    title, due = milestone(mr)
    if not title:
        return "—"
    return esc(title) + (f' <span class="muted small">(due {esc(due)})</span>' if due else "")


def render_note(md: Markdown, note: dict) -> str:
    head = f'{username(note.get("author"))} · {esc(when(note.get("created_at")))}'
    return f'<div><div class="note-head">{head}</div>{md.block(note.get("body"))}</div>'


def position_text(note: dict) -> str:
    p = note.get("position") or {}
    path = p.get("new_path") or p.get("old_path")
    line = p.get("new_line") or p.get("old_line")
    return f"{path}:{line}" if path and line else (path or "")


def render_mr(snap: Snapshot, mr: MergeRequest) -> str:
    md = Markdown(snap, "../")
    d = mr.data
    target, iid = d.get("target_branch") or "dev", mr.iid
    appr, appr_cls = approval_text(mr)
    # branch names may hold shell characters; the head sha comes from GitLab: only plain hex is used
    local_base = shlex.quote(gitstate.head_ref(target))
    local_head = gitstate.mr_ref(iid)
    full_sha = d.get("sha") or ""
    full_sha = full_sha if re.fullmatch(r"[0-9a-f]{40}|[0-9a-f]{64}", full_sha) else ""
    sha = full_sha[:12]
    emergency = (mr.git_state or {}).get("emergency_branch")
    local_git = (f"git log --oneline {local_base}..{local_head}\n"
                 + (f"git log --oneline {shlex.quote(gitstate.head_ref(emergency))}..{local_head}\n"
                    if emergency else "")
                 + f"git diff {local_base}...{local_head}\n"
                 f"git switch -c mr-{iid} {local_head}")
    # the same refs as a run fetches them, so the commands above stay valid afterwards
    gitlab_git = ("git fetch origin "
                  + shlex.quote(f"+refs/heads/{target}:{gitstate.head_ref(target)}") + " "
                  + shlex.quote(f"+refs/merge-requests/{iid}/head:{local_head}"))
    source_note = (f" The last line makes a new branch <code>mr-{iid}</code> from the MR; a local branch "
                   f"<code>{esc(d.get('source_branch') or '')}</code> of yours may hold another state. The new "
                   "branch tracks nothing: these commands push nothing to anyone." )
    moved_note = (f" This page shows the MR at head <code>{esc(sha)}</code>; if <code>git rev-parse "
                  f"{esc(local_head)}</code> prints another commit, the MR changed after this snapshot "
                  f"(<code>git diff {esc(local_base)}...{esc(sha)}</code> is this page's state, if that commit "
                  "is still in the clone; the target branch may have moved as well)." if sha else "")
    target_read = mr.git_state is not None and (mr.git_state.get("target") or "unknown") != "unknown"
    if target_read:
        local_note = ("mr-export fetched these commits with Git (SSH, or HTTPS as the way out) into "
                      "<code>refs/mr-export/</code> of the clone it reads, so they work in that clone while GitLab "
                      "is down; your branches and <code>origin/*</code> stay as they are. Every successful run "
                      "moves these refs to the newest state, so they hold the state of the last run that read Git." + moved_note + source_note)
    else:
        local_note = ("<strong>This snapshot has no Git data for this merge request</strong> (Git was not read, or "
                      "its head or target branch was missing): these refs may be missing or older. "
                      f"<code>git rev-parse {esc(local_head)}</code> shows whether the ref exists, not whether it "
                      "is current." + moved_note + source_note)
    meta = (
        '<dl class="meta">'
        f"<dt>Branches</dt><dd><code>{esc(d.get('source_branch'))}</code> → <code>{esc(target)}</code></dd>"
        f"<dt>Author</dt><dd>{username(d.get('author'))}</dd>"
        f"<dt>Assignees</dt><dd>{users(d.get('assignees')) or '—'}</dd>"
        f"<dt>Reviewers</dt><dd>{users(d.get('reviewers')) or '—'}</dd>"
        f"<dt>Milestone</dt><dd>{milestone_text(mr)}</dd>"
        f"<dt>Labels</dt><dd>{''.join(f'<span class=pill>{esc(lb)}</span>' for lb in d.get('labels') or []) or '—'}</dd>"
        f'<dt>Approvals</dt><dd><span class="pill {appr_cls}">{esc(appr)}</span></dd>'
        f"<dt>Pipeline</dt><dd>{pipeline_pill(mr)}</dd>"
        f"<dt>Merge status</dt><dd>{esc(d.get('detailed_merge_status') or d.get('merge_status') or '—')}</dd>"
        f"<dt>Created · updated</dt><dd>{esc(when(d.get('created_at')))} · {esc(when(d.get('updated_at')))}</dd>"
        f"<dt>Head commit</dt><dd><code>{esc((d.get('sha') or '')[:12])}</code></dd>"
        "</dl>")
    threads, activity = [], []
    for disc in mr.discussions:
        notes = disc.get("notes", [])
        if not notes:
            continue
        if notes[0].get("system"):
            activity += [f'<div class="small"><span class="muted">{esc(when(n.get("created_at")))} · '
                         f'{username(n.get("author"))}</span> {md.inline(n.get("body") or "")}</div>'
                         for n in notes]
            continue
        first = notes[0]
        is_open = first.get("resolvable") and not first.get("resolved")
        state = ('<span class="pill warn">open</span>' if is_open
                 else '<span class="pill ok">resolved</span>' if first.get("resolvable") else "")
        where = position_text(first)
        where_html = f" <code>{esc(where)}</code>" if where else ""
        threads.append(f'<div class="thread{" open" if is_open else ""}"><div>{state}{where_html}</div>'
                       + "".join(render_note(md, n) for n in notes) + "</div>")
    diff_file = snap.path / "mr" / f"{iid}.diff"
    changes = (diffview.render_panel(diffview.parse(diff_file.read_text(encoding="utf-8")),
                                     f"git diff {local_base}...{full_sha or local_head}")
               if diff_file.is_file() else
               '<div class="panel"><h2>Changes</h2><p class="muted">No diff in this snapshot '
               "(Git over SSH was not read). Use the commands above.</p></div>")
    partial = snap.failed(iid) or (snap.complete is False and mr.approvals is None)
    warn = ('<div class="panel"><strong class="bad">Not all data of this merge request could be read.</strong>'
            '<div class="small">Threads or approvals may be missing; see the top of the overview.</div></div>'
            if partial else "")
    body = (
        f'<p class="small"><a href="../index.html">← all merge requests</a>'
        + (f" · {link(snap, d.get('web_url'), 'open in GitLab')}" if d.get("web_url") else "") + "</p>"
        f"<h1>!{iid} {md.inline(d.get('title') or '')}</h1>{warn}"
        f'<div class="panel">{meta}</div>'
        f'<div class="panel"><h2>Look at the code without GitLab</h2><pre><code>{esc(local_git)}</code></pre>'
        f'<p class="small muted">{local_note} The three dots in <code>git diff</code> show only what the MR '
        "changes since it branched off.</p>"
        '<p class="small">When GitLab answers again, this fetches the newest state of the same refs; then run '
        f'the commands above:</p><pre><code>{esc(gitlab_git)}</code></pre>'
        "</div>"
        f"{changes}"
        f'<div class="panel"><h2>Description</h2>{md.block(d.get("description"))}</div>'
        f'<div class="panel"><h2>Threads ({len(threads)})</h2>'
        + ("".join(threads) or '<p class="muted">No comments.</p>') + "</div>"
        + (f'<details class="panel"><summary>Activity ({len(activity)})</summary>{"".join(activity)}</details>'
           if activity else ""))
    return page(f"!{iid} {d.get('title') or ''}", body)


def render(snap: Snapshot, top_labels: list[str] | None = None, stale_after_hours: int = 3) -> Path:
    """Writes index.html and mr/<iid>.html into the snapshot; returns index.html."""
    (snap.path / "mr").mkdir(exist_ok=True)
    for mr in snap.mrs:
        (snap.path / "mr" / f"{mr.iid}.html").write_text(render_mr(snap, mr), encoding="utf-8")
    index = snap.path / "index.html"
    last_run = lastrun.read(snap.path.parent)   # <out_dir>/<repo>/last-run.json, when there is one
    index.write_text(render_index(snap, top_labels, stale_after_hours, last_run), encoding="utf-8")
    return index
