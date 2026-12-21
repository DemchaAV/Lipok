#!/usr/bin/env node
// lipok — install the Lipok skills into Claude Code and check what they need.
//   npx github:DemchaAV/Lipok install      copy the skills into ~/.claude/skills (after a check)
//   npx github:DemchaAV/Lipok doctor       only the check
//   npx github:DemchaAV/Lipok uninstall    remove the folders that install copied
// No dependencies. Written for Windows, macOS and Linux; CI runs it on Windows and Ubuntu.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const ROOT = path.resolve(__dirname, "..");
// The folders we install, each with the file that makes it what it is. lipok-guard is a Claude Code
// mod, not a skill, and calls lipok's scripts beside it: it goes in last and comes out first.
const MARKS = { lipok: "SKILL.md", "lipok-task": "SKILL.md", "lipok-guard": path.join(".claude-plugin", "plugin.json") };
const SKILLS = Object.keys(MARKS);
// Where mods work: https://code.claude.com/docs/en/plugins/mods/overview.md (the Desktop app: from 2.1.286)
const MODS_FROM = [2, 1, 287];
const RESTART = "sessions that are already open load it after a restart, or after /reload-plugins typed in them; one that already has the mod may take an updated copy by itself";
const VERSION = require(path.join(ROOT, "package.json")).version;

// Windows would run a program of the current folder before the one on PATH: `git`, `claude.cmd`, ...
process.env.NoDefaultCurrentDirectoryInExePath = "1";

const ok = (m) => console.log(`  ok    ${m}`);
const bad = (m) => console.log(`  MISS  ${m}`);
const warn = (m) => console.log(`  warn  ${m}`);

function run(cmd, args, shell = false) {
  const r = spawnSync(cmd, args, { encoding: "utf8", windowsHide: true, timeout: 20000, shell });
  if (r.error || r.status !== 0) return null;
  return `${r.stdout || ""}${r.stderr || ""}`.trim();
}

function skillsDir(args) {
  const i = args.indexOf("--dir");
  if (i >= 0) {
    const v = args[i + 1];
    if (!v || v.startsWith("-")) throw new Error("--dir needs a folder");
    return path.resolve(v);
  }
  return path.resolve(process.env.CLAUDE_SKILLS_DIR || path.join(os.homedir(), ".claude", "skills"));
}

// Whether the lipok-guard mod can work. It is optional, so nothing here is more than a warning.
function doctorEngine() {
  // On Windows `claude` may be a .cmd file, which only a shell starts.
  const said = process.platform === "win32" ? run("claude --version", [], true) : run("claude", ["--version"]);
  const found = said && said.match(/(\d+)\.(\d+)\.(\d+)/);
  const min = MODS_FROM.join(".");
  const app = "The Desktop app has its own Claude Code, which this check cannot see: /status in a session there shows it, and 2.1.286 is enough";
  if (!found) { warn(`no version from the claude command; in the terminal the optional lipok-guard mod needs ${min} or newer. ${app}`); return; }
  const by = found.slice(1).map((n, i) => n - MODS_FROM[i]).find((d) => d !== 0) || 0;
  if (by >= 0) ok(`claude ${found[0]}, new enough for the lipok-guard mod`);
  else warn(`claude ${found[0]} is too old for the optional lipok-guard mod: the terminal needs ${min} or newer. ${app}`);
}

// The folder holds our mod: its manifest is valid JSON with the name lipok-guard. install.sh decides the
// same without a parser, so a manifest that writes plain letters as \u00xx is not ours in either.
function ourMod(dir) {
  try {
    const text = fs.readFileSync(path.join(dir, MARKS["lipok-guard"]), "utf8").replace(/^\uFEFF/, "");
    return !/\\u00[2-7]/.test(text) && JSON.parse(text).name === "lipok-guard";
  } catch { return false; }
}

// Something at the mod's place that is not ours to replace or remove: why, and what to do. A link is
// not asked: it goes as a link, and what it points to stays.
function foreign(at, again = "the command") {
  if (!lstat(at) || isLink(at) || ourMod(at)) return null;
  const file = ".claude-plugin/plugin.json";
  const why = fs.existsSync(path.join(at, file)) ? `its ${file} cannot be read, or its name there is not lipok-guard` : `it has no ${file}`;
  return `${at} is not Lipok's mod: ${why}. Move it out of the skills folder, or delete it by hand if you do not need it (it may be a damaged copy of the mod), then run ${again} again`;
}

