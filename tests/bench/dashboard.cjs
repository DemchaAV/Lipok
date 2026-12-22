// dashboard.cjs <old lipok_dashboard.py> <new lipok_dashboard.py> <empty folder> [--lanes 12] [--home DIR] [--sec 60]
// Two versions of the dashboard on the same home, one after the other: the time to build and write
// the page, its size, the first render in Chromium, the time from an appended event to its row on
// an open page, the bytes one update sends, the server's CPU and memory and the tab's heap over
// --sec seconds with an event every 5 s. --home: a copy of this LIPOK_HOME (made by you; it is
// written to) instead of a made-up one. Prints a table. Needs Playwright (see dashboard_browser.cjs).
"use strict";
const fs = require("fs"), path = require("path"), cp = require("child_process");
let pw; for (const p of ["playwright", process.env.PLAYWRIGHT_DIR].filter(Boolean)) try { pw = pw || require(p); } catch (e) { /* the next one */ }
if (!pw) { console.log("playwright is not installed"); process.exit(2); }
const a = process.argv.slice(2), opt = (k, d) => a.includes(k) ? a[a.indexOf(k) + 1] : d, OUT = path.resolve(a[2]), SEC = +opt("--sec", 60);
const PY = process.env.PYTHON || (process.platform === "win32" ? "python" : "python3"), sleep = ms => new Promise(r => setTimeout(r, ms));
const med = x => x.slice().sort((p, q) => p - q)[x.length >> 1], env = h => ({ ...process.env, LIPOK_HOME: h, LIPOK_DASHBOARD_SAMPLE: "0" });
const BUILD = `
import importlib.util, json, sys, time
s = importlib.util.spec_from_file_location("lipok_dashboard", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
b, p = [], []
for _ in range(5):
    t = time.perf_counter(); r = m.build(sys.argv[2], time.time()); u = time.perf_counter(); h = m.page(r); v = time.perf_counter()
    b.append(u - t); p.append(v - u)
print(json.dumps({"build": sorted(b)[2] * 1000, "page": sorted(p)[2] * 1000, "bytes": len(h.encode("utf-8"))}))`;
// CPU seconds and resident bytes of a process, from the system
const PROC = `
import ctypes, sys
pid = int(sys.argv[1])
if sys.platform == "win32":
    from ctypes import wintypes as w
    class M(ctypes.Structure):
        _fields_ = [("cb", w.DWORD), ("f", w.DWORD)] + [(n, ctypes.c_size_t) for n in ("peak", "rss", "a", "b", "c", "d", "e", "g")]
    k = ctypes.WinDLL("kernel32"); k.OpenProcess.restype = w.HANDLE; h = w.HANDLE(k.OpenProcess(0x1000, False, pid)); m = M(); m.cb = ctypes.sizeof(m)
    k.K32GetProcessMemoryInfo(h, ctypes.byref(m), m.cb); t = [w.FILETIME() for _ in range(4)]; k.GetProcessTimes(h, *map(ctypes.byref, t))
    print(sum((x.dwHighDateTime << 32) + x.dwLowDateTime for x in t[2:]) / 1e7, m.rss)
else:
    import os
    f = open(f"/proc/{pid}/stat").read().rsplit(")", 1)[1].split()
    print((int(f[11]) + int(f[12])) / os.sysconf("SC_CLK_TCK"), int(f[21]) * os.sysconf("SC_PAGE_SIZE"))`;
