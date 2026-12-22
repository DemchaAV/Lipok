// dashboard_browser.cjs <lipok_dashboard.py> <empty folder> [--browser chromium|firefox|webkit] [--only WORDS] [--shots] [--baseline DIR] [--update]
// The dashboard in a real browser (Chromium, or --browser, through Playwright, a development tool only: the module
// is looked for in NODE_PATH and in PLAYWRIGHT_DIR). Homes are made up by dashboard_home.py and the
// clock is pinned, so the same code draws the same pixels on the same machine.
//   pages   1, 5, 12, 20 and 50 lanes, a finished plan and an empty home: every view at six window
//           sizes in both themes: nothing wider than the window, no text under 12 px, text contrast
//           of WCAG AA, every control named, 44 px targets on a phone, no request, no script
//   live    the served page through a proxy it can lose: zoom, place, choice, filters, open folds and
//           scroll kept over an update, follow, fit, full screen, keys, the error, the lost connection
//           and the way back, reduced motion
//   shots   (--shots, or with --baseline) one picture of each view, size and theme in <folder>/shots;
//           with --baseline DIR each is compared to DIR's (--update writes DIR instead)
// Prints a line per failure, then "browser tests: PASS=n FAIL=n"; exit 1 when one failed.
"use strict";
const fs = require("fs"), path = require("path"), http = require("http"), cp = require("child_process");
let pw;
for (const p of ["playwright", process.env.PLAYWRIGHT_DIR].filter(Boolean)) try { pw = pw || require(p); } catch (e) { /* the next one */ }
if (!pw) { console.log("browser tests: playwright is not installed (npm i playwright, or PLAYWRIGHT_DIR)"); process.exit(2); }
const args = process.argv.slice(2), opt = k => args.includes(k) ? args[args.indexOf(k) + 1] : null;
const [DASH, OUT] = args.map(x => path.resolve(x)), only = (opt("--only") || "pages live shots").split(/[ ,]+/);
const BASE = opt("--baseline"), UPDATE = args.includes("--update"), SHOTS = args.includes("--shots") || !!BASE;
const BROWSER = opt("--browser") || "chromium";
const PY = process.env.PYTHON || (process.platform === "win32" ? "python" : "python3"), NOW = 1767225600;   // 2026-01-01T00:00:00Z
const VIEWS = ["now", "inbox", "analytics", "tasks", "agents", "activity", "projects", "resources", "more"];
const SIZES = [[1920, 1080], [1440, 900], [1366, 768], [768, 1024], [390, 844], [360, 800]], THEMES = ["dark", "light"];
const HOMES = { h1: ["1"], h5: ["5", "--samples"], h12: ["12", "--usage", "52,88", "--samples"], h20: ["20"], h50: ["50"], done: ["3", "--done"], empty: null };
let pass = 0; const failed = [];
const ok = (name, v, why) => { if (v) pass++; else { failed.push(name); console.log(`FAIL ${name}${why === undefined ? "" : ": " + (typeof why === "string" ? why : JSON.stringify(why))}`); } };
const py = (...a) => cp.execFileSync(PY, ["-I", ...a], { encoding: "utf8", env: { ...process.env, LIPOK_DASHBOARD_SAMPLE: "0" } });
function home(name, now) {
  const h = path.join(OUT, name); fs.mkdirSync(h, { recursive: true });
  if (HOMES[name.split("-")[0]]) py(path.join(__dirname, "dashboard_home.py"), h, ...HOMES[name.split("-")[0]], ...(now ? ["--now", String(now)] : []));
  return h;
}
const RENDER = `
import importlib.util, sys
s = importlib.util.spec_from_file_location("lipok_dashboard", sys.argv[1]); m = importlib.util.module_from_spec(s); s.loader.exec_module(m)
open(sys.argv[3], "w", encoding="utf-8", newline="").write(m.render(sys.argv[2], ${NOW}))`;