// Called before anything is copied or removed
function guardForeign(dest) {
  const not = foreign(path.join(dest, "lipok-guard"));
  if (not) throw new Error(`nothing was changed: ${not}`);
}

// Another copy of the mod that sessions load through CLAUDE_CODE_PLUGIN_DIRS. Only read, never set.
function doctorOtherCopy(dest) {
  const manifest = (dir) => path.join(dir, MARKS["lipok-guard"]);
  const dirs = (process.env.CLAUDE_CODE_PLUGIN_DIRS || "").split(path.delimiter)
    .map((d) => d.replace(/^~(?=$|[\\/])/, os.homedir()))
    .filter((d) => path.isAbsolute(d))                 // Claude Code skips the others too
    .flatMap((d) => {                                  // a plugin, or a folder of plugins
      if (fs.existsSync(manifest(d))) return [d];
      try { return fs.readdirSync(d).filter((n) => !n.startsWith(".")).map((n) => path.join(d, n)); } catch { return []; }
    });
  for (const dir of dirs) {
    if (ourMod(dir) && !sameFolder(realPath(dir), realPath(path.join(dest, "lipok-guard")))) {
      warn(`CLAUDE_CODE_PLUGIN_DIRS names another copy of lipok-guard, ${dir}: sessions with that variable may load it instead of the one in ${dest}`);
    }
  }
}

// Every file under <the package's skills>/<at>, as <at>/...; not a stray .DS_Store or the like
function filesIn(at) {
  return fs.readdirSync(path.join(ROOT, "skills", at), { withFileTypes: true })
    .flatMap((e) => (e.isDirectory() ? filesIn(`${at}/${e.name}`) : e.name.startsWith(".") ? [] : [`${at}/${e.name}`]));
}

function doctorMod(dest) {
  const at = path.join(dest, "lipok-guard");
  if (!lstat(at)) { warn(`the optional lipok-guard mod is not installed in ${dest}`); return; }
  const not = foreign(at, "install");
  if (not) { warn(not); return; }
  let files;
  try { files = filesIn("lipok-guard"); } catch { warn(`this package lacks its own skills/lipok-guard, so the mod in ${dest} was not checked`); return; }
  // every file of the package's mod (the manifest is asked below), and what it runs in the skill beside it
  const missing = [...files.filter((f) => path.basename(f) !== "plugin.json"), "lipok/SKILL.md", "lipok/scripts/lipok.py"]
    .filter((f) => !fs.existsSync(path.join(dest, f)));
  if (!ourMod(at)) missing.unshift("lipok-guard/.claude-plugin/plugin.json with the name lipok-guard");   // behind a link
  if (missing.length) warn(`the lipok-guard mod in ${dest} is not whole, it lacks ${missing.join(", ")}: run install again`);
  else ok(`lipok-guard mod in ${dest}; ${RESTART}`);
}

// Every check returns true when the skills can work. Optional ones only warn. `installing`: the
// folders are about to be copied, so what is in `dest` now is not worth a line.
function doctor(dest, installing) {
  console.log(`Lipok ${VERSION} — checking what the skills need`);
  let good = true;

  const git = run("git", ["--version"]);
  if (git) ok(git); else { bad("git — install Git"); good = false; }

  const gh = run("gh", ["--version"]);
  if (!gh) { bad("gh — install the GitHub CLI (https://cli.github.com)"); good = false; }
  else if (!run("gh", ["auth", "status"])) { bad("gh is not signed in — run: gh auth login"); good = false; }
  else ok(`${gh.split("\n")[0]}, signed in`);

  // The skills run `python`, or `python3` where there is no `python` (macOS, Linux).
  const ver = "import sys;print('%d.%d' % sys.version_info[:2])";
  const pyName = ["python", "python3"].find((p) => run(p, ["-c", ver]));
  if (!pyName) { bad("python — install Python 3.10+"); good = false; }
  else {
    const py = run(pyName, ["-c", ver]);
    const [maj, min] = py.split(".").map(Number);
    if (maj > 3 || (maj === 3 && min >= 10)) ok(`${pyName} ${py}`);
    else { bad(`${pyName} ${py} — need 3.10+`); good = false; }
  }

  // The scripts are bash. On Windows Claude Code runs them in Git Bash, not WSL.
  if (process.platform === "win32") {
    const candidates = [process.env.CLAUDE_CODE_GIT_BASH_PATH,
      "C:\\Program Files\\Git\\bin\\bash.exe", "C:\\Program Files (x86)\\Git\\bin\\bash.exe"];
    const where = run("where", ["git"]);
    if (where) {
      for (const g of where.split(/\r?\n/)) candidates.push(path.join(path.dirname(path.dirname(g)), "bin", "bash.exe"));
    }
    const found = candidates.find((c) => c && fs.existsSync(c));
    if (found) ok(`Git Bash ${found}`); else { bad("Git Bash — install Git for Windows"); good = false; }
  } else if (run("bash", ["--version"])) ok("bash");
  else { bad("bash"); good = false; }

  const claude = path.join(os.homedir(), ".claude");
  if (fs.existsSync(claude)) ok(`Claude Code folder ${claude}`);
  else warn(`no ${claude} yet — open the Claude Code app once`);

  const planStatus = path.join(dest, "plan-status", "plan_status.py");
  if (fs.existsSync(planStatus)) ok('plan-status skill (plan position in "status")');
  else warn("optional plan-status skill not found: the status answer will not show the plan's position");

  doctorEngine();
  if (!installing) doctorMod(dest);
  doctorOtherCopy(dest);

  console.log(good ? "Ready." : "Fix the MISS lines, then run the command again.");
  return good;
}

