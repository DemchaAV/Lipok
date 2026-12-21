#!/usr/bin/env bash
# The installers and links: `bin/lipok.js install|uninstall` and `install.sh` with a skills folder
# reached through a link (a junction on Windows), a path that does not exist yet, another letter
# case or a short name. Checked: the package's own folder is refused however it is spelled, before
# anything is created or removed; a skill folder that is itself a link is replaced or removed as a
# link, and what it points to stays whole; an install that fails leaves the old skill as it was and
# nothing else behind; install.sh finds a non-ASCII path in any locale. Everything happens on copies
# of the package in the case's folder, always with an explicit target: these commands delete folders.
. "$(dirname "$0")/../lib.sh"
ROOT="$(cd "$ACC/../.." && pwd)"
W="$CASE_DIR/w"; mkdir -p "$W"
export CLAUDE_SKILLS_DIR="$CASE_DIR/default-skills"   # a check that forgets its target lands here

skip() { echo "SKIP $CASE/$1: $2"; }
mkpkg() { mkdir -p "$1"; cp -R "$ROOT/bin" "$ROOT/skills" "$ROOT/package.json" "$ROOT/install.sh" "$1/"; }
# link <what it points to> <the link>: a junction on Windows (Git Bash's ln -s copies), else a symlink
link() { node -e 'const [t, l] = process.argv.slice(1); require("fs").symlinkSync(t, l, "junction")' "$1" "$2"; }
is_link() { [ -L "$1" ]; }
gone() { [ ! -e "$1" ] && [ ! -L "$1" ]; }
real_dir() { [ -d "$1" ] && [ ! -L "$1" ]; }
sum() { (cd "$1" && find . | LC_ALL=C sort && find . -type f -exec cksum {} + | LC_ALL=C sort); }

# do_<way> <package> <target>: the three commands that change a skills folder
do_node() { node "$1/bin/lipok.js" install --dir "$2"; }
do_sh() { CLAUDE_SKILLS_DIR="$2" bash "$1/install.sh"; }
do_un() { node "$1/bin/lipok.js" uninstall --dir "$2"; }

# refused <name> <package> <target>: every command refuses it and leaves the package as it was,
# file for file. A command that got through has damaged the package, so the next one gets a new copy.
refused() {
  local name="$1" pkg="$2" to="$3" way before
  for way in node sh un; do
    before=$(sum "$pkg")
    case "$way" in un) t "$name-$way" 1 "refusing to uninstall from" -- do_un "$pkg" "$to" ;;
      *) t "$name-$way" 1 "refusing to install into" -- "do_$way" "$pkg" "$to" ;; esac
    if [ "$before" = "$(sum "$pkg")" ]; then ok "$name-$way-whole"
    else no "$name-$way-whole" "the package changed"; rm -rf "${pkg:?}/skills"; mkpkg "$pkg"; fi
  done
}

# --- the package's own folder, under other names ------------------------------------------------
P="$W/pkg"; mkpkg "$P"
link "$P/skills" "$W/to-skills"
link "$P" "$W/to-pkg"
link "$P/skills/lipok/references" "$W/to-skill"
t links-made 0 "" -- is_link "$W/to-skills"
refused plain "$P" "$P/skills"
refused link-to-skills "$P" "$W/to-skills"
refused link-to-package "$P" "$W/to-pkg/skills"
refused link-to-skill "$P" "$W/to-skill"   # the link's own parent is not the package's
refused link-inside-skill "$P" "$W/to-skills/lipok"
refused link-not-there-yet "$P" "$W/to-skills/new/deep"
refused dotdot "$P" "$P/none/../skills"   # on Linux `none` is really looked up: no such folder
refused package-through-link "$W/to-pkg" "$P/skills"

# the package lies where a target skill would go: installing or removing that skill deletes it
mkdir -p "$W/holder"; mkpkg "$W/holder/lipok"; link "$W/holder" "$W/to-holder"
refused holds-package "$W/holder/lipok" "$W/to-holder"