// in the page: what is wrong with what is shown now
function audit(phone) {
  const bad = [], D = document.documentElement, over = D.scrollWidth - D.clientWidth;
  if (over > 0) bad.push(`wider than the window by ${over}`);
  const rgb = s => { const m = /rgba?\(([^)]+)\)/.exec(s); if (m) { const v = m[1].split(/[ ,/]+/).map(Number); return [v[0], v[1], v[2], v[3] === undefined ? 1 : v[3]]; } const c = /color\(srgb ([^)]+)\)/.exec(s); if (!c) return [0, 0, 0, 0]; const v = c[1].split(/[ /]+/).map(Number); return [v[0] * 255, v[1] * 255, v[2] * 255, v[3] === undefined ? 1 : v[3]]; };
  const lum = c => { const f = c.slice(0, 3).map(x => { x /= 255; return x <= .03928 ? x / 12.92 : ((x + .055) / 1.055) ** 2.4; }); return .2126 * f[0] + .7152 * f[1] + .0722 * f[2]; };
  const mix = (a, b) => [0, 1, 2].map(i => a[i] * a[3] + b[i] * (1 - a[3])).concat(1);
  const under = e => { const st = []; for (; e; e = e.parentElement) { const c = rgb(getComputedStyle(e).backgroundColor); if (c[3] > 0) st.push(c); if (c[3] === 1) break; } let r = [255, 255, 255, 1]; while (st.length) r = mix(st.pop(), r); return r; };
  const seen = new Set(), w = document.createTreeWalker(document.body, NodeFilter.SHOW_TEXT);
  while (w.nextNode()) {
    const e = w.currentNode.parentElement; if (!w.currentNode.data.trim() || seen.has(e) || !e.getClientRects().length || e.closest("svg,style,script")) continue; seen.add(e);
    const c = getComputedStyle(e), size = parseFloat(c.fontSize); if (c.visibility === "hidden") continue;
    if (size < 12) bad.push(`text of ${size}px: ${e.textContent.trim().slice(0, 40)}`);
    const leaf = e.closest(".node"), bg = leaf ? rgb(getComputedStyle(leaf, "::before").backgroundColor) : under(e),   // a count on a leaf: the leaf itself is drawn by ::before
      fg = mix(rgb(c.color), bg), a = lum(fg), b = lum(bg), k = (Math.max(a, b) + .05) / (Math.min(a, b) + .05);
    if (k < (size >= 24 || size >= 18.6 && +c.fontWeight >= 700 ? 3 : 4.5)) bad.push(`contrast ${k.toFixed(2)}: .${e.className} ${e.textContent.trim().slice(0, 40)}`);
  }
  for (const e of document.querySelectorAll("a,button,label,summary,[role=button],[role=link]")) {
    if (!e.getClientRects().length) continue;
    if (!(e.getAttribute("aria-label") || e.textContent.trim() || e.getAttribute("title"))) bad.push(`no name: <${e.tagName.toLowerCase()} class="${e.className}">`);
    if (phone && e.matches("button,.nav,.filters label,.sw label,.per label,.seg label")) { const r = e.getBoundingClientRect(); if (r.height < 43.5) bad.push(`target ${Math.round(r.height)}px high: ${e.textContent.trim().slice(0, 30)}`); }
  }
  for (const e of document.querySelectorAll("img,svg[role=img]")) if (!(e.getAttribute("alt") || e.getAttribute("aria-label") || e.querySelector("title"))) bad.push("a picture without a name");
  // a running bar is the running colour, never the waits': its moving layer has no ground of its own
  if ([...document.querySelectorAll(".run .flow")].some(e => e.getClientRects().length && rgb(getComputedStyle(e).backgroundColor)[3] > 0)) bad.push("a running bar in the colour of a wait");
  const h = [...document.querySelectorAll("h1")].filter(e => e.getClientRects().length).length;
  if (h !== 1) bad.push(`${h} h1 shown`);
  return [...new Set(bad)].slice(0, 6);
}
const show = (p, v, th) => p.evaluate(([v, th]) => { document.getElementById("v-" + v).checked = true; document.getElementById("th-" + th).checked = true; scrollTo(0, 0); }, [v, th]);