// Where a path really is: links and junctions followed, short names and drive aliases spelled
// out. The part that does not exist yet is kept as given, under the deepest folder that does.
function realPath(p) {
  const rest = [];
  let d = path.resolve(p);
  while (!fs.existsSync(d) && path.dirname(d) !== d) { rest.unshift(path.basename(d)); d = path.dirname(d); }
  try { d = fs.realpathSync.native(d); } catch { /* some virtual drives cannot tell: keep it as given */ }
  return path.join(d, ...rest);
}

// One folder under two spellings is still one folder: the file system's own id says so, whatever
// the letter case or the kind of path.
function sameFolder(a, b) {
  if (a === b) return true;
  try {
    const x = fs.statSync(a, { bigint: true }), y = fs.statSync(b, { bigint: true });
    return x.ino !== 0n && x.ino === y.ino && x.dev === y.dev;
  } catch { return false; }                           // one of them does not exist
}

// a is b, or lies somewhere inside it (both from realPath)
function inside(a, b) {
  for (let d = a; ; d = path.dirname(d)) {
    if (sameFolder(d, b)) return true;
    if (path.dirname(d) === d) return false;
  }
}

// Every link in a folder, at any depth; links are not followed.
function linksIn(dir) {
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((e) => {
    const p = path.join(dir, e.name);
    return e.isSymbolicLink() ? [p] : e.isDirectory() ? linksIn(p) : [];
  });
}

// Refuses a target where the command would replace or remove the package's own files (2026-11-15
// audit): the package's skills folder, one inside it, or a folder in `held` that the package lies
// in - its root, its skills folder, one skill or a link in a skill, each of which may be somewhere else.
// Called before anything is created or removed.
function guardPackage(action, dest, held) {
  const own = path.join(ROOT, "skills");
  if (inside(realPath(dest), realPath(own))) throw new Error(`refusing to ${action} the package itself: ${dest}`);
  const skills = SKILLS.map((s) => path.join(own, s));
  const mine = [ROOT, own, ...skills, ...skills.filter((s) => fs.existsSync(s)).flatMap(linksIn)].map(realPath);
  const holder = held.find((d) => mine.some((m) => inside(m, realPath(d))));
  if (holder) throw new Error(`refusing to ${action} a folder that holds the package: ${holder}`);
}

const lstat = (p) => fs.lstatSync(p, { throwIfNoEntry: false });
const isLink = (p) => Boolean(lstat(p)?.isSymbolicLink());

const removeAll = (p) => fs.rmSync(p, { recursive: true, force: true });
const sayLink = (done, at, pointed) => console.log(`${done} the link ${at} (it pointed to ${pointed}, which is left as it was)`);

// Removes a skill's folder. A link there (a junction on Windows) goes as a link: what it points to
// is not ours.
const removePlace = (p) => (isLink(p) ? fs.unlinkSync(p) : removeAll(p));