const proc = pid => { const x = cp.execFileSync(PY, ["-I", "-c", PROC, String(pid)], { encoding: "utf8" }).trim().split(" ").map(Number); return { cpu: x[0], rss: x[1] }; };
async function one(b, name, dash) {
  const h = path.join(OUT, name), r = {};
  if (opt("--home")) fs.cpSync(opt("--home"), h, { recursive: true });
  else { fs.mkdirSync(h, { recursive: true }); cp.execFileSync(PY, ["-I", path.join(__dirname, "..", "dashboard_home.py"), h, opt("--lanes", "12")]); }
  const logs = []; (function walk(d) { for (const e of fs.readdirSync(d, { withFileTypes: true })) { const f = path.join(d, e.name); if (e.isDirectory()) walk(f); else if (e.name === "events.jsonl") logs.push(f); } })(path.join(h, "projects"));
  const log = logs.sort((p, q) => fs.statSync(q).mtimeMs - fs.statSync(p).mtimeMs)[0], task = path.basename(path.dirname(log));
  Object.assign(r, JSON.parse(cp.execFileSync(PY, ["-I", "-c", BUILD, dash, h], { encoding: "utf8", env: env(h) })));
  const pf = path.join(OUT, name + ".port"), srv = cp.spawn(PY, ["-I", dash, "--serve", "--port-file", pf, "--idle-min", "30"], { env: env(h), stdio: "ignore" });
  try {
    while (!fs.existsSync(pf)) await sleep(50);
    const url = fs.readFileSync(pf, "utf8").trim().match(/http\S+/)[0], fcp = [], dom = [];
    for (let i = 0; i < 6; i++) {
      const p = await b.newPage({ viewport: { width: 1440, height: 900 } }); await p.goto(url, { waitUntil: "load" }); await p.waitForTimeout(150);
      const x = await p.evaluate(() => ({ f: performance.getEntriesByName("first-contentful-paint")[0].startTime, d: performance.getEntriesByType("navigation")[0].domContentLoadedEventEnd }));
      if (i) { fcp.push(x.f); dom.push(x.d); } await p.close();   // the first load warms the server's cache
    }
    r.fcp = med(fcp); r.dom = med(dom);
    const p = await b.newPage({ viewport: { width: 1440, height: 900 } }), sent = [], cdp = await p.context().newCDPSession(p); await cdp.send("Performance.enable");
    p.on("response", async q => { if (/\/\?t=/.test(q.url())) try { sent.push((await q.body()).length); } catch (e) { /* the page is gone */ } });
    await p.goto(url); await p.waitForTimeout(1500); sent.length = 0;
    let n = 0; const append = () => { const sha = "be" + String(++n).padStart(5, "0") + "c"; fs.appendFileSync(log, JSON.stringify({ schema: 1, ts: new Date().toISOString().slice(0, 19) + "Z", event: "gate.passed", task, session: null, role: "worker", sha, verdict: "PASS", key: "gate:" + sha }) + "\n"); return sha; };
    const metrics = async () => { await cdp.send("HeapProfiler.collectGarbage"); const m = Object.fromEntries((await cdp.send("Performance.getMetrics")).metrics.map(x => [x.name, x.value])); return { heap: m.JSHeapUsedSize, nodes: m.Nodes, task: m.TaskDuration }; };
    const lat = []; for (let i = 0; i < 8; i++) { const t = Date.now(), sha = append(); await p.waitForFunction(s => document.getElementById("view-activity").textContent.includes(s), sha, { polling: 20, timeout: 20000 }); lat.push(Date.now() - t); await sleep(300 + 130 * i); }
    r.latency = med(lat); r.sent = med(sent);
    const p0 = proc(srv.pid), m0 = await metrics(), t0 = Date.now(); let top = p0.rss;
    while (Date.now() - t0 < SEC * 1000) { append(); await sleep(5000); top = Math.max(top, proc(srv.pid).rss); }
    const p1 = proc(srv.pid), m1 = await metrics(), s = (Date.now() - t0) / 1000;
    Object.assign(r, { cpu: 100 * (p1.cpu - p0.cpu) / s, rss0: p0.rss, rss1: p1.rss, top, tab: 100 * (m1.task - m0.task) / s, heap0: m0.heap, heap1: m1.heap, nodes0: m0.nodes, nodes1: m1.nodes });
    const q0 = proc(srv.pid); await sleep(10000); r.idle = 10 * (proc(srv.pid).cpu - q0.cpu); await p.close();
  } finally { srv.kill(); }
  return r;
}
(async () => {
  fs.mkdirSync(OUT, { recursive: true }); const b = await pw.chromium.launch(), o = await one(b, "old", path.resolve(a[0])), n = await one(b, "new", path.resolve(a[1])); await b.close();
  const mb = x => (x / 1048576).toFixed(1) + " MB", ms = x => Math.round(x) + " ms", pc = x => x.toFixed(1) + "%";
  console.log(`| | Old | New |\n|---|---|---|`);
  for (const [t, k, f] of [["Model built", "build", ms], ["Page written", "page", ms], ["Page size", "bytes", mb], ["First paint", "fcp", ms], ["Page ready", "dom", ms], ["Event to screen", "latency", ms], ["Sent per update", "sent", mb],
    [`Server CPU, an event every 5 s (one core)`, "cpu", pc], ["Server CPU, idle with a tab open", "idle", pc], ["Tab CPU, an event every 5 s", "tab", pc], ["Server memory, start", "rss0", mb], [`Server memory after ${SEC} s`, "rss1", mb], ["Server memory, top", "top", mb], ["Tab heap, start", "heap0", mb], [`Tab heap after ${SEC} s`, "heap1", mb], ["DOM nodes, start", "nodes0", String], [`DOM nodes after ${SEC} s`, "nodes1", String]])
    console.log(`| ${t} | ${f(o[k])} | ${f(n[k])} |`);
})().catch(e => { console.log(e.stack); process.exit(1); });