# only a part of the package lies there: its root, while `skills` is a link to elsewhere; or one
# skill, while the package links to it
mkdir -p "$W/root-in"; mkpkg "$W/root-in/lipok"; mv "$W/root-in/lipok/skills" "$W/moved-skills"
link "$W/moved-skills" "$W/root-in/lipok/skills"
refused holds-root "$W/root-in/lipok" "$W/root-in"
mkdir -p "$W/skill-in"; mkpkg "$W/pkg-of-links"; mv "$W/pkg-of-links/skills/lipok" "$W/skill-in/lipok"
link "$W/skill-in/lipok" "$W/pkg-of-links/skills/lipok"; before=$(sum "$W/skill-in")
refused holds-skill "$W/pkg-of-links" "$W/skill-in"
eq holds-skill-content "$before" "$(sum "$W/skill-in")"

# a folder deep in one skill is a link into the place of the installed one
PL="$W/pkg-inner"; mkpkg "$PL"; mkdir -p "$W/inner/lipok/more"; echo more > "$W/inner/lipok/more/file"
link "$W/inner/lipok/more" "$PL/skills/lipok/references/more"; before=$(sum "$W/inner")
refused holds-inner "$PL" "$W/inner"
eq holds-inner-content "$before" "$(sum "$W/inner")"

# the package lies beside the skills: an install there is refused as before, an uninstall only
# removes the two skills
mkdir -p "$W/beside/lipok"; mkpkg "$W/beside/clone"; link "$W/beside/clone" "$W/beside/lipok-task"
before=$(sum "$W/beside/clone")
t beside-node 1 "a folder that holds the package" -- do_node "$W/beside/clone" "$W/beside"
t beside-sh 1 "a folder that holds the package" -- do_sh "$W/beside/clone" "$W/beside"
t beside-un 0 "removed" -- do_un "$W/beside/clone" "$W/beside"
t beside-un-gone 0 "" -- gone "$W/beside/lipok"
t beside-un-link-gone 0 "" -- gone "$W/beside/lipok-task"
eq beside-whole "$before" "$(sum "$W/beside/clone")"

if [ -e "$W/PKG/SKILLS" ]; then
  refused letter-case "$P" "$W/PKG/SKILLS"
  refused letter-case-new "$P" "$W/PKG/SKILLS/new"
else for n in letter-case letter-case-new; do skip "$n" "this file system tells letter case apart"; done; fi
if command -v cygpath >/dev/null 2>&1; then
  mkpkg "$W/a long package name"
  short=$(cygpath -d "$W/a long package name" 2>/dev/null | tr '\\' '/')
  case "$short" in
    *~*) refused short-name "$W/a long package name" "$short/skills" ;;
    *) skip short-name "this drive makes no 8.3 names" ;;
  esac
  refused long-form "$P" "//?/$(cygpath -m "$P")/skills"
  refused backslashes "$P" "$(cygpath -w "$P")\\skills"
  m=$(cygpath -m "$P"); share="//localhost/${m%%:*}\$${m#*:}"   # the same disk, as a network share
  if [ -d "$share/skills" ]; then refused share-name "$P" "$share/skills"
  else skip share-name "the disk's administrative share is not open to this user"; fi
else for n in short-name long-form backslashes share-name; do skip "$n" "a Windows spelling"; done; fi

# --- not the package: still installed -----------------------------------------------------------
installed() { diff -rq "$P/skills/lipok" "$1/lipok" && diff -rq "$P/skills/lipok-task" "$1/lipok-task"; }
mkdir -p "$W/elsewhere"; link "$W/elsewhere" "$W/to-elsewhere"
for way in node sh; do
  t "through-link-$way" 0 "installed" -- "do_$way" "$P" "$W/to-elsewhere/$way/skills"
  t "through-link-$way-there" 0 "" -- installed "$W/elsewhere/$way/skills"
  t "near-name-$way" 0 "installed" -- "do_$way" "$P" "$P/skills-$way"   # beside skills/, not in it
  t "near-name-$way-there" 0 "" -- installed "$P/skills-$way"
