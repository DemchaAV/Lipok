"""lipok_hub_report.py - the resource hub's report page. Run with
`python -I lipok_hub_report.py --html --out FILE [--days N] [--json]`.

It reads the hub's files under <LIPOK_HOME>/hub/ (LIPOK_HOME is the environment variable, else
~/.lipok) and writes one static HTML page; it writes nothing else, starts no process and never
changes a hub file.
  ledger   hub/ledger/*.json: the jobs and reservations running now (every entry, whatever --days)
  history  hub/history/YYYY-MM.jsonl: one line per ended run (lipok_hub.py, "history"), kept when
           it ended (or, without an end, started) within the last N days; a line is in the file
           of the month its run started, so the month before the window is read too
  samples  hub/samples/YYYY-MM-DD.jsonl: machine samples (lipok_hub.py, "sample"), kept when
           their t is within the last N days
Records are read as schema 1; a record without "schema" (the first sampler wrote none) is read
the same way, a record with another schema is skipped, unknown fields are ignored. A line that is
not a JSON object and a file that cannot be read are skipped and counted in the page's notes; a
value of the wrong type is read as missing. None of them stops the report.

Sections, each saying "no data" when its source is empty:
  jobs      running from the ledger; recent runs from the history; runs by repo and class
  waits     wait_s and duration_s per class: p50 and p90 (nearest rank)
  failures  runs whose verdict is not PASS, by verdict and reason, and the latest of them
  drift     per class and job, ad hoc runs (adhoc: true) left out: the declared ws_gb and commit_gb (a ledger entry's own vector for
            that repo and job where one exists, else the class preset of lipok_hub.CLASSES,
            imported by path from this folder) against the measured peak_ws and peak_commit;
            without lipok_hub.py the declared side reads "no class weights"
  mcp       from the samples' processes section (hub sample --processes): the programs that can
            launch an MCP server (package runners, script hosts, container clients). Samples keep
            process names only, so a server is not told apart from another process of the same
            program
  pressure  commit total against its limit and physical memory available, over time; the chart
            is downsampled to at most MAX_POINTS points (each keeps its bucket's extremes)

The page is self-contained: inline CSS and inline SVG, light and dark by prefers-color-scheme, no
script, font or network request (its Content-Security-Policy forbids them); every value taken
from the files is HTML-escaped.

Options: --html writes the page to --out FILE (both or neither); --json prints the computed record
as one JSON line; at least one of them. --days N (1..DAYS_MAX, default DAYS).

Exit codes (Lipok's): 0 done, 1 the page could not be written, 2 usage, 3 nothing to report (no
ledger entry, history line or sample in range: `NOTHING TO REPORT ...`, no file written),
4 refused (--out is a folder, or inside the hub folder). Last line: `REPORT <path>` with --html,
else the JSON record.
"""
import html
import importlib.util
import json
import math
import os
import pathlib
import re
import sys
from datetime import datetime, timedelta, timezone

DAYS = 30
DAYS_MAX = 3660
MAX_POINTS = 360        # chart points after downsampling
RECENT_ROWS = 50        # recent runs listed
FAILED_ROWS = 20        # latest failed runs listed
TABLE_ROWS = 60         # rows of any other table
MCP_ROWS = 15
GB = 1024 ** 3
UNDER = 0.5             # measured below this share of the declared weight reads "under"
HISTORY_NAME = re.compile(r"(\d{4})-(\d{2})\.jsonl")
SAMPLES_NAME = re.compile(r"(\d{4})-(\d{2})-(\d{2})\.jsonl")
# lipok_hub.py's MCP launchers (RUNNERS, SUB_RUNNERS, CONTAINER_CLIENTS, SCRIPT_HOSTS), used
# when that module cannot be loaded.
MCP_HOSTS = re.compile(r"^(?:npx|pnpx|bunx|uvx|npm|pnpm|yarn|bun|pipx|uv|docker|podman|node|nodejs"
                       r"|deno|python[\d.]*)$")


class Usage(Exception):
    pass


# --- reading -------------------------------------------------------------------------------------

def lipok_home():
    """<LIPOK_HOME>, resolved as lipok.py resolves it."""
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def load_hub():
    """lipok_hub.py from this folder, loaded by path (-I leaves this folder off sys.path), or the
    reason it could not be. Importing it has no side effects (its docstring says so); no bytecode
    is written beside it."""
    path = pathlib.Path(os.path.abspath(__file__)).parent / "lipok_hub.py"
    keep = sys.dont_write_bytecode
    try:
        spec = importlib.util.spec_from_file_location("lipok_hub", path)
        if spec is None or spec.loader is None:
            return None, f"{path.name} not found"
        mod = importlib.util.module_from_spec(spec)
        sys.dont_write_bytecode = True
        spec.loader.exec_module(mod)
        if not isinstance(getattr(mod, "CLASSES", None), dict):
            return None, f"{path.name} has no CLASSES"
        return mod, None
    except Exception as e:   # a missing or broken file degrades the drift section, nothing more
        return None, f"{path.name} could not be loaded ({type(e).__name__})"
    finally:
        sys.dont_write_bytecode = keep