async function pages(b, name) {
  const h = home(name, NOW), f = path.join(OUT, name + ".html"), errs = [];
  py("-c", RENDER, DASH, h, f);
  const html = fs.readFileSync(f, "utf8");
  ok(`${name}: no script and nothing from outside`, !/<script|<link|<iframe|\ssrc=|@import|url\((?!#)/i.test(html));
  const c = await b.newContext({ javaScriptEnabled: true, reducedMotion: "reduce" }), p = await c.newPage();
  p.on("pageerror", e => errs.push(e.message)); p.on("console", m => m.type() === "error" && errs.push(m.text()));
  p.on("request", r => { if (!r.url().startsWith("file:")) errs.push("request " + r.url()); });
  await p.goto("file://" + (f[0] === "/" ? "" : "/") + f.replace(/\\/g, "/"));
  for (const [w, ht] of SIZES) {
    await p.setViewportSize({ width: w, height: ht });
    for (const th of THEMES) for (const v of VIEWS) {
      await show(p, v, th);
      const bad = await p.evaluate(audit, w < 700);
      ok(`${name} ${v} ${w}x${ht} ${th}`, !bad.length, bad.join("; "));
      if (SHOTS && (name === "h5" || name === "h12") && (w === 1440 || w === 390)) {
        const n = `${name}-${v}-${w}-${th}.png`, pic = await p.screenshot({ fullPage: false });
        fs.mkdirSync(path.join(OUT, "shots"), { recursive: true }); fs.writeFileSync(path.join(OUT, "shots", n), pic);
        if (BASE && UPDATE) { fs.mkdirSync(BASE, { recursive: true }); fs.writeFileSync(path.join(BASE, n), pic); }
        else if (BASE) await compare(b, n, pic);
      }
    }
  }
  // the bar of a phone: five of one size, nothing to scroll; what More leads to is marked by More
  for (const w of [390, 360]) {
    await p.setViewportSize({ width: w, height: 800 }); await show(p, "resources", "dark");
    const bar = await p.evaluate(() => { const s = document.querySelector(".side"), n = [...s.querySelectorAll(".nav")].filter(e => e.getClientRects().length), R = n.map(e => e.getBoundingClientRect());
      return { names: n.map(e => e.querySelector("span:not(.badge)").textContent).join(), over: s.scrollWidth - s.clientWidth, in: R.every(r => r.left >= 0 && r.right <= innerWidth && r.height >= 44 && r.width >= 44), on: n.filter(e => getComputedStyle(e).fontWeight === "600").map(e => e.textContent).join() }; });
    ok(`${name}: the phone's bar at ${w}`, bar.names === "Now,Inbox,Tasks,Agents,More" && bar.over === 0 && bar.in && bar.on === "More", bar);
    await p.locator('.nav[for="v-more"]:visible').click(); await p.locator('.mrow[for="v-analytics"]').click();
    ok(`${name}: More leads on, with no script, at ${w}`, await p.evaluate(() => document.getElementById("v-analytics").checked && document.getElementById("view-more").getClientRects().length === 0));
    await show(p, "now", "dark");
    const head = await p.evaluate(() => { const e = [...document.querySelectorAll(".fh")].find(e => e.getClientRects().length); return e ? e.getBoundingClientRect().height : 0; });
    ok(`${name}: Now's head is at most 300 px high at ${w}`, head <= 300, head);
  }
  // ids of sessions: short ones all different, no whole one shown before it is asked for
  const ids = await p.evaluate(() => { const out = {}; for (const v of ["agents", "activity"]) { document.getElementById("v-" + v).checked = true; const q = document.getElementById("view-" + v), by = {};
    q.querySelectorAll("[title].sid,.sid>[title]").forEach(e => { (by[e.textContent] = by[e.textContent] || new Set()).add(e.title.slice(-36)); });
    out[v] = { long: (q.innerText.match(/[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}/g) || []).length, twice: Object.values(by).filter(s => s.size > 1).length, n: Object.keys(by).length }; } return out; });
  ok(`${name}: short session ids`, Object.values(ids).every(x => !x.long && !x.twice) && (name === "empty" || name === "done" || ids.agents.n > 0), ids);
  ok(`${name}: no error, no request`, !errs.length, errs.slice(0, 3).join("; "));
  await c.close();
}
async function compare(b, n, pic) {
  const f = path.join(BASE, n);
  if (!fs.existsSync(f)) return ok(`shot ${n}`, false, "no baseline (--update writes it)");
  const old = fs.readFileSync(f); if (old.equals(pic)) return ok(`shot ${n}`, true);
  const p = await b.newPage(), r = await p.evaluate(async ([a, c]) => {
    const px = async s => { const i = new Image(); i.src = "data:image/png;base64," + s; await i.decode(); const k = document.createElement("canvas"); k.width = i.width; k.height = i.height; const x = k.getContext("2d"); x.drawImage(i, 0, 0); return x.getImageData(0, 0, i.width, i.height); };
    const u = await px(a), v = await px(c); if (u.width !== v.width || u.height !== v.height) return 1;
    let d = 0; for (let i = 0; i < u.data.length; i += 4) if (Math.abs(u.data[i] - v.data[i]) + Math.abs(u.data[i + 1] - v.data[i + 1]) + Math.abs(u.data[i + 2] - v.data[i + 2]) > 48) d++;
    return d / (u.data.length / 4);
  }, [old.toString("base64"), pic.toString("base64")]);
  await p.close(); ok(`shot ${n}`, r < .001, `${(r * 100).toFixed(2)}% of the pixels differ`);
}

async function live(b) {
  const h = home("h12-live"), log = path.join(h, "projects", "acme-orchard", "tasks", "t1", "events.jsonl"), pf = path.join(OUT, "port.txt");
  const srv = cp.spawn(PY, ["-I", DASH, "--serve", "--port-file", pf, "--idle-min", "5"], { env: { ...process.env, LIPOK_HOME: h, LIPOK_DASHBOARD_SAMPLE: "0" }, stdio: "ignore" });
  let front, broken = false; const socks = new Set();
  try {
    for (let i = 0; i < 100 && !fs.existsSync(pf); i++) await new Promise(r => setTimeout(r, 100));
    const u = new URL(fs.readFileSync(pf, "utf8").trim().match(/http\S+/)[0]);
    const open = port => new Promise(r => {   // the page's way to the server: cut and put back by the test
      front = http.createServer((q, s) => {
        if (broken && !q.url.startsWith("/events")) { s.writeHead(500); return s.end(); }
        const x = http.request({ host: "127.0.0.1", port: u.port, path: q.url, method: q.method, headers: { ...q.headers, host: u.host } }, a => { s.writeHead(a.statusCode, a.headers); a.pipe(s); });
        x.on("error", () => s.destroy()); s.on("close", () => x.destroy()); q.pipe(x);
      });
      front.on("connection", k => { socks.add(k); k.on("close", () => socks.delete(k)); }); front.listen(port, "127.0.0.1", () => r(front.address().port));
    });
    const port = await open(0), errs = [];
    const p = await b.newPage({ viewport: { width: 1440, height: 900 } }); p.on("pageerror", e => errs.push(e.stack));
    // when a change was told and when its page was asked for and came: said when an update is late
    await p.addInitScript(() => { window.__at = []; const E = EventSource, now = () => Math.round(performance.timeOrigin + performance.now()), F = window.fetch;
      window.EventSource = class extends E { constructor(...a) { super(...a); for (const k of ["open", "changed", "error"]) this.addEventListener(k, () => window.__at.push([k, now()])); } };
      window.fetch = (...a) => { window.__at.push(["fetch", now()]); return F(...a).then(x => { window.__at.push(["answer", now()]); const X = x.text.bind(x); x.text = () => X().then(s => { window.__at.push(["read", now()]); return s; }); return x; }); };
      let last = now(); setInterval(() => { const n = now(); if (n - last > 700) window.__at.push(["stood still for " + (n - last), n]); last = n; const v = document.getElementById("view-activity"); if (!window.__shown && v && /abc1234/.test(v.textContent)) window.__shown = window.__at.push(["shown", n]); }, 100);
      let q = 0; const f = () => { const n = now(); if (q && n - q > 700) window.__at.push(["no frame for " + (n - q), n]); q = n; requestAnimationFrame(f); }; requestAnimationFrame(f); });
    await p.goto(`http://127.0.0.1:${port}/${u.search}`);
    const conn = w => p.waitForFunction(w => document.querySelector(".conn").textContent.trim() === w, w, { timeout: 20000 }).then(() => true, () => false);
    ok("live: connected", await conn("Live"));
    // Now shows the chosen task's own view: the one whose timeline is laid out
    const V = await p.evaluate(() => [...document.querySelectorAll(".view")].find(v => { const t = v.querySelector(".tl"); return t && t.getClientRects().length; }).id);
    const tl = p.locator(`[id="${V}"] .tl`), pos = () => tl.evaluate(t => ({ z: +getComputedStyle(t.querySelector(".tlc")).getPropertyValue("--z"), at: t.querySelector(".tls").scrollLeft, follow: t.querySelector("[data-do=follow]").getAttribute("aria-pressed") === "true", sel: (t.querySelector(".run.sel") || { dataset: {} }).dataset.n || null }));
    const z0 = await pos(); ok("live: follows from the start", z0.follow);
    await tl.locator("[data-do=in]").click(); await tl.locator("[data-do=in]").click(); ok("live: zoomed in", (await pos()).z > z0.z * 1.5, [z0, await pos()]);
    await tl.locator(".tls").evaluate(e => { e.scrollLeft = -400; }); await p.waitForTimeout(100);
    // a run that needs another one: chosen, its line to that one is drawn and the rest steps back
    const dep = await p.evaluate(V => { const d = [...document.getElementById(V).querySelectorAll(".rd dt")].find(x => x.textContent === "Needs" && x.nextElementSibling.querySelector("a")); return d && d.closest(".rd").id.split("-").pop(); }, V);
    ok("live: a run with a dependency", !!dep);
    await tl.locator(`.run[data-n="${dep}"]`).evaluate(e => e.click());
    ok("live: dependency lines", await tl.locator(".links path").count() > 0 && await tl.evaluate(t => t.classList.contains("dim")));
    await p.evaluate(V => { document.getElementById("fs-blocked") && (document.getElementById("fs-blocked").checked = true); document.getElementById(V).querySelector("details.item").open = true; scrollTo(0, 150); }, V);
    // boxes that scroll inside the page and the place of the focus are kept too
    await p.setViewportSize({ width: 1440, height: 520 }); await p.waitForTimeout(150);
    await p.evaluate(V => { document.querySelector(".side").scrollTop = 60; const t = document.getElementById(V).querySelector(".tree"); t.style.maxHeight = "120px"; t.scrollTop = 90; }, V);
    await tl.locator("[data-do=in]").focus({ preventScroll: true }); await p.evaluate(() => scrollTo(0, 150));
    const box = await p.evaluate(V => [document.querySelector(".side").scrollTop, document.getElementById(V).querySelector(".tree").scrollTop], V);
    const was = await pos(), fold = await p.evaluate(V => document.getElementById(V).querySelector("details.item").id, V), t0 = Date.now();
    fs.appendFileSync(log, JSON.stringify({ schema: 1, ts: new Date().toISOString().slice(0, 19) + "Z", event: "gate.passed", task: "t1", session: null, role: "worker", id: "1.1", sha: "abc1234def", verdict: "PASS", key: "gate:browser" }) + "\n");
    ok("live: an appended event appears", await p.waitForFunction(() => /abc1234/.test(document.getElementById("view-activity").textContent), null, { timeout: 15000 }).then(() => true, () => false));
    // the first event too: a browser may hold back the first bytes of a quiet stream
    const late = Date.now() - t0; console.log(`update latency ${late} ms`); ok("live: within 5 s", late < 5000, [late, ...(await p.evaluate(() => window.__at)).map(([k, x]) => `${k} ${x - t0}`)].join(", "));
    const now = await pos();
    ok("live: zoom, place and choice kept", Math.abs(now.z - was.z) < was.z * .02 && Math.abs(now.at - was.at) < 12 && now.sel === was.sel && !now.follow, [was, now]);
    ok("live: filter, fold and scroll kept", await p.evaluate(f => (!document.getElementById("fs-blocked") || document.getElementById("fs-blocked").checked) && document.getElementById(f).open && scrollY === 150, fold));
    ok("live: sidebar's place and focus kept", await p.evaluate(b => document.querySelector(".side").scrollTop === b[0] && b[0] > 0 && document.activeElement.dataset.do === "in", box), box);
    await p.setViewportSize({ width: 1440, height: 900 }); await p.waitForTimeout(150);
    await tl.locator("[data-do=follow]").click(); ok("live: follow", (await pos()).follow && (await pos()).at === 0);
    await tl.locator("[data-do=fit]").click(); ok("live: fit", (await pos()).z === 1);
    await tl.locator("[data-do=full]").click(); await p.waitForTimeout(300);
    ok("live: full screen", await tl.evaluate(t => t.classList.contains("fs") && t.getBoundingClientRect().width >= innerWidth - 2));
    await p.keyboard.press("Escape"); await p.keyboard.press("Escape"); await p.waitForTimeout(200);
    ok("live: full screen left", !await tl.evaluate(t => t.classList.contains("fs")));
    await tl.locator(".run[tabindex='0']").focus(); await p.keyboard.press("ArrowLeft"); const f1 = await p.evaluate(() => document.activeElement.dataset.n); await p.keyboard.press("Enter");
    ok("live: a run chosen by keys", f1 !== undefined && (await pos()).sel === f1, [f1, await pos()]);
    await p.keyboard.press("Escape"); ok("live: Escape lets it go", (await pos()).sel === null);
    // the views by the keyboard alone: a radio group
    await p.locator("#v-now").focus(); await p.keyboard.press("ArrowDown"); ok("live: views by arrow keys", await p.evaluate(() => document.getElementById("view-inbox").getClientRects().length > 0));
    await p.keyboard.press("ArrowUp");
    // a session's whole id: closed at first, opened, copied, still open after an update
    await p.evaluate(() => document.getElementById("v-agents").click());
    const det = p.locator("#view-agents details.det").first(), code = det.locator(".fid code");
    ok("live: an agent's details are closed", !await code.isVisible()); await det.locator("summary").click();
    const whole = await code.innerText(); ok("live: the whole id", /^local_[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$/.test(whole), whole);
    await det.locator("[data-do=copy]").click(); ok("live: it is copied", await p.waitForFunction(() => /Copied|Selected/.test(document.querySelector("#view-agents .det[open] [data-do=copy]").textContent), null, { timeout: 3000 }).then(() => true, () => false) && await p.evaluate(() => getSelection().toString()) === whole);
    // an update leaves the elements that did not change in place
    await p.evaluate(() => { window.__kept = [document.querySelector("#view-agents .det"), document.querySelector(".side"), document.querySelector("details.item")]; });
    fs.appendFileSync(log, JSON.stringify({ schema: 1, ts: new Date().toISOString().slice(0, 19) + "Z", event: "gate.passed", task: "t1", session: null, role: "worker", id: "1.1", sha: "dca4321fed", verdict: "PASS", key: "gate:browser2" }) + "\n");
    await p.waitForFunction(() => /dca4321/.test(document.getElementById("view-activity").textContent), null, { timeout: 15000 });
    ok("live: an update is made in place", await p.evaluate(() => window.__kept.every(e => e.isConnected) && window.__kept[0].open));
    // the page mended step by step is the page as it is loaded anew
    const text = () => p.evaluate(() => ["now", "inbox", "agents", "activity", "tasks", "projects"].map(v => document.getElementById("view-" + v).textContent.replace(/\d+[smhd]\d*[mh]?/g, "~").replace(/Cop(y|ied)|Selected/g, "")).join("\n"));
    const mended = await text(); await p.evaluate(() => sessionStorage.clear()); const q = await b.newPage(); await q.goto(p.url());
    const fresh = await q.evaluate(() => ["now", "inbox", "agents", "activity", "tasks", "projects"].map(v => document.getElementById("view-" + v).textContent.replace(/\d+[smhd]\d*[mh]?/g, "~").replace(/Cop(y|ied)|Selected/g, "")).join("\n")); await q.close();
    ok("live: a mended page equals a new one", mended === fresh, [...mended].findIndex((c, i) => c !== fresh[i]) + ": " + mended.slice(Math.max(0, [...mended].findIndex((c, i) => c !== fresh[i]) - 40)).slice(0, 120));
    await p.evaluate(() => document.getElementById("v-now").click());
    // a filter that leaves nothing says so, also after an update and with no :has() rule in the way of one
    await p.evaluate(() => document.getElementById("v-activity").click());
    const nm = () => p.locator("#view-activity .nm").isVisible(), pick = i => p.evaluate(i => document.getElementById(i).click(), i);
    const two = await p.evaluate(() => { const ids = k => [...document.querySelectorAll(`input[name=${k}]`)].map(e => e.id).filter(i => i !== k), rows = [...document.querySelectorAll("#view-activity .ar")];
      for (const a of ids("aa")) for (const y of ids("ay")) if (!rows.some(e => e.classList.contains(a) && e.classList.contains(y))) return [a, y]; return null; });
    ok("live: two filters with nothing in common", !!two && !await nm()); await pick(two[0]); ok("live: one filter leaves rows", !await nm()); await pick(two[1]); ok("live: nothing matches", await nm());
    fs.appendFileSync(log, JSON.stringify({ schema: 1, ts: new Date().toISOString().slice(0, 19) + "Z", event: "gate.passed", task: "t1", session: null, role: "worker", id: "1.1", sha: "eda4321fed", verdict: "PASS", key: "gate:browser3" }) + "\n");
    await p.waitForFunction(() => /eda4321/.test(document.getElementById("view-activity").textContent), null, { timeout: 15000 }); ok("live: nothing matches after an update", await nm());
    await pick("ay"); await pick("aa"); ok("live: all again", !await nm() && await p.evaluate(() => ![...document.getElementById("fcss").sheet.cssRules].some(r => /:has\(/.test(r.selectorText))));
    await p.evaluate(() => document.getElementById("v-now").click());
    // the page cannot be updated: said so, what is shown stays, and the way back
    broken = true; fs.appendFileSync(log, "\n"); fs.utimesSync(log, new Date(), new Date());
    ok("live: an error is said", await conn("Error") && /could not be updated/.test(await p.locator("#ban").innerText()));
    broken = false; await p.locator("#ban [data-do=retry]").click(); ok("live: tried again", await conn("Live") && await p.locator("#ban").isHidden());
    // the server is gone: Reconnecting, then Disconnected with the time of what is shown; then back
    front.close(); socks.forEach(k => k.destroy()); ok("live: reconnecting", await conn("Reconnecting"));
    ok("live: disconnected", await conn("Disconnected") && /no longer changes/.test(await p.locator("#ban").innerText()));
    await open(port); ok("live: connected again by itself", await conn("Live") && await p.locator("#ban").isHidden());
    ok("live: no page error", !errs.length, errs[0]);
    const m = await b.newPage({ viewport: { width: 390, height: 844 }, hasTouch: true, reducedMotion: "reduce" }); m.on("pageerror", e => errs.push(e.stack));
    // no real full screen, as on an iPhone: headless Firefox would make the window the size of its screen
    await m.addInitScript(() => { delete Element.prototype.requestFullscreen; });
    await m.goto(`http://127.0.0.1:${port}/${u.search}`); await m.locator("[data-do=full][data-tl]:visible").first().click(); await m.waitForTimeout(300);
    const bad = await m.evaluate(audit, true); ok("live: the phone's full timeline", !bad.filter(x => !/h1 shown/.test(x)).length && await m.locator(".tl.fs").count() === 1, bad.join("; "));
    ok("live: nothing moves with reduced motion", await m.evaluate(() => document.getAnimations().filter(a => a.playState === "running").length) === 0);
    if (await m.locator(".tl.fs").count()) await m.keyboard.press("Escape");
    await m.locator('.nav[for="v-more"]:visible').click(); await m.locator('.mrow[for="v-activity"]').click();
    ok("live: Activity through More", await m.evaluate(() => document.getElementById("view-activity").getClientRects().length > 0 && getComputedStyle(document.querySelector('.nav[for="v-more"]')).fontWeight === "600"));
    ok("live: a filter is one line on the phone", await m.evaluate(() => [...document.querySelectorAll("#view-activity .filters")].every(f => f.getBoundingClientRect().height < 60)));
    ok("live: no page error on the phone", !errs.length, errs[0]);
  } finally { srv.kill(); if (front) front.close(); socks.forEach(k => k.destroy()); }
}
(async () => {
  fs.mkdirSync(OUT, { recursive: true });
  const b = await pw[BROWSER].launch();
  try {
    const jobs = [];
    if (only.includes("pages")) for (const n of Object.keys(HOMES)) jobs.push(() => pages(b, n));
    if (only.includes("live")) jobs.push(() => live(b));
    const run = async () => { while (jobs.length) await jobs.pop()(); };
    await Promise.all([run(), run(), run(), run()]);
  } finally { await b.close(); }
  console.log(`browser tests${BROWSER === "chromium" ? "" : ` (${BROWSER})`}: PASS=${pass} FAIL=${failed.length}`); process.exit(failed.length ? 1 : 0);
})().catch(e => { console.log("FAIL " + (e.stack || e)); console.log(`browser tests: PASS=${pass} FAIL=${failed.length + 1}`); process.exit(1); });