done
t near-name-un 0 "removed" -- do_un "$P" "$P/skills-node"
t near-name-un-gone 0 "" -- gone "$P/skills-node/lipok"

# a skills folder that is a link to nothing: an error, and nothing appears where it points
link "$W/nowhere" "$W/to-nowhere"
for way in node sh; do
  t "dangling-target-$way" 1 "" -- "do_$way" "$P" "$W/to-nowhere"
  t "dangling-target-$way-nothing" 0 "" -- gone "$W/nowhere"
done

# install.sh cannot tell where the target is: it stops, and does not take another folder for it
mkdir -p "$W/cwd"
lost() { (cd "$W/cwd" && CLAUDE_SKILLS_DIR="$1" timeout 60 bash "$P/install.sh"); }   # it must also end
if command -v cygpath >/dev/null 2>&1; then
  for d in Q R S T U V W X Y Z ""; do [ -n "$d" ] && [ ! -d "$d:/" ] && break; done
  if [ -n "$d" ]; then t lost-drive 1 "no such drive" -- lost "$d:\\new\\skills"
  else skip lost-drive "every drive letter is in use"; fi
  t lost-half-path 1 "not a full path" -- lost "C:new"
  t lost-no-drive 1 "not a full path" -- lost "\\new\\skills"
  t lost-volume 1 "cannot create directory" -- lost "\\\\?\\Volume{none}\\new"
  eq lost-cwd "" "$(ls -A "$W/cwd")"
else for n in lost-drive lost-half-path lost-no-drive lost-volume lost-cwd; do skip "$n" "a Windows spelling"; done; fi
mkdir -p "$W/locked"; chmod 000 "$W/locked"
if (cd "$W/locked") 2>/dev/null; then skip lost-locked "this user can enter a folder with no rights"
else
  t lost-locked 1 "ermission denied" -- lost "$W/locked/new/skills"
  eq lost-locked-stops "" "$(lost "$W/locked/new/skills" 2>&1 | grep mkdir)"   # not even tried
fi
chmod 755 "$W/locked"

# --- a path that is not ASCII, in a locale that knows only ASCII --------------------------------
N="$W/каталог é"; mkdir -p "$N"
in_locale() { # in_locale <C|POSIX|LANG> <cmd...>
  ( unset LC_ALL LC_CTYPE LANG; if [ "$1" = LANG ]; then export LANG=C; else export LC_ALL="$1"; fi; shift; "$@" )
}
mkpkg "$N/pkg"; link "$P/skills" "$N/to-skills"
for l in C POSIX LANG; do
  spell="plain"; command -v cygpath >/dev/null 2>&1 && spell="plain drive backslash posix"
  for how in $spell; do
    d="$N/$l-$how/skills"; mkdir -p "$d"; top=$(ls -A "$W"); mid=$(ls -A "$N"); n="ascii-locale-$l-$how"
    case "$how" in drive) to=$(cygpath -m "$d") ;; backslash) to=$(cygpath -w "$d") ;; posix) to=$(cygpath -u "$d") ;; *) to="$d" ;; esac
    t "$n" 0 "installed" -- in_locale "$l" do_sh "$P" "$to"
    t "$n-there" 0 "" -- installed "$d"
    t "$n-new" 0 "installed" -- in_locale "$l" do_sh "$P" "$to/new é"   # not there yet
    t "$n-new-there" 0 "" -- installed "$d/new é"
    eq "$n-no-other" "$top$mid" "$(ls -A "$W")$(ls -A "$N")"
  done
  before=$(sum "$P"); top=$(ls -A "$W"); mid=$(ls -A "$N")
  t "ascii-locale-$l-link" 1 "refusing to install into" -- in_locale "$l" do_sh "$P" "$N/to-skills"
  t "ascii-locale-$l-link-new" 1 "refusing to install into" -- in_locale "$l" do_sh "$P" "$N/to-skills/new"
  eq "ascii-locale-$l-link-whole" "$before" "$(sum "$P")"
  t "ascii-locale-$l-package" 0 "installed" -- in_locale "$l" do_sh "$N/pkg" "$W/from-$l"
  t "ascii-locale-$l-package-there" 0 "" -- installed "$W/from-$l"
  t "ascii-locale-$l-package-self" 1 "refusing to install into" -- in_locale "$l" do_sh "$N/pkg" "$N/pkg/skills"
  eq "ascii-locale-$l-no-other" "$(printf '%s\nfrom-%s' "$top" "$l" | LC_ALL=C sort)$mid" "$(ls -A "$W" | LC_ALL=C sort)$(ls -A "$N")"
