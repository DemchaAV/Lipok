#!/usr/bin/env bash
# install.sh — copy the Lipok skills into Claude Code's skills folder (no Node needed).
# Replaces only the folders it installs (lipok, lipok-task, lipok-guard); everything else there is
# left alone.
set -eu
unset CDPATH   # with it set, `cd` may go elsewhere and print where
ROOT="$(cd "$(dirname "$0")" && pwd -P)"
# lipok-guard is a Claude Code mod, not a skill, and calls lipok's scripts beside it: it goes in last
SKILLS="lipok lipok-task lipok-guard"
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

mark() { case "$1" in lipok-guard) echo .claude-plugin/plugin.json ;; *) echo SKILL.md ;; esac; }   # what makes it whole

# our_mod <folder>: its manifest is valid JSON whose own "name" (not one deeper in it) is lipok-guard.
# bin/lipok.js decides the same with JSON.parse; without a parser the text is reduced step by step.
# Control characters stand for the parts, as no valid string holds one: \5 the string "name", \6
# "lipok-guard", \7 any other string, \10 any other value (\2 is a line end or tab, \1 what may not
# be there). Then the innermost lists and objects become values until only the members of the outer
# object are left; the last "name" counts. Whatever does not reduce is not ours, and neither is a
# manifest that writes plain letters as \u00xx: it might hide a name.
our_mod() {
  local name=$'\005' ours=$'\006' str=$'\007' val=$'\010' ws=$'\002' a=$'\003' b=$'\004' bom=$'\357\273\277' any key
  any="[$name$ours$str$val]"; key="[$name$ours$str]"
  [ yes = "$( { LC_ALL=C tr '\000-\010\013\014\016-\037' '\001' < "$1/$(mark lipok-guard)" | LC_ALL=C tr '\t\n\r\177' '\002\002\002x' |
    LC_ALL=C sed -nE -e "s/^$bom//" -e '/\\u00[2-7]/d' -e 's,\\(["\\/bfnrt]|u[0-9a-fA-F]{4}),~,g' \
      -e 's/"([^"[:cntrl:]\]*)"/'"$a\\1$b/g" -e "s/${a}name$b/$name/g" -e "s/${a}lipok-guard$b/$ours/g" -e "s/$a[^$b]*$b/$str/g" \
      -e "s/-?(0|[1-9][0-9]*)(\\.[0-9]+)?([eE][-+]?[0-9]+)?/$val/g" -e "s/true|false|null/$val/g" -e "s/[ $ws]//g" \
      -e '/^\{.*\}$/!d' -e 's/^\{(.*)\}$/\1/' \
      -e ':again' -e "s/\\[($any(,$any)*)?\\]/$val/g" -e "s/\\{($key:$any(,$key:$any)*)?\\}/$val/g" -e 'tagain' \
      -e "s/^($key:$any,)*$name:$ours(,[$ours$str]:$any)*\$/yes/p"; } 2>/dev/null )" ]
}
# foreign <place>: something at the mod's place that is not ours to replace; says why and what to do.
# A link is not asked: it goes as a link, and what it points to stays.
foreign() {
  local why="its $(mark lipok-guard) cannot be read, or its name there is not lipok-guard"
  if ! there "$1" || [ -L "$1" ] || our_mod "$1"; then return 1; fi
  if [ ! -e "$1/$(mark lipok-guard)" ]; then why="it has no $(mark lipok-guard)"; fi
  echo "$1 is not Lipok's mod: $why. Move it out of the skills folder, or delete it by hand if you do not need it (it may be a damaged copy of the mod), then run the command again"
}

UPDATED=""; LEFT=""; TODO=""; COPYING=""
drop() { rm -rf "$1" || LEFT="$LEFT; delete $1 by hand"; }    # what cannot go is named by stop
stop() {
  echo "error: $1$LEFT" >&2
  if [ -n "$UPDATED" ]; then echo "already updated:$UPDATED" >&2; fi
  if [ -n "$TODO" ]; then echo "not tried:$TODO" >&2; fi
  if [ -n "$COPYING" ]; then echo "The install is not complete: when the cause is gone, run install again" >&2; fi
  exit 1
}