def when(v):
    """An ISO time from the files as epoch seconds, or None."""
    if not isinstance(v, str) or not v:
        return None
    try:
        d = datetime.fromisoformat(v[:-1] + "+00:00" if v.endswith("Z") else v)
    except ValueError:
        return None
    if d.tzinfo is None:
        d = d.replace(tzinfo=timezone.utc)
    try:
        return d.timestamp()
    except (OverflowError, OSError, ValueError):
        return None


def iso(epoch):
    return datetime.fromtimestamp(epoch, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def schema1(rec):
    """A record of schema 1, or of none (the first sampler wrote none); true and 1.0 are not 1."""
    s = rec.get("schema", 1)
    return type(s) is int and s == 1


def num(v):
    """A finite number from the files, or None (booleans and strings are not numbers)."""
    if isinstance(v, bool) or not isinstance(v, (int, float)):
        return None
    try:
        return v if math.isfinite(v) else None
    except OverflowError:   # an integer too large for a float
        return None


def word(v):
    """A short text value from the files, or None."""
    if v is None or isinstance(v, (dict, list)):
        return None
    return str(v)


def read_jsonl(path, notes):
    """The JSON objects of a .jsonl file, one per line, schema 1 or none; the rest is counted."""
    out, bad, other = [], 0, 0
    try:
        with open(path, encoding="utf-8", errors="replace") as f:
            for line in f:
                line = line.strip().lstrip("﻿")
                if not line:
                    continue
                try:
                    rec = json.loads(line)
                except (ValueError, RecursionError):   # RecursionError: nesting too deep
                    bad += 1
                    continue
                if not isinstance(rec, dict):
                    bad += 1
                elif not schema1(rec):
                    other += 1
                else:
                    out.append(rec)
    except OSError as e:
        notes.append(f"{path.parent.name}/{path.name}: cannot be read ({type(e).__name__})")
        return []
    if bad:
        notes.append(f"{path.parent.name}/{path.name}: {bad} unreadable line(s) skipped")
    if other:
        notes.append(f"{path.parent.name}/{path.name}: {other} record(s) of another schema skipped")
    return out


def _files(folder, pattern, notes):
    try:
        names = sorted(p.name for p in folder.iterdir()) if folder.is_dir() else []
    except OSError as e:
        notes.append(f"{folder.name}/: cannot be listed ({type(e).__name__})")
        return []
    return [(folder / n, m) for n in names for m in [pattern.fullmatch(n)] if m]


def load(home, since, until):
    """{ledger, unreadable, history, samples, notes} from <home>/hub, the history and samples
    limited to `since` .. `until` (epoch seconds; a time past `until` is a clock or file error)."""
    hub, notes = home / "hub", []
    ledger, unreadable = [], []
    for p, _ in _files(hub / "ledger", re.compile(r".+\.json"), notes):
        try:
            rec = json.loads(p.read_text(encoding="utf-8-sig"))
        except (OSError, ValueError, RecursionError):
            rec = None
        if isinstance(rec, dict) and schema1(rec):
            ledger.append(rec)
        else:
            unreadable.append(p.name[:-5])
    first = datetime.fromtimestamp(since, timezone.utc)
    # a history line is in the file of the month its run started: a run that ended in the window
    # may have started in the month before it
    before = (first.year, first.month - 1) if first.month > 1 else (first.year - 1, 12)
    history = []
    for p, m in _files(hub / "history", HISTORY_NAME, notes):
        if (int(m[1]), int(m[2])) < before:
            continue
        for r in read_jsonl(p, notes):
            t = when(r.get("ended")) or when(r.get("started"))
            if t is not None and since <= t <= until:
                history.append(r)
    samples = []
    for p, m in _files(hub / "samples", SAMPLES_NAME, notes):
        if (int(m[1]), int(m[2]), int(m[3])) < (first.year, first.month, first.day):
            continue
        for r in read_jsonl(p, notes):
            t = when(r.get("t"))
            if t is not None and since <= t <= until:
                r["_t"] = t
                samples.append(r)
    history.sort(key=lambda r: when(r.get("ended")) or when(r.get("started")) or 0)
    samples.sort(key=lambda r: r["_t"])
    return {"ledger": ledger, "unreadable": unreadable, "history": history, "samples": samples,
            "notes": notes}


# --- sections ------------------------------------------------------------------------------------

def pct(values, p):
    """The p-th percentile by nearest rank, or None."""
    v = sorted(values)
    return v[max(0, math.ceil(p / 100 * len(v)) - 1)] if v else None


def _cls(r):
    return word(r.get("class")) or "?"


def jobs_section(ledger, unreadable, history, now):
    running = []
    for e in ledger:
        kind = ("reservation" if e.get("reservation") is True
                else "admitted" if e.get("admitted") is True else "record-only")
        hb = when(e.get("heartbeat"))
        running.append({"job": word(e.get("job")), "repo": word(e.get("repo")),
                        "job_name": word(e.get("job_name")), "class": word(e.get("class")),
                        "kind": kind, "holder": word(e.get("holder")),
                        "started": word(e.get("started")),
                        "heartbeat_age_s": None if hb is None else max(0, int(now - hb))})
    running.sort(key=lambda r: r["started"] or "")
    recent = [{k: (num(r.get(k)) if k in ("duration_s", "wait_s", "exit") else word(r.get(k)))
               for k in ("job", "repo", "job_name", "class", "ended", "duration_s", "wait_s",
                         "verdict", "reason", "exit")}
              for r in reversed(history[-RECENT_ROWS:])]
    for row, r in zip(recent, reversed(history[-RECENT_ROWS:])):
        row["adhoc"], row["recovered"] = r.get("adhoc") is True, r.get("recovered") is True
    groups = {}
    for r in history:
        g = groups.setdefault((word(r.get("repo")) or "?", _cls(r)),
                              {"runs": 0, "pass": 0, "failed": 0, "duration_s": 0})
        g["runs"] += 1
        g["pass" if r.get("verdict") == "PASS" else "failed"] += 1
        g["duration_s"] += num(r.get("duration_s")) or 0
    by = [dict(repo=k[0], **{"class": k[1]}, **v) for k, v in sorted(groups.items())]
    return {"empty": not (ledger or unreadable or history), "running": running,
            "unreadable": unreadable, "runs": len(history), "recent": recent,
            "by_repo_class": by[:TABLE_ROWS], "groups": len(by)}


def waits_section(history):
    per = {}
    for r in history:
        w = per.setdefault(_cls(r), {"wait": [], "duration": []})
        for key, field in (("wait", "wait_s"), ("duration", "duration_s")):
            v = num(r.get(field))
            if v is not None:
                w[key].append(v)
    rows = [{"class": c, "runs": sum(1 for r in history if _cls(r) == c),
             "wait_p50": pct(w["wait"], 50), "wait_p90": pct(w["wait"], 90),
             "duration_p50": pct(w["duration"], 50), "duration_p90": pct(w["duration"], 90)}
            for c, w in sorted(per.items())]
    return {"empty": not history, "classes": rows}


def failures_section(history):
    failed = [r for r in history if r.get("verdict") != "PASS"]
    counts = {}
    for r in failed:
        key = (word(r.get("verdict")) or "?", word(r.get("reason")) or "?")
        counts[key] = counts.get(key, 0) + 1
    by = [{"verdict": k[0], "reason": k[1], "runs": n}
          for k, n in sorted(counts.items(), key=lambda kv: (-kv[1], kv[0]))]
    latest = [{"job": word(r.get("job")), "repo": word(r.get("repo")),
               "job_name": word(r.get("job_name")), "class": word(r.get("class")),
               "ended": word(r.get("ended")), "verdict": word(r.get("verdict")),
               "reason": word(r.get("reason")), "exit": num(r.get("exit"))}
              for r in reversed(failed[-FAILED_ROWS:])]
    return {"empty": not history, "runs": len(history), "failed": len(failed),
            "by_reason": by[:TABLE_ROWS], "latest": latest}


def drift_section(history, ledger, classes, reason):
    """Declared against measured weight per (class, repo, job). classes None: reason says why."""
    own = {}
    for e in ledger:   # a job's own vector, where its ledger entry carries one
        if isinstance(e.get("vector"), dict):
            own[(word(e.get("repo")), word(e.get("job_name")))] = e["vector"]
    groups, adhoc = {}, 0
    for r in history:
        if r.get("adhoc") is True:   # another command than the job's own: not its weight
            adhoc += 1
            continue
        key = (_cls(r), word(r.get("repo")) or "?", word(r.get("job_name")) or "?")
        g = groups.setdefault(key, {"runs": 0, "ws": [], "commit": []})
        g["runs"] += 1
        for k, field in (("ws", "peak_ws"), ("commit", "peak_commit")):
            v = num(r.get(field))
            if v is not None:
                g[k].append(v)
    rows = []
    for (c, repo, job), g in sorted(groups.items()):
        vec, source = own.get((repo, job)), "job"
        if vec is None:
            vec = classes.get(c) if classes is not None else None
            source = "class" if vec is not None else None
        row = {"class": c, "repo": repo, "job_name": job, "runs": g["runs"], "declared": source}
        for k, field in (("ws", "ws_gb"), ("commit", "commit_gb")):
            declared = num(vec.get(field)) if isinstance(vec, dict) else None
            measured = max(g[k]) / GB if g[k] else None
            row[f"{field}_declared"], row[f"{field}_measured"] = declared, measured
            row[f"{field}_state"] = (None if declared is None or measured is None or declared <= 0
                                     else "over" if measured > declared
                                     else "under" if measured < UNDER * declared else "ok")
        rows.append(row)
    rows.sort(key=lambda r: (r["ws_gb_state"] != "over" and r["commit_gb_state"] != "over",
                             r["class"], r["repo"], r["job_name"]))
    return {"empty": not history, "weights": None if classes is None else "lipok_hub.CLASSES",
            "no_weights": reason, "adhoc_skipped": adhoc, "rows": rows[:TABLE_ROWS],
            "groups": len(rows)}


def _prog(path):
    """lipok_hub.prog's rule: the bare name, lower-case, without .exe/.cmd/.bat/.com/.ps1."""
    base = re.split(r"[\\/]", path or "")[-1].lower()
    stem, dot, ext = base.rpartition(".")
    return stem if dot and ext in ("exe", "cmd", "bat", "com", "ps1") else base


def mcp_hosts(hub):
    """(prog, is_host): lipok_hub.py's launcher sets where it has them all, else MCP_HOSTS."""
    try:
        runners = set(hub.RUNNERS) | set(hub.SUB_RUNNERS) | set(hub.CONTAINER_CLIENTS) | {"uv"}
        scripts, prog = hub.SCRIPT_HOSTS, hub.prog
        return prog, lambda n: n in runners or bool(scripts.match(n))
    except (AttributeError, TypeError):
        return _prog, lambda n: bool(MCP_HOSTS.match(n))


def mcp_section(samples, hub):
    prog, is_host = mcp_hosts(hub)
    seen, per = 0, {}
    for s in samples:
        p = s.get("processes")
        if not isinstance(p, dict) or p.get("available") is False:
            continue
        rows = [x for k in ("by_ws", "by_commit") if isinstance(p.get(k), list)
                for x in p[k] if isinstance(x, dict)]
        if not rows and not isinstance(p.get("by_ws"), list):
            continue
        seen += 1
        here, keys = {}, set()
        for x in rows:   # a process may be in both rankings: once per pid (or per row without one)
            name = prog(word(x.get("name")) or "")
            pid, ws = x.get("pid"), num(x.get("private_ws"))
            ws = num(x.get("ws")) if ws is None else ws
            key = pid if type(pid) is int else ("row", name, ws, num(x.get("commit")))
            if not is_host(name) or key in keys:
                continue
            keys.add(key)
            h = here.setdefault(name, {"n": 0, "ws": 0, "commit": 0})
            h["n"] += 1
            h["ws"] += ws or 0
            h["commit"] += num(x.get("commit")) or 0
        for name, h in here.items():
            a = per.setdefault(name, {"samples": 0, "n": [], "ws": [], "commit": []})
            a["samples"] += 1
            for k in ("n", "ws", "commit"):
                a[k].append(h[k])
    rows = [{"program": name, "samples": a["samples"], "instances_max": max(a["n"]),
             "ws_max": max(a["ws"]), "ws_p50": pct(a["ws"], 50), "commit_max": max(a["commit"])}
            for name, a in per.items()]
    rows.sort(key=lambda r: (-r["ws_max"], r["program"]))
    return {"empty": seen == 0, "samples": len(samples), "with_processes": seen,
            "programs": rows[:MCP_ROWS]}


def _section(s, key):
    v = s.get(key)
    return v if isinstance(v, dict) and v.get("available") is not False else {}


def downsample(points, limit=MAX_POINTS):
    """At most `limit` points: each bucket keeps its first time, the highest commit and limit and
    the lowest physical memory available, so a short peak survives."""
    if len(points) <= limit:
        return points
    out, size = [], len(points) / limit
    for i in range(limit):
        b = points[int(i * size):int((i + 1) * size)] or [points[min(int(i * size), len(points) - 1)]]
        pick = lambda k, f: f([p[k] for p in b if p[k] is not None], default=None)   # noqa: E731
        out.append({"t": b[0]["t"], "commit": pick("commit", max), "limit": pick("limit", max),
                    "available": pick("available", min), "total": pick("total", max)})
    return out


def pressure_section(samples):
    points = []
    for s in samples:
        c, m = _section(s, "commit"), _section(s, "memory")
        p = {"t": s["_t"], "commit": num(c.get("total")), "limit": num(c.get("limit")),
             "available": num(m.get("physical_available")), "total": num(m.get("physical_total"))}
        if p["commit"] is not None or p["available"] is not None:
            points.append(p)
    if not points:
        return {"empty": True, "samples": len(samples)}
    commits = [p["commit"] for p in points if p["commit"] is not None]
    pcts = [p["commit"] / p["limit"] for p in points if p["commit"] is not None and p["limit"]]
    avail = [p["available"] for p in points if p["available"] is not None]
    totals = [p["total"] for p in points if p["total"] is not None]
    return {"empty": False, "samples": len(samples), "points_read": len(points),
            "first": iso(points[0]["t"]), "last": iso(points[-1]["t"]),
            "commit_peak": max(commits, default=None),
            "commit_pct_peak": max(pcts, default=None),
            "available_min": min(avail, default=None),
            "physical_total": totals[-1] if totals else None,
            "points": downsample(points)}


def build(home, days, now):
    since = now - days * 86400
    d = load(home, since, now + 86400)
    hub, reason = load_hub()
    rec = {"schema": 1, "t": iso(now), "days": days, "since": iso(since),
           "sources": {"ledger": len(d["ledger"]) + len(d["unreadable"]),
                       "history": len(d["history"]), "samples": len(d["samples"])},
           "notes": d["notes"],
           "jobs": jobs_section(d["ledger"], d["unreadable"], d["history"], now),
           "waits": waits_section(d["history"]),
           "failures": failures_section(d["history"]),
           "drift": drift_section(d["history"], d["ledger"],
                                  hub.CLASSES if hub is not None else None, reason),
           "mcp": mcp_section(d["samples"], hub),
           "pressure": pressure_section(d["samples"])}
    return rec


# --- the page ------------------------------------------------------------------------------------

def esc(v):
    """HTML-escaped text; a lone surrogate (a non-UTF-8 name on POSIX) becomes "?"."""
    text = "" if v is None else str(v)
    return html.escape(text.encode("utf-8", "replace").decode("utf-8"), quote=True)


def gb(v):
    return "-" if v is None else f"{v / GB:.2f}"


def gbs(v):   # a value already in GB
    return "-" if v is None else f"{v:g}" if isinstance(v, int) else f"{v:.2f}"


def secs(v):
    if v is None:
        return "-"
    v = int(round(v))
    return f"{v}s" if v < 120 else f"{v // 60}m{v % 60:02d}s" if v < 7200 else f"{v // 3600}h{v % 3600 // 60:02d}m"


def table(headers, rows):
    """A table; a cell given as (value, css class) gets that class when the class is not empty."""
    def cell(c):
        if isinstance(c, tuple) and c[1]:
            return f'<td class="{esc(c[1])}">{esc(c[0])}</td>'
        return f"<td>{esc(c[0] if isinstance(c, tuple) else c)}</td>"
    head = "".join(f"<th>{esc(h)}</th>" for h in headers)
    body = "".join("<tr>" + "".join(cell(c) for c in r) + "</tr>" for r in rows)
    return (f'<div class="scroll"><table><thead><tr>{head}</tr></thead>'
            f"<tbody>{body}</tbody></table></div>")


def nodata(why):
    return f'<p class="nodata">no data: {esc(why)}</p>'


def more(shown, total, what):
    return f'<p class="muted">{esc(shown)} of {esc(total)} {esc(what)} shown</p>' if total > shown else ""


def chart(points, series, title):
    """An inline SVG line chart of `series` [(key, label, css class)] over points' t, in GB."""
    w, h, left, bottom, pad = 720, 220, 52, 26, 8
    xs = [p["t"] for p in points]
    vals = [p[k] for p in points for k, _, _ in series if p[k] is not None]
    if not vals:
        return ""
    t0, t1 = xs[0], xs[-1] if xs[-1] > xs[0] else xs[0] + 1
    vmax = max(vals) / GB * 1.05 or 1
    x = lambda t: left + (t - t0) / (t1 - t0) * (w - left - pad)   # noqa: E731
    y = lambda v: pad + (1 - v / GB / vmax) * (h - pad - bottom)   # noqa: E731
    out = [f'<svg viewBox="0 0 {w} {h}" role="img" aria-label="{esc(title)}">']
    for i in range(5):
        v = vmax * i / 4
        yy = pad + (1 - i / 4) * (h - pad - bottom)
        out.append(f'<line class="grid" x1="{left}" x2="{w - pad}" y1="{yy:.1f}" y2="{yy:.1f}"/>'
                   f'<text class="axis" x="{left - 6}" y="{yy + 4:.1f}" text-anchor="end">{v:.0f}</text>')
    out.append(f'<text class="axis" x="{left}" y="{h - 6}">{esc(iso(t0)[:16])}</text>'
               f'<text class="axis" x="{w - pad}" y="{h - 6}" text-anchor="end">{esc(iso(t1)[:16])}</text>')
    for k, label, css in series:
        segs, cur = [], []
        for p in points:   # a missing value breaks the line
            if p[k] is None:
                if cur:
                    segs.append(cur)
                cur = []
            else:
                cur.append(f"{x(p['t']):.1f},{y(p[k]):.1f}")
        if cur:
            segs.append(cur)
        out += [f'<polyline class="{css}" points="{" ".join(s)}"/>' for s in segs]
    out.append("</svg>")
    legend = "".join(f'<span class="key {css}">{esc(label)}</span>' for _, label, css in series)
    return f'<figure><figcaption>{esc(title)} (GB) {legend}</figcaption>{"".join(out)}</figure>'


CSS = """
:root{--bg:#ffffff;--fg:#1c2128;--muted:#5d6672;--line:#d8dde3;--head:#f3f5f7;--c1:#2463d1;
--c2:#a3361f;--c3:#127a5b;--c4:#7a4fc4;--bad:#b42318;--warn:#a15c07;--ok:#127a5b}
@media (prefers-color-scheme: dark){:root{--bg:#121519;--fg:#e4e7eb;--muted:#9aa3ad;
--line:#2d333b;--head:#1b2027;--c1:#6ea2ff;--c2:#f0876e;--c3:#4fc79f;--c4:#b99cf2;--bad:#ff8a7a;
--warn:#f0b35a;--ok:#4fc79f}}
*{box-sizing:border-box}
body{margin:0;background:var(--bg);color:var(--fg);font:14px/1.45 system-ui,-apple-system,
"Segoe UI",Roboto,sans-serif}
main{max-width:1100px;margin:0 auto;padding:16px}
h1{font-size:22px;margin:8px 0 2px}h2{font-size:17px;margin:28px 0 8px;padding-top:12px;
border-top:1px solid var(--line)}h3{font-size:14px;margin:16px 0 6px}
.muted,.nodata{color:var(--muted)}.nodata{font-style:italic}
.scroll{overflow-x:auto}
table{border-collapse:collapse;width:100%;font-variant-numeric:tabular-nums}
th,td{text-align:left;padding:4px 8px;border-bottom:1px solid var(--line);white-space:nowrap}
th{background:var(--head);font-weight:600}
td.bad{color:var(--bad);font-weight:600}td.warn{color:var(--warn)}td.ok{color:var(--ok)}
.stats{display:flex;flex-wrap:wrap;gap:8px 24px;margin:6px 0}.stats b{font-weight:600}
figure{margin:10px 0}figcaption{color:var(--muted);margin-bottom:4px}
svg{width:100%;height:auto;display:block}
.grid{stroke:var(--line);stroke-width:1}.axis{fill:var(--muted);font-size:11px}
polyline{fill:none;stroke-width:1.6}
.s1{stroke:var(--c1)}.s2{stroke:var(--c2);stroke-dasharray:5 4}.s3{stroke:var(--c3)}
.s4{stroke:var(--c4);stroke-dasharray:5 4}
.key{margin-left:12px}.key::before{content:"";display:inline-block;width:14px;height:3px;
margin-right:5px;vertical-align:middle;background:currentColor}
.key.s1{color:var(--c1)}.key.s2{color:var(--c2)}.key.s3{color:var(--c3)}.key.s4{color:var(--c4)}
ul.notes{color:var(--muted);margin:4px 0;padding-left:20px}
"""

STATE = {"over": "bad", "under": "warn", "ok": "ok"}


def render(rec):
    j, w, f, d, m, p = (rec[k] for k in ("jobs", "waits", "failures", "drift", "mcp", "pressure"))
    s = rec["sources"]
    out = [f"<h1>Resource hub report</h1><p class=\"muted\">{esc(rec['since'])} to {esc(rec['t'])}"
           f" ({esc(rec['days'])} days): {esc(s['ledger'])} ledger entries, {esc(s['history'])}"
           f" history lines, {esc(s['samples'])} samples</p>"]
    if rec["notes"]:
        out.append('<ul class="notes">' + "".join(f"<li>{esc(n)}</li>" for n in rec["notes"][:TABLE_ROWS])
                   + "</ul>" + more(min(len(rec["notes"]), TABLE_ROWS), len(rec["notes"]), "notes"))

    out.append("<h2>Jobs</h2>")
    if j["empty"]:
        out.append(nodata("no ledger entry and no history line in range"))
    else:
        out.append("<h3>Running</h3>")
        if j["running"] or j["unreadable"]:
            rows = [(r["job"], r["repo"], r["job_name"] if r["kind"] != "reservation" else r["holder"],
                     r["class"], r["kind"], r["started"], secs(r["heartbeat_age_s"]))
                    for r in j["running"][:TABLE_ROWS]]
            rows += [(u, "", "", "", ("unreadable", "bad"), "", "") for u in j["unreadable"]]
            out.append(table(["job", "repo", "job / holder", "class", "kind", "started",
                              "heartbeat age"], rows))
            out.append(more(min(len(j["running"]), TABLE_ROWS), len(j["running"]), "running entries"))
        else:
            out.append(nodata("the ledger is empty"))
        out.append("<h3>By repo and class</h3>")
        if j["by_repo_class"]:
            out.append(table(["repo", "class", "runs", "pass", "failed", "total duration"],
                             [(r["repo"], r["class"], r["runs"], r["pass"],
                               (r["failed"], "bad") if r["failed"] else 0, secs(r["duration_s"]))
                              for r in j["by_repo_class"]]))
            out.append(more(len(j["by_repo_class"]), j["groups"], "groups"))
        else:
            out.append(nodata("no history line in range"))
        out.append("<h3>Recent runs</h3>")
        if j["recent"]:
            out.append(table(["ended", "repo", "job", "class", "verdict", "reason", "exit",
                              "wait", "duration", "id"],
                             [(r["ended"], r["repo"], (r["job_name"] or "")
                               + (" (ad hoc)" if r["adhoc"] else "")
                               + (" (recovered)" if r["recovered"] else ""), r["class"],
                               (r["verdict"], "ok" if r["verdict"] == "PASS" else "bad"),
                               r["reason"], r["exit"], secs(r["wait_s"]), secs(r["duration_s"]),
                               r["job"]) for r in j["recent"]]))
            out.append(more(len(j["recent"]), j["runs"], "runs"))
        else:
            out.append(nodata("no history line in range"))

    out.append("<h2>Waits and durations per class</h2>")
    if w["empty"]:
        out.append(nodata("no history line in range"))
    else:
        out.append(table(["class", "runs", "wait p50", "wait p90", "duration p50", "duration p90"],
                         [(r["class"], r["runs"], secs(r["wait_p50"]), secs(r["wait_p90"]),
                           secs(r["duration_p50"]), secs(r["duration_p90"])) for r in w["classes"]]))

    out.append("<h2>Failures</h2>")
    if f["empty"]:
        out.append(nodata("no history line in range"))
    elif not f["failed"]:
        out.append(f'<p>no failed run in {esc(f["runs"])} runs</p>')
    else:
        out.append(f'<p>{esc(f["failed"])} of {esc(f["runs"])} runs did not pass</p>')
        out.append(table(["verdict", "end reason", "runs"],
                         [(r["verdict"], r["reason"], r["runs"]) for r in f["by_reason"]]))
        out.append("<h3>Latest</h3>")
        out.append(table(["ended", "repo", "job", "class", "verdict", "reason", "exit", "id"],
                         [(r["ended"], r["repo"], r["job_name"], r["class"], (r["verdict"], "bad"),
                           r["reason"], r["exit"], r["job"]) for r in f["latest"]]))

    out.append("<h2>Weight drift</h2>")
    if d["empty"]:
        out.append(nodata("no history line in range"))
    else:
        if d["weights"] is None:
            out.append(f'<p class="nodata">no class weights: {esc(d["no_weights"])}</p>')
        out.append('<p class="muted">declared: the job\'s own vector from its ledger entry, else its'
                   " class preset; measured: the highest peak over its runs; over = measured above"
                   f" declared, under = below {UNDER:.0%} of it; ad hoc runs (another command than"
                   f" the job's own) are left out: {d['adhoc_skipped']}</p>")
        out.append(table(["class", "repo", "job", "runs", "declared from", "ws GB declared",
                          "ws GB peak", "commit GB declared", "commit GB peak"],
                         [(r["class"], r["repo"], r["job_name"], r["runs"], r["declared"] or "-",
                           gbs(r["ws_gb_declared"]),
                           (gbs(r["ws_gb_measured"]), STATE.get(r["ws_gb_state"], "")),
                           gbs(r["commit_gb_declared"]),
                           (gbs(r["commit_gb_measured"]), STATE.get(r["commit_gb_state"], "")))
                          for r in d["rows"]]))
        out.append(more(len(d["rows"]), d["groups"], "jobs"))

    out.append("<h2>MCP footprint</h2>")
    if m["empty"]:
        out.append(nodata("no sample in range carries process data (hub sample --processes)"))
    else:
        out.append(f'<p class="muted">{esc(m["with_processes"])} of {esc(m["samples"])} samples'
                   " carry process data (the top processes only). Samples keep process names, not"
                   " command lines, so an MCP server is not told apart from another process of the"
                   " same program: these are the programs that can launch one, agent sessions"
                   " running on the same programs included.</p>")
        if m["programs"]:
            out.append(table(["program", "samples seen in", "instances (max)", "private ws GB max",
                              "private ws GB p50", "commit GB max"],
                             [(r["program"], r["samples"], r["instances_max"], gb(r["ws_max"]),
                               gb(r["ws_p50"]), gb(r["commit_max"])) for r in m["programs"]]))
        else:
            out.append('<p class="nodata">no program that can launch an MCP server in the top lists</p>')

    out.append("<h2>Machine pressure</h2>")
    if p["empty"]:
        out.append(nodata("no sample in range with commit or memory counters"))
    else:
        pc = p["commit_pct_peak"]
        out.append('<div class="stats">'
                   f'<span>samples <b>{esc(p["points_read"])}</b></span>'
                   f'<span>{esc(p["first"])} to {esc(p["last"])}</span>'
                   f'<span>commit peak <b>{esc(gb(p["commit_peak"]))} GB</b></span>'
                   f'<span>of limit, highest <b>{esc("-" if pc is None else f"{pc:.0%}")}</b></span>'
                   f'<span>available, lowest <b>{esc(gb(p["available_min"]))} GB</b></span>'
                   f'<span>physical memory <b>{esc(gb(p["physical_total"]))} GB</b></span></div>')
        pts = p["points"]
        out.append(chart(pts, [("commit", "commit total", "s1"), ("limit", "commit limit", "s2")],
                         "Commit against its limit"))
        out.append(chart(pts, [("available", "physical available", "s3"),
                               ("total", "physical total", "s4")], "Physical memory"))
        if len(pts) < p["points_read"]:
            out.append(f'<p class="muted">{esc(p["points_read"])} samples drawn as {esc(len(pts))}'
                       " points (each keeps its bucket's highest commit and lowest available)</p>")
    return ("<!doctype html>\n<html lang=\"en\"><head><meta charset=\"utf-8\">"
            "<meta http-equiv=\"Content-Security-Policy\" content=\"default-src 'none'; "
            "style-src 'unsafe-inline'\">"
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            f"<title>Resource hub report</title><style>{CSS}</style></head><body><main>"
            + "\n".join(out) + "</main></body></html>\n")


# --- command line --------------------------------------------------------------------------------

def parse(argv):
    o = {"--html": False, "--json": False, "--out": None, "--days": None}
    i = 0
    while i < len(argv):
        a = argv[i]
        name, eq, val = a.partition("=")
        if a in ("--html", "--json"):
            if o[a]:
                raise Usage(f"{a} given twice")
            o[a] = True
        elif name in ("--out", "--days"):
            if o[name] is not None:
                raise Usage(f"{name} given twice")
            if not eq:
                i += 1
                if i >= len(argv):
                    raise Usage(f"{name} needs a value")
                val = argv[i]
            if not val:
                raise Usage(f"{name} needs a value")
            o[name] = val
        else:
            raise Usage(f"unknown argument {a!r}")
        i += 1
    if not (o["--html"] or o["--json"]):
        raise Usage("give --html --out FILE, --json, or both")
    if o["--html"] != (o["--out"] is not None):
        raise Usage("--html and --out FILE go together")
    days = DAYS
    if o["--days"] is not None:
        if not re.fullmatch(r"[0-9]{1,5}", o["--days"]) or not 1 <= int(o["--days"]) <= DAYS_MAX:
            raise Usage(f"--days must be a whole number from 1 to {DAYS_MAX}")
        days = int(o["--days"])
    return o, days


def write_page(out, text):
    tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
    try:
        with open(tmp, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        os.replace(tmp, out)
    finally:
        if tmp.exists():
            tmp.unlink()


def main(argv):
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if any(a in ("-h", "--help") for a in argv[1:]):
        print(__doc__)
        return 0
    try:
        o, days = parse(argv[1:])
    except Usage as e:
        print(f"USAGE {e}\nUSAGE lipok_hub_report.py --html --out FILE [--days N] [--json]")
        return 2
    home = lipok_home()
    out = None
    if o["--html"]:
        out = pathlib.Path(os.path.abspath(o["--out"]))
        hub = pathlib.Path(os.path.abspath(home / "hub"))
        real_out, real_hub = os.path.realpath(out), os.path.realpath(hub)
        if os.path.normcase(real_out).startswith(os.path.normcase(real_hub) + os.sep) \
                or os.path.normcase(real_out) == os.path.normcase(real_hub):
            print(f"REFUSED --out {out} is inside the hub folder: its files are read-only here")
            return 4
        if out.is_dir():
            print(f"REFUSED --out {out} is a folder")
            return 4
    now = datetime.now(timezone.utc).timestamp()
    rec = build(home, days, now)
    s = rec["sources"]
    if not (s["ledger"] or s["history"] or s["samples"]):
        for n in rec["notes"]:
            print(f"note: {n}")
        print(f"NOTHING TO REPORT no ledger entry, history line or sample in the last {days} days"
              f" under {home / 'hub'}")
        return 3
    print(f"report: ledger {s['ledger']}, history {s['history']}, samples {s['samples']},"
          f" {days} days, notes {len(rec['notes'])}")
    if o["--json"]:
        print(json.dumps(rec, separators=(",", ":")))
    if out is not None:
        try:
            write_page(out, render(rec))
        except OSError as e:
            print(f"ERROR cannot write {out}: {type(e).__name__}: {e}")
            return 1
        print(f"REPORT {out}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