done

# --- a skill folder that is itself a link -------------------------------------------------------
# users <name>: a skills folder where lipok is a link to the user's own folder, lipok-task a link
# to nothing, and another skill is not ours
users() {
  mkdir -p "$W/$1/skills/other" "$W/$1/mine/sub"
  echo mine > "$W/$1/mine/sub/file"; echo other > "$W/$1/skills/other/SKILL.md"
  link "$W/$1/mine" "$W/$1/skills/lipok"; link "$W/$1/missing" "$W/$1/skills/lipok-task"
}
for way in node sh un; do
  users "u-$way"; U="$W/u-$way"; mine=$(sum "$U/mine")
  shown=$("do_$way" "$P" "$U/skills" 2>&1); rc=$?
  eq "skill-link-$way" 0 "$rc"
  case "$way" in un) word=removed ;; *) word=replaced ;; esac
  said() { printf "%s\n" "$shown" | tr "\\\\" / | grep "$word the link .*/skills/$1 (it pointed to .*/u-$way/$2"; }
  t "skill-link-$way-said" 0 "" -- said lipok mine
  t "skill-link-$way-dangling-said" 0 "" -- said lipok-task missing
  eq "skill-link-$way-content" "$mine" "$(sum "$U/mine")"
  t "skill-link-$way-nothing-made" 0 "" -- gone "$U/missing"
  t "skill-link-$way-other" 0 "" -- test -f "$U/skills/other/SKILL.md"
  if [ "$way" = un ]; then
    t skill-link-un-gone 0 "" -- gone "$U/skills/lipok"
    t skill-link-un-dangling-gone 0 "" -- gone "$U/skills/lipok-task"
    t skill-link-un-again 0 "not installed" -- do_un "$P" "$U/skills"
  else
    t "skill-link-$way-dir" 0 "" -- real_dir "$U/skills/lipok"
    t "skill-link-$way-there" 0 "" -- installed "$U/skills"
  fi
done

# the link points into the package itself (a working copy linked in): only the link goes
for way in node sh un; do
  mkdir -p "$W/dev-$way"; link "$P/skills/lipok" "$W/dev-$way/lipok"; before=$(sum "$P/skills")
  t "dev-link-$way" 0 "the link" -- "do_$way" "$P" "$W/dev-$way"
  eq "dev-link-$way-package" "$before" "$(sum "$P/skills")"
done

