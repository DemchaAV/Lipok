// timeline.cjs <lipok_dashboard.py> <empty folder> [--lanes 1,5,12,20,50] [--throttle 1] [--soak 0] [--json FILE]
// What the execution timeline costs in Chromium, per number of lanes, on made-up homes
// (dashboard_home.py) served by --serve at 1440x900. --throttle 4: the tab's CPU four times slower.
//   load     first paint, page ready, and until the timeline is laid out and two frames have passed
//   frames   the time between frames (P50/P95/P99, ms) while the page scrolls, while the zoomed
//            timeline is panned, and while the pointer goes over the runs; one step per frame
//   zoom     from the press of a zoom button to the second frame after it (median, worst of 12)
//   update   from an event appended to the log to its row on the page (median of 6), and the tab's
//            own work for one update (script, style and layout)
//   tasks    long tasks (over 50 ms): their number and the longest, for the load and for the rest
//   memory   DOM nodes and JS heap after a collection; with --soak SEC also after that long with an
//            event every 2 s
// Prints a table and, with --json, writes the figures. Needs Playwright (see dashboard_browser.cjs).
"use strict";
const fs = require("fs"), path = require("path"), cp = require("child_process");
let pw; for (const p of ["playwright", process.env.PLAYWRIGHT_DIR].filter(Boolean)) try { pw = pw || require(p); } catch (e) { /* the next one */ }
if (!pw) { console.log("playwright is not installed"); process.exit(2); }
const a = process.argv.slice(2), opt = (k, d) => a.includes(k) ? a[a.indexOf(k) + 1] : d, OUT = path.resolve(a[1]);
const LANES = opt("--lanes", "1,5,12,20,50").split(",").map(Number), SLOW = +opt("--throttle", 1), SOAK = +opt("--soak", 0);
const PY = process.env.PYTHON || (process.platform === "win32" ? "python" : "python3"), sleep = ms => new Promise(r => setTimeout(r, ms));
const at = (x, q) => x.length ? x.slice().sort((p, r) => p - r)[Math.min(x.length - 1, Math.floor(x.length * q))] : 0;

// in the page: run step(i) once per frame, n times; the times between the frames
const FRAMES = `window.__frames = (n, step) => new Promise(done => { const t = []; let i = 0, last = 0;
  requestAnimationFrame(function f(now) { if (last) t.push(now - last); last = now; if (i >= n) return done(t); step(i++); requestAnimationFrame(f); }); });
window.__long = []; new PerformanceObserver(l => { for (const e of l.getEntries()) window.__long.push([e.startTime, e.duration]); }).observe({ type: "longtask", buffered: true });`;

