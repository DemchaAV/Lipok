#!/usr/bin/env python3
"""dashboard_home.py <empty folder> <lanes> [--now SECONDS] [--done] [--usage 5H,WEEK] [--samples]: a made-up LIPOK_HOME for the
dashboard's tests and its benchmark: one project, one task with <lanes> lanes, every run, wait, gate,
dependency and merge written the way lipok_state writes them. The same arguments (and --now) make the
same bytes. --done: every item merged and the task closed. --usage: the usage
guard on (90 and 95), with a reading of these percentages published through lipok_usage. Nothing outside the folder is touched.
--samples: machine samples every 5 minutes over the task's time, with a gap of an hour."""
import argparse
import importlib.util
import json
import pathlib
import random
import sys
import time

WORDS = "parser cache schema export retry search login limits report theme layout index queue sync audit token".split()
DOING = "split speed-up tests docs cleanup guard migration errors".split()


def stamp(x):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(x))


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("home")
    p.add_argument("lanes", type=int)
    p.add_argument("--now", type=int, default=None)
    p.add_argument("--done", action="store_true")
    p.add_argument("--usage")
    p.add_argument("--samples", action="store_true")
    a = p.parse_args()
    now, n, rnd = a.now or int(time.time()), a.lanes, random.Random(a.lanes)
    proj = pathlib.Path(a.home) / "projects" / "acme-orchard"
    task = proj / "tasks" / "t1"
    if proj.exists():
        sys.exit(f"dashboard_home: {proj} exists")
    task.mkdir(parents=True)
    t0, sid = now - 20 * 3600, "local_" + "0" * 8 + "-0000-4000-8000-%012d"
    ev, items, chunks, lanes = [], [], {}, {}

    def add(x, event, role="worker", **kw):
        ev.append((x, {"schema": 1, "ts": stamp(x), "event": event, "task": "t1", "session": None, "role": role, **kw}))
    add(t0, "task.created", "manager", key="task-new:t1", title="Orchard 2.0")
    pr, last = 200, []
    for lane in range(1, n + 1):
        ck, owner, top = f"K{lane}", sid % lane, str(lane)
        items.append({"id": top, "title": f"{rnd.choice(WORDS).capitalize()} work", "parent": None, "status": "pending", "deps": []})
        add(t0 + 5, "item.added", "manager", id=top, title=items[-1]["title"], source="PLAN.md", key=f"add:{top}")
        add(t0 + 60, "chunk.handed_out", "manager", chunk=ck, lane=str(lane), key=f"chunk:t1/L{lane}/{ck}")
        mode = "merged" if a.done else ("working", "working", "idle", "ready", "working", "decision", "idle", "blocked")[(lane - 1) % 8]
        x, k, cur = t0 + 120 + rnd.randrange(0, 5400), 0, None
        while True:
            k += 1
            took = rnd.randrange(2400, 12600)
            final = x + took > now - 5400
            iid, slug = f"{lane}.{k}", f"{rnd.choice(WORDS)}-{rnd.choice(DOING)}-{lane}{k}"
            deps = [rnd.choice(last)] if last and rnd.random() < .4 else []
            it = {"id": iid, "title": f"{slug} — the {slug.replace('-', ' ')} step, with its tests", "parent": top, "deps": deps, "chunk": ck,
                  "lane": str(lane), "owner": owner, "status": "working", "pr": None, "sha": None}
            if final and mode == "idle":
                items.append(dict(it, status="pending", chunk=None, lane=None, owner=None))
                add(t0 + 6, "item.added", "manager", id=iid, parent=top, title=it["title"], deps=deps, source="PLAN.md", key=f"add:{iid}")
                break
            items.append(it)
            key, sha = f"item:t1/L{lane}/{ck}/{slug}#1", "%040x" % rnd.getrandbits(160)
            add(t0 + 6, "item.added", "manager", id=iid, parent=top, title=it["title"], deps=deps, source="PLAN.md", key=f"add:{iid}")
            add(x, "item.started", attempt=1, chunk=ck, id=iid, key=key, lane=str(lane), owner=owner)
            if final and not a.done:
                cur = (slug, iid)
                w = min(now - 300, x + took // 3)
                if mode == "ready":
                    pr += 1
                    it.update(status="ready", pr=pr)
                    add(w, "pr.verified", "manager", id=iid, key=f"verify:{pr}:{sha}", pr=pr, sha=sha, verdict="OK")
                    add(w, "item.ready", "manager", id=iid, key=f"ready:{pr}:{sha}", pr=pr, sha=sha)
                elif mode in ("decision", "blocked"):
                    it["status"] = mode
                    add(w, "item." + mode, "manager", id=iid, key=f"{mode}:{iid}#1")
                break
            if k % 3 == 0:
                add(x + took // 3, "item.decision", "manager", id=iid, key=f"decision:{iid}#1")
                add(x + took // 2, "item.answered", "manager", id=iid, key=f"answered:{iid}#1")
            pr += 1
            end = min(x + took, now - 600)
            if rnd.random() < .25:
                add(end - 1500, "gate.failed", key=f"gate:f{pr}", sha=sha, verdict="FAIL")
            add(end - 300, "gate.passed", key=f"gate:p{pr}", sha=sha, verdict="PASS")
            add(end - 120, "pr.verified", "manager", id=iid, key=f"verify:{pr}:{sha}", pr=pr, sha=sha, verdict="OK")
            add(end - 120, "item.ready", "manager", id=iid, key=f"ready:{pr}:{sha}", pr=pr, sha=sha)
            add(end, "pr.merged", "manager", key=f"book:{pr}", pr=pr, sha=sha[:7])
            add(end, "item.merged", "manager", id=iid, key=f"book:{pr}:item", pr=pr, sha=sha[:7])
            it.update(status="merged", pr=pr, sha=sha[:7])
            last.append(iid)
            x = end + rnd.randrange(60, 2400)
            if x > now - 5400:
                break
        done = cur is None
        chunks[ck] = {"lane": str(lane), "status": "done" if done else "handed_out"}
        if done:
            add(min(x, now - 60), "chunk.done", "manager", chunk=ck, key=f"chunk-done:t1/L{lane}/{ck}", lane=str(lane))
        items[[i["id"] for i in items].index(top)]["status"] = "merged" if a.done else "pending"
        cdir = task / "chunks" / ck
        st_ = {"task": "t1", "lane": lane, "chunk": ck, "item": cur[0] if cur else "none", "attempt": 1,
               "status": "DONE" if done else {"ready": "REVIEWED", "decision": "DECISION", "blocked": "BLOCKED"}.get(mode, "WORKING"),
               "key": f"t1/L{lane}/{ck}/{cur[0]}#1" if cur else "none", "pr": pr if mode == "ready" else "none"}
        cdir.mkdir(parents=True)
        (cdir / "lane-state.md").write_text("".join(f"{k_}: {v}\n" for k_, v in st_.items()), encoding="utf-8", newline="\n")
        ls = {"task": "t1", "lane": lane, "repo": "acme/orchard", "worker": owner, "chunk": ck, "chunk-key": f"t1/L{lane}/{ck}",
              "chunk-status": "DONE" if done else "DECISION" if mode == "decision" else "BLOCKED" if mode == "blocked" else "WORKING",
              "lane-state": (cdir / "lane-state.md").as_posix(), "pr": pr if mode == "ready" else "none",
              "pr-status": "READY" if mode == "ready" else "none", "booked": "none", "last-line": stamp(now - 240),
              "progress-line": stamp(now - 240), "paused": "no", "wait-since": stamp(now - 3000) if mode in ("ready", "decision", "blocked") else "none",
              "wait-kind": {"ready": "merge", "decision": "decision", "blocked": "blocked"}.get(mode, "none"), "merge-wait-min": 0, "decision-wait-min": 0}
        d = task / "lanes" / str(lane)
        d.mkdir(parents=True)
        (d / "state.md").write_text("".join(f"{k_}: {v}\n" for k_, v in ls.items()), encoding="utf-8", newline="\n")
    if a.done:
        add(now - 30, "task.closed", "manager", key="task-close:t1")
    ev.sort(key=lambda e: e[0])
    (task / "events.jsonl").write_text("".join(json.dumps(e, ensure_ascii=False) + "\n" for _, e in ev), encoding="utf-8", newline="\n")
    for i in items:
        i.setdefault("added_at", stamp(t0 + 6))
        i.setdefault("added_by", None)
        for k_ in ("chunk", "lane", "owner", "pr", "sha"):
            i.setdefault(k_, None)
    (task / "plan.json").write_text(json.dumps({"schema": 1, "task": "t1", "items": items, "chunks": chunks, "events": len(ev), "applied": len(ev),
                                                "ignored": 0, "unknown": 0, "keys": []}, ensure_ascii=False, indent=1), encoding="utf-8", newline="\n")
    (task / "task.json").write_text(json.dumps({"id": "t1", "title": "Orchard 2.0", "repo": "acme/orchard", "plan": "PLAN.md", "lanes": n,
                                                "created": stamp(t0), "status": "closed" if a.done else "active", "manager": sid % 0}, indent=1), encoding="utf-8", newline="\n")
    (proj / "project.json").write_text(json.dumps({"repo": "acme/orchard"}), encoding="utf-8", newline="\n")
    if not a.done:
        (proj / "active").write_text("t1\n", encoding="utf-8", newline="\n")
    sessions = pathlib.Path(a.home) / "sessions"
    sessions.mkdir()
    for lane in range(0, n + 1):
        rec = {"schema": 1, "id": sid % lane, "role": "worker" if lane else "manager", "project": "acme/orchard", "task": "t1",
               "lane": str(lane) if lane else None, "folder": f"orchard-l{lane}", "registered": stamp(t0), "last_seen": stamp(now - 120),
               "ended": stamp(now - 30) if a.done else None}
        (sessions / f"{sid % lane}.json").write_text(json.dumps(rec), encoding="utf-8", newline="\n")
    if a.usage:
        here = pathlib.Path(__file__).resolve().parent.parent / "skills" / "lipok" / "scripts" / "lipok_usage.py"
        spec = importlib.util.spec_from_file_location("lipok_usage", here)
        um = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(um)
        five, week = map(float, a.usage.split(","))
        um.set_config({"usage_guard.enabled": True, "usage_guard.five_hour_limit": 90, "usage_guard.weekly_limit": 95}, now - 600, a.home)
        um.publish("claude", "main", stamp(now - 60), {"rateLimits": [
            {"kind": "five_hour", "percentUsed": five, "resetsAt": stamp(now + 7200)},
            {"kind": "seven_day", "percentUsed": week, "resetsAt": stamp(now + 3 * 86400)}]}, now, home=a.home)
    if a.samples:
        d = pathlib.Path(a.home) / "hub" / "samples"
        d.mkdir(parents=True)
        gb, x, cpu, mem = 1024 ** 3, t0, 30.0, 15.0
        while x < now:
            cpu = min(98.0, max(4.0, cpu + rnd.uniform(-16, 16)))
            mem = min(27.0, max(10.0, mem + rnd.uniform(-.8, .8)))
            if not now - 9 * 3600 < x < now - 8 * 3600:
                cat = {"count": 312, "ws": int(3 * gb), "private_ws": int(2.4 * gb), "commit": int(4 * gb), "cpu": 3.1, "cpu_rows": 300}
                lip = {"count": 2, "ws": int(.09 * gb), "private_ws": int(.07 * gb), "commit": int(.09 * gb), "cpu": .3, "cpu_rows": 2}
                rec = {"schema": 1, "t": stamp(x), "os": "linux", "interval_s": .5, "cpu": {"available": True, "percent": round(cpu, 1), "count": 12},
                       "memory": {"available": True, "physical_total": 32 * gb, "physical_available": int((32 - mem) * gb)},
                       "commit": {"available": True, "total": int((mem + 8) * gb), "limit": 64 * gb, "peak": 40 * gb},
                       "categories": {"available": True, "count": 314, "cpu_interval_s": .5, "cpu_count": 12, "claude-code": dict(cat, count=n + 1, cpu=4.2),
                                      "lipok-watchers": dict(lip, count=1), "lipok-dashboard": dict(lip, count=1), "other": cat, "lipok": lip}}
                with open(d / (stamp(x)[:10] + ".jsonl"), "a", encoding="utf-8", newline="\n") as f:
                    f.write(json.dumps(rec) + "\n")
            x += 300
    print(f"HOME {a.home} lanes={n} items={len(items)} events={len(ev)}")


if __name__ == "__main__":
    main()