# --- an install that fails ----------------------------------------------------------------------
# older <dir>: a skills folder with an older copy of both skills
older() {
  local s f
  mkdir -p "$1/lipok/sub" "$1/lipok-task/sub"
  for s in lipok lipok-task; do for f in SKILL.md old-file sub/a sub/b; do echo "old $s $f" > "$1/$s/$f"; done; done
}
# a file of the old skill is held open by another process
if command -v cygpath >/dev/null 2>&1; then
  hold() { # hold <file> <mark>: open, not shared, until <mark>.end appears (a minute at most)
    bg "$2.out" -- powershell.exe -NoProfile -Command "\$f = [IO.File]::Open('$(cygpath -w "$1")', 'Open', 'Read', 'None')
      [IO.File]::WriteAllText('$(cygpath -w "$2").held', ''); \$n = 0
      while (-not [IO.File]::Exists('$(cygpath -w "$2").end') -and \$n++ -lt 600) { Start-Sleep -Milliseconds 100 }"
  }
  for way in node sh; do for s in lipok lipok-task; do
    n="held-$way-$s"; D="$W/$n"; older "$D"; before=$(sum "$D/$s"); names=$(ls -A "$D")
    hold "$D/$s/sub/a" "$W/$n"; t "$n-held" 0 "" -- wait_for 30 test -e "$W/$n.held"
    shown=$("do_$way" "$P" "$D" 2>&1); rc=$?
    : > "$W/$n.end"; wait "$BGPID"
    eq "$n" 1 "$rc"
    t "$n-said" 0 "$s is as it was" -- printf '%s\n' "$shown"
    eq "$n-whole" "$before" "$(sum "$D/$s")"
    eq "$n-nothing-left" "$names" "$(ls -A "$D")"
    if [ "$s" = lipok-task ]; then
      t "$n-first" 0 "already updated: " -- printf '%s\n' "$shown"
      t "$n-first-there" 0 "" -- diff -rq "$P/skills/lipok" "$D/lipok"
    fi
  done; done
else skip held "an open file does not stop a rename on this system"; fi
# the skills folder cannot be written
D="$W/read-only"; older "$D"; before=$(sum "$D"); chmod 555 "$D"
if (: > "$D/try") 2>/dev/null; then rm -f "$D/try"; skip read-only "this user can write to a folder without the right to"
else for way in node sh; do
  t "read-only-$way" 1 "is as it was" -- "do_$way" "$P" "$D"
  eq "read-only-$way-whole" "$before" "$(sum "$D")"
done; fi
chmod 755 "$D"

# Every step made to fail, on every system: stand-ins for mv, cp and rm on PATH, and for three calls
# of Node's fs. BREAK names the step: `aside` and `in` refuse the rename; `half` is a disk that
# cannot rename the old folder and a delete that stops in the middle, `half-copy` that disk and a
# copy that stops, `copied` that disk alone;
# `half-in` stops while the new skill moves in; `in-held` and `half-held` are `in` and `half` when
# the copy cannot be deleted either; `half-full` is `half` when the disk fills up on the way back;
# `stuck` is `in` when the old skill cannot go back; `old-stays` cannot delete the old copy.
mkdir -p "$W/fail"
cat > "$W/fail/mv" <<'S'
#!/bin/sh
case "$BREAK:$1:$2" in
  aside:*:*/.lipok.old-*|in*:*/.lipok.installing-*:*|stuck:*/.lipok.*:*) echo "mv: refused" >&2; exit 1 ;;
  half:*:*/.lipok.old-*|half-full:*:*/.lipok.old-*|half-held:*:*/.lipok.old-*) cp -R "$1" "$2"; /bin/rm -r "$1/sub" "$1/old-file"; exit 1 ;;
  half-copy:*:*/.lipok.old-*) mkdir "$2"; cp "$1/SKILL.md" "$2/"; exit 1 ;;
  grown:*:*/.lipok.old-*) mkdir "$2"; echo part > "$2/SKILL.md"; : > "$1/added"; exit 1 ;;
  back-copied:*/.lipok.installing-*:*) exit 1 ;;
  back-copied:*/.lipok.old-*:*) cp -R "$1" "$2"; /bin/rm "$1/SKILL.md"; exit 1 ;;
  copied:*:*/.lipok.old-*) cp -R "$1" "$2" && /bin/rm -r "$1"; exit ;;
  half-in:*/.lipok.installing-*:*) mkdir "$2"; cp "$1/SKILL.md" "$2/new-only"; exit 1 ;;
esac
exec /bin/mv "$@"
S
cat > "$W/fail/cp" <<'S'
#!/bin/sh
case "$BREAK:$1" in half-full:-Rpn) mkdir -p "$3/sub"; : > "$3/old-file"; : > "$3/sub/a"; : > "$3/sub/b"; exit 1 ;; esac
exec /bin/cp "$@"
S
cat > "$W/fail/rm" <<'S'
#!/bin/sh
case "$BREAK:$*" in old-stays:*/.lipok.old-*|half-held:*/.lipok.old-*|in-held:*/.lipok.installing-*)
  if [ -e "$2" ]; then echo "rm: refused" >&2; exit 1; fi ;;