// Runs `work` with a folder of this run's own in the skills folder, where copies on their way in or
// out are kept: on the same disk, and one level too deep for Claude Code, which would load a
// half-copied mod that lies directly in the skills folder. It goes at the end unless something is
// still in it, which was then named.
function withSide(dest, work) {
  const side = path.join(dest, `.lipok-tmp-${process.pid}`);
  try { fs.rmdirSync(side); } catch { /* none, or one that is not empty */ }   // a killed run had this pid
  try { fs.mkdirSync(side); } catch (e) {
    if (e.code === "EEXIST") throw new Error(`${side} is in the way (an earlier run may have left the old skill there)`);
    throw new Error(`could not make ${side}: ${e.message}; ${dest} is as it was`);
  }
  try { work(side); } finally { try { fs.rmdirSync(side); } catch { /* not empty */ } }
}

// Names what a killed run left in the skills folder. It may be the only copy of the old skill, or
// belong to a run that is still going, so it is never deleted. Older versions kept their copies
// directly in the skills folder. An empty one is not worth a line.
function sayLeftovers(dest) {
  const list = (p) => { try { return fs.readdirSync(p); } catch { return []; } };   // no such folder yet
  for (const n of list(dest).filter((x) => /^\.lipok(-tmp|(-task)?\.(old|installing))-\d+$/.test(x) && list(path.join(dest, x)).length)) {
    warn(`${path.join(dest, n)} belongs to another run of this command. If none is running, that run was stopped: the old skill may be in there, so look before you delete it`);
  }
}

// Moves the old skill aside. A container's disk refuses to rename a folder of a lower layer
// (EXDEV): there it is copied and then deleted, and put together again when the delete fails.
function setAside(to, old) {
  try { fs.renameSync(to, old); return; } catch (e) { if (e.code !== "EXDEV") throw e; }
  const whole = { recursive: true, verbatimSymlinks: true };
  fs.cpSync(to, old, whole);
  try { fs.rmSync(to, { recursive: true }); } catch (e) {
    try { fs.cpSync(old, to, whole); } catch { e.inPart = true; }
    throw e;
  }
}

// Puts a copy of `src` at `to`. The copy is made first and the old skill (or link) is moved aside,
// both in the folder `side` (withSide); the old one is deleted only when the new one is in place.
// When a step before that fails, the old skill is put back and the copies are removed; what cannot
// be is named. Something else that appears at `to` meanwhile (another run's skill) is left alone.
function replaceSkill(src, to, side) {
  const name = path.basename(to);
  const tmp = path.join(side, `.${name}.installing-${process.pid}`);
  const old = path.join(side, `.${name}.old-${process.pid}`);
  const had = Boolean(lstat(to));
  const pointed = isLink(to) ? fs.readlinkSync(to) : null;
  let step = `copy to ${tmp}`, aside = false, moving = false;
  try {
    fs.cpSync(src, tmp, { recursive: true });
    if (had) {
      step = `replace ${name}`;
      const not = name === "lipok-guard" && foreign(to);   // it may have come since the first check
      if (not) throw new Error(not);
      step = "move the old skill aside (is something in it open or running, or a program's current folder in it?)";
      setAside(to, old);
      aside = true;
    }
    step = "move the new skill in";
    moving = true;
    if (lstat(to)) throw new Error("the place is taken");   // an empty folder there would be replaced
    fs.renameSync(tmp, to);
  } catch (e) {
    let state = `${to} is as it was`, copies = [tmp, old];
    if (e.inPart) { copies = [tmp]; state = `the old skill could not be put together again; a whole copy is in ${old}`; }
    if (moving && lstat(to)) {
      copies = [tmp];
      state = `something else appeared at ${to} and was left alone${had ? `; the old skill is in ${old}` : ""}`;
    } else if (aside) {
      try { fs.renameSync(old, to); } catch { copies = [tmp]; state = `the old skill could not be put back; it is in ${old}`; }
    }
    for (const p of copies) try { removeAll(p); } catch { state += `; delete ${p} by hand`; }
    throw new Error(`could not ${step}: ${e.message}; ${state}`);
  }
  if (pointed !== null) sayLink("replaced", to, pointed);
  console.log(`installed ${to}`);
  try { if (had) removePlace(old); } catch (e) {
    console.error(`warning: ${to} is the new skill, but the old copy could not be removed (${e.message}): delete ${old} by hand`);
  }
}