# replace_skill <source> <place> <side>: puts a copy of source at place. The copy is made first and
# the old skill (or link) is moved aside, both in the folder `side`, which is on the same disk; the
# old one is deleted only when the new one is in place. When a step before that fails, the old skill
# is put back and the copies are removed; what cannot be is named.
replace_skill() {
  local src="$1" to="$2" side="$3" name tmp old before="" link="" not_ours
  name="$(basename -- "$to")"; tmp="$side/.$name.installing-$$"; old="$side/.$name.old-$$"
  if ! cp -R "$src" "$tmp"; then drop "$tmp"; stop "could not copy to $tmp; $to is as it was"; fi
  if [ "$name" = lipok-guard ] && not_ours="$(foreign "$to")"; then drop "$tmp"; stop "$not_ours"; fi   # it may be new
  if there "$to"; then
    before="$(names "$to")"      # undo compares by it, so it cannot do without
    if [ -z "$before" ]; then drop "$tmp"; stop "could not list $to (is find missing?); it is as it was"; fi
    if [ -L "$to" ]; then link="$(readlink "$to")"; fi
    if ! mv "$to" "$old"; then
      undo "could not move the old skill aside (is something in it open or running, or a program's current folder in it?)" "$to" "$old" "$tmp" "$before"
    fi
  fi
  if there "$to"; then taken "$to" "$old" "$tmp"; fi
  if ! mv "$tmp" "$to"; then
    if there "$to"; then taken "$to" "$old" "$tmp" ", or a part of the new skill,"; fi
    undo "could not move the new skill in" "$to" "$old" "$tmp" "$before"
  fi
  # mv puts the copy inside a folder that appeared in the last moment
  if there "$to/${tmp##*/}" || [ ! -f "$to/$(mark "$name")" ]; then taken "$to" "$old" "$tmp"; fi
  if [ -n "$link" ]; then echo "replaced the link $to (it pointed to $link, which is left as it was)"; fi
  echo "installed $to"
  UPDATED="$UPDATED $to"
  rm -rf "$old" || echo "warning: $to is the new skill, but the old copy could not be removed: delete $old by hand" >&2
}
# taken <place> <old> <copy> [<or what>]: something else appeared at the place after the old skill left it, such
# as another run's skill. It is not ours: only our copy goes, and the old skill stays where it is.
taken() {
  local old=""
  if there "$2"; then old="; the old skill is in $2"; fi
  if there "$3"; then drop "$3"; fi
  if there "$1/${3##*/}"; then drop "$1/${3##*/}"; fi
  stop "could not move the new skill in: something else${4:-} appeared at $1 and was left alone$old"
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
    elif there "$2/${3##*/}"; then state="something else appeared at $2; the old skill is in $2/${3##*/}"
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
for s in $SKILLS; do [ -f "$SRC/$s/$(mark "$s")" ] || stop "missing $SRC/$s"; done
if m="$(foreign "$DEST/lipok-guard")"; then stop "nothing was changed: $m"; fi
mkdir -p "$DEST"
# What a killed run left may be the only copy of the old skill, or belong to a run that is still
# going: named, never deleted. Older versions kept their copies directly in the skills folder.
# An empty one is not worth a line.
for p in "$DEST"/.lipok-tmp-[0-9]* "$DEST"/.lipok.old-[0-9]* "$DEST"/.lipok-task.old-[0-9]* \
         "$DEST"/.lipok.installing-[0-9]* "$DEST"/.lipok-task.installing-[0-9]*; do
  case "${p##*-}" in *[!0-9]*) continue ;; esac      # not a process id: not ours
  if [ -n "$(ls -A "$p" 2>/dev/null)" ]; then echo "warning: $p belongs to another run of this command. If none is running, that run was stopped: the old skill may be in there, so look before you delete it" >&2; fi
done
# This run's own folder for the copies on their way in or out: on the same disk, and one level too
# deep for Claude Code, which would load a half-copied mod that lies directly in the skills folder.
SIDE="$DEST/.lipok-tmp-$$"
rmdir "$SIDE" 2>/dev/null || :     # an empty one: a killed run had this process id
if there "$SIDE"; then stop "$SIDE is in the way (an earlier run may have left the old skill there)"; fi
mkdir "$SIDE" || stop "could not make $SIDE; $DEST is as it was"
# It stays when something is still in it, also when the run is stopped by a signal
trap 'rmdir "$SIDE" 2>/dev/null || echo "note: $SIDE still holds copies of this run; the old skill may be one of them" >&2' EXIT
COPYING=1
for s in $SKILLS; do TODO="$TODO $DEST/$s"; done
for s in $SKILLS; do TODO="${TODO#" $DEST/$s"}"; replace_skill "$SRC/$s" "$DEST/$s" "$SIDE"; done
echo "lipok-guard is a Claude Code mod: sessions that are already open load it after a restart, or after /reload-plugins typed in them; one that already has the mod may take an updated copy by itself. It holds nothing back until the usage guard is turned on."