esac
exec /bin/rm "$@"
S
mkdir -p "$W/no-find"; printf '#!/bin/sh\nexit 127\n' > "$W/no-find/find"
chmod +x "$W/fail/mv" "$W/fail/cp" "$W/fail/rm" "$W/no-find/find"
cat > "$W/fail/fs.cjs" <<'S'
const fs = require("fs"), path = require("path"), B = process.env.BREAK;
const { renameSync, rmSync, cpSync } = fs;
const no = (code) => { throw Object.assign(new Error(`${code}: refused`), { code }); };
const is = (p, what) => path.basename(p).startsWith(`.lipok.${what}-`);
fs.renameSync = (a, b) => {
  if (is(b, "old")) { if (B === "aside") no("EPERM"); if (/^(half|half-copy|half-held|half-full|copied)$/.test(B)) no("EXDEV"); }
  if (is(a, "installing") && /^(in|half-in|in-held|stuck)$/.test(B)) no("EPERM");
  if (is(a, "old") && B === "stuck") no("EPERM");
  return renameSync(a, b);
};
fs.cpSync = (a, b, o) => {
  if (B === "half-copy" && is(b, "old")) { fs.mkdirSync(b); fs.copyFileSync(path.join(a, "SKILL.md"), path.join(b, "SKILL.md")); no("EIO"); }
  if (B === "half-full" && is(a, "old")) { fs.mkdirSync(path.join(b, "sub")); fs.writeFileSync(path.join(b, "sub", "a"), ""); no("ENOSPC"); }
  return cpSync(a, b, o);
};
fs.rmSync = (p, o) => {
  if (/^(old-stays|half-held)$/.test(B) && is(p, "old") && fs.existsSync(p)) no("EPERM");
  if (B === "in-held" && is(p, "installing") && fs.existsSync(p)) no("EPERM");
  if (/^half(-held|-full)?$/.test(B) && path.basename(p) === "lipok") { rmSync(path.join(p, "sub"), o); rmSync(path.join(p, "old-file"), o); no("EPERM"); }
  return rmSync(p, o);
};
S
FAILBIN="$W/fail"; command -v cygpath >/dev/null 2>&1 && FAILBIN=$(cygpath -u "$FAILBIN")
broken_node() { BREAK="$1" node -r "$W/fail/fs.cjs" "$2/bin/lipok.js" install --dir "$3"; }
broken_sh() { BREAK="$1" PATH="$FAILBIN:$PATH" CLAUDE_SKILLS_DIR="$3" bash "$2/install.sh"; }
for way in node sh; do
  for b in aside half half-copy in half-in; do
    n="fail-$b-$way"; D="$W/$n"; older "$D"; before=$(sum "$D")
    t "$n" 1 "lipok is as it was" -- "broken_$way" "$b" "$P" "$D"
    eq "$n-whole" "$before" "$(sum "$D")"   # the whole skills folder: nothing is left beside the skills
  done
  for b in in-held half-held; do   # the old skill comes back; the copy that stays is named
    n="fail-$b-$way"; D="$W/$n"; older "$D"; before=$(sum "$D/lipok")
    t "$n" 1 "lipok is as it was; delete " -- "broken_$way" "$b" "$P" "$D"
    eq "$n-whole" "$before" "$(sum "$D/lipok")"
  done
  n="fail-stuck-$way"; D="$W/$n"; older "$D"; before=$(sum "$D/lipok")
  t "$n" 1 "could not be put back; it is in " -- "broken_$way" stuck "$P" "$D"
  eq "$n-kept" "$before" "$(sum "$D"/.lipok.old-*)"
  eq "$n-copy-gone" "" "$(ls -A "$D" | grep installing)"
  n="fail-half-full-$way"; D="$W/$n"; older "$D"; before=$(sum "$D/lipok")
  t "$n" 1 "could not be put together again" -- "broken_$way" half-full "$P" "$D"
  eq "$n-kept" "$before" "$(sum "$D"/.lipok.old-*)"
  D="$W/fail-first-$way"   # no older skill there: nothing at all is left
  t "fail-first-$way" 1 "could not move the new skill in" -- "broken_$way" in "$P" "$D"
  eq "fail-first-$way-empty" "" "$(ls -A "$D")"
  users "fail-link-$way"; U="$W/fail-link-$way"; before=$(ls -lA "$U/skills" | grep lipok); mine=$(sum "$U/mine")
  t "fail-link-$way" 1 "is as it was" -- "broken_$way" in "$P" "$U/skills"
  eq "fail-link-$way-kept" "$before" "$(ls -lA "$U/skills" | grep lipok)"
  eq "fail-link-$way-content" "$mine" "$(sum "$U/mine")"
  D="$W/fail-copied-$way"; older "$D"
  t "fail-copied-$way" 0 "installed" -- "broken_$way" copied "$P" "$D"
  t "fail-copied-$way-there" 0 "" -- installed "$D"
  eq "fail-copied-$way-nothing-left" "lipok lipok-task" "$(ls -A "$D" | xargs)"
  D="$W/fail-old-stays-$way"; older "$D"; before=$(sum "$D/lipok")
  t "fail-old-stays-$way" 0 "the old copy could not be removed" -- "broken_$way" old-stays "$P" "$D"
  t "fail-old-stays-$way-there" 0 "" -- installed "$D"
  eq "fail-old-stays-$way-kept" "$before" "$(sum "$D"/.lipok.old-*)"