// Removes a skill: moved aside first, which fails as a whole while something in it is in use, so
// that a skill is not left half deleted.
function removeSkill(to, side) {
  const pointed = isLink(to) ? fs.readlinkSync(to) : null;
  const at = path.join(side, `.${path.basename(to)}.old-${process.pid}`);
  try { setAside(to, at); } catch (e) {
    let state = "it is as it was";
    if (e.inPart) state = `it could not be put together again; a whole copy is in ${at}`;
    else try { removeAll(at); } catch { state += `; delete ${at} by hand`; }
    throw new Error(`could not remove ${to}: ${e.message}; ${state}. Is something in it open or running, or a program's current folder in it? Stop that and run uninstall again`);
  }
  try { removePlace(at); } catch (e) {
    console.error(`warning: ${to} is no longer installed, but its files could not be deleted (${e.message}): delete ${at} by hand`);
  }
  if (pointed !== null) sayLink("removed", to, pointed);
  console.log(`removed ${to}`);
}

function install(args) {
  const dest = skillsDir(args);
  guardPackage("install into", dest, [dest]);
  const source = (s) => path.join(ROOT, "skills", s);
  const missing = SKILLS.find((s) => !fs.existsSync(path.join(source(s), MARKS[s])));
  if (missing) throw new Error(`package is missing ${source(missing)}`);
  guardForeign(dest);
  const ready = doctor(dest, true);
  fs.mkdirSync(dest, { recursive: true });
  sayLeftovers(dest);
  const updated = [];
  withSide(dest, (side) => {
    for (const s of SKILLS) {
      const to = path.join(dest, s);
      try { replaceSkill(source(s), to, side); } catch (e) {   // only the folder we install
        const rest = SKILLS.slice(updated.length + 1).map((n) => path.join(dest, n));
        throw new Error([e.message, updated.length && `already updated: ${updated.join(" ")}`, rest.length && `not tried: ${rest.join(" ")}`,
          "The install is not complete: when the cause is gone, run install again"].filter(Boolean).join("\n"));
      }
      updated.push(to);
    }
  });
  console.log(`\nlipok-guard is a Claude Code mod: ${RESTART}. It holds nothing back until the usage guard is turned on.`);
  console.log("Next: open a project in the Claude Code app and type  /lipok-task <plan or task>");
  if (!ready) console.log("The skills are in place, but fix the MISS lines above before the first task.");
}

function uninstall(args) {
  const dest = skillsDir(args);
  // only these folders go, so a package elsewhere under dest is safe; so is one behind a link
  guardPackage("uninstall from", dest, SKILLS.map((s) => path.join(dest, s)).filter((p) => !isLink(p)));
  guardForeign(dest);
  sayLeftovers(dest);
  const places = SKILLS.map((s) => path.join(dest, s)).reverse(), removed = [];
  const there = places.filter(lstat);
  for (const to of places) if (!there.includes(to)) console.log(`not installed ${to}`);
  if (there.length) withSide(dest, (side) => {
    for (const to of there) {
      try { removeSkill(to, side); } catch (e) {
        throw removed.length ? new Error(`${e.message}\nalready removed: ${removed.join(" ")}`) : e;
      }
      removed.push(to);
    }
  });
  if (removed.includes(path.join(dest, "lipok-guard"))) console.log("Sessions that are already open may still run lipok-guard: restart them, or type /reload-plugins in them.");
  console.log("Task state and settings in ~/.lipok are kept; delete them by hand if you no longer need them.");
}

const HELP = `lipok ${VERSION}
  lipok install [--dir <skills folder>]    check, then copy the skills (default ~/.claude/skills)
  lipok doctor [--dir <skills folder>]     check git, gh, python, bash, and the lipok-guard mod
  lipok uninstall [--dir <skills folder>]  remove the lipok and lipok-task skills and the lipok-guard mod
  lipok version`;

function main(argv) {
  const [cmd, ...args] = argv;
  try {
    switch (cmd) {
      case "install": install(args); return 0;
      case "doctor": return doctor(skillsDir(args)) ? 0 : 1;
      case "uninstall": uninstall(args); return 0;
      case "version": case "--version": case "-v": console.log(VERSION); return 0;
      case undefined: case "help": case "--help": case "-h": console.log(HELP); return 0;
      default: console.log(`unknown command: ${cmd}\n\n${HELP}`); return 2;
    }
  } catch (e) {
    console.error(`error: ${e.message}`);
    return 1;
  }
}

process.exitCode = main(process.argv.slice(2));
