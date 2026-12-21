#!/usr/bin/env bash
# The installers and links: `bin/lipok.js install|uninstall` and `install.sh` with a skills folder
# reached through a link (a junction on Windows), a path that does not exist yet, another letter
# case or a short name. Checked: the package's own folder is refused however it is spelled, before
# anything is created or removed; a skill folder that is itself a link is replaced or removed as a
# link, and what it points to stays whole. Everything happens on copies of the package in the
# case's folder, always with an explicit target: these commands delete folders.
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
# (a cygpath that knows the package's path and not the target's)
mkdir -p "$W/stub" "$W/cwd"
printf '#!/bin/sh\ncase "$2" in */lost/*) exit 1 ;; esac\nprintf "%%s\\n" "$2"\n' > "$W/stub/cygpath"
chmod +x "$W/stub/cygpath"
STUB="$W/stub"; command -v cygpath >/dev/null 2>&1 && STUB=$(cygpath -u "$STUB")
lost() { (cd "$W/cwd" && PATH="$1" do_sh "$P" "$2"); }
t lost-cygpath 1 "" -- lost "$STUB:$PATH" "$W/lost/skills"
t lost-cygpath-nothing 0 "" -- gone "$W/lost"
eq lost-cygpath-cwd "" "$(ls -A "$W/cwd")"
mkdir -p "$W/locked"; chmod 000 "$W/locked"
if (cd "$W/locked") 2>/dev/null; then skip lost-locked "this user can enter a folder with no rights"
else
  t lost-locked 1 "ermission denied" -- lost "$PATH" "$W/locked/new/skills"
  eq lost-locked-stops "" "$(lost "$PATH" "$W/locked/new/skills" 2>&1 | grep mkdir)"   # not even tried
fi
chmod 755 "$W/locked"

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

t default-untouched 0 "" -- gone "$CASE_DIR/default-skills"
done_case
