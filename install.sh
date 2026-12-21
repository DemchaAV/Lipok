#!/usr/bin/env bash
# install.sh — copy the Lipok skills into Claude Code's skills folder (no Node needed).
# Replaces only the folders it installs (lipok, lipok-task); everything else there is left alone.
set -eu
unset CDPATH   # with it set, `cd` may go elsewhere and print where
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
SKILLS="lipok lipok-task"
DEST="${CLAUDE_SKILLS_DIR:-$HOME/.claude/skills}"

# real_path <path>: where it really is, links followed; the part that does not exist yet is kept
# as given, under the deepest folder that does. Creates nothing. Every step that can fail says
# `|| return 1`: set -e is off inside $(...), and an empty path would become another folder.
# Git Bash's own `cd` reads C:/... in any locale; cygpath garbles non-ASCII names in the C locale.
real_path() {
  local d="$1" rest="" part
  case "$OSTYPE" in msys*|cygwin*)
    case "$d" in '\\'*) ;; '\'*) echo "not a full path: $1" >&2; return 1 ;; esac   # \name: which drive?
    d="${d//\\//}"
    case "$d" in [A-Za-z]:|[A-Za-z]:[!/]*) echo "not a full path: $1" >&2; return 1 ;; esac ;;
  esac
  while [ ! -d "$d" ]; do
    rest="$(basename -- "$d")/$rest"; d="$(dirname -- "$d")"
    case "$OSTYPE:$d" in msys*:[A-Za-z]:|cygwin*:[A-Za-z]:)   # a drive's root; without the slash it is no folder
      d="$d/"; [ -d "$d" ] || { echo "no such drive: $d" >&2; return 1; } ;;
    esac
  done
  d="$(cd -P -- "$d" && pwd -P)" || return 1
  while [ -n "$rest" ]; do
    part="${rest%%/*}"; rest="${rest#*/}"
    case "$part" in
      ''|.) ;;
      ..) d="$(dirname -- "$d")" ;;
      *) d="${d%/}/$part"; if [ -d "$d" ]; then d="$(cd -P -- "$d" && pwd -P)" || return 1; fi ;;
    esac
  done
  printf '%s\n' "$d"
}
# inside <a> <b>: a is b or lies somewhere inside it (both from real_path). -ef asks the file
# system whether two paths are one folder, whatever their letter case or spelling.
inside() {
  local d="$1"
  while :; do
    if [ "$d" = "$2" ] || [ "$d" -ef "$2" ]; then return 0; fi
    if [ "$d" = / ]; then return 1; fi
    d="${d%/*}"; d="${d:-/}"
  done
}

there() { [ -e "$1" ] || [ -L "$1" ]; }                       # a link to nothing is there too
names() { find "$1" 2>/dev/null | LC_ALL=C sort; }            # every name in a folder; a link is one name

UPDATED=""; LEFT=""
drop() { rm -rf "$1" || LEFT="$LEFT; delete $1 by hand"; }    # what cannot go is named by stop
stop() {
  echo "error: $1$LEFT" >&2
  if [ -n "$UPDATED" ]; then echo "already updated:$UPDATED" >&2; fi
  exit 1
}

# replace_skill <source> <place> <side>: puts a copy of source at place. The copy is made first and
# the old skill (or link) is moved aside, both under names of their own in the folder `side`, which
# is on the same disk; the old one is deleted only when the new one is in place. When a step before
# that fails, the old skill is put back and the copies are removed; what cannot be is named.
replace_skill() {
  local src="$1" to="$2" side="$3" name tmp old before="" link=""
  name="$(basename -- "$to")"; tmp="$side/.$name.installing-$$"; old="$side/.$name.old-$$"
  if there "$old"; then stop "$old is in the way (an earlier run may have left the old skill there)"; fi
  rm -rf "$tmp"
  if ! cp -R "$src" "$tmp"; then drop "$tmp"; stop "could not copy to $tmp; $to is as it was"; fi
  if there "$to"; then
    before="$(names "$to")"      # undo compares by it, so it cannot do without
    if [ -z "$before" ]; then drop "$tmp"; stop "could not list $to (is find missing?); it is as it was"; fi
    if [ -L "$to" ]; then link="$(readlink "$to")"; fi
    if ! mv "$to" "$old"; then
      undo "could not move the old skill aside (is something in it open or running?)" "$to" "$old" "$tmp" "$before"
    fi
  fi
  if ! mv "$tmp" "$to"; then       # nothing is at `to` now, so mv cannot put the copy inside it
    if ! rm -rf "$to"; then
      drop "$tmp"; stop "could not move the new skill in; $to is unfinished, and the old skill, if there was one, is in $old"
    fi
    undo "could not move the new skill in" "$to" "$old" "$tmp" "$before"
  fi
  if [ -n "$link" ]; then echo "replaced the link $to (it pointed to $link, which is left as it was)"; fi
  echo "installed $to"
  UPDATED="$UPDATED $to"
  rm -rf "$old" || echo "warning: $to is the new skill, but the old copy could not be removed: delete $old by hand" >&2
}
# undo <what failed> <place> <old> <copy> <names before>: puts the old skill back, removes the copy
# and stops. The old skill first: the copy may be held open. Where a rename is not possible (a lower
# layer of a container's disk) mv copies and then deletes, so place and old may each be in part:
# what is still in the place is never written over, and old goes only when both hold the same.
undo() {
  local state="$2 is as it was"
  if there "$3"; then
    if [ "$(names "$2")" = "$5" ]; then drop "$3"          # it never left
    elif there "$2"; then
      cp -Rpn "$3/." "$2/" 2>/dev/null || :                 # some versions fail when they skip a file
      if diff -r "$3" "$2" >/dev/null 2>&1; then drop "$3"
      else state="the old skill could not be put together again; its files are in $3 and $2"; fi
    elif ! mv "$3" "$2"; then
      state="the old skill could not be put back; it is in $3"
      if there "$2"; then state="$state and $2, one of them in part"; fi
    fi
  fi
  drop "$4"
  stop "$1; $state"
}

# Installing into the package's own skills folder (or a folder inside it, or one that contains
# it) would replace or remove the package's own files (2026-11-15 audit). Checked before the
# target is created. "Contains it" is asked of the package's root, its skills folder, each skill
# and every linked folder in a skill: any of them may be somewhere else.
SRC="$(real_path "$ROOT/skills")"
DEST="$(real_path "$DEST")"
if inside "$DEST" "$SRC"; then echo "refusing to install into the package itself: $DEST"; exit 1; fi
parts() {
  printf '%s\n' "$ROOT" "$ROOT/skills"
  for s in $SKILLS; do echo "$ROOT/skills/$s"; find "$ROOT/skills/$s/" -type l 2>/dev/null; done
}
while IFS= read -r m; do
  m="$(real_path "$m")"
  if inside "$m" "$DEST"; then echo "refusing to install into a folder that holds the package: $DEST"; exit 1; fi
done < <(parts)
mkdir -p "$DEST"
for s in $SKILLS; do
  [ -f "$SRC/$s/SKILL.md" ] || stop "missing $SRC/$s"
  replace_skill "$SRC/$s" "$DEST/$s" "$DEST"
done
