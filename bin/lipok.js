#!/usr/bin/env node
// lipok — install the Lipok skills into Claude Code and check what they need.
//   npx github:DemchaAV/Lipok install      copy the skills into ~/.claude/skills (after a check)
//   npx github:DemchaAV/Lipok doctor       only the check
//   npx github:DemchaAV/Lipok uninstall    remove the two skill folders
// No dependencies. Written for Windows, macOS and Linux; CI runs it on Windows and Ubuntu.
"use strict";

const fs = require("fs");
const os = require("os");
const path = require("path");
const { spawnSync } = require("child_process");

const ROOT = path.resolve(__dirname, "..");
const SKILLS = ["lipok", "lipok-task"];
const VERSION = require(path.join(ROOT, "package.json")).version;

const ok = (m) => console.log(`  ok    ${m}`);
const bad = (m) => console.log(`  MISS  ${m}`);
const warn = (m) => console.log(`  warn  ${m}`);

function run(cmd, args) {
  const r = spawnSync(cmd, args, { encoding: "utf8", windowsHide: true, timeout: 20000 });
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

// Every check returns true when the skills can work. Optional ones only warn.
function doctor() {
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

  const planStatus = path.join(skillsDir([]), "plan-status", "plan_status.py");
  if (fs.existsSync(planStatus)) ok('plan-status skill (plan position in "status")');
  else warn("optional plan-status skill not found: the status answer will not show the plan's position");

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
// both under names of their own in the folder `side`, which is on the same disk; the old one is
// deleted only when the new one is in place. When a step before that fails, the old skill is put
// back and the copies are removed; what cannot be is named.
function replaceSkill(src, to, side) {
  const name = path.basename(to);
  const tmp = path.join(side, `.${name}.installing-${process.pid}`);
  const old = path.join(side, `.${name}.old-${process.pid}`);
  if (lstat(old)) throw new Error(`${old} is in the way (an earlier run may have left the old skill there)`);
  const had = Boolean(lstat(to));
  const pointed = isLink(to) ? fs.readlinkSync(to) : null;
  let step = `copy to ${tmp}`, aside = false;
  try {
    removeAll(tmp);
    fs.cpSync(src, tmp, { recursive: true });
    if (had) {
      step = "move the old skill aside (is something in it open or running?)";
      setAside(to, old);
      aside = true;
    }
    step = "move the new skill in";
    fs.renameSync(tmp, to);
  } catch (e) {
    let state = `${to} is as it was`, copies = [tmp, old];
    if (e.inPart) { copies = [tmp]; state = `the old skill could not be put together again; a whole copy is in ${old}`; }
    if (aside) {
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

function install(args) {
  const dest = skillsDir(args);
  guardPackage("install into", dest, [dest]);
  const ready = doctor();
  fs.mkdirSync(dest, { recursive: true });
  const updated = [];
  for (const s of SKILLS) {
    const src = path.join(ROOT, "skills", s), to = path.join(dest, s);
    try {
      if (!fs.existsSync(path.join(src, "SKILL.md"))) throw new Error(`package is missing ${src}`);
      replaceSkill(src, to, dest);                    // only the folder we install
    } catch (e) {
      throw updated.length ? new Error(`${e.message}\nalready updated: ${updated.join(" ")}`) : e;
    }
    updated.push(to);
  }
  console.log("\nNext: open a project in the Claude Code app and type  /lipok-task <plan or task>");
  if (!ready) console.log("The skills are in place, but fix the MISS lines above before the first task.");
}

function uninstall(args) {
  const dest = skillsDir(args);
  // only these folders go, so a package elsewhere under dest is safe; so is one behind a link
  guardPackage("uninstall from", dest, SKILLS.map((s) => path.join(dest, s)).filter((p) => !isLink(p)));
  for (const s of SKILLS) {
    const to = path.join(dest, s);
    if (!lstat(to)) { console.log(`not installed ${to}`); continue; }
    const pointed = isLink(to) ? fs.readlinkSync(to) : null;
    removePlace(to);
    if (pointed !== null) sayLink("removed", to, pointed);
    console.log(`removed ${to}`);
  }
  console.log("Task state in ~/.lipok is kept; delete it by hand if you no longer need it.");
}

const HELP = `lipok ${VERSION}
  lipok install [--dir <skills folder>]    check, then copy the skills (default ~/.claude/skills)
  lipok doctor                             check git, gh, python, bash
  lipok uninstall [--dir <skills folder>]  remove the lipok and lipok-task skills
  lipok version`;

function main(argv) {
  const [cmd, ...args] = argv;
  try {
    switch (cmd) {
      case "install": install(args); return 0;
      case "doctor": return doctor() ? 0 : 1;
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
