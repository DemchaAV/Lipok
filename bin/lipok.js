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

// Refuses a target where the command would replace or remove the package's own files (2026-11-15
// audit): the package's skills folder, one inside it, or a folder in `held` that the package lies
// in - its root, its skills folder or one skill, each of which may be a link to somewhere else.
// Called before anything is created or removed.
function guardPackage(action, dest, held) {
  const own = path.join(ROOT, "skills");
  if (inside(realPath(dest), realPath(own))) throw new Error(`refusing to ${action} the package itself: ${dest}`);
  const mine = [ROOT, own, ...SKILLS.map((s) => path.join(own, s))].map(realPath);
  const holder = held.find((d) => mine.some((m) => inside(m, realPath(d))));
  if (holder) throw new Error(`refusing to ${action} a folder that holds the package: ${holder}`);
}

const lstat = (p) => fs.lstatSync(p, { throwIfNoEntry: false });
const isLink = (p) => Boolean(lstat(p)?.isSymbolicLink());

// Removes one skill's place in the skills folder. A link there (a junction on Windows) goes as a
// link: what it points to is not ours. `done` is the word for it in the output.
function removeSkill(to, done) {
  if (!isLink(to)) { fs.rmSync(to, { recursive: true, force: true }); return; }
  const pointed = fs.readlinkSync(to);
  fs.unlinkSync(to);
  console.log(`${done} the link ${to} (it pointed to ${pointed}, which is left as it was)`);
}

function install(args) {
  const dest = skillsDir(args);
  guardPackage("install into", dest, [dest]);
  const ready = doctor();
  fs.mkdirSync(dest, { recursive: true });
  for (const s of SKILLS) {
    const src = path.join(ROOT, "skills", s);
    if (!fs.existsSync(path.join(src, "SKILL.md"))) throw new Error(`package is missing ${src}`);
    const to = path.join(dest, s);
    const tmp = path.join(dest, `.${s}.installing-${process.pid}`);
    fs.rmSync(tmp, { recursive: true, force: true });
    fs.cpSync(src, tmp, { recursive: true });         // copy first: a failed copy leaves the old skill
    removeSkill(to, "replaced");                      // only the folder we install
    fs.renameSync(tmp, to);
    console.log(`installed ${to}`);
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
    removeSkill(to, "removed");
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