done
# mv that copies, in install.sh only: a file appears in the skill while the copy aside fails, and
# the part that was copied is not written over the whole; the way back is a copy that stops
D="$W/fail-grown"; older "$D"
t fail-grown 1 "could not be put together again" -- broken_sh grown "$P" "$D"
eq fail-grown-kept "old lipok SKILL.md" "$(cat "$D/lipok/SKILL.md")"
D="$W/fail-back-copied"; older "$D"; before=$(sum "$D/lipok")
t fail-back-copied 1 "one of them in part" -- broken_sh back-copied "$P" "$D"
eq fail-back-copied-kept "$before" "$(sum "$D/lipok")"

# without find install.sh could not tell whether the old skill came back: it does not begin
D="$W/no-find-there"; older "$D"; before=$(sum "$D"); NOFIND="$W/no-find"
command -v cygpath >/dev/null 2>&1 && NOFIND=$(cygpath -u "$NOFIND")
t no-find 1 "could not list" -- env PATH="$NOFIND:$PATH" CLAUDE_SKILLS_DIR="$D" bash "$P/install.sh"
eq no-find-whole "$before" "$(sum "$D")"

# an old copy with the name this run would use is not deleted: it may be the only one
D="$W/in-the-way"; older "$D"
t in-the-way-sh 1 "is in the way" -- env CLAUDE_SKILLS_DIR="$D" bash -c 'mkdir "$1/.lipok.old-$$"; echo kept > "$1/.lipok.old-$$/file"; exec bash "$2/install.sh"' - "$D" "$P"
eq in-the-way-sh-kept kept "$(cat "$D"/.lipok.old-*/file)"
D="$W/in-the-way-node"; older "$D"
cat > "$W/fail/way.cjs" <<'S'
const d = `${process.argv[4]}/.lipok.old-${process.pid}`, fs = require("fs");
fs.mkdirSync(d); fs.writeFileSync(`${d}/file`, "kept\n");
S
t in-the-way-node 1 "is in the way" -- node -r "$W/fail/way.cjs" "$P/bin/lipok.js" install --dir "$D"
eq in-the-way-node-kept kept "$(cat "$D"/.lipok.old-*/file)"

t default-untouched 0 "" -- gone "$CASE_DIR/default-skills"
done_case