async function one(b, n) {
  const h = path.join(OUT, "h" + n), pf = path.join(OUT, "h" + n + ".port"), r = { lanes: n };
  fs.mkdirSync(h, { recursive: true });
  cp.execFileSync(PY, ["-I", path.join(__dirname, "..", "dashboard_home.py"), h, String(n), "--samples"]);
  const log = path.join(h, "projects", "acme-orchard", "tasks", "t1", "events.jsonl");
  const srv = cp.spawn(PY, ["-I", path.resolve(a[0]), "--serve", "--port-file", pf, "--idle-min", "30"], { env: { ...process.env, LIPOK_HOME: h, LIPOK_DASHBOARD_SAMPLE: "0" }, stdio: "ignore" });
  try {
    while (!fs.existsSync(pf)) await sleep(50);
    const url = fs.readFileSync(pf, "utf8").trim().match(/http\S+/)[0], fcp = [], dom = [], laid = [], long = [];
    let c, p, cdp;
    for (let i = 0; i < 6; i++) {   // the first load warms the server's cache; the last one stays open
      if (c) await c.close();
      c = await b.newContext({ viewport: { width: 1440, height: 900 } }); p = await c.newPage(); await p.addInitScript(FRAMES);
      cdp = await c.newCDPSession(p); if (SLOW > 1) await cdp.send("Emulation.setCPUThrottlingRate", { rate: SLOW });
      await p.goto(url, { waitUntil: "load" });
      const x = await p.evaluate(() => new Promise(done => requestAnimationFrame(() => requestAnimationFrame(() => { const e = performance.now(); setTimeout(() => {
        const v = performance.getEntriesByType("navigation")[0]; done({ f: performance.getEntriesByName("first-contentful-paint")[0].startTime, d: v.domContentLoadedEventEnd, e, b: v.responseEnd, l: window.__long.slice() }); }, 60); }))));
      if (i) { fcp.push(x.f - x.b); dom.push(x.d - x.b); laid.push(x.e - x.b); long.push(Math.max(0, ...x.l.map(q => q[1]))); }
    }
    Object.assign(r, { fcp: at(fcp, .5), dom: at(dom, .5), laid: at(laid, .5), loadLong: at(long, .5) });
    await cdp.send("Performance.enable");
    const m = async gc => { if (gc) await cdp.send("HeapProfiler.collectGarbage"); return Object.fromEntries((await cdp.send("Performance.getMetrics")).metrics.map(x => [x.name, x.value])); };
    const cost = (x, y) => ({ script: 1e3 * (y.ScriptDuration - x.ScriptDuration), style: 1e3 * (y.RecalcStyleDuration - x.RecalcStyleDuration), layout: 1e3 * (y.LayoutDuration - x.LayoutDuration), task: 1e3 * (y.TaskDuration - x.TaskDuration) });
    const m0 = await m(true); r.nodes = m0.Nodes; r.heap = m0.JSHeapUsedSize;
    Object.assign(r, await p.evaluate(() => { const t = [...document.querySelectorAll(".tl")].find(e => e.getClientRects().length); window.__t = () => document.getElementById(t.id); return { tlNodes: t.querySelectorAll("*").length, runs: t.querySelectorAll(".run").length }; }));
    await p.evaluate(() => { window.__long.length = 0; });
    const frames = async (name, body, n) => { const x = await m(), t = await p.evaluate(body, n); r[name] = [at(t, .5), at(t, .95), at(t, .99)]; r[name + "Cost"] = Object.fromEntries(Object.entries(cost(x, await m())).map(([k, v]) => [k, v / t.length])); };
    await frames("scroll", n => { const H = document.documentElement.scrollHeight - innerHeight; return window.__frames(n, i => scrollTo(0, H * (1 - Math.cos(i / n * 2 * Math.PI)) / 2)); }, 150);
    await p.evaluate(() => { scrollTo(0, 0); for (let i = 0; i < 4; i++) window.__t().querySelector("[data-do=in]").click(); }); await sleep(200);
    await frames("pan", n => { const e = window.__t().querySelector(".tls"), W = e.scrollWidth - e.clientWidth; return window.__frames(n, i => { e.scrollLeft = -W * (1 - Math.cos(i / n * 2 * Math.PI)) / 2; }); }, 150);
    await p.evaluate(() => { for (let i = 0; i < 4; i++) window.__t().querySelector("[data-do=out]").click(); window.__t().querySelector("[data-do=follow]").click(); }); await sleep(200);
    await frames("hover", n => { const q = [...window.__t().querySelectorAll(".run")]; return window.__frames(n, i => q[i % q.length].dispatchEvent(new PointerEvent("pointerover", { bubbles: true, pointerType: "mouse" }))); }, 100);
    await p.evaluate(() => document.body.dispatchEvent(new PointerEvent("pointerover", { bubbles: true, pointerType: "mouse" })));
    const z = [], zx = await m();
    for (let i = 0; i < 12; i++) { z.push(await p.evaluate(k => new Promise(done => requestAnimationFrame(() => { const s = performance.now(); window.__t().querySelector(k).click(); requestAnimationFrame(() => requestAnimationFrame(() => done(performance.now() - s))); })), i % 6 < 3 ? "[data-do=in]" : "[data-do=out]")); await sleep(60); }
    r.zoom = [at(z, .5), Math.max(...z)]; r.zoomCost = Object.fromEntries(Object.entries(cost(zx, await m())).map(([k, v]) => [k, v / 12]));
    let k = 0; const append = () => { const sha = "be" + String(++k).padStart(5, "0") + "c"; fs.appendFileSync(log, JSON.stringify({ schema: 1, ts: new Date().toISOString().slice(0, 19) + "Z", event: "gate.passed", task: "t1", session: null, role: "worker", sha, verdict: "PASS", key: "gate:" + sha }) + "\n"); return sha; };
    const lat = [], ux = await m();
    for (let i = 0; i < 6; i++) { const t = Date.now(), sha = append(); await p.waitForFunction(s => document.getElementById("view-activity").textContent.includes(s), sha, { polling: 20, timeout: 20000 }); lat.push(Date.now() - t); await sleep(300 + 130 * i); }
    r.update = at(lat, .5); r.updateCost = Object.fromEntries(Object.entries(cost(ux, await m())).map(([q, v]) => [q, v / 6]));
    const l = await p.evaluate(() => window.__long.map(x => x[1])); r.long = [l.length, Math.max(0, ...l)];
    if (SOAK) {
      const s0 = await m(true), t0 = Date.now(); while (Date.now() - t0 < SOAK * 1e3) { append(); await sleep(2000); } const s1 = await m(true);
      r.soak = { heap: [s0.JSHeapUsedSize, s1.JSHeapUsedSize], nodes: [s0.Nodes, s1.Nodes], listeners: [s0.JSEventListeners, s1.JSEventListeners], cpu: 100 * (s1.TaskDuration - s0.TaskDuration) / ((Date.now() - t0) / 1e3) };
    }
    await c.close();
  } finally { srv.kill(); }
  return r;
}
(async () => {
  fs.mkdirSync(OUT, { recursive: true }); const b = await pw.chromium.launch(), all = [];
  for (const n of LANES) all.push(await one(b, n));   // one after the other: each has the computer to itself
  await b.close(); if (opt("--json")) fs.writeFileSync(opt("--json"), JSON.stringify(all, null, 1));
  const f = x => x.toFixed(x < 10 ? 1 : 0), tri = x => x.map(f).join(" / "), mb = x => (x / 1048576).toFixed(1), c = x => `${f(x.script)} + ${f(x.style)} + ${f(x.layout)}`;
  const row = (t, g) => console.log(`| ${t} | ${all.map(g).join(" | ")} |`);
  console.log(`| ${SLOW > 1 ? `CPU ${SLOW}x slower` : "Lanes"} | ${LANES.join(" | ")} |\n|---|${LANES.map(() => "---|").join("")}`);
  row("Runs drawn", x => x.runs); row("DOM nodes, page (timeline)", x => `${x.nodes} (${x.tlNodes})`); row("JS heap, MB", x => mb(x.heap));
  row("First paint, ms", x => f(x.fcp)); row("Page ready, ms", x => f(x.dom)); row("Timeline laid out, ms", x => f(x.laid)); row("Longest task while loading, ms", x => f(x.loadLong));
  row("Page scroll, frame P50 / P95 / P99, ms", x => tri(x.scroll)); row("Timeline pan, frame P50 / P95 / P99, ms", x => tri(x.pan)); row("Pointer over runs, frame P50 / P95 / P99, ms", x => tri(x.hover));
  row("Work per pan frame: script + style + layout, ms", x => c(x.panCost)); row("Work per hover frame, ms", x => c(x.hoverCost)); row("Work per scroll frame, ms", x => c(x.scrollCost));
  row("Zoom, median (worst), ms", x => `${f(x.zoom[0])} (${f(x.zoom[1])})`); row("Work per zoom, ms", x => c(x.zoomCost));
  row("Event to screen, ms", x => f(x.update)); row("Work per update, ms", x => c(x.updateCost)); row("Long tasks after loading (longest, ms)", x => `${x.long[0]} (${f(x.long[1])})`);
  if (SOAK) { row(`Heap over ${SOAK} s, MB`, x => x.soak.heap.map(mb).join(" to ")); row(`DOM nodes over ${SOAK} s`, x => x.soak.nodes.join(" to ")); row("Listeners", x => x.soak.listeners.join(" to ")); }
})().catch(e => { console.log(e.stack); process.exit(1); });
