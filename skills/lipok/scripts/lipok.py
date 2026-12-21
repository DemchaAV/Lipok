"""lipok.py - state helper for the Lipok skills. Run with `python -I`.

Paths: everything lives under ~/.lipok (outside any repository, visible from every worktree).
Every path this script prints is in forward-slash form (C:/Users/...), which Git Bash accepts.
  ~/.lipok/locks/<resource>/                     machine-wide locks
  ~/.lipok/projects/<owner>-<repo>/project.json  the project profile
  ~/.lipok/projects/<owner>-<repo>/active        id of the active task
  ~/.lipok/projects/<owner>-<repo>/tasks/<id>/   the task's state (task.json, lanes/, chunks/, ...)

Two state files per lane (v6):
  <task>/lanes/<N>/state.md            the Manager's, chunk level (which chunk, worker, watches)
  <task>/chunks/<K>/lane-state.md      the worker's, item level (item, attempt, key, PR, its watches)

Commands (each prints its result; the last line is the one to read):
  root        --repo R                         the project folder
  profile     --repo R                         project.json after checking it
  profile-set --repo R key=value ...           change profile fields (a value that parses as JSON
                                               is JSON); writes nothing unless still valid
  task-new    --repo R --title T [--plan PATH] [--lanes N] [--item-profile PATH]
                                               create a task, make it active, print its folder
                                               (flat scheme only; the three-level one is deferred)
  task-active --repo R                         the active task folder
  task-set    --repo R key=value ...           set fields of the active task's task.json
  task-close  --repo R                         mark the active task closed and clear `active`;
                                               stop the task's watchers (lipok_watch.py), each
                                               by identity: one line STOPPED or RECLAIMED
                                               <id> pid=<pid> each, before CLOSED <task>
  chunk <state.md> --chunk K<n> [--force]     the Manager starts a chunk on a lane: chunk key,
                                               the chunk's folders and the worker's lane-state.md;
                                               refuses a lane whose chunk is not finished
                                               (chunk-status other than none/DONE/DROPPED), and
                                               like item and bump a lane whose usage limit is
                                               reached or near ("launch rules", exit 5)
  item  <lane-state.md> --chunk K<n> --slug S (--item "<plan line>" | --item-file F)
        [--attempts N] [--force]
                                               start an item on a lane: attempt=1, key, report;
                                               refuses a slug used before (its report exists) and,
                                               without --force, a lane whose item is not finished
                                               (status other than none/MERGED/CLOSED/DROPPED);
                                               --attempts N: the chunk plan runs the item in N
                                               planned executor attempts (batches) - the stall
                                               watch counts a loop only past them (default 1)
  bump  <lane-state.md>                        next attempt of the lane's item; prints KEY <key>
  get   <state.md> <key>                       one field
  set   <state.md> key=value ... [--expect key=value ...]
                                               set fields of an EXISTING lane state; refuse unknown
                                               keys; with --expect refuse unless they still hold
  show  <state.md>                             all fields
  line  <lanes/N/state.md> <TYPE> [<key|ck>]  the Manager, on every line from the worker: stamps
                                               last-line (and progress-line for PLAN, READY,
                                               MERGED, CHUNK_DONE), clears death-turn, does the
                                               late check (LATE ... exit 4, logged to events.log)
                                               and opens the decision wait on DECISION/BLOCKED;
                                               CHUNK_DONE records the chunk done in the task's
                                               log (Execution state); TYPE ANSWERED (the
                                               Manager's own mark when it sends the user's
                                               answer) closes that wait
  book  <lanes/N/state.md> <pr> --repo R      the Manager, on a merge: confirms it on GitHub,
                                               sets booked=<pr> pr=none pr-status=none and adds
                                               the merge wait: BOOKED <pr> <sha> <date> |
                                               ALREADY BOOKED <pr> | NOT MERGED <pr> <state> (4)
  verify-pr <pr> --repo R --report F [--area "glob,glob"] [--lane <lanes/N/state.md>]
                                               check a PR the worker calls ready against GitHub
                                               and the report: VERIFY OK <pr> <full head sha>
                                               (exit 0) or VERIFY FAIL <pr>: <reasons> (exit 4);
                                               the profile's required_checks must all be
                                               registered; the report's GATE: evidence is checked
                                               by "verify-pr gate rules"; with --lane the lane
                                               guard too (the lane-state it names is REVIEWED
                                               under the report's KEY, the chunk-status is not
                                               BLOCKED or DECISION), read after GitHub's answers;
                                               OK sets pr, pr-status=READY and opens the merge
                                               wait, FAIL sets pr-status=REDIRECTED
  merge <pr> --repo R --report F --lane <lanes/N/state.md> --sha <full sha> [--area "glob,glob"]
                                               the Manager's merge of a READY PR: the lane holds
                                               <pr> READY, verify-pr's checks and lane guard run
                                               again, the PR head is still <sha>, then
                                               gh pr merge --squash --match-head-commit <sha> and
                                               book: MERGE OK <pr> <sha>, then book's line
                                               (BOOKED ...). An already merged PR is only booked
                                               (BOOKED | ALREADY BOOKED). Any failing guard: one
                                               line MERGE REFUSED <pr>: <reasons> (exit 4), and
                                               gh pr merge is not run (a gh pr merge that fails
                                               is the same line)
  required-checks --repo R                     the profile's required_checks, one per line
  stall-check <state.md> [--repo R] [--window-h H] [--max-attempts M]
              [--watch [--every S] [--hours H]]
                                               is the lane moving: STALL OK | STALL LOOP <key>
                                               attempt=<n> | STALL QUIET <h>h since <t> | STALL IDLE;
                                               progress is `progress-line` (PLAN, READY, MERGED,
                                               CHUNK_DONE), not any line; a loop counts attempts
                                               above `loop-ack` (<item key>#<attempt> acknowledged);
                                               idle while paused, waiting on the user or the merge;
                                               --watch waits for the first non-OK line (a timer)
  lane-env --repo R --lane N                   write <task>/lanes/N/env from project.json lane_env
  cut-check <cut.md> [--repo R] [--files F] [--max-lanes N]
                                               can the cut's chunks run in parallel: chunks that
                                               do not come AFTER one another must not share a file
                                               (the main checkout's git ls-files, or --files) nor
                                               overlapping AREA globs; AFTER must name chunks and
                                               hold no cycle; an item sits in one chunk only;
                                               prints CHUNK / WAVES lines, a LANES line (how many
                                               rounds each number of lanes takes), then CUT OK
                                               lanes=<n> or CUT FAIL <reasons> (exit 4)
  usage <task folder> [--manager <dir|file|cwd>]... [--worker <dir>]... [--since T] [--until T]
                                               who spent the tokens, from the transcripts on disk
                                               (no model call): manager, worker (own turns),
                                               executors (workers' subagents), each with a share
                                               of relative cost, and COORDINATION <n>%; the window
                                               is task.json created..closed (or now); workers are
                                               every lane's worker-dir and earlier workers of the
                                               lane; the Manager counts only with --manager
  config show                                  the settings in force in ~/.lipok/config.json, and
                                               which are set, default or not set
  config set PATH VALUE [PATH VALUE]...        change settings, as `usage_guard.weekly_limit 95`; the
                                               value none removes a limit; unknown fields are kept;
                                               a bad value or an unknown path changes nothing (exit 4)
  usage-guard set [--5h N|none] [--weekly N|none]
                                               the usage limits, in percent; the first one turns the
                                               guard on, but not after `disable`; `--provider NAME`
                                               with that provider's windows for another one
  usage-guard enable | disable                 turn the guard on, off (the limits are kept)
  usage-guard status [--json]                  what is used of each limit, how old that is, the
                                               state, the sessions stopped; reads only
  usage-guard resume [PROVIDER/ACCOUNT]        end a suspension by hand; the account may be left out
                                               when only one is suspended; sends no message
                                               (all of these: docs/usage-guard/commands.md; the last
                                               line is GUARD on|off|unset|unusable)
  usage-guard publish|stopped|claim|take [--now TIME]
                                               the usage guard for callers outside Python: one
                                               JSON object on stdin, one JSON line on stdout, also
                                               for a refusal or an error (docs/usage-guard/core.md,
                                               "Commands"); a busy lock is waited for 2 s, then
                                               refused `locked`; not `usage`, which reads transcripts;
                                               --now: a clock for tests
  gate-run --repo R --out DIR [--dirty]       run the profile's gate in this worktree as a process
                                               tree the job runner (lipok_runner.py) owns, under
                                               lock run on the profile's gate_resources (none: no
                                               lock); writes DIR/gate.txt (its stdout and stderr
                                               together) and DIR/gate-result.json (schema 1, see
                                               "gate-run rules"); exit 0 only for verdict PASS, 4
                                               for any other; the last stdout line is the gate's
                                               own last line, so `gate-run ... > f 2>&1` still ends
                                               with it
  plan show --repo R [--task t<n>] [--item ID | --chunk K<n>] [--json]
                                               the task's live plan (the active task, or
                                               --task): every item, one line each, indented by
                                               depth; --item ID: its parents and it with its
                                               sub-items; --chunk K<n>: the chunk's items; last
                                               line PLAN <task> <all|item=ID|chunk=K> items=<n>
                                               <status>=<n> ... version=<plan_version>; --json:
                                               one JSON line instead; reads only, writes nothing
  plan next --repo R [--task t<n>] [--json]    the items to start: pending, every dep (its own and
                                               its parents') merged, no unfinished sub-item; last
                                               line NEXT <task> <n>[: <ids>]; reads only
  plan add --repo R [--task t<n>] --parent <ID|-> "title" [--deps a,b] [--key K]
           [--role R] [--session S]           add an item under ID (-: the top level); ADDED
                                               <id> version=<plan_version>; the same command
                                               again (same parent, title and deps, or the same
                                               --key) adds nothing: ALREADY ADDED <id>
                                               [(<merged|dropped>: give --key to add it again)];
                                               writes the item's line into the task's checklist
                                               ("checklist line")
  plan set --repo R [--task t<n>] <ID> working|blocked|decision|dropped [--role R] [--session S]
                                               the statuses no other command sets: SET <id>
                                               <status>, ALREADY <STATUS> <id> when it is in it
                                               (nothing recorded); handed_out, ready, merged and
                                               pending are refused, naming their command
  plan import --repo R [--task t<n>] [--plan FILE] [--role R] [--session S]
                                               give an existing task its log: a task of Lipok
                                               1.1.0 is migrated (MIGRATED <task> <n> records,
                                               <m> items), a log with no plan imports FILE or the
                                               plan task.json names (IMPORTED <task> <n> items
                                               from <file>); again: ALREADY IMPORTED <task>
                                               <file>
  plan render --repo R [--task t<n>]           set the marks of the task's checklist from its
                                               plan ("marks rules"): MARKS <task> <file> set=<n>
                                               kept=<n> left=<n>; NO PLAN, NO CHECKLIST (exit 3)
  lock acquire <resource> --holder H --repo R  take a machine-wide lock (exit 4 if another holds it,
                                               or a live lock run does; the same holder, any
                                               attempt, gets its own lock again; a lock run's lock
                                               whose owner is provably dead is reclaimed first)
  lock release <resource> --holder H --repo R  release it (exit 4 if another holder or a live lock
                                               run has it)
  lock run <res>[,<res>...] --holder H --repo R [--wait-min N] [--poll-s S] -- <cmd...>
                                               take every named lock or none, run the command,
                                               release what this run took (also on Ctrl-C,
                                               SIGTERM/SIGHUP, console close); exits with the
                                               command's code (128+N when signal N stopped it),
                                               or 4 after --wait-min minutes (TIMEOUT waiting for
                                               <res> held by <holder>); default: wait forever,
                                               poll every --poll-s seconds (default 10, +-20%).
                                               Its own lines go to stderr (WAITING ..., STALE ...,
                                               LOCKED <res,...> <holder>, RELEASED <res,...>), so
                                               the command's last stdout line stays last.
                                               LIPOK_LOCKRUN_PIDFILE=F (a test hook) writes its
                                               pid to F once it holds the locks
  lock show [<resource>]                       who holds what, since when; a lock taken by lock run
                                               adds ` pid=<pid> [command=<pid>] alive|unknown`,
                                               and one whose owner is provably dead reads
                                               `STALE <res>: ... dead`
  lock break <resource> --by H                 remove a dead holder's lock (the Manager only)
  hub <command> ...                            the resource hub: hands its arguments unchanged
                                               to lipok_hub.py beside this file (loaded by
                                               absolute path, run in this process), so its
                                               output, last line and exit code are that
                                               script's own (a lipok_hub.py that cannot be
                                               loaded is `ERROR cannot load ...`, exit 1);
                                               `hub` alone prints lipok_hub.py's docstring
                                               (exit 2). `hub run` is off for a repository
                                               until its hub.json turns it on (lipok_hub.py's
                                               docstring, docs/resource-hub/)

A holder is <repo>:<key>, compared without its `#<attempt>`: o/r:t1/L1/K1/x#1 and o/r:t1/L1/K1/x#2
are the same holder; o/r:t1/L1/K1/x and o/q:t1/L1/K1/x are not.
item/bump/set/task-set/task-close serialise on a lock file beside the file they change.

launch rules. chunk, item and bump start new work, so each first asks the usage guard
(lipok_usage.py, docs/usage-guard/core.md) for the gate of the account the lane's worker session
runs on. A gate that allows no new work is one line `REFUSED usage-guard: ...` on stdout and exit
code 5, before anything is written: it names the windows and their resets, where they are known.
--force does not pass it: change the limit (usage-guard set), end the suspension by hand
(usage-guard resume) or turn the guard off (usage-guard disable). When the usage is not known, the
settings cannot be used (then only a suspension in force refuses) or the guard cannot be asked,
one `WARNING usage-guard: ...` line on stderr says so and the command goes on. With usable
settings and the guard off or never set, nothing is said or refused. No other command asks:
finished work can always be reported and merged.

Execution state. The commands that change a task also record it in the task's log
(events.jsonl and plan.json, docs/state/schema.md) through lipok_state.py beside this file, which
only those commands load: task-new (task.created, then the import of the plan task.json names,
stored as an absolute path), task-close (watch.stopped for each watcher of the task it stops or
reclaims, then task.closed), chunk (chunk.handed_out; item.handed_out
for the items its brief.md names, recorded by item when the brief comes later), item and bump
(item.started, attempt N from the lane state; item also item.dropped for the lane item it
replaces when that one is DROPPED), verify-pr --lane on VERIFY OK (pr.verified, item.ready),
book on BOOKED (pr.merged, item.merged), line CHUNK_DONE (item.dropped for the chunk's last lane
item when it is DROPPED, chunk.done, then item.merged for each brief item whose sub-items are
all finished, one at least merged with a PR) and gate-run (gate.passed / gate.failed, in the
repository's active task). Each event carries an idempotency key from what makes it unique
(task-new:<task>, chunk:<chunk key>[:<id>], item:<item key>, drop:<item key>, verify:<pr>:<sha>,
ready:<pr>:<sha>, book:<pr>[:item], chunk-done:<chunk key>[:<id>], task-close:<task>,
watch-stopped:<watcher record id>, gate:<job>), so a command run again records nothing twice. A lane item is a sub-item of the
brief's item it works: the brief's one item, or, of several, the one whose title stands whole
in its line or whose id leads it right after the slug ("<slug> — 5.1: ..."; two ids, or an id
against a title, name none, and item's STATE line then says what would). item and bump add the sub-item when it has none (item.added, key
item-added:<chunk key>/<slug>, and its item.handed_out), so its merged PR finishes that piece
only; the brief's item is merged at CHUNK_DONE, once every sub-item of it is merged or dropped
(an item with one still open stays, and one STATE line names it). A plan's own parent line that
no brief names (a stage) is merged with its last sub-item, by CHUNK_DONE, book or plan set ...
dropped (item.merged, key sub-items-merged:<id>). A lane item of a several-item
brief in flight with no sub-item (a 1.1.0 task's migration) gets one, and is started, by
verify-pr --lane or book. One that maps to none records its history events only. A task
without plan.json ran before its log existed (Lipok 1.1.0) and is migrated once, on its first
touch. The engine never decides a
result: its refusal or error is one `STATE <what>: <reason>` line on stderr (as is the one-time
`STATE migrated: ...`), and the command's stdout and exit code stay what they were. task.json,
which lipok_state.py writes too (plan_version), is locked and written with its file_lock and
write_atomic.

plan rules. show and next read plan.json alone when it is current (its seal holds and the log
ends at its offset: docs/state/schema.md, "From the offset"); otherwise lipok_state.py replays
the log after it in memory, without a lock or a write. A task without an imported plan is NO
PLAN (exit 3): `plan import` gives it one. add, set and import write through lipok_state.py,
whose refusal is their result: REFUSED <reason>: <detail> (exit 4); NO ITEM, NO CHUNK, NO TASK
are exit 3. add's idempotency key is plan-add:<parent>:<hash of parent, title, sorted deps>, or
plan-add:key:<K> with --key, so a retry prints the id the first run added (a title added
again on purpose, say after its first item was dropped, takes its own --key). Events of add,
set and import carry --role (default manager) and --session (default none; add's item records
it as added_by).

marks rules. The checklist a task imported (the absolute path task.json names, whose base name
is the import's source) shows each of its items' status in plan.json as the line's mark: `[ ]`
pending, `[~]` handed_out, working, blocked or decision, `[>]` ready, `[x]` merged (`[X]` is
kept as written); a dropped item's line keeps the mark it has. chunk, item, bump, verify-pr
--lane, book, line DECISION|BLOCKED|ANSWERED|CHUNK_DONE, plan add, plan set and a migration by
plan import set them after they record (an import reads the marks: none to set), and `plan
render` on demand. The file is parsed as the import parsed it
(lipok_state.parse_checklist), so an unchanged line has the id it had then; a line whose title
is no longer its item's (edited by hand, or a line added since) keeps its mark, and one
`STATE marks: <file> lines left as they are: <n>, ...` line on stderr names them, with every
later line whose id is not its own number (an id by position may have moved); a made-up
parent has no line. Each changed line is one crlf-replace.py edit (the line, with the lines
above it when the line alone is not one place in the file), so only mark characters change:
line ends, a BOM and every other byte stay. The file is written only when a mark changes,
atomically, keeping its permission bits, after reading it again and finding it as it was read
(an edit seen then: read and rendered again; one landing in the instant after that check is
not seen); renders of one task are serialised on <task>/marks.lock; a read-only file is left.
After a command, no checklist imported (or none named by task.json) is nothing to say, and a missing
plan.json or checklist, an unreadable or unparsable one, is one STATE line: the command's
result and exit code stand.

checklist line. plan add writes the new item's line into that checklist before it renders: under
its parent, after the parent's sub-items with lower ids and the notes below them (lines with no
checkbox, not blank, indented deeper than the new line; deeper than the parent's line when the
line follows it); for a top-level item after the section's last item. The line copies the
nearest sibling's indent, bullet and numbering (`3.3 title`, `4. title`, or the title alone
where the ids are positions; read back decides), mark `[ ]`; it takes the line end of the line
it follows, and every other byte stays. It is written only when the parent's line and the lines
under it are their items' (titles as in plan.json) and the checklist, parsed again, reads it as
the item (id and title) and every other line as before; else one `STATE marks: <file>: no line
written for <id>: <reason>` line (a parent with no line, a line that is not its item's, a title
with leading or trailing spaces, which cannot read back). Written like the
marks: on <task>/marks.lock, read again before the atomic replace, a read-only file left. The same
add again writes nothing when the line is there, and writes it when it is not (a run that stopped
before it, a line deleted by hand; not for an item already merged or dropped), saying the same
STATE line again when it still cannot.

lock run rules. The holder file is the one lock acquire writes; lock run adds
locks/<res>/meta.json {holder, pid, pid_start, pid_space, since, child_pid, child_start}: the lock
run process and, once started, its command. An owner is dead only on proof: the same pid_space
(host, and on Linux the pid namespace), and both pids gone or now with another creation time
(Windows GetProcessTimes, Linux /proc/<pid>/stat starttime); anything unreadable counts as alive.
Before its first try a run puts one ticket per resource in locks/.queue/<res>/<ns-time>-<pid> (the
same name in every queue) and touches it every poll. It takes the locks only when its ticket is
the oldest live one in every queue, so runs are served first come, first served; and it takes all
or none: if one is held, it releases what it took in that try and waits, so it never holds one
lock while waiting for another. A lock this holder (any attempt) took with lock acquire is used
and left held; a lock another lock run holds is not shared, even with the same holder. A ticket is
removed when its owner is provably dead, or when it is not provably alive and untouched for 5
minutes plus ten of its polls. A lock whose meta.json proves its owner dead is removed, logged to
locks/broken.log ("reclaimed") and reported as STALE; a lock without meta.json (lock acquire) is
never removed by lock run - only `lock break` by the Manager. A signal is acted on between steps;
a lock folder is removed holder first, meta.json last.

gate-run rules. The record is lipok_runner.py's GATE_RESULT_FIELDS (the schema comment above it
says what each field means). The gate string is split with shlex.split, then <out> is replaced
by DIR in each word. On Windows a program path in it (./mvnw) is the worktree's and is tried
with each PATHEXT extension first, and a bare program name is looked up on PATH. The verdict:
KILLED (gate-run got SIGINT, SIGTERM, SIGHUP or Ctrl-Break while the gate ran), then TIMEOUT
(the profile's gate_timeout_min passed), then INVALID (HEAD or the tracked files changed during
the run, or git cannot read the tree after it: tree.after "error"); otherwise PASS when the exit
code is 0 and the last line is "GATE PASS", FAIL when neither is (or the gate could not start:
exit_code null), and RESULT MISMATCH when only one is. Every end kills the gate's tree and runs
the runner's cleanup before the record is written. Refused (exit 4, nothing run, no record
written; the dirty-tree refusal also removes an earlier run's record from DIR): a tree that is
not clean, unless --dirty (a preflight: tree.before is dirty:<hash>, and verify-pr never accepts
it); a DIR inside the worktree that git does not ignore. Profile fields: gate_resources (lock
names), gate_timeout_min (minutes, a fraction allowed, after which the run is killed;
gate_minutes stays the expected duration), gate_probes (name -> one command; its first non-blank
output line goes to env.probes), gate_vars (variable names; the set ones go to env.vars with
their values, unset ones are left out), gate_cleanup (a list of commands, each one string split
with shlex.split, "{job}" replaced by the job id in each word; run after every end of the gate,
from the worktree's top folder, by the runner's cleanup, which gives each one 60 seconds; each
reports "CLEANUP OK|FAILED|TIMEOUT command ..." on stderr; gate.txt is not touched, a failing
command does not change the verdict, and the tree after the run is read after them, so one that
changes tracked files makes the run INVALID). With gate_resources the run re-enters itself under `lock
run --holder gate-run/<job>`, so the record is written while the locks are held; a stop request
reaches that inner run through a file, never as a signal. config.sha256: on Windows a word that
is an MSYS path (/c/Users/... as Git Bash writes it) is hashed as the file it names (C:/Users/...;
other /... words, the MSYS mounts, through Git for Windows' cygpath -w, found on PATH or beside
git, else left as written); the manifest names the word as written.

verify-pr gate rules. The report's GATE: names gate-run's --out folder (it must hold
gate-result.json), or a file: the record is then gate-result.json beside it (so gate.txt,
gate-result.json itself, or a redirect of gate-run's stdout kept in that folder). A record found
must have the schema-1 shape, sha equal to the PR head (40 hex), verdict PASS, tree.before and
tree.after both clean, config.sha256 equal to the current profile gate's hash, and an output file
beside it whose sha256 is output_sha256; each failure is its own reason. The current hash is the
one gate-run would make in a clean worktree at the PR head: words naming a worktree file are read
at the PR head from the main_checkout's git objects (that commit must be there), absolute paths
from this machine; a word naming a symbolic link, a path outside the worktree, or a file that is
not tracked at the head but exists in the main checkout fails with its own reason, since its
hash cannot be rebuilt. A record found decides alone. A file with no record beside it keeps the older
rule (its last line is GATE PASS and it is newer than the head commit) while the profile's
gate_record is "optional" (the default); with "required" it fails.

Exit codes: 0 done, 1 a file could not be read or written, 2 usage, 3 not found, 4 refused, 5 the
usage guard allows no new work now (only chunk, item and bump: "launch rules"). lock run and hub
return codes of their own (hub run: 5 is TIMEOUT).
"""
import hashlib
import json
import os
import pathlib
import posixpath
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import time
from contextlib import contextmanager
from datetime import datetime, timezone
from fnmatch import fnmatchcase

HOME = pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))

# The Manager's lane state (v6, chunk level).
LANE_KEYS = [
    "task", "lane", "repo", "worker", "worker-dir", "branch-name", "chunk", "chunk-key",
    "chunk-status", "lane-state", "pr", "pr-status", "booked", "worker-watch", "stall-watch",
    "pending", "last-line", "progress-line", "loop-ack", "death-turn", "paused",
    "wait-since", "wait-kind", "merge-wait-min", "decision-wait-min",
]
# v5 lane-state fields, still accepted in an old state.md so a v5 task can be read and moved on.
LEGACY_LANE_KEYS = ["item", "slug", "attempt", "key", "status", "report", "watch", "rerun",
                    "last-turn"]
# The worker's lane state (v6, item level).
ITEM_KEYS = [
    "task", "lane", "repo", "chunk", "item", "slug", "attempt", "key", "status", "report", "pr",
    "watch", "gate-run", "rerun", "last-turn", "turn", "booked", "paused", "planned-attempts",
]
CHUNK_DONE = {"none", "DONE", "DROPPED"}
TASK_KEYS = {
    "id", "title", "repo", "plan", "scheme", "lanes", "item_profile", "created", "status",
    "manager", "plan_version", "closed", "arch",
}
TASK_INT_KEYS = {"lanes", "plan_version"}
PROFILE_REQUIRED = ["repo", "main_checkout", "base_branch", "gate", "quiet_window_min", "author"]
PROFILE_INTS = ["quiet_window_min", "gate_minutes", "max_lanes", "max_ready_prs",
                "progress_window_h", "max_attempts"]
ITEM_DONE = {"none", "MERGED", "CLOSED", "DROPPED"}


class Usage(Exception):
    pass


class NotFound(Exception):
    pass


class Refused(Exception):
    pass


class LaunchHeld(Exception):
    pass


class Broken(Exception):
    pass


def now():
    return datetime.now(timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def show_path(p):
    return pathlib.Path(p).as_posix()


def read_text(path):
    # Windows refuses a read for an instant while another process replaces the file
    # (write_atomic's os.replace): about 1% of reads under 8 concurrent writers (2026-11-15).
    for i in range(100):
        try:
            return pathlib.Path(path).read_text(encoding="utf-8-sig")
        except UnicodeDecodeError as e:
            raise Broken(f"ERROR {show_path(path)} is not UTF-8: {e}")
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


def read_json(path):
    try:
        return json.loads(read_text(path))
    except json.JSONDecodeError as e:
        raise Broken(f"ERROR {show_path(path)} is not valid JSON: {e}")


def write_atomic(path, text):
    st = shared_state_module(path)
    if st is not None:   # a file lipok_state.py writes too: its implementation, one for both
        return st.write_atomic(path, text)
    path = pathlib.Path(path)
    path.parent.mkdir(parents=True, exist_ok=True)
    fd, tmp = tempfile.mkstemp(dir=path.parent, prefix=path.name + ".", suffix=".tmp")
    try:
        with os.fdopen(fd, "w", encoding="utf-8", newline="\n") as f:
            f.write(text)
        # Windows refuses the replace while another process has the target open: retry briefly.
        for i in range(100):
            try:
                os.replace(tmp, path)
                return
            except PermissionError:
                if i == 99:
                    raise
                time.sleep(0.05)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


@contextmanager
def file_lock(path, timeout=30):
    """Serialise read-modify-write of one file across processes. A file lipok_state.py writes
    too (SHARED_STATE_FILES) is locked by its file_lock, the same lock file and format, so the
    two scripts share one implementation there."""
    st = shared_state_module(path)
    if st is not None:
        entered = False
        try:
            with st.file_lock(path, timeout):
                entered = True
                yield
        except st.Refused as e:
            if entered or e.reason != "locked":
                raise
            raise Refused(f"REFUSED {show_path(path)} is locked by another writer "
                          f"({show_path(str(path) + '.lock')})") from None
        return
    lock = pathlib.Path(str(path) + ".lock")
    lock.parent.mkdir(parents=True, exist_ok=True)
    end = time.time() + timeout
    while True:
        try:
            fd = os.open(lock, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            os.write(fd, f"{os.getpid()} {now()}\n".encode())
            os.close(fd)
            break
        except (FileExistsError, PermissionError):
            # PermissionError: Windows, while another process is deleting the lock file.
            try:
                if time.time() - lock.stat().st_mtime > 120:   # left by a killed process
                    lock.unlink()
                    continue
            except (FileNotFoundError, PermissionError):
                continue
            if time.time() > end:
                raise Refused(f"REFUSED {show_path(path)} is locked by another writer ({show_path(lock)})")
            time.sleep(0.05)
    try:
        yield
    finally:
        for i in range(100):
            try:
                lock.unlink()
                break
            except FileNotFoundError:
                break
            except PermissionError:
                time.sleep(0.05)


def project_dir(repo):
    if not repo or not re.fullmatch(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+", repo):
        raise Usage(f"--repo must be owner/name, got {repo!r}")
    return HOME / "projects" / repo.replace("/", "-")


def read_fields(path, must_exist=True):
    p = pathlib.Path(path)
    if not p.is_file():
        if must_exist:
            raise NotFound(f"NO STATE FILE {show_path(p)}")
        return {}
    return fields_in(read_text(p))


def fields_in(text):
    """The `key: value` lines of a lane state file's text."""
    fields = {}
    for line in text.splitlines():
        if not line.strip() or line.lstrip().startswith("#"):
            continue
        k, sep, v = line.partition(":")
        if sep:
            fields[k.strip()] = v.strip()
    return fields


def is_item_state(path):
    return pathlib.Path(path).name == "lane-state.md"


def keys_for(path):
    return ITEM_KEYS if is_item_state(path) else LANE_KEYS + LEGACY_LANE_KEYS


def write_fields(path, fields):
    known = keys_for(path)
    order = [k for k in known if k in fields] + [k for k in fields if k not in known]
    write_atomic(path, "".join(f"{k}: {fields[k]}\n" for k in order))


def check_value(k, v):
    if "\n" in v or "\r" in v:
        raise Usage(f"value of {k} must be one line")


def parse_pairs(items):
    out = {}
    for item in items:
        k, sep, v = item.partition("=")
        if not sep or not k:
            raise Usage(f"expected key=value, got {item!r}")
        check_value(k, v)
        out[k] = v
    return out


def opt(args, name, default=None):
    if name in args:
        i = args.index(name)
        if i + 1 >= len(args):
            raise Usage(f"{name} needs a value")
        val = args[i + 1]
        del args[i:i + 2]
        return val
    return default


def flag(args, name):
    if name in args:
        args.remove(name)
        return True
    return False


def no_rest(args):
    if args:
        raise Usage(f"unexpected arguments: {' '.join(args)}")


def active_task(repo):
    pdir = project_dir(repo)
    a = pdir / "active"
    if not a.exists():
        return None
    tid = read_text(a).strip()
    if not tid:
        return None
    t = pdir / "tasks" / tid
    if not (t / "task.json").is_file():
        raise NotFound(f"ACTIVE TASK MISSING {show_path(t)} (fix or empty {show_path(a)})")
    return t


def need_active(repo):
    t = active_task(repo)
    if t is None:
        raise NotFound("NO ACTIVE TASK")
    return t


def load_profile(repo):
    p = project_dir(repo) / "project.json"
    if not p.exists():
        raise NotFound(f"NO PROFILE {show_path(p)}")
    return p, read_json(p)


def lane_key(f):
    for k in ("task", "lane", "chunk", "slug", "attempt"):
        if f.get(k, "none") in ("", "none"):
            raise Refused(f"REFUSED cannot build the key: field {k} is {f.get(k)!r}")
    return f"{f['task']}/L{f['lane']}/{f['chunk']}/{f['slug']}#{f['attempt']}"


def holder_base(h):
    return re.sub(r"#\d+$", "", h.strip())


def task_dir_of(state_path):
    # <task>/lanes/<N>/state.md  or  <task>/chunks/<K>/lane-state.md: both three levels down
    return pathlib.Path(state_path).resolve().parent.parent.parent


# ---------------------------------------------------------------- the execution state
# The commands that change a task's state record it in the task's log (docs/state/schema.md)
# through lipok_state.py beside this file, loaded only by those commands. The engine never
# decides a command's result: its refusal or error is one `STATE <what>: <reason>` line on
# stderr, and the command's own stdout lines and exit code stand.

SHARED_STATE_FILES = ("task.json",)   # this script writes it, and lipok_state.py (plan_version)
_state_failed = []                     # the error lipok_state.py could not be loaded with
_state_said = set()                    # STATE lines printed by this process


def load_state():
    """lipok_state.py beside this file (load_beside); a load that failed once is not tried
    again in this process."""
    if _state_failed:
        raise _state_failed[0]
    try:
        return load_beside("lipok_state")
    except Exception as e:
        _state_failed.append(e)
        raise


def state_warn(what, err):
    """One `STATE <what>: <reason>` line on stderr, never on stdout where results are parsed;
    `err` an exception (a lipok_state.Refused gives its reason and detail) or a text. The same
    line is printed once per process, and so is the error lipok_state.py failed to load with,
    whatever command or file it is reported for."""
    if _state_failed and err is _state_failed[0]:
        if _state_failed[0] in _state_said:
            return
        _state_said.add(_state_failed[0])
    if isinstance(err, str):
        text = err
    elif getattr(err, "reason", None) is not None:
        text = f"{err.reason}: {err.detail}" if getattr(err, "detail", "") else err.reason
    else:
        text = f"{type(err).__name__}: {err}"
    line = "STATE " + " ".join(f"{what}: {text}".split())
    if line not in _state_said:
        _state_said.add(line)
        print(line, file=sys.stderr, flush=True)


def shared_state_module(path):
    """lipok_state for a file in SHARED_STATE_FILES, whose lock and atomic write are then that
    module's; None for any other file, or when the module cannot be loaded (a STATE line, and
    this script's own copy of the same algorithm is used)."""
    if pathlib.Path(path).name not in SHARED_STATE_FILES:
        return None
    try:
        return load_state()
    except Exception as e:
        state_warn("lipok_state.py", e)
        return None


class StateLog:
    """The log of one task, for the events one command records (state_log opens it)."""

    def __init__(self, st, tdir, repo, task, home, role):
        self.st, self.tdir, self.repo, self.task, self.home, self.role = st, tdir, repo, task, home, role
        self._plan = None
        self._started = None   # started_slugs, read once
        self.new_lane_item = False   # set by `item`: the lane item starts now (sub_items)

    def plan_or_raise(self):
        if self._plan is None:
            self._plan = self.st.current_plan(self.repo, self.task, self.home)[0]
        return self._plan

    def plan(self):
        """The task's plan (current_plan: plan.json and the log after its offset; no lock),
        read once per command; None after a STATE line when it cannot be read."""
        try:
            return self.plan_or_raise()
        except Exception as e:
            state_warn("plan", e)
            return None

    def emit(self, event, key, **fields):
        """Append `event` with the idempotency key `key`: a command run again records nothing
        twice (a key the plan read by this command already holds is not even sent). True when
        appended; a refusal or an error is a STATE line."""
        if self._plan is not None and key in (self._plan.get("keys") or ()):
            return False
        try:
            rec = self.st.emit(self.repo, self.task, event, role=self.role, home=self.home,
                               key=key, **fields)
        except Exception as e:
            state_warn(event, e)
            return False
        return rec != self.st.DUPLICATE


def state_log(tdir, role, what, first_touch=True):
    """The StateLog of the task in folder `tdir`, or None after one STATE line (`what` names
    the command) when the engine cannot be loaded or the folder is not where it looks for that
    task's log. `first_touch`: a task without plan.json ran before its log existed (task-new
    writes both, from this version on), and is migrated from its Lipok 1.1.0 files once, here,
    before the command changes them; a STATE line on stderr says so. So is a log with no
    plan.imported (task-new could not import the plan it names: a path that is not there), which
    every plan-changing event would refuse once a chunk folder exists; migrate reads the plan
    if it is there by now, else the chunks' briefs."""
    try:
        st = load_state()
        tdir = pathlib.Path(tdir)
        data = read_json(tdir / "task.json")
        repo = data.get("repo") if isinstance(data, dict) else None
        task, home = tdir.name, tdir.parent.parent.parent.parent
        if not isinstance(repo, str) or os.path.normcase(st.task_dir(repo, task, home).resolve()) \
                != os.path.normcase(tdir.resolve()):
            raise Broken(f"{show_path(tdir)} is not the folder of task {task} of {repo!r}")
        log = StateLog(st, tdir, repo, task, home, role)
        if first_touch and (not (tdir / "plan.json").exists() or log.plan_or_raise()["imported_at"] is None):
            try:
                n = st.migrate(repo, task, role=role, home=home)[1]
            except st.Refused as e:
                if e.reason != "already imported":   # a log with a plan: plan.json is rebuilt
                    raise
                n = 0
            if n:
                state_warn("migrated", f"{task} from its Lipok 1.1.0 files, {n} records")
            log._plan = None   # read again after the migration
        return log
    except Exception as e:
        state_warn(what, e)
        return None


def lane_worker(tdir, lane):
    """The worker session of lane `lane` (lanes/<N>/state.md), as an item's owner; None when
    unset."""
    w = read_fields(pathlib.Path(tdir) / "lanes" / str(lane) / "state.md", must_exist=False).get("worker")
    return w if w not in (None, "", "none") else None


def plan_entries(plan):
    """The plan's items as parse_checklist's entries (id, title, synthesized) plus chunk,
    status and pr, for the matching rules of lipok_state (_brief_ids, _slug_line)."""
    synth = set((plan.get("writer") or {}).get("synthesized") or ())
    return [{"id": i.get("id"), "title": i.get("title") or "", "synthesized": i.get("id") in synth,
             "chunk": i.get("chunk"), "lane": i.get("lane"), "status": i.get("status"),
             "pr": i.get("pr"), "sha": i.get("sha")}
            for i in plan.get("items") or () if isinstance(i, dict)]


def plan_items(log):
    """True when the task's plan has an item (a plan read; a task created without a plan has
    none, and a lane item that names none of them is then no news)."""
    plan = log.plan()
    return bool(plan and plan.get("items"))


def brief_ids(log, chunk):
    """The plan ids chunk `chunk`'s brief.md names under ITEMS:, matched as a migration
    matches them (lipok_state._brief_ids); [] without a brief or a plan."""
    plan = log.plan()
    brief = log.tdir / "chunks" / chunk / "brief.md"
    if plan is None or not brief.is_file():
        return []
    return list(dict.fromkeys(log.st._brief_ids(read_text(brief), plan_entries(plan))))


# A lane item's line, as a chunk's plan.md and `item` write it: "<slug> — ...", the slug after a
# "#<pr> <sha> " or before a " (#<pr> ...)" of a merged line ("#12 b2c3d4e layout — ...",
# "colors (#13, merge c3d4e5f) — ...")
SLUG_LEAD = re.compile("(?:#[0-9]+ +[0-9a-f]{7,40} +)?([a-z0-9][a-z0-9_-]*)(?: +[(][^)]*[)])? +— ")


def sub_items(log, chunk, slug, ids, parent=None):
    """The sub-items of chunk `chunk` that can be the lane item `slug`, as (own, named): items at
    any depth under one of `ids`, the brief's items, that this chunk holds, or that no chunk holds
    yet under `parent`, the brief's item the lane item works (brief_parent: the brief's one item,
    or the one of several its line names) — the plan's own lines under it, the lines of a chunk's
    plan.md a migration added, nested ones included, and the lane items `item` and `bump` added.
    `own`: those whose title is led by the slug (SLUG_LEAD), as `item` titles a sub-item and a
    chunk's plan.md writes a lane item's line, and, unless this chunk holds it, not finished (a
    merged line no chunk holds is an earlier piece of work, never a new lane item's). `named`:
    the rest that the slug's word may name, as a migration reads a lane state: not finished
    (merged or dropped), not led by a slug, and under no line led by one (a
    line led by another slug, "docs — update the api docs", and its children are that item's,
    never the ones of a slug they merely mention)."""
    plan = log.plan()
    if plan is None:
        return [], []
    entries = plan_entries(plan)
    if parent is None and len(ids) == 1:
        parent = ids[0]
    leads = {}
    for e in entries:
        m = SLUG_LEAD.match(e["title"])
        leads[e["id"]] = m.group(1) if m else None
    own, named = [], []
    for e in entries:
        i = e["id"]
        if i in ids or not any(i.startswith(b + ".") for b in ids) or not (
                e["chunk"] == chunk or (e["chunk"] is None and parent is not None
                                        and i.startswith(parent + "."))):
            continue
        if leads[i] == slug:
            if e["chunk"] is not None or e["status"] not in ("merged", "dropped"):
                own.append(e)
            continue
        up = i.rpartition(".")[0]
        while up not in ids and leads.get(up) is None and "." in up:
            up = up.rpartition(".")[0]
        if leads[i] is None and up in ids and e["status"] not in ("merged", "dropped"):
            named.append(e)
    busy = {e["id"] for e in named if e["status"] not in ("pending", "handed_out")}
    if busy:   # a line a lane item started is that lane item's, never another slug's
        by = started_slugs(log)
        # a line started with no lane item's key (a migration's start) was the lane item in
        # flight then: kept for it (bump, verify-pr, book), never for a new one (`item`)
        unknown = set() if log.new_lane_item else {slug}
        named = [e for e in named if e["id"] not in busy
                 or (by is not None and {slug} == by.get(e["id"], unknown))]
    return own, named


def started_slugs(log):
    """id -> the slugs of the lane items whose item.started (key item:<lane key>/<slug>#<n>)
    names it, read from the task's log once per command; None after a STATE line when the log
    cannot be read. A line started under no such key (a migrated one) has no entry."""
    if log._started is None:
        try:
            recs = log.st.read_events(log.st.events_path(log.repo, log.task, log.home))[0]
        except Exception as e:
            state_warn("log", e)
            return None
        out = {}
        for r in recs:
            k = r.get("key")
            if r.get("event") == "item.started" and isinstance(k, str) and k.startswith("item:"):
                out.setdefault(r.get("id"), set()).add(k[5:].rpartition("#")[0].rpartition("/")[2])
        log._started = out
    return log._started


def sub_item(log, chunk, slug, ids, parent=None):
    """The plan entry of the lane item `slug` among its chunk's sub-items (sub_items), or None,
    never guessed: the one whose title is led by the slug (of several, the one this chunk
    holds, else none); else, when none is, the one of the others whose title names the slug,
    as a migration reads a lane state (lipok_state._slug_line)."""
    own, named = sub_items(log, chunk, slug, ids, parent)
    if len(own) > 1:
        own = [e for e in own if e["chunk"] == chunk]
        return own[0] if len(own) == 1 else None
    if own:
        return own[0]
    n = log.st._slug_line(slug, named)
    return named[n] if n is not None else None


def item_id(log, chunk, slug, line):
    """The plan id of the lane item `slug` of chunk `chunk` (its line `line`), never guessed: its
    sub-item (sub_item; item and bump add it, record_sub_item) under the brief's item it works
    (brief_parent). The brief's item itself is never taken, or its first merged PR would finish
    it; it is merged when its chunk is done (record_chunk_done). None when no rule gives exactly
    one. Neither set changes when the brief's items are handed out, so item, bump, verify-pr and
    book give one lane item the same id."""
    if log.plan() is None:
        return None
    ids = brief_ids(log, chunk)
    sub = sub_item(log, chunk, slug, ids, brief_parent(log, ids, line))
    return sub["id"] if sub is not None else None


# An id where a lane item's line starts, its slug left out: "5.1: ...", "5.1. ...", "5.1) ...",
# "(5.1) ...", "5.1 ..."; never a part of a longer number or word ("5.1.1", "5.10", "5.1-5.3")
LINE_ID = re.compile(r"(?:[(]([0-9]+(?:[.][0-9]+)*)[)]:?|([0-9]+(?:[.][0-9]+)*)([:.)]?))(?=\s|$)")


def brief_parent(log, ids, line):
    """The brief's item a lane item with line `line` works: the brief's one item, or, of several
    (`ids`), the one whose title stands whole in the line, or the one whose id leads the line
    right after the slug (lead_id). None when neither gives exactly one, and when the leading id
    is not the item a whole title names."""
    if len(ids) == 1:
        return ids[0]
    line = line or ""
    entries = plan_entries(log.plan() or {})
    titles = {e["id"]: e["title"] for e in entries}

    def within(title, text):
        return re.search(r"(?<!\w)" + re.escape(title) + r"(?!\w)", text) is not None

    named = [i for i in ids if titles.get(i) and within(titles[i], line)]
    lead = lead_id(log, entries, ids, line)
    if lead is None:
        return named[0] if len(named) == 1 else None
    if not named:   # by its id alone: a line that holds another item's id too names neither
        others = [i for i in ids if i != lead and re.search(
            r"(?<![\w.])" + re.escape(i) + r"(?!\w|[.][0-9])", line)]
        return None if others else lead
    # a title that is a part of the led item's own ("Parser" in "Parser tests") names no other item
    return lead if lead in named and all(within(titles[i], titles[lead]) for i in named) else None


def lead_id(log, entries, ids, line):
    """The id of `ids` that leads `line` right after its slug (LINE_ID), or None. A number with no
    dot needs a mark ("2: ...", "2. ...", "(2) ..."): "2 more tests" is a count. A number that
    another item's title keeps (a checklist read in file order: docs/state/schema.md, "Numbers
    that are not ids") is that line's number, not an id."""
    m = SLUG_LEAD.match(line)
    m = LINE_ID.match(line[m.end():] if m else line)
    if m is None:
        return None
    num = m.group(1) or m.group(2)
    if num not in ids or not (m.group(1) or m.group(3) or "." in num):
        return None
    for e in entries:
        kept = log.st.LEAD_NUMBER_RE.match(e["title"])
        if e["id"] != num and kept and kept.group(1) == num:
            return None
    return num


def item_names(entries, ids):
    """`ids` with their titles, in id order, for a STATE line: 1 "Parser" | 2 "Renderer"."""
    titles = {e["id"]: e["title"] for e in entries}
    return " | ".join(f'{i} "{titles.get(i, "")}"' for i in sorted(ids, key=id_sort))


def link_hint(log, f):
    """What to write so that the lane item `f` links to one of its brief's items: "" when its line
    names one already (the item is then missing for another reason)."""
    ids = brief_ids(log, f["chunk"])
    if not ids:
        return "; its chunk's brief.md names no item of the plan under ITEMS:"
    if brief_parent(log, ids, f.get("item", "")) is not None:
        return ""
    ids = sorted(ids, key=id_sort)
    return (f"; its PR will leave the brief's item unmerged; to link it, start the text after the "
            f"slug with one id of the brief (\"{ids[0]}: ...\") or write one whole title in it: "
            f"{item_names(plan_entries(log.plan() or {}), ids)}")


def lane_item_id(log, f):
    """item_id of the lane item `f` (a lane-state.md's fields) for verify-pr and book; when it has
    no sub-item yet in a brief of several items (in flight since before this version: a 1.1.0
    task's migration makes sub-items only for a one-item brief), it gets one and is started at
    the lane's attempt first (record_item_started), so its PR merges that piece, never the
    brief's item."""
    iid = item_id(log, f["chunk"], f["slug"], f.get("item", ""))
    ids = brief_ids(log, f["chunk"]) if iid is None else []
    if len(ids) > 1 and f.get("key") not in (None, "", "none") and f.get("attempt", "").isdigit() \
            and f.get("task") and f.get("lane") \
            and brief_parent(log, ids, f.get("item", "")) is not None:
        record_item_started(log, f)
        log._plan = None
        iid = item_id(log, f["chunk"], f["slug"], f.get("item", ""))
    return iid


def record_handout(log, chunk, lane, owner, ckey):
    """item.handed_out for each item chunk `chunk`'s brief names that is not final and not
    already out to this chunk and lane, key chunk:<chunk key>:<id>."""
    plan = log.plan()
    if plan is None:
        return
    items = {e["id"]: e for e in plan_entries(plan)}
    for i in brief_ids(log, chunk):
        it = items[i]
        if it["status"] in ("merged", "dropped") or (
                it["status"] != "pending" and it["chunk"] == chunk and it["lane"] == str(lane)):
            continue
        log.emit("item.handed_out", f"chunk:{ckey}:{i}", id=i, chunk=chunk, lane=str(lane), owner=owner)


def record(log, what, fn, *args):
    """Run the recording `fn(log, *args)` when the log is open; anything it raises (a bug, an
    unreadable brief) is a STATE line naming `what`, never the command's failure."""
    if log is None:
        return
    try:
        fn(log, *args)
    except Exception as e:
        state_warn(what, e)


def record_item_started(log, f):
    """The lane item's sub-item under the brief's item it works (record_sub_item), then
    item.started for the lane item `f` (a lane-state.md's fields) at its attempt, key
    item:<item key>; one STATE line when no plan item is that item, saying what line would link
    it (link_hint). A brief that cannot be read
    is item.started's one STATE line; a sub-item that cannot be recorded is one `STATE
    item.added` line, and nothing is started in its place."""
    owner = lane_worker(log.tdir, f["lane"])
    brief_ids(log, f["chunk"])   # an unreadable brief raises here: item.started's STATE line
    try:
        record_sub_item(log, f, f"{f['task']}/L{f['lane']}/{f['chunk']}", owner)
    except Exception as e:
        state_warn("item.added", e)
        return
    iid = item_id(log, f["chunk"], f["slug"], f.get("item", ""))
    if iid is None:
        if plan_items(log):   # a plan with no items (none was given) has nothing to name
            state_warn("item.started", f"{f['key']} names no item of the plan{link_hint(log, f)}")
        return
    log.emit("item.started", f"item:{f['key']}", id=iid, attempt=int(f["attempt"]),
             chunk=f["chunk"], lane=f["lane"], owner=owner)


def cmd_root(args):
    repo = opt(args, "--repo")
    no_rest(args)
    print(show_path(project_dir(repo)))


def cmd_profile(args):
    repo = opt(args, "--repo")
    no_rest(args)
    p, data = load_profile(repo)
    if data.get("repo") and data["repo"] != repo:
        raise Refused(f"PROFILE MISMATCH repo={data['repo']} asked={repo}")
    print(json.dumps(data, ensure_ascii=False, indent=2))
    missing = [k for k in PROFILE_REQUIRED if k not in data]
    if missing:
        raise Refused(f"PROFILE INCOMPLETE missing={','.join(missing)}")
    bad = profile_problems(data)
    if bad:
        raise Refused(f"PROFILE INVALID {', '.join(bad)} (numbers must be positive integers)")
    print(f"PROFILE OK {show_path(p)}")


def profile_problems(data):
    bad = [k for k in PROFILE_INTS if k in data
           and not (isinstance(data[k], int) and not isinstance(data[k], bool) and data[k] > 0)]
    rc = data.get("required_checks")
    if rc is not None and not (isinstance(rc, list) and all(isinstance(x, str) and x.strip() for x in rc)):
        bad.append("required_checks (a list of check names)")
    a = data.get("author")
    if not (isinstance(a, dict) and a.get("name") and a.get("email")):
        bad.append("author (needs name and email)")
    # gate-run's fields
    gr = data.get("gate_resources")
    if gr is not None and not (isinstance(gr, list)
                               and all(isinstance(x, str) and re.fullmatch(RES_RE, x) for x in gr)):
        bad.append("gate_resources (a list of lock names: lower-case letters, digits, dashes)")
    gp = data.get("gate_probes")
    if gp is not None and not (isinstance(gp, dict) and all(
            isinstance(k, str) and k.strip() and isinstance(v, str) and split_ok(v)
            for k, v in gp.items())):
        bad.append("gate_probes (an object: name -> one command)")
    gv = data.get("gate_vars")
    if gv is not None and not (isinstance(gv, list) and all(
            isinstance(x, str) and re.fullmatch(r"[^=\s]+", x) for x in gv)):
        bad.append("gate_vars (a list of environment variable names)")
    gt = data.get("gate_timeout_min")
    if gt is not None and not (isinstance(gt, (int, float)) and not isinstance(gt, bool)
                               and 0 < gt < float("inf")):
        bad.append("gate_timeout_min (a positive number of minutes)")
    gc = data.get("gate_cleanup")
    if gc is not None and not (isinstance(gc, list)
                               and all(isinstance(x, str) and split_ok(x) for x in gc)):
        bad.append("gate_cleanup (a list of commands, each one string)")
    # verify-pr's
    if data.get("gate_record") is not None and data["gate_record"] not in GATE_RECORD_MODES:
        bad.append("gate_record (optional or required)")
    return bad


def split_ok(command):
    """True when shlex.split gives `command` at least one word."""
    try:
        return bool(shlex.split(command))
    except ValueError:
        return False


def cmd_profile_set(args):
    """Change fields of an existing profile. A value that parses as JSON is JSON (3, true,
    ["a","b"], {"name":"n","email":"e"}); anything else is a string. Nothing is written unless the
    whole profile is still valid."""
    repo = opt(args, "--repo")
    pairs = parse_pairs(args)
    if not pairs:
        raise Usage("profile-set --repo R key=value ...")
    if "repo" in pairs:
        raise Refused("REFUSED repo cannot change; a profile belongs to one repository")
    p, _ = load_profile(repo)
    with file_lock(p):
        data = read_json(p)
        old = {k: data.get(k) for k in pairs}
        for k, v in pairs.items():
            try:
                data[k] = json.loads(v)
            except ValueError:
                data[k] = v
        bad = profile_problems(data) + [k for k in PROFILE_REQUIRED if k not in data]
        if bad:
            raise Refused(f"REFUSED the profile would be invalid: {', '.join(bad)}")
        write_atomic(p, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    for k in pairs:
        print(f"SET {k}: {json.dumps(old[k], ensure_ascii=False)} -> {json.dumps(data[k], ensure_ascii=False)}")
    print(f"PROFILE OK {show_path(p)}")


def cmd_task_new(args):
    repo, title = opt(args, "--repo"), opt(args, "--title")
    plan, scheme = opt(args, "--plan", ""), opt(args, "--scheme", "flat")
    item_profile, lanes_s = opt(args, "--item-profile", ""), opt(args, "--lanes", "1")
    no_rest(args)
    if not title:
        raise Usage("task-new needs --title")
    if scheme != "flat":
        raise Refused("REFUSED only the flat scheme is supported (v6: the three-level one is deferred)")
    if not lanes_s.isdigit() or int(lanes_s) < 1:
        raise Usage(f"--lanes must be a positive number, got {lanes_s!r}")
    for k, v in (("title", title), ("plan", plan), ("item-profile", item_profile)):
        check_value(k, v)
    pdir = project_dir(repo)
    cur = active_task(repo)
    if cur is not None:
        raise Refused(f"REFUSED active task exists: {show_path(cur)}")
    lanes = int(lanes_s)
    tasks = pdir / "tasks"
    tasks.mkdir(parents=True, exist_ok=True)
    nums = [int(m.group(1)) for d in tasks.iterdir() if (m := re.fullmatch(r"t(\d+)", d.name))]
    tid = f"t{max(nums, default=0) + 1}"
    tdir = tasks / tid
    if plan:   # absolute, so every reader finds it whatever folder it runs in
        plan = show_path(os.path.abspath(os.path.expanduser(plan)))
    task = {
        "id": tid, "title": title, "repo": repo, "plan": plan, "scheme": scheme,
        "lanes": lanes, "item_profile": item_profile,
        "created": now(), "status": "active", "plan_version": 1, "arch": "v6",
    }
    for sub in ["decomposition", "decisions", "reviews", "chunks"]:
        (tdir / sub).mkdir(parents=True, exist_ok=True)
    for n in range(1, lanes + 1):
        write_fields(tdir / "lanes" / str(n) / "state.md", fresh_lane(tid, n, repo))
    write_atomic(tdir / "task.json", json.dumps(task, ensure_ascii=False, indent=2) + "\n")
    write_atomic(pdir / "active", tid + "\n")
    # The log starts here, before any chunk folder exists (the engine takes a task with one and
    # no plan.imported for a Lipok 1.1.0 task to migrate): task.created, then the import of the
    # plan task.json names (plan.imported with no items when it names none).
    record(state_log(tdir, "manager", "task-new", first_touch=False), "plan.imported", record_task_new, title)
    print(f"TASK {tid} {show_path(tdir)}")


def record_task_new(log, title):
    log.emit("task.created", f"task-new:{log.task}", title=title)
    try:
        log.st.import_plan(log.repo, log.task, None, role=log.role, home=log.home)
    except Exception as e:
        state_warn("plan.imported", e)


def cmd_task_active(args):
    repo = opt(args, "--repo")
    no_rest(args)
    print(show_path(need_active(repo)))


def cmd_task_set(args):
    t = need_active(opt(args, "--repo"))
    pairs = parse_pairs(args)
    if not pairs:
        raise Usage("task-set --repo R key=value ...")
    bad = [k for k in pairs if k not in TASK_KEYS]
    if bad:
        raise Refused(f"REFUSED unknown task keys: {','.join(bad)}")
    notint = [k for k in pairs if k in TASK_INT_KEYS and not pairs[k].isdigit()]
    if notint:
        raise Usage(f"{','.join(notint)} must be a number")
    tj = t / "task.json"
    with file_lock(tj):
        data = read_json(tj)
        for k, v in pairs.items():
            data[k] = int(v) if k in TASK_INT_KEYS else v
        write_atomic(tj, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    if pairs.get("manager", "none") not in ("", "none"):   # the only key that loads the engine
        record(state_log(t, "manager", "task-set"), "session.registered", record_manager,
               pairs["manager"])
    print(f"SET {','.join(pairs)} in {show_path(tj)}")


def record_manager(log, sid):
    """session_register for the Manager session `sid` of the task: role manager, the task's
    project and id, and this process's working folder (the Manager runs task-set in its own
    session's folder). Registered again (a session that runs and is the same task's) it is a sign
    of life; the engine's refusal (an ended session, one of another task) is the STATE line."""
    log.st.session_register(sid, "manager", log.repo, show_path(os.getcwd()), task=log.task,
                            home=log.home)


def cmd_task_close(args):
    repo = opt(args, "--repo")
    no_rest(args)
    t = need_active(repo)
    log = state_log(t, "manager", "task-close")   # a 1.1.0 task is migrated before it closes
    # before the status is written: a watcher that saw "closed" first would end by itself
    # unrecorded, so every watcher live when the stop runs is stopped and recorded here (one
    # armed during the stop ends by itself on `closed`, unrecorded)
    stop_watchers(t, repo, t.name, log)
    tj = t / "task.json"
    with file_lock(tj):
        data = read_json(tj)
        data["status"], data["closed"] = "closed", now()
        write_atomic(tj, json.dumps(data, ensure_ascii=False, indent=2) + "\n")
    write_atomic(project_dir(repo) / "active", "")
    record(log, "task.closed", lambda lg: lg.emit("task.closed", f"task-close:{lg.task}"))
    record(log, "session.ended", record_sessions_ended)
    print(f"CLOSED {data['id']}")


def stop_watchers(tdir, repo, task, log):
    """Stop the task's watchers (lipok_watch.stop_task_watchers: each by its pid and start time;
    a dead record removed, nothing killed) as the task closes, printing `STOPPED <id>
    pid=<pid>` or `RECLAIMED <id> pid=<pid>` for each and recording it in the task log as
    watch.stopped {watcher, verdict: stopped|reclaimed} under the key `watch-stopped:<id>` (a
    record met again records nothing twice; one the log refuses, or a record without an id or a
    session, is its own `STATE watch.stopped` line). With no watcher record under <LIPOK_HOME>/watchers
    nothing is loaded. One the watcher module cannot stop, or a module that
    cannot be loaded, is one `STATE watch: ...` line: task-close's result stands. A watcher that
    missed the stop still ends by itself on its next poll (it reads task.json's status)."""
    home = pathlib.Path(tdir).parent.parent.parent.parent
    try:
        if not any(p.suffix == ".json" for p in (home / "watchers").iterdir()):
            return
    except OSError:   # no registry: no watcher ever ran on this home
        return
    try:
        watch = load_beside("lipok_watch")
        res = watch.stop_task_watchers(repo, task, home=home)
    except Exception as e:
        state_warn("watch", e)
        return
    for kind in ("stopped", "reclaimed"):
        for r in res[kind]:
            print(f"{kind.upper()} {r.get('id')} pid={r.get('pid')}")
            record(log, "watch.stopped", record_watch_stopped, watch, task, r, kind)
    if res["failed"]:
        state_warn("watch", "; ".join(f"FAILED {r.get('id')} pid={r.get('pid')}: {why}"
                                      for r, why in res["failed"]))


def record_watch_stopped(log, watch, task, rec, verdict):
    """watch.stopped for the watcher record `rec` that task-close stopped or reclaimed; its
    `watcher` is the name the watcher writes its own events under (lipok_watch.watcher_id)."""
    session, rid = rec.get("session"), rec.get("id")
    if not isinstance(rid, str) or not rid:
        state_warn("watch.stopped", f"a watcher record of pid {rec.get('pid')} has no id")
        return
    if not isinstance(session, str) or not session:
        state_warn("watch.stopped", f"watcher {rid} has no session")
        return
    log.emit("watch.stopped", f"watch-stopped:{rid}",
             watcher=watch.watcher_id(task, session), verdict=verdict)


def record_sessions_ended(log):
    """session_ended for every session registered to the task (its file names this project and
    task) that has not ended: the Manager and the workers of every lane. Each one the engine
    cannot end is its own STATE line, and the others are still ended; a task closed again finds
    them ended and writes nothing."""
    recs, _skipped = log.st.list_sessions(log.home)
    for rec in recs:
        if rec["project"] == log.repo and rec["task"] == log.task and rec["ended"] is None:
            try:
                log.st.session_ended(rec["id"], home=log.home)
            except Exception as e:
                state_warn("session.ended", e)


def cmd_item(args):
    chunk, slug = opt(args, "--chunk"), opt(args, "--slug")
    item, item_file = opt(args, "--item"), opt(args, "--item-file")
    planned = opt(args, "--attempts", "1")
    force = flag(args, "--force")
    if len(args) != 1 or not (chunk and slug) or (item is None) == (item_file is None):
        raise Usage("item <state.md> --chunk K<n> --slug S (--item \"<plan line>\" | --item-file F) "
                    "[--attempts N] [--force]")
    if not planned.isdigit() or int(planned) < 1:
        raise Usage(f"--attempts must be a positive whole number, got {planned!r}")
    if item_file is not None:
        lines = [l.strip() for l in read_text(item_file).splitlines() if l.strip()]
        if len(lines) != 1:
            raise Usage(f"--item-file must hold one non-empty line, it holds {len(lines)}")
        item = lines[0]
    check_value("item", item)
    if not item.strip():
        raise Usage("the item line is empty")
    if not re.fullmatch(r"K[0-9]+", chunk):
        raise Usage(f"chunk must be K<number>, got {chunk!r}")
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", slug):
        raise Usage(f"slug must be lower-case letters, digits and dashes, got {slug!r}")
    path = args[0]
    if not is_item_state(path):
        raise Usage("item works on the worker's chunks/<K>/lane-state.md (v6), not on lanes/<N>/state.md")
    launch_gate(path)
    log = state_log(task_dir_of(path), "worker", "item") if pathlib.Path(path).is_file() else None
    with file_lock(path):
        f = read_fields(path)
        if f.get("chunk") not in (None, "none", chunk):
            raise Refused(f"REFUSED this lane-state is chunk {f.get('chunk')}, not {chunk}")
        if not force and f.get("status", "none") not in ITEM_DONE:
            raise Refused(f"REFUSED lane item {f.get('key')} is {f.get('status')}; finish it, "
                          f"set status=DROPPED, or pass --force")
        report = task_dir_of(path) / "chunks" / chunk / "reports" / f"{slug}.md"
        if report.exists():
            raise Refused(f"REFUSED slug {slug} was used before ({show_path(report)}); pick a new slug")
        dropped = dict(f) if f.get("status") == "DROPPED" else None   # the lane item it replaces
        f.update({"chunk": chunk, "slug": slug, "item": item, "attempt": "1", "status": "WORKING",
                  "last-turn": "none", "pr": "none", "watch": "none", "rerun": "none", "gate-run": "none",
                  "planned-attempts": str(int(planned))})
        f["key"] = lane_key(f)
        f["report"] = show_path(report)
        for sub in ("briefs", "reports", "notes"):
            (task_dir_of(path) / "chunks" / chunk / sub).mkdir(parents=True, exist_ok=True)
        write_fields(path, f)
    record(log, "item.dropped", record_dropped, dropped)
    record(log, "item.started", record_item, f)
    render_after(log)
    print(f"REPORT {f['report']}")
    print(f"KEY {f['key']}")


def record_dropped(log, f):
    """item.dropped (key drop:<item key>) for the plan item of the lane item `f` (a lane-state.md's
    fields) when its lane state says DROPPED and the item is not final: a lane item the worker
    dropped is finished, so it no longer holds its brief item open (record_chunk_done). When the
    item is the lane item's own line (led by its slug: SLUG_LEAD), the open lines under it are
    its detail and are dropped first, deepest first (key drop:<item key>:<id>): the engine drops
    no item with an open child. Nothing for None, another status, or a lane item that maps to no
    item; the engine's refusal (a plan line with open lines under it) is its STATE line."""
    if not f or f.get("status") != "DROPPED" or f.get("chunk") in (None, "", "none") \
            or f.get("slug") in (None, "", "none") or f.get("key") in (None, "", "none"):
        return
    iid = item_id(log, f["chunk"], f["slug"], f.get("item", ""))
    plan = log.plan()
    entries = plan_entries(plan) if plan is not None else []
    st = {e["id"]: e["status"] for e in entries}
    if iid is None or st.get(iid) in (None, "merged", "dropped"):
        return
    title = next(e["title"] for e in entries if e["id"] == iid)
    m = SLUG_LEAD.match(title)
    if m and m.group(1) == f["slug"]:
        for e in sorted((e for e in entries if e["id"].startswith(iid + ".")
                         and st.get(e["id"]) not in ("merged", "dropped")),
                        key=lambda e: -e["id"].count(".")):
            log.emit("item.dropped", f"drop:{f['key']}:{e['id']}", id=e["id"])
    log.emit("item.dropped", f"drop:{f['key']}", id=iid)
    log._plan = None


def record_item(log, f):
    """The chunk's hand-out, when `chunk` ran before its brief was written (the same keys:
    recorded once), then item.started at attempt 1 (record_item_started, with the lane item's
    sub-item)."""
    ckey = f"{f['task']}/L{f['lane']}/{f['chunk']}"
    record_handout(log, f["chunk"], f["lane"], lane_worker(log.tdir, f["lane"]), ckey)
    log.new_lane_item = True
    record_item_started(log, f)


def record_sub_item(log, f, ckey, owner):
    """A lane item is one piece of a brief's item, with its own PR: it becomes a sub-item of that
    item, as a migration makes the lines of a chunk's plan.md (docs/state/schema.md, "What
    migrate reads"), so that its merged PR finishes only that piece and the brief's item is
    merged when its chunk is done (record_chunk_done). The brief's item is its one item, or, of
    several, the one its line names by whole title or leading id (brief_parent); with
    none of them, nothing is added. When the lane item has no sub-item (sub_item), lipok_state.add
    one (key item-added:<item key without the attempt>; add raises plan_version), titled by the
    item's line led by the slug ("<slug> — <line>" when the line does not start so); then
    item.handed_out to the chunk and lane for a sub-item no chunk holds yet, so a hand-out an
    earlier run could not write is written by the next."""
    chunk, slug = f["chunk"], f["slug"]
    ids = brief_ids(log, chunk)
    if log.plan() is None or not ids:
        return
    parent = brief_parent(log, ids, f.get("item", ""))
    if parent is None:
        return
    sub = sub_item(log, chunk, slug, ids, parent)
    if sub is None:
        if sub_items(log, chunk, slug, ids, parent)[0]:
            return   # several lines led by the slug, none of them the one: not one more
        line = f.get("item", "")
        lead = SLUG_LEAD.match(line)
        title = line if lead is not None and lead.group(1) == slug else f"{slug} — {line or slug}"
        log.st.add(log.repo, log.task, parent, title, role=log.role, home=log.home,
                   key=f"item-added:{ckey}/{slug}")
        log._plan = None   # read again: the new sub-item, or the one an earlier run added
        sub = sub_item(log, chunk, slug, ids, parent)
        if sub is None:
            return
    if sub["chunk"] is None:
        log.emit("item.handed_out", f"chunk:{ckey}:{sub['id']}", id=sub["id"], chunk=chunk,
                 lane=str(f["lane"]), owner=owner)
        log._plan = None


def cmd_bump(args):
    if len(args) != 1:
        raise Usage("bump <state.md>")
    launch_gate(args[0])
    log = (state_log(task_dir_of(args[0]), "worker", "bump")
           if is_item_state(args[0]) and pathlib.Path(args[0]).is_file() else None)
    with file_lock(args[0]):
        f = read_fields(args[0])
        if not f.get("attempt", "").isdigit() or f["attempt"] == "0":
            raise Refused(f"REFUSED no item on this lane (attempt {f.get('attempt')!r})")
        f["attempt"] = str(int(f["attempt"]) + 1)
        f["key"] = lane_key(f)
        write_fields(args[0], f)
    record(log, "item.started", record_item_started, f)   # attempt N: the lane state's
    render_after(log)
    print(f"KEY {f['key']}")


def cmd_get(args):
    if len(args) != 2:
        raise Usage("get <state.md> <key>")
    f = read_fields(args[0])
    if args[1] not in f:
        raise NotFound(f"NO FIELD {args[1]}")
    print(f[args[1]])


def cmd_set(args):
    # Every pair after --expect is a condition (2026-11-15: `--expect a=1 b=2` used to SET b=2).
    expect = []
    if "--expect" in args:
        i = args.index("--expect")
        expect = [a for a in args[i + 1:] if a != "--expect"]
        args = args[:i]
        if not expect:
            raise Usage("--expect needs key=value")
    if len(args) < 2:
        raise Usage("set <state.md> key=value ... [--expect key=value ...]")
    path, pairs = args[0], parse_pairs(args[1:])
    known = keys_for(path)
    bad = [k for k in pairs if k not in known]
    if bad:
        raise Refused(f"REFUSED unknown keys: {','.join(bad)} (known: {','.join(known)})")
    with file_lock(path):
        f = read_fields(path)
        for k, v in parse_pairs(expect).items():
            if f.get(k) != v:
                raise Refused(f"REFUSED expected {k}={v}, found {k}={f.get(k)}")
        f.update(pairs)
        write_fields(path, f)
    # only a set of the lane's worker (or its folder) loads the engine: every other set stays as cheap
    if not is_item_state(path) and ("worker" in pairs or "worker-dir" in pairs) \
            and all(lane_session(f)):
        record(state_log(task_dir_of(path), "manager", "set"), "session.registered",
               record_worker, f)
    print(f"SET {' '.join(f'{k}={v}' for k, v in pairs.items())}")


def lane_session(f):
    """(worker, worker-dir) of a Manager's lane state `f`, each None when unset."""
    return tuple(f.get(k) if f.get(k) not in (None, "", "none") else None
                 for k in ("worker", "worker-dir"))


def record_worker(log, f):
    """session_register for the worker of lane state `f`: role worker, the task's project and id,
    the lane, and the folder its LANE line named (worker-dir, the folder of its transcripts). A
    worker is registered once its lane state names both, by the set that completes the pair or by
    its next line (record_seen); registered again, it is a sign of life."""
    w, d = lane_session(f)
    log.st.session_register(w, "worker", log.repo, d, task=log.task, lane=f.get("lane"),
                            home=log.home)


def manager_session(tdir):
    """The Manager session task.json names, when its session file is there (it was registered by
    task-set manager=) and has not ended; None otherwise, read without loading the engine."""
    try:
        m = read_json(pathlib.Path(tdir) / "task.json").get("manager")
        if not isinstance(m, str) or m in ("", "none"):
            return None
        rec = read_json(HOME / "sessions" / f"{m}.json")
    except Exception:   # no file (never registered), or one that is not JSON: nothing to mark
        return None
    return m if isinstance(rec, dict) and rec.get("ended") is None else None


def record_manager_seen(log, sid):
    """session_seen for the Manager `sid` (manager_session) that ran this line."""
    if sid is not None:
        log.st.session_seen(sid, home=log.home)


def record_seen(log, f):
    """A line from the lane's worker (lane state `f`) was stamped: session_seen for that worker,
    whose engine logs session.seen only after an hour of silence; a worker not registered yet is
    registered here (record_worker) when its lane state names its folder, and passed over in
    silence when it does not."""
    w, d = lane_session(f)
    if w is None:
        return
    if log.st.session_path(w, log.home).is_file():
        log.st.session_seen(w, home=log.home)
    elif d is not None:
        record_worker(log, f)


def cmd_show(args):
    if len(args) != 1:
        raise Usage("show <state.md>")
    for k, v in read_fields(args[0]).items():
        print(f"{k}: {v}")


def cmd_lane_env(args):
    repo, lane = opt(args, "--repo"), opt(args, "--lane")
    no_rest(args)
    if not lane or not lane.isdigit() or int(lane) < 1:
        raise Usage("lane-env --repo R --lane N")
    lane = str(int(lane))
    t = need_active(repo)
    _, prof = load_profile(repo)
    env = {}
    for k, tmpl in (prof.get("lane_env") or {}).items():
        s = str(tmpl)
        m = (re.fullmatch(r"\s*(\d+)\s*\+\s*\{N\}\s*", s)
             or re.fullmatch(r"\s*\{N\}\s*\+\s*(\d+)\s*", s))
        env[k] = str(int(m.group(1)) + int(lane)) if m else s.replace("{N}", lane)
        check_value(k, env[k])
    out = t / "lanes" / lane / "env"
    write_atomic(out, "".join(f"{k}={v}\n" for k, v in env.items()))
    print(f"LANE-ENV {len(env)} vars {show_path(out)}")


def fresh_lane(tid, n, repo):
    return {
        "task": tid, "lane": str(n), "repo": repo, "worker": "none", "worker-dir": "none",
        "branch-name": "none", "chunk": "none", "chunk-key": "none", "chunk-status": "none",
        "lane-state": "none", "pr": "none", "pr-status": "none", "booked": "none",
        "worker-watch": "none", "stall-watch": "none", "pending": "none",
        "last-line": "none", "progress-line": "none", "loop-ack": "none",
        "death-turn": "none", "paused": "no",
        "wait-since": "none", "wait-kind": "none", "merge-wait-min": "0", "decision-wait-min": "0",
    }


def cmd_chunk(args):
    chunk = opt(args, "--chunk")
    force = flag(args, "--force")
    if len(args) != 1 or not chunk:
        raise Usage("chunk <lanes/N/state.md> --chunk K<n> [--force]")
    if not re.fullmatch(r"K[0-9]+", chunk):
        raise Usage(f"chunk must be K<number>, got {chunk!r}")
    path = args[0]
    if is_item_state(path):
        raise Usage("chunk works on the Manager's lanes/<N>/state.md")
    launch_gate(path)
    tdir = task_dir_of(path)
    log = state_log(tdir, "manager", "chunk") if pathlib.Path(path).is_file() else None
    with file_lock(path):
        f = read_fields(path)
        if not force and f.get("chunk-status", "none") not in CHUNK_DONE:
            raise Refused(f"REFUSED lane chunk {f.get('chunk-key')} is {f.get('chunk-status')}; "
                          f"finish it, set chunk-status=DROPPED, or pass --force")
        cdir = tdir / "chunks" / chunk
        ls = cdir / "lane-state.md"
        if ls.exists() and not force:
            raise Refused(f"REFUSED chunk {chunk} was started before ({show_path(ls)}); pick a new one")
        for sub in ("briefs", "reports", "notes"):
            (cdir / sub).mkdir(parents=True, exist_ok=True)
        for k in ("task", "lane"):
            if f.get(k, "none") in ("", "none"):
                raise Refused(f"REFUSED lane state has no {k}")
        ckey = f"{f['task']}/L{f['lane']}/{chunk}"
        write_fields(ls, {
            "task": f["task"], "lane": f["lane"], "repo": f.get("repo", "none"), "chunk": chunk,
            "item": "none", "slug": "none", "attempt": "0", "key": "none", "status": "none",
            "report": "none", "pr": "none", "watch": "none", "gate-run": "none", "rerun": "none",
            "last-turn": "none", "turn": "none", "booked": "none", "paused": "no",
            "planned-attempts": "none",
        })
        f.update({"chunk": chunk, "chunk-key": ckey, "chunk-status": "BRIEFED",
                  "lane-state": show_path(ls), "pr": "none", "pr-status": "none",
                  "last-line": now(), "progress-line": now(), "loop-ack": "none",
                  "death-turn": "none"})
        write_fields(path, f)
    record(log, "chunk.handed_out", record_chunk, chunk, f, ckey)
    render_after(log)
    print(f"BRIEF {show_path(cdir / 'brief.md')}")
    print(f"PLAN {show_path(cdir / 'plan.md')}")
    print(f"LANE-STATE {show_path(ls)}")
    print(f"CHUNK-KEY {ckey}")


def record_chunk(log, chunk, f, ckey):
    """chunk.handed_out (key chunk:<chunk key>) and item.handed_out for the items its brief
    names, when the brief is written already; otherwise `item` records them once it is."""
    owner = f.get("worker") if f.get("worker") not in (None, "", "none") else None
    log.emit("chunk.handed_out", f"chunk:{ckey}", chunk=chunk, lane=f["lane"])
    record_handout(log, chunk, f["lane"], owner, ckey)


WORKER_LINES = {"LANE", "PLAN", "READY", "MERGED", "DECISION", "BLOCKED", "CHUNK_DONE", "ALIVE",
                "PAUSED"}
PROGRESS_LINES = {"PLAN", "READY", "MERGED", "CHUNK_DONE"}
ITEM_LINES = {"READY", "DECISION", "BLOCKED", "ALIVE", "PAUSED"}


def minutes_since(stamp, until=None):
    try:
        start = parse_time(stamp)
    except ValueError:
        return 0
    end = until or datetime.now(timezone.utc)
    return max(0, int((end - start).total_seconds() // 60))


def add_minutes(f, field, n):
    cur = f.get(field, "0")
    f[field] = str((int(cur) if cur.isdigit() else 0) + n)


def cmd_line(args):
    """The Manager's bookkeeping for one line from the worker. Every field it writes used to be a
    hand-typed `set`; one was forgotten on 2026-11-12 (progress-line on a MERGED) and the stall
    watch raised a false STALL QUIET three hours later."""
    if len(args) not in (2, 3):
        raise Usage("line <lanes/N/state.md> <TYPE> [<key|ck>]")
    path, kind = args[0], args[1]
    key = args[2] if len(args) == 3 else ""
    if is_item_state(path):
        raise Usage("line works on the Manager's lanes/<N>/state.md")
    if kind not in WORKER_LINES | {"ANSWERED"}:
        raise Usage(f"TYPE must be one of {', '.join(sorted(WORKER_LINES))} or ANSWERED, got {kind!r}")
    t = now()
    with file_lock(path):
        f = read_fields(path)
        if kind == "ANSWERED":
            if f.get("wait-kind") == "decision" and f.get("wait-since", "none") not in ("", "none"):
                n = minutes_since(f["wait-since"])
                add_minutes(f, "decision-wait-min", n)
                f["wait-since"], f["wait-kind"] = "none", "none"
                write_fields(path, f)
                said = f"ANSWERED after {n}m"
            else:
                said = "ANSWERED (no decision wait open)"
        else:
            f["last-line"], f["death-turn"] = t, "none"
            late = ""
            if key and kind not in ("LANE",):
                ck = "/".join(key.split("/")[:3])
                if f.get("chunk-key", "none") not in ("", "none") and ck != f["chunk-key"]:
                    late = f"chunk {ck} is not the lane's {f['chunk-key']}"
                elif kind in ITEM_LINES and key.count("/") >= 3:
                    ls = f.get("lane-state", "none")
                    cur = read_fields(ls, must_exist=False).get("key", "none") if ls not in ("", "none") else "none"
                    if cur not in ("", "none") and key != cur:
                        late = f"item {key} is not the lane-state's {cur}"
            if late:   # recorded nowhere else: a late line is no sign of the worker's life either
                write_fields(path, f)
                log = pathlib.Path(path).parent / "events.log"
                with open(log, "a", encoding="utf-8", newline="\n") as fh:
                    fh.write(f"{t}  LATE  {kind} {key} ({late})\n")
                raise Refused(f"LATE {kind} {key}: {late}; logged to {show_path(log)}")
            if kind in PROGRESS_LINES:
                f["progress-line"] = t
            if kind in ("DECISION", "BLOCKED") and f.get("wait-kind", "none") in ("", "none"):
                f["wait-since"], f["wait-kind"] = t, "decision"
            write_fields(path, f)
    # The engine is loaded only when there is something to record: the lane's worker (each line
    # stamped is a sign of its life), a decision opened or answered, a chunk done.
    has_chunk = f.get("chunk", "none") not in ("", "none")
    # the Manager runs every line it stamps, ANSWERED included: a sign of its own life
    mgr = manager_session(task_dir_of(path))
    if kind == "ANSWERED":   # the Manager's own mark: no line stamped, no sign of the worker's life
        log = state_log(task_dir_of(path), "manager", "line") if has_chunk or mgr else None
        record(log, "session.seen", record_manager_seen, mgr)
        if has_chunk:
            record(log, "item.answered", record_answered, f)
            render_after(log)
        print(said)
        return
    w, d = lane_session(f)   # a worker with neither a folder nor a session file: nothing to record
    want = ((w is not None and (d is not None or (HOME / "sessions" / f"{w}.json").is_file()))
            or mgr is not None or kind == "CHUNK_DONE"
            or (kind in ("DECISION", "BLOCKED") and has_chunk))
    log = state_log(task_dir_of(path), "manager", "line") if want else None
    record(log, "session.seen", record_manager_seen, mgr)
    record(log, "session.seen", record_seen, f)
    if kind in ("DECISION", "BLOCKED") and has_chunk:
        record(log, f"item.{kind.lower()}", record_wait, kind, key, f)
    if kind == "CHUNK_DONE":   # a late one returned above
        ck = "/".join(key.split("/")[:3]) if key else f.get("chunk-key", "none")
        parts = ck.split("/")
        if len(parts) == 3 and re.fullmatch(r"K[0-9]+", parts[2]):
            record(log, "chunk.done", record_chunk_done, parts[2], f.get("lane", "none"), ck)
        else:
            state_warn("chunk.done", f"no chunk key ({ck!r})")
    if kind == "CHUNK_DONE" or (kind in ("DECISION", "BLOCKED") and has_chunk):
        render_after(log)
    print(f"LINE {kind} {t}")


def record_wait(log, kind, key, f):
    """item.decision (a DECISION line) or item.blocked (BLOCKED) for what the line is about: with
    an item key, the lane's item (lane_item_id; its lane-state.md must hold that key); with a
    chunk key or none (a decision from the plan stage), each item the chunk's brief names that is
    out and not finished (handed_out, working, ready, blocked or decision). An item already in that
    status is passed over, so a line sent again records nothing; the key is
    <decision|blocked>:<line key>:<id>#<n>, n counting the times that line put it there (a second
    question after an answer is the next n). A line that names no item of the plan is one STATE
    line."""
    event, status = ("item.decision", "decision") if kind == "DECISION" else ("item.blocked", "blocked")
    if key.count("/") >= 3:
        ls = lane_item(f)
        iid = lane_item_id(log, ls) if ls.get("key") == key and ls.get("chunk") else None
        ids = [iid] if iid is not None else []
    else:
        ids = brief_ids(log, f["chunk"])
        key = key or f.get("chunk-key", "none")
        if ids and f.get("chunk-key", "none") not in ("", "none"):
            # a brief written after `chunk` has its items handed out by the first `item`; a
            # decision from the plan stage comes before that, so the hand-out is recorded here,
            # with the keys `item` would give it (nothing twice)
            record_handout(log, f["chunk"], f["lane"], lane_worker(log.tdir, f["lane"]),
                           f["chunk-key"])
            log._plan = None
    plan = log.plan()
    if plan is None:
        return
    entries = {e["id"]: e for e in plan_entries(plan)}
    if key.count("/") < 3:   # the brief's items that are out: a pending one waits on nothing yet
        ids = [i for i in ids if entries.get(i) and not entries[i]["synthesized"]
               and entries[i]["status"] not in ("pending", "merged", "dropped")]
    if not ids:
        if plan_items(log):
            state_warn(event, f"{key} names no item of the plan that is out")
        return
    keys = plan.get("keys") or ()
    for i in ids:
        if entries.get(i, {}).get("status") == status:
            continue
        pre = f"{kind.lower()}:{key}:{i}#"
        log.emit(event, pre + str(1 + sum(1 for k in keys if k.startswith(pre))), id=i)


def record_answered(log, f):
    """The Manager answered (line ANSWERED): each item of the lane's chunk out to this lane that
    waits on a decision or is blocked is working again — item.answered when it was started since
    its hand-out, else item.handed_out to the same chunk and lane (the engine's answer for an item
    nobody started), key answered:<id>#<n>. An item that waits on nothing is passed over, so an
    answer sent again records nothing. An item blocked after its PR was READY is working after
    the answer, whatever it was: the protocol runs verify-pr again when the PR stays READY
    (record_verified then records item.ready anew), and sends the worker back otherwise."""
    plan = log.plan()
    if plan is None:
        return
    started = set((plan.get("writer") or {}).get("started") or ())
    keys, chunk, lane = plan.get("keys") or (), f["chunk"], str(f.get("lane"))
    for e in plan_entries(plan):
        if (e["chunk"] != chunk or e["lane"] != lane or e["synthesized"]
                or e["status"] not in ("decision", "blocked")):
            continue
        pre = f"answered:{e['id']}#"
        k = pre + str(1 + sum(1 for x in keys if x.startswith(pre)))
        if e["id"] in started:
            log.emit("item.answered", k, id=e["id"])
        else:
            log.emit("item.handed_out", k, id=e["id"], chunk=chunk, lane=lane,
                     owner=lane_worker(log.tdir, lane))


def record_chunk_done(log, chunk, lane, ck):
    """chunk.done for chunk `chunk` (key chunk-done:<chunk key>) unless the plan has it done
    already (a migration read its done.md), then item.merged (key chunk-done:<chunk key>:<id>)
    for each item its brief names whose sub-items are all final (merged or dropped; a line under a
    finished lane item's own line, led by its slug, counts as finished with it), one of them at least merged with a PR: the
    event carries the PR (and sha) of the highest-numbered one. A brief item is handled before
    its parent, so a brief naming both merges both. The chunk's lane item, when its lane state
    says DROPPED, has its sub-item dropped first (record_dropped). When chunk.done is refused or
    fails (its STATE line), nothing is merged.
    A brief item with an unfinished sub-item, or with no merged one, stays as it is; one STATE
    line names each such item and why, then all of them with their titles. Sent again once those
    sub-items are finished, the line merges it then (the chunk.done already recorded is not
    written twice). Last, the plan's own parent lines above the brief's items are merged when
    these were their last (record_parents)."""
    plan = log.plan()
    if plan is None:
        return
    if ((plan.get("chunks") or {}).get(chunk) or {}).get("status") != "done":
        log.emit("chunk.done", f"chunk-done:{ck}", chunk=chunk, lane=str(lane))
        log._plan = None
        plan = log.plan()
        if plan is None or ((plan.get("chunks") or {}).get(chunk) or {}).get("status") != "done":
            return   # refused or failed (its STATE line): no item is merged in a chunk not done
    ls = read_fields(log.tdir / "chunks" / chunk / "lane-state.md", must_exist=False)
    if ls.get("chunk") == chunk:
        record_dropped(log, ls)   # the chunk's last lane item, dropped: its sub-item is finished
    plan = log.plan()
    if plan is None:
        return
    entries = plan_entries(plan)
    status = {e["id"]: e["status"] for e in entries}
    final = ("merged", "dropped")
    left, unmerged = [], []
    # deepest first, so a brief item named with its parent is merged before the parent is read
    for i in sorted(brief_ids(log, chunk), key=lambda x: -x.count(".")):
        if status.get(i) in final:
            continue
        subs = [e for e in entries if e["id"].startswith(i + ".") and not e["synthesized"]]
        # a line under a finished lane item's own line (led by a slug) finished with it: its
        # unticked detail; the plan's own lines under a finished plan line still count
        own = {e["id"] for e in subs if SLUG_LEAD.match(e["title"])}
        subs = [e for e in subs
                if not any(a in own and status.get(a) in final for a in ancestors(e["id"], i))]
        open_ = [e["id"] for e in subs if status.get(e["id"]) not in final]
        merged = [e for e in subs if status.get(e["id"]) == "merged" and e["pr"] is not None]
        if open_ or not merged:
            unmerged.append(i)
        if open_:
            left.append(f"{i} stays {status.get(i)} (sub-items not finished: {', '.join(open_)})")
        elif not merged:
            left.append(f"{i} stays {status.get(i)} (no merged sub-item with a PR)")
        else:
            last = max(merged, key=lambda e: e["pr"])
            if log.emit("item.merged", f"chunk-done:{ck}:{i}", id=i, pr=last["pr"],
                        sha=last["sha"]):
                log._plan = None   # its parent, handled next, reads it merged with its PR
                plan = log.plan() or plan
                entries = plan_entries(plan)
                status = {e["id"]: e["status"] for e in entries}
    if left:
        state_warn("item.merged", f"{'; '.join(left)}. UNMERGED in the plan: "
                                  f"{item_names(entries, unmerged)}")
    record_parents(log, brief_ids(log, chunk))


def record_parents(log, ids):
    """item.merged (key sub-items-merged:<id>) for each of the plan's own parent lines above the
    items `ids` (a stage of the checklist) whose sub-items are all merged or dropped, one at least
    merged, the nearest first: no chunk delivers such a line, so nothing else would finish it. It
    carries the PR (and sha) of the highest-numbered merged item under it. Left as they are: a
    parent some chunk holds or a brief names (its CHUNK_DONE merges it), one that waits on a
    decision or is blocked, and one with no PR under it. A made-up parent has a derived status."""
    briefed = None
    for i in sorted(ids, key=lambda x: -x.count(".")):
        up = i.rpartition(".")[0]
        while up:
            plan = log.plan()
            entries = plan_entries(plan) if plan is not None else []
            e = next((e for e in entries if e["id"] == up), None)
            if e is None:
                break
            if e["status"] not in ("merged", "dropped"):
                if e["synthesized"] or e["chunk"] is not None or e["status"] in ("blocked", "decision"):
                    break
                kids = [k["status"] for k in entries if k["id"].rpartition(".")[0] == up]
                prs = [k for k in entries if k["id"].startswith(up + ".")
                       and k["status"] == "merged" and k["pr"] is not None]
                if not prs or log.st.derived_status(kids) != "merged":
                    break
                if briefed is None:
                    briefed = {b for d in (log.tdir / "chunks").glob("K*") for b in brief_ids(log, d.name)}
                if up in briefed:
                    break
                last = max(prs, key=lambda k: k["pr"])
                if not log.emit("item.merged", f"sub-items-merged:{up}", id=up, pr=last["pr"],
                                sha=last["sha"]):
                    break
                log._plan = None   # the parent above reads this one merged
            up = up.rpartition(".")[0]


def ancestors(item, top):
    """The ids between `top` and `item` (both left out): ancestors("1.2.3.4", "1") is 1.2, 1.2.3."""
    parts, n = item.split("."), top.count(".") + 1
    return [".".join(parts[:k]) for k in range(n + 1, len(parts))]


def cmd_book(args):
    repo = opt(args, "--repo")
    if len(args) != 2 or not args[1].isdigit():
        raise Usage("book <lanes/N/state.md> <pr> --repo R")
    path, pr = args
    if is_item_state(path):
        raise Usage("book works on the Manager's lanes/<N>/state.md")
    project_dir(repo)
    # `booked` lists every PR booked on the lane, so an old line cannot book one twice; a lane
    # holding another PR refuses (2026-11-15 audit: `book 7` wiped PR #9's READY).
    def booked(f):
        return [b for b in f.get("booked", "none").split(",") if b not in ("", "none")]
    f0 = read_fields(path)
    if pr in booked(f0):
        print(f"ALREADY BOOKED {pr}")
        return
    if f0.get("pr", "none") not in ("", "none", pr):
        raise Refused(f"REFUSED the lane holds PR #{f0['pr']} ({f0.get('pr-status')}), not #{pr}")
    v = gh_json(["pr", "view", pr, "--repo", repo, "--json", "state,mergedAt,mergeCommit"])
    if v.get("state") != "MERGED" or not v.get("mergedAt"):
        raise Refused(f"NOT MERGED {pr} {v.get('state')}")
    sha = ((v.get("mergeCommit") or {}).get("oid") or "")[:7]
    merged = parse_time(v["mergedAt"])
    log = state_log(task_dir_of(path), "manager", "book")
    with file_lock(path):
        f = read_fields(path)
        if pr in booked(f):
            print(f"ALREADY BOOKED {pr}")
            return
        wait = ""
        if f.get("wait-kind") == "merge" and f.get("wait-since", "none") not in ("", "none"):
            n = minutes_since(f["wait-since"], merged)
            add_minutes(f, "merge-wait-min", n)
            f["wait-since"], f["wait-kind"] = "none", "none"
            wait = f" waited {n}m"
        try:   # read before the lane forgets the PR; the booking never fails on it
            item = lane_item(f)
        except Exception as e:
            state_warn("item.merged", e)
            item = {}
        f["booked"] = ",".join(booked(f) + [pr])
        f["pr"], f["pr-status"] = "none", "none"
        write_fields(path, f)
    record(log, "pr.merged", record_booked, int(pr), sha or None, item)
    render_after(log)
    print(f"BOOKED {pr} {sha} {merged:%Y-%m-%d}{wait}")


def record_booked(log, pr, sha, item):
    """pr.merged (key book:<pr>) and item.merged (key book:<pr>:item) for the item that
    carries the PR: the item of the plan, not final, whose pr it is (item.ready set it); of
    several such carriers, the one shared_carrier picks; with none, the lane's item when its
    lane-state.md names the PR. Without one, pr.merged alone (history) and a STATE line: "is
    carried by <ids>" when several carry it and none is picked, else "is no item of the plan".
    A plan's own parent line this was the last item of is merged too (record_parents)."""
    log.emit("pr.merged", f"book:{pr}", pr=pr, sha=sha)
    plan = log.plan()
    if plan is None:
        return
    ids = sorted((e["id"] for e in plan_entries(plan)
                  if e["pr"] == pr and e["status"] not in ("merged", "dropped")), key=id_sort)
    iid = ids[0] if len(ids) == 1 else shared_carrier(log, ids, item, pr) if ids else None
    if iid is None and not ids and item.get("pr") == str(pr) and item.get("chunk") and item.get("slug"):
        iid = lane_item_id(log, item)
    if iid is None:
        if len(ids) > 1:
            state_warn("item.merged", f"PR #{pr} is carried by {', '.join(ids)}: none is the "
                       "lane's item or a sub-item of all the others")
        elif plan_items(log):
            state_warn("item.merged", f"PR #{pr} is no item of the plan")
        return
    log.emit("item.merged", f"book:{pr}:item", id=iid, pr=pr, sha=sha)
    log._plan = None
    record_parents(log, [iid])


def shared_carrier(log, ids, item, pr):
    """Of several unfinished items `ids` that carry PR `pr` (a 1.1.0 checklist line annotated
    with the PR its chunk's line carries too), the one book merges: the lane's item (`item`, a
    lane-state.md's fields naming that PR; lane_item_id) when it is one of them, else the one
    that is a sub-item of all the others (the deepest of one chain); None when neither rule
    gives one. A lane item that cannot be read is one STATE line, and the deepest rule still
    applies."""
    if item.get("pr") == str(pr) and item.get("chunk") and item.get("slug"):
        try:
            iid = lane_item_id(log, item)
        except Exception as e:
            state_warn("item.merged", e)
            iid = None
        if iid in ids:
            return iid
    deepest = [i for i in ids if all(o == i or i.startswith(o + ".") for o in ids)]
    return deepest[0] if len(deepest) == 1 else None


def gh_json(args):
    """Run gh (or $LIPOK_GH, for tests) and parse its JSON. `gh pr checks` exits 8 or 1 with
    pending or failing checks and still prints JSON, so the output decides, not the exit code."""
    cmd = shlex.split(os.environ.get("LIPOK_GH", "gh")) + args
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace")
    except OSError as e:
        raise Broken(f"ERROR cannot run {cmd[0]}: {e}")
    try:
        return json.loads(p.stdout)
    except ValueError:
        # A PR with no check at all: `gh pr checks` prints this and no JSON (exit 1).
        if args[:2] == ["pr", "checks"] and "no checks reported" in (p.stderr + p.stdout):
            return []
        msg = (p.stderr or p.stdout).strip().replace("\n", " ")[:300]
        raise Broken(f"ERROR gh {' '.join(args[:2])} failed (exit {p.returncode}): {msg}")


def parse_time(s):
    """An ISO time; one without a zone is UTC (a hand-typed stamp used to crash the comparison
    with an aware one). Anything else raises ValueError."""
    t = datetime.fromisoformat(str(s).strip().replace("Z", "+00:00"))
    return t if t.tzinfo else t.replace(tzinfo=timezone.utc)


THREADS_QUERY = ("query($owner:String!,$name:String!,$number:Int!){repository(owner:$owner,name:$name)"
                 "{pullRequest(number:$number){reviewThreads(first:100){nodes{isResolved}}}}}")


def report_checks(header, files, prof):
    """What the item report claims, checked for shape and consistency. Returns failure strings."""
    fails = []
    m = re.search(r"^STATUS:\s*(\S+)", header, re.M)
    if not m or m.group(1) != "REVIEWED":
        fails.append(f"report STATUS is {m.group(1) if m else 'missing'}, not REVIEWED")
    m = re.search(r"^TESTS:\s*run\s+(\d+),\s*failed\s+(\d+)", header, re.M)
    if not m:
        fails.append("report has no 'TESTS: run <n>, failed <n>'")
    elif int(m.group(1)) == 0 or int(m.group(2)) != 0:
        fails.append(f"tests run {m.group(1)}, failed {m.group(2)}")
    m = re.search(r"^REVIEW:\s*rounds\s+(\d+),\s*open majors\s+(\d+)", header, re.M)
    if not m:
        fails.append("report has no 'REVIEW: rounds <n>, open majors <n>'")
    elif int(m.group(1)) == 0 or int(m.group(2)) != 0:
        fails.append(f"review rounds {m.group(1)}, open Blocker/Critical/Major {m.group(2)}")
    m = re.search(r"^BOTS:\s*answered\s+(\d+)\s+of\s+(\d+)", header, re.M)
    if not m:
        fails.append("report has no 'BOTS: answered <n> of <m>'")
    elif m.group(1) != m.group(2):
        fails.append(f"bot/CodeQL comments answered {m.group(1)} of {m.group(2)}")
    code = [p for p in files if not (p.lower().endswith((".md", ".txt", ".rst")) or p.startswith("docs/"))]
    if prof.get("sabotages", True) and code:
        m = re.search(r"^SABOTAGES:\s*caught\s+(\d+)\s+of\s+(\d+)", header, re.M)
        if not m:
            fails.append("code changed, report has no 'SABOTAGES: caught <n> of <m>'")
        elif int(m.group(2)) == 0 or m.group(1) != m.group(2):
            fails.append(f"sabotages caught {m.group(1)} of {m.group(2)}")
    return fails


def gate_check(header, last_commit, head, prof):
    """The report's gate evidence. `GATE:` names gate-run's --out folder, which must hold
    gate-result.json; or a file: gate.txt or gate-result.json in that folder, or any other file,
    such as a redirect of gate-run's stdout. The record is gate-result.json in the folder, or
    beside the file. A record found is checked by gate_record_failures and decides alone (its sha
    binds the run to the commit, so the file times are not read). A file with no record beside it
    keeps the older rule - its last line is GATE PASS and it is newer than the head commit - unless
    the profile's gate_record is "required"."""
    m = re.search(r"^GATE:\s*(\S.*?)\s*$", header, re.M)
    if not m or m.group(1) == "none":
        return ["report names no gate output file ('GATE: <path>')"]
    g = pathlib.Path(m.group(1))
    if g.is_dir():
        if not (g / GATE_RECORD).is_file():
            return [f"gate folder {m.group(1)} holds no {GATE_RECORD}"]
        return gate_record_failures(g / GATE_RECORD, head, prof)
    if not g.is_file():
        return [f"gate file {m.group(1)} does not exist"]
    if (g.parent / GATE_RECORD).is_file():
        return gate_record_failures(g.parent / GATE_RECORD, head, prof)
    if prof.get("gate_record", "optional") == "required":
        return [f"no {GATE_RECORD} beside the gate file {m.group(1)} (the profile's gate_record "
                f"is required)"]
    lines = [l.strip() for l in read_text(g).splitlines() if l.strip()]
    if not lines or lines[-1] != "GATE PASS":
        return [f"gate file ends {lines[-1][:60] if lines else '(empty)'!r}, not GATE PASS"]
    if last_commit:
        mt = datetime.fromtimestamp(g.stat().st_mtime, timezone.utc)
        if mt < last_commit:
            return [f"gate ran {mt:%Y-%m-%dT%H:%MZ}, before the head commit {last_commit:%Y-%m-%dT%H:%MZ}"]
    return []


def cmd_verify_pr(args):
    repo, report = opt(args, "--repo"), opt(args, "--report")
    area, lane = opt(args, "--area", ""), opt(args, "--lane")
    if len(args) != 1 or not args[0].isdigit() or not report:
        raise Usage('verify-pr <pr> --repo R --report F [--area "glob,glob"] [--lane <lanes/N/state.md>]')
    pr = args[0]
    guard = None
    if lane is not None:
        if is_item_state(lane):
            raise Usage("--lane is the Manager's lanes/<N>/state.md")
        read_fields(lane)   # it must exist before GitHub is asked anything
        guard = lambda head: lane_guard(lane, report)
    try:
        head = verify_pr(pr, repo, report, area, guard)
    except Refused:
        if lane is not None:
            with file_lock(lane):
                f = read_fields(lane)
                f["pr"], f["pr-status"] = pr, "REDIRECTED"
                write_fields(lane, f)
        raise
    if lane is not None:
        log = state_log(task_dir_of(lane), "manager", "verify-pr")
        with file_lock(lane):
            f = read_fields(lane)
            f["pr"], f["pr-status"] = pr, "READY"
            if f.get("wait-kind", "none") != "merge":
                f["wait-since"], f["wait-kind"] = now(), "merge"
            write_fields(lane, f)
        record(log, "pr.verified", record_verified, int(pr), head, report, f)
        render_after(log)
    # the full sha: `gh pr merge --match-head-commit` refuses a short one; a reader that splits
    # the line on spaces still finds it where the short one was, the fourth word
    print(f"VERIFY OK {pr} {head}")


def lane_guard(lane, report):
    """What keeps a lane's PR from READY and from the merge, read from the state files: the
    lane's chunk-status is not BLOCKED or DECISION, and the worker's lane-state it names has
    status REVIEWED under the report's KEY (a BLOCKED, or another attempt, written after the
    worker called it ready). Returns failure strings, one per failing point."""
    f = read_fields(lane)
    fails = []
    cs = f.get("chunk-status", "none")
    if cs in ("BLOCKED", "DECISION"):
        fails.append(f"lane chunk-status is {cs}")
    m = re.search(r"^KEY:[ \t]*(\S+)", read_text(report).split("\n---", 1)[0], re.M)
    rkey = m.group(1) if m else None
    if rkey is None:
        fails.append("report has no 'KEY: <item key>'")
    ls = f.get("lane-state", "none")
    g = lane_item(f)
    if not g:
        fails.append("the lane names no readable lane-state" if ls in ("", "none")
                     else f"lane-state {show_path(ls)} is missing or empty")
        return fails
    st = g.get("status", "none")
    if st != "REVIEWED":
        fails.append(f"lane-state status is {st}, not REVIEWED")
    if rkey is not None and g.get("key") != rkey:
        fails.append(f"lane-state key {g.get('key', 'none')} is not the report's KEY {rkey}")
    return fails


FULL_SHA = re.compile(r"[0-9a-f]{40}|[0-9a-f]{64}")


def cmd_merge(args):
    repo, report = opt(args, "--repo"), opt(args, "--report")
    lane, sha, area = opt(args, "--lane"), opt(args, "--sha"), opt(args, "--area", "")
    if len(args) != 1 or not args[0].isdigit() or not report or not lane or sha is None:
        raise Usage('merge <pr> --repo R --report F --lane <lanes/N/state.md> --sha <full sha> '
                    '[--area "glob,glob"]')
    pr = args[0]
    if is_item_state(lane):
        raise Usage("--lane is the Manager's lanes/<N>/state.md")
    project_dir(repo)
    refuse = lambda why: Refused(f"MERGE REFUSED {pr}: {why}")
    # never a short sha to gh: the merge is pinned to the exact commit verify-pr printed
    if not FULL_SHA.fullmatch(sha):
        raise refuse(f"--sha {sha} is not a full commit sha (40 hex digits, as VERIFY OK prints it)")
    f = read_fields(lane)
    v = gh_json(["pr", "view", pr, "--repo", repo, "--json", "state,mergedAt,mergeCommit"])
    if v.get("state") == "MERGED":
        # a re-run after the merge: book says ALREADY BOOKED, or books it once if it was not
        booked = f.get("booked", "none").split(",")
        if pr not in booked and f.get("pr", "none") not in ("", "none", pr):
            raise refuse(f"PR #{pr} is merged but not booked, and the lane holds PR #{f['pr']} "
                         f"{f.get('pr-status', 'none')}: book #{pr} once the lane no longer holds it")
        return cmd_book([lane, pr, "--repo", repo])
    if f.get("pr") != pr or f.get("pr-status") != "READY":
        raise refuse(f"the lane holds PR #{f.get('pr', 'none')} {f.get('pr-status', 'none')}, "
                     f"not #{pr} READY: run verify-pr --lane first")
    moved = []
    def guard(head):
        if head != sha:
            moved.append(f"the head moved since verify: {sha[:7]} was verified, the PR head is {head[:7]}")
        return moved + lane_guard(lane, report)
    try:
        verify_pr(pr, repo, report, area, guard)
    except Refused as e:
        why = str(e).split(": ", 1)[-1]
        if moved and why == moved[0]:
            # only --sha differs, and the report's HEAD is still the PR head: a stale or mistyped
            # --sha, or a head the worker moved and reported (not checked by verify-pr yet - the
            # merge re-ran every check on it, so READY stays and a merge with that sha may follow)
            raise refuse(why)
        with file_lock(lane):
            g = read_fields(lane)
            if g.get("pr") == pr:
                g["pr-status"] = "REDIRECTED"
                write_fields(lane, g)
        raise refuse(why)
    cmd = shlex.split(os.environ.get("LIPOK_GH", "gh")) + [
        "pr", "merge", pr, "--repo", repo, "--squash", "--match-head-commit", sha]
    try:
        p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8", errors="replace",
                           stdin=subprocess.DEVNULL)   # never a prompt
    except OSError as e:
        raise Broken(f"ERROR cannot run {cmd[0]}: {e}")
    if p.returncode != 0:
        msg = (p.stderr or p.stdout).strip().replace("\n", " ")[:300]
        raise refuse(f"gh pr merge --match-head-commit {sha[:7]} failed (exit {p.returncode}; "
                     f"a head that moved is refused here): {msg}")
    print(f"MERGE OK {pr} {sha}")
    return cmd_book([lane, pr, "--repo", repo])


def lane_item(f):
    """The fields of the lane-state.md a Manager's lane state `f` names ({} when none)."""
    ls = f.get("lane-state", "none")
    return read_fields(ls, must_exist=False) if ls not in ("", "none") else {}


def record_verified(log, pr, head, report, f):
    """pr.verified and item.ready (keys verify:<pr>:<sha>, ready:<pr>:<sha>) for the item whose
    report verify-pr read (chunks/<K>/reports/<slug>.md): the lane's item when that is its slug;
    without such an item of the plan, pr.verified alone and a STATE line. An item no longer ready
    though its ready key is taken (answered after a BLOCKED after READY) is ready again under
    ready:<pr>:<sha>#<n>."""
    ls, rp = lane_item(f), pathlib.Path(report)
    if ls.get("slug") == rp.stem and ls.get("chunk"):
        iid = lane_item_id(log, ls)
    else:
        iid = item_id(log, rp.parent.parent.name, rp.stem, "")
    log.emit("pr.verified", f"verify:{pr}:{head}", pr=pr, sha=head, verdict="OK", id=iid)
    if iid is None:
        if plan_items(log):
            state_warn("item.ready", f"PR #{pr} ({rp.name}) is no item of the plan")
        return
    key, plan = f"ready:{pr}:{head}", log.plan()
    keys = (plan or {}).get("keys") or ()
    item = next((e for e in plan_entries(plan or {}) if e["id"] == iid), None)
    if key in keys and item is not None and item["status"] != "ready":
        # verified again on the same head after the item left ready (a BLOCKED after READY,
        # answered): ready again, under the next free key; while it is ready, nothing twice
        n = 2
        while f"{key}#{n}" in keys:
            n += 1
        key = f"{key}#{n}"
    log.emit("item.ready", key, id=iid, pr=pr, sha=head)


def required_checks(prof):
    return [x.strip() for x in prof.get("required_checks") or [] if isinstance(x, str) and x.strip()]


def cmd_required_checks(args):
    repo = opt(args, "--repo")
    no_rest(args)
    for name in required_checks(load_profile(repo)[1]):
        print(name)


def verify_pr(pr, repo, report, area, guard=None):
    """The PR's checks against GitHub and the report; `guard(head)` (the lane guard, for --lane
    and merge) is read last, after GitHub's answers, so a state written meanwhile still counts.
    Returns the PR's full head sha; raises Refused with every failing point."""
    _, prof = load_profile(repo)
    base = prof.get("base_branch")
    v = gh_json(["pr", "view", pr, "--repo", repo, "--json",
                 "state,isDraft,headRefOid,baseRefName,files,autoMergeRequest,commits,"
                 "mergeable,reviewDecision"])
    fails = []
    if v.get("state") != "OPEN":
        fails.append(f"PR is {v.get('state')}")
    if v.get("isDraft"):
        fails.append("PR is a draft")
    if v.get("baseRefName") != base:
        fails.append(f"base is {v.get('baseRefName')}, not {base}")
    if v.get("autoMergeRequest"):
        fails.append("auto-merge is on")
    # A PR the human cannot merge, or one a reviewer sent back, is not ready (2026-11-15 audit).
    if v.get("mergeable") == "CONFLICTING":
        fails.append("conflicts with the base branch")
    elif v.get("mergeable") == "UNKNOWN":
        fails.append("mergeability unknown (GitHub is still computing it): run verify-pr again in a minute")
    if v.get("reviewDecision") == "CHANGES_REQUESTED":
        fails.append("a reviewer requested changes")
    head = v.get("headRefOid", "")
    files = [f.get("path", "") for f in v.get("files") or []]
    if len(files) >= 100:   # gh lists at most 100 files: the area check would miss the rest
        fails.append(f"{len(files)}+ files: too many to check against the area; split the PR")
    commits = v.get("commits") or []
    last_commit = parse_time(commits[-1]["committedDate"]) if commits and commits[-1].get("committedDate") else None

    full = read_text(report)
    header = full.split("\n---", 1)[0]
    note = prof.get("note_field") or "PLAN-NOTE"
    if not re.search(rf"^{re.escape(note)}:[ \t]*\S", full, re.M):
        fails.append(f"report has no '{note}: <one line>' (the profile's note_field)")
    m = re.search(r"HEAD:\s*([0-9a-f]{7,40})", header)
    if not m or not head.startswith(m.group(1)):
        fails.append(f"report HEAD {m.group(1) if m else 'missing'} is not the PR head {head[:7]}")
    fails += report_checks(header, files, prof)
    fails += gate_check(header, last_commit, head, prof)

    checks = gh_json(["pr", "checks", pr, "--repo", repo, "--json", "name,bucket"])
    if not checks:
        fails.append("no CI checks registered")
    else:
        failing = [c["name"] for c in checks if c.get("bucket") in ("fail", "cancel")]
        pending = [c["name"] for c in checks if c.get("bucket") == "pending"]
        if failing:
            fails.append("CI failing: " + ", ".join(failing))
        if pending:
            fails.append("CI pending: " + ", ".join(pending))
    # A required check that never registered looks like green CI (2026-11-12: a deploy check
    # had not started while the test check was already green).
    names = {c.get("name", "") for c in checks or []}
    missing = [n for n in required_checks(prof) if n not in names]
    if missing:
        fails.append("required check not registered: " + ", ".join(missing))

    owner, name = repo.split("/")
    t = gh_json(["api", "graphql", "-f", f"query={THREADS_QUERY}", "-F", f"owner={owner}",
                 "-F", f"name={name}", "-F", f"number={pr}"])
    try:
        nodes = t["data"]["repository"]["pullRequest"]["reviewThreads"]["nodes"]
    except (KeyError, TypeError):
        raise Broken(f"ERROR unexpected review-threads answer: {str(t)[:200]}")
    open_threads = sum(1 for n in nodes if not n.get("isResolved"))
    if open_threads:
        fails.append(f"{open_threads} unresolved review thread(s)")

    globs = [g.strip() for g in area.split(",") if g.strip()]
    if globs:
        outside = [p for p in files if not any(fnmatchcase(p, g) for g in globs)]
        if outside:
            more = f" (+{len(outside) - 3})" if len(outside) > 3 else ""
            fails.append("outside the chunk's area: " + ", ".join(outside[:3]) + more)

    if guard is not None:
        fails += guard(head)
    if fails:
        raise Refused(f"VERIFY FAIL {pr}: " + "; ".join(fails))
    return head   # the caller prints VERIFY OK, after it recorded the verdict


def stall_line(path, window_h, max_attempts):
    f = read_fields(path)
    status = f.get("chunk-status", "none")
    if f.get("paused") == "yes" or status in CHUNK_DONE | {"PLAN", "DECISION", "BLOCKED", "PAUSED"}:
        return f"STALL IDLE chunk-status={status} paused={f.get('paused')}"
    if f.get("pr-status") == "READY":
        return f"STALL IDLE PR #{f.get('pr')} READY, waiting on the merge"
    ls = f.get("lane-state", "none")
    ls_path = pathlib.Path(ls) if ls not in ("", "none") else None
    if ls_path and ls_path.is_file():
        g = read_fields(ls_path)
        a, key = g.get("attempt", "0"), g.get("key", "none")
        ack = 0
        la = f.get("loop-ack", "none")
        if la not in ("", "none") and key not in ("", "none") and la.rsplit("#", 1)[0] == key.rsplit("#", 1)[0]:
            tail = la.rsplit("#", 1)[-1]
            ack = int(tail) if tail.isdigit() else 0
        # Attempts the chunk plan planned (an item run in batches) are work, not a loop
        # (2026-11-12: an item run in 4 planned batches tripped STALL LOOP).
        pa = g.get("planned-attempts", "none")
        planned = int(pa) if pa.isdigit() and int(pa) > 0 else 1
        limit = ack + max_attempts if ack else max_attempts + planned - 1
        if a.isdigit() and int(a) > limit:
            return f"STALL LOOP {key} attempt={a}" + (f" planned={planned}" if planned > 1 else "")
    last = f.get("progress-line", "none")
    if last in ("", "none"):
        last = f.get("last-line", "none")
    if last in ("", "none"):
        if not (ls_path and ls_path.is_file()):
            return "STALL OK no line yet, no lane-state"
        ref = datetime.fromtimestamp(ls_path.stat().st_mtime, timezone.utc)
        last = ref.strftime("%Y-%m-%dT%H:%M:%SZ")
    else:
        try:
            ref = parse_time(last)
        except ValueError:
            return f"STALL QUIET unreadable stamp {last!r} in {show_path(path)}: fix progress-line"
    age_h = (datetime.now(timezone.utc) - ref).total_seconds() / 3600
    if age_h > window_h:
        return f"STALL QUIET {age_h:.1f}h since {last}"
    return f"STALL OK last line {int(age_h * 60)}m ago"


def cmd_stall_check(args):
    repo = opt(args, "--repo")
    window, maxa = opt(args, "--window-h"), opt(args, "--max-attempts")
    every, hours = opt(args, "--every", "300"), opt(args, "--hours", "12")
    watch = flag(args, "--watch")
    if len(args) != 1:
        raise Usage("stall-check <lanes/N/state.md> [--repo R] [--window-h H] [--max-attempts M] "
                    "[--watch [--every S] [--hours H]]")
    prof = load_profile(repo)[1] if repo else {}
    try:
        window_h = float(window if window is not None else prof.get("progress_window_h", 3))
        max_attempts = int(maxa if maxa is not None else prof.get("max_attempts", 3))
        every_s, hours_f = int(every), float(hours)
    except ValueError:
        raise Usage("--window-h, --hours are numbers; --max-attempts, --every are whole numbers")
    path = args[0]
    if not watch:
        print(stall_line(path, window_h, max_attempts))
        return
    end = time.time() + hours_f * 3600
    while time.time() < end:
        line = stall_line(path, window_h, max_attempts)
        if not line.startswith("STALL OK"):
            print(line)
            return
        time.sleep(max(1, min(every_s, end - time.time())))
    print(f"STALL OK after {hours}h")


NO_HOLDER = "? (no holder file)"


def read_holder(d):
    """The holder line of lock folder `d`, or NO_HOLDER. Another run's release can
    remove holder (or the whole folder) at any moment, between an exists() and the read as well:
    a file gone is no holder, and a waiter waits on. Any other error (a holder that cannot be
    read for another reason) still raises."""
    try:
        return read_text(d / "holder").strip()
    except FileNotFoundError:
        return NO_HOLDER


RES_RE = r"[a-z0-9][a-z0-9-]*"
UNKNOWN_START = -1   # proc_start: the process exists, its creation time cannot be read


def pid_space():
    """The pid numbering this process lives in. A pid written in another one (another machine,
    the other side of WSL, a container sharing the folder) proves nothing here, alive or dead."""
    import socket
    host = socket.gethostname()
    if os.name == "nt":
        return f"nt {host}"
    try:
        return f"linux {host} " + os.readlink("/proc/self/ns/pid")
    except OSError:
        return f"{sys.platform} {host}"


def proc_start(pid):
    """A stable creation-time value of process `pid`, UNKNOWN_START when it exists but the time
    cannot be read, or None when there is no such (running) process."""
    if os.name == "nt":
        import ctypes
        from ctypes import wintypes
        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.OpenProcess.restype = wintypes.HANDLE
        k32.OpenProcess.argtypes = [wintypes.DWORD, wintypes.BOOL, wintypes.DWORD]
        k32.GetExitCodeProcess.argtypes = [wintypes.HANDLE, ctypes.POINTER(wintypes.DWORD)]
        k32.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(wintypes.FILETIME)] * 4
        k32.CloseHandle.argtypes = [wintypes.HANDLE]
        h = k32.OpenProcess(0x1000, False, pid)   # PROCESS_QUERY_LIMITED_INFORMATION
        if not h:
            # ACCESS_DENIED: it exists but belongs to someone we may not query
            return UNKNOWN_START if ctypes.get_last_error() == 5 else None
        try:
            code = wintypes.DWORD()
            if not k32.GetExitCodeProcess(h, ctypes.byref(code)):
                return UNKNOWN_START
            if code.value != 259:   # STILL_ACTIVE
                return None
            c, e, k, u = (wintypes.FILETIME() for _ in range(4))
            if not k32.GetProcessTimes(h, ctypes.byref(c), ctypes.byref(e), ctypes.byref(k),
                                       ctypes.byref(u)):
                return UNKNOWN_START
            return (c.dwHighDateTime << 32) | c.dwLowDateTime
        finally:
            k32.CloseHandle(h)
    if pathlib.Path("/proc/self/stat").exists():
        try:
            fields = pathlib.Path(f"/proc/{pid}/stat").read_text().rsplit(")", 1)[1].split()
        except FileNotFoundError:
            return None
        except (OSError, IndexError):
            return UNKNOWN_START
        if fields[0] in ("Z", "X"):   # a zombie has exited; only its exit status is left
            return None
        return int(fields[19])        # field 22: starttime (fields[0] is field 3)
    try:
        os.kill(pid, 0)
    except ProcessLookupError:
        return None
    except OSError:
        return UNKNOWN_START
    return UNKNOWN_START


def me_record(holder):
    pid = os.getpid()
    return {"holder": holder, "pid": pid, "pid_start": proc_start(pid), "pid_space": pid_space()}


def liveness(m):
    """'alive', 'dead' or 'unknown' for the process a meta.json or a ticket names. 'dead' is a
    proof: the pid is gone, or it now belongs to a process with another creation time. Anything
    that cannot be checked (another pid space, an unreadable time, a broken record) is 'unknown'."""
    if not isinstance(m, dict) or m.get("pid_space") != pid_space():
        return "unknown"
    pid, start = m.get("pid"), m.get("pid_start")
    if type(pid) is not int or pid <= 0 or not (start is None or type(start) is int):
        return "unknown"
    s = proc_start(pid)
    if s is None:
        return "dead"
    if s == UNKNOWN_START or start in (None, UNKNOWN_START):
        return "unknown"
    return "alive" if s == start else "dead"


def owner_state(m):
    """liveness() of a lock run's owner: the lock run process and, once it has started, its
    command (child_pid). Dead only when both are proven dead: a command whose lock run was
    hard-killed alone still runs inside the resource."""
    a = liveness(m)
    if not isinstance(m, dict) or "child_pid" not in m:
        return a
    b = liveness({"pid": m.get("child_pid"), "pid_start": m.get("child_start"),
                  "pid_space": m.get("pid_space")})
    if a == b == "dead":
        return "dead"
    return "alive" if "alive" in (a, b) else "unknown"


def remove_lock(d):
    """Remove a lock folder: holder first, meta.json last. Windows refuses to delete a file
    another process has open (a waiter reading holder); a removal that stops half-way then leaves
    a meta.json naming the owner, which later proves it dead, never a folder that looks like a
    lock acquire lock. True when the folder is gone."""
    for name in ("holder", "meta.json"):
        for i in range(100):
            try:
                (d / name).unlink()
                break
            except FileNotFoundError:
                break
            except PermissionError:
                if i == 99:
                    return False
                time.sleep(0.05)
    shutil.rmtree(d, ignore_errors=True)
    return not d.exists()


def acquired_holder(d):
    """The holder of a lock taken by lock acquire (no meta.json), else None. A lock run writes
    meta.json before holder and removes holder before meta.json, so while its holder exists its
    meta.json does too: read holder, then look for meta.json, then check holder is still there."""
    if not (d / "holder").exists():
        return None
    h = read_holder(d)
    if (d / "meta.json").exists() or not (d / "holder").exists():
        return None
    return h


def read_meta(d):
    try:
        m = json.loads(read_text(d / "meta.json"))
        return m if isinstance(m, dict) else None
    except (OSError, ValueError, Broken):
        return None


def reclaim_if_dead(locks, res):
    """Remove the lock of `res` when its meta.json proves the owner dead; returns the line that
    says so, or None. Serialised per resource and re-read inside, so two reclaimers never remove
    a lock a third has just taken."""
    d = locks / res
    try:
        with file_lock(locks / ".queue" / f"{res}.reclaim", timeout=1):
            m = read_meta(d) if d.is_dir() else None
            if m is None or owner_state(m) != "dead":
                return None
            was = read_holder(d)
            with open(locks / "broken.log", "a", encoding="utf-8") as fh:
                fh.write(f"{now()} {res} held by [{was}] reclaimed: owner pid {m['pid']} dead\n")
            if not remove_lock(d):
                return f"STALE {res}: {was} pid={m['pid']} dead; reclaim incomplete, retried next poll"
            return f"STALE {res}: {was} pid={m['pid']} dead; reclaimed"
    except Refused:   # another reclaimer holds it: try again on the next poll
        return None


TICKET_QUIET_S = 300   # a waiter touches its ticket every poll; see live_tickets


def live_tickets(qdir):
    """The tickets of one resource queue, oldest first. A ticket is removed when its owner is
    provably dead, or when its owner is not provably alive (another pid space, an unreadable
    creation time) and it has not been touched for TICKET_QUIET_S plus ten of its polls."""
    out = []
    try:
        names = sorted(p.name for p in qdir.iterdir() if p.is_file() and not p.name.endswith(".tmp"))
    except FileNotFoundError:
        return out
    for n in names:
        p = qdir / n
        try:
            t = json.loads(read_text(p))
        except FileNotFoundError:
            continue
        except (OSError, ValueError, Broken):
            t = None
        if not isinstance(t, dict):
            # being written, or broken: it holds the queue a while, then it is dropped
            try:
                if time.time() - p.stat().st_mtime > 60:
                    p.unlink()
                    continue
            except OSError:
                continue
            out.append((n, {"holder": "? (unreadable ticket)"}))
            continue
        state = liveness(t)
        quiet = TICKET_QUIET_S + 10 * (t.get("poll") if type(t.get("poll")) in (int, float) else 10)
        try:
            gone = state == "dead" or (state != "alive" and time.time() - p.stat().st_mtime > quiet)
        except OSError:
            continue
        if gone:
            try:
                p.unlink()
            except OSError:
                pass
            continue
        out.append((n, t))
    return out


def lock_run(args):
    """lock run <res>[,<res>...] --holder H --repo R [--wait-min N] [--poll-s S] -- <cmd...>"""
    import math
    import random
    import signal
    import threading
    usage = "lock run <res>[,<res>...] --holder H --repo R [--wait-min N] [--poll-s S] -- <cmd...>"
    if "--" not in args:
        raise Usage(usage)
    i = args.index("--")
    args, cmd = args[:i], args[i + 1:]
    h, r = opt(args, "--holder"), opt(args, "--repo")
    wait_min, poll_s = opt(args, "--wait-min"), opt(args, "--poll-s", "10")
    if not args or not h or not r or not cmd:
        raise Usage(usage)
    names = args.pop(0)
    no_rest(args)
    project_dir(r)
    check_value("holder", h)
    holder = f"{r}:{h}"
    res = sorted({n.strip() for n in names.split(",") if n.strip()})
    if not res:
        raise Usage("lock run needs at least one resource")
    for n in res:
        if not re.fullmatch(RES_RE, n):
            raise Usage(f"resource must be lower-case letters, digits and dashes, got {n!r}")
    try:
        poll = float(poll_s)
        deadline = None if wait_min is None else time.time() + float(wait_min) * 60
    except ValueError:
        raise Usage("--wait-min and --poll-s must be numbers")
    if not (math.isfinite(poll) and poll > 0) or (deadline is not None and not math.isfinite(deadline)):
        raise Usage("--poll-s must be a number above 0 and --wait-min a finite number")

    def say(line):
        print(line, file=sys.stderr, flush=True)

    locks = HOME / "locks"
    me = me_record(holder)
    stamp = f"{time.time_ns():020d}-{os.getpid()}"
    tickets = []
    taken = []          # locks this run created; only these are released
    child = [None]
    done = [False]
    guard = threading.Lock()

    def mine(d):
        """A lock acquire'd by this holder: no meta.json. It is used and left held. A lock another
        lock run holds is never shared, even with the same holder."""
        h_ = acquired_holder(d)
        return h_ is not None and holder_base(h_.split(" since ")[0]) == holder_base(holder)

    def ours(d):
        m = read_meta(d)
        return (m is not None and m.get("pid") == me["pid"] and m.get("pid_start") == me["pid_start"]
                and holder_base(read_holder(d).split(" since ")[0]) == holder_base(holder))

    def release(names_):
        for n in names_:
            d = locks / n
            if d.is_dir() and ours(d):
                remove_lock(d)

    def cleanup():
        with guard:
            if done[0]:
                return
            done[0] = True
            release(taken)
            for p in tickets:
                try:
                    p.unlink()
                except OSError:
                    pass

    class Stop(Exception):
        pass

    # A signal only sets a flag; it is acted on between steps (each poll slice, each wait slice),
    # never between creating a lock folder and writing its meta.json.
    stop = [0]

    def on_signal(signum, frame):
        stop[0] = stop[0] or signum

    def check():
        if stop[0]:
            raise Stop(stop[0])

    sigs = [s for s in ("SIGINT", "SIGTERM", "SIGHUP", "SIGBREAK") if hasattr(signal, s)]
    old = {}
    for s in sigs:
        try:
            old[s] = signal.signal(getattr(signal, s), on_signal)
        except (OSError, ValueError):
            pass
    win_handler = None
    if os.name == "nt":
        # Closing the console, logoff or shutdown reach no Python signal handler: release from the
        # console control handler (it runs on its own thread; Windows waits for it briefly).
        import ctypes
        from ctypes import wintypes
        HANDLER = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.DWORD)

        # cleanup() here may run while the main thread is still taking locks; a lock taken after
        # it names this process, which dies within seconds, so it reads STALE and is reclaimed.
        def on_ctrl(event):
            if event in (2, 5, 6):   # CTRL_CLOSE_EVENT, CTRL_LOGOFF_EVENT, CTRL_SHUTDOWN_EVENT
                c = child[0]
                if c is not None and c.poll() is None:
                    try:
                        c.kill()
                    except OSError:
                        pass
                cleanup()
            return False             # let the next handler (Python's Ctrl-C) run
        win_handler = HANDLER(on_ctrl)
        ctypes.windll.kernel32.SetConsoleCtrlHandler(win_handler, True)

    rc = 0
    try:
        # The ticket goes in before the first try: a newcomer never overtakes a waiter that is
        # asleep between two polls.
        ticket = json.dumps(dict(me, since=now(), poll=poll)) + "\n"
        for n in res:
            p = locks / ".queue" / n / stamp
            write_atomic(p, ticket)
            tickets.append(p)
        told = set()
        while True:
            check()
            for p in tickets:   # the heartbeat that keeps an unprovable ticket in the queue
                try:
                    os.utime(p)
                except FileNotFoundError:
                    write_atomic(p, ticket)
                except OSError:
                    pass
            blocker = None
            used = set()       # acquire'd by this holder: neither queued for nor taken
            for n in res:
                d = locks / n
                if d.is_dir():
                    line = reclaim_if_dead(locks, n)
                    if line:
                        say(line)
                if d.is_dir() and mine(d):
                    used.add(n)
                    continue
                head = live_tickets(locks / ".queue" / n)
                if head and head[0][0] != stamp:
                    blocker = blocker or (n, f"{head[0][1].get('holder', '?')} (queued ahead)")
            if blocker is None:
                attempt = []
                for n in res:
                    if n in used:
                        continue
                    d = locks / n
                    try:
                        d.mkdir(parents=True)
                    except FileExistsError:
                        if mine(d):
                            used.add(n)
                            continue
                        blocker = (n, read_holder(d))
                        break
                    try:
                        write_atomic(d / "meta.json", json.dumps(dict(me, since=now())) + "\n")
                    except BaseException:
                        shutil.rmtree(d, ignore_errors=True)   # nothing names an owner yet
                        raise
                    attempt.append(n)
                    taken.append(n)
                    write_atomic(d / "holder", f"{holder} since {now()}\n")
                if blocker is None:
                    break
                release(attempt)   # all or nothing: never hold one lock while waiting for another
                for n in attempt:
                    taken.remove(n)
            if blocker[0] not in told:
                told.add(blocker[0])
                # a release half-way (holder gone, folder not yet) is no lock acquire lock
                no_meta = (blocker[1] != NO_HOLDER and (locks / blocker[0]).is_dir()
                           and not (locks / blocker[0] / "meta.json").exists())
                say(f"WAITING {blocker[0]} held by {blocker[1]}"
                    + (" (taken by lock acquire; only the Manager may break it)" if no_meta else ""))
            if deadline is not None and time.time() >= deadline:
                say(f"TIMEOUT waiting for {blocker[0]} held by {blocker[1]}")
                rc = 4
                return rc
            pause = poll * random.uniform(0.8, 1.2)
            if deadline is not None:
                pause = max(0.05, min(pause, deadline - time.time()))
            end = time.time() + pause
            while True:
                check()
                left = end - time.time()
                if left <= 0:
                    break
                time.sleep(min(0.2, left))
        for p in tickets:
            try:
                p.unlink()
            except OSError:
                pass
        tickets.clear()
        say(f"LOCKED {','.join(res)} {holder}")
        pidfile = os.environ.get("LIPOK_LOCKRUN_PIDFILE")
        if pidfile:   # test hook: where the tests find this process to kill it
            pathlib.Path(pidfile).write_text(str(os.getpid()), encoding="utf-8")
        check()
        if os.name == "nt":
            # CreateProcess looks in System32 before PATH: `bash` would be WSL's, not the caller's
            cmd = [shutil.which(cmd[0]) or cmd[0]] + cmd[1:]
        try:
            child[0] = subprocess.Popen(cmd)
        except OSError as e:
            say(f"ERROR cannot run {cmd[0]!r}: {e}")
            rc = 1
            return rc
        cs = proc_start(child[0].pid)
        if cs not in (None, UNKNOWN_START):
            # the command is an owner too: a hard kill of this process alone leaves it running
            for n in taken:
                d = locks / n
                m = read_meta(d)
                if m is not None and ours(d):
                    try:
                        write_atomic(d / "meta.json", json.dumps(dict(m, child_pid=child[0].pid,
                                                                      child_start=cs)) + "\n")
                    except OSError as e:
                        say(f"WARNING {n}: command pid not recorded ({e})")
        try:
            while True:
                try:
                    rc = child[0].wait(timeout=0.5)   # a short wait keeps signals deliverable
                    # the command may die of the same signal (one console, one process group)
                    # before this process acts on it: the run still ends as stopped
                    if stop[0]:
                        rc = 128 + int(stop[0])
                    break
                except subprocess.TimeoutExpired:
                    check()
        except Stop as e:
            c = child[0]
            try:
                if os.name != "nt":
                    c.send_signal(e.args[0])
                else:
                    c.terminate()
                c.wait(timeout=10)
            except (OSError, subprocess.TimeoutExpired):
                c.kill()
                c.wait()
            rc = 128 + int(e.args[0])
        if rc < 0:   # POSIX: killed by a signal
            rc = 128 - rc
        return rc
    except Stop as e:
        rc = 128 + int(e.args[0])
        return rc
    finally:
        for s in old:
            try:
                signal.signal(getattr(signal, s), signal.SIG_IGN)
            except (OSError, ValueError):
                pass
        c = child[0]
        if c is not None and c.poll() is None:   # an unexpected error: the locks outlive no command
            try:
                c.terminate()
                c.wait(timeout=10)
            except (OSError, subprocess.TimeoutExpired):
                c.kill()
                c.wait()
        cleanup()
        if taken or child[0] is not None:
            say(f"RELEASED {','.join(taken) or 'none'}")
        for s, h_ in old.items():
            try:
                signal.signal(getattr(signal, s), h_)
            except (OSError, ValueError, TypeError):
                pass
        if win_handler is not None:
            ctypes.windll.kernel32.SetConsoleCtrlHandler(win_handler, False)


def show_lock(locks, n):
    d = locks / n
    if not d.is_dir():
        return f"{n}: free"
    m = read_meta(d)
    if m is None or "pid" not in m:
        return f"{n}: {read_holder(d)}"
    state = owner_state(m)
    cmd = f" command={m['child_pid']}" if "child_pid" in m else ""
    line = f"{n}: {read_holder(d)} pid={m['pid']}{cmd} {state}"
    return f"STALE {line}" if state == "dead" else line


def cmd_lock(args):
    if not args:
        raise Usage("lock acquire|release|run|show|break ...")
    sub = args.pop(0)
    locks = HOME / "locks"
    locks.mkdir(parents=True, exist_ok=True)
    if sub == "run":
        return lock_run(args)
    if sub == "show":
        names = [args.pop(0)] if args else sorted(
            p.name for p in locks.iterdir() if p.is_dir() and not p.name.startswith("."))
        no_rest(args)
        if not names:
            print("NO LOCKS")
        for n in names:
            print(show_lock(locks, n))
        return
    if not args:
        raise Usage(f"lock {sub} <resource> ...")
    res = args.pop(0)
    if not re.fullmatch(RES_RE, res):
        raise Usage(f"resource must be lower-case letters, digits and dashes, got {res!r}")
    d = locks / res
    def full_holder(verb):
        # A key like t1/L1/K1/x#2 repeats in every project: the holder carries its repository,
        # or one project could take or release another's lock (2026-11-15 audit).
        h, r = opt(args, "--holder"), opt(args, "--repo")
        no_rest(args)
        if not h or not r:
            raise Usage(f"lock {verb} <resource> --holder H --repo R")
        project_dir(r)
        check_value("holder", h)
        return f"{r}:{h}"
    def run_owner(verb):
        # a lock run's lock belongs to that run while it lives, whoever the holder is
        m = read_meta(d)
        if m is None or "pid" not in m:
            return
        state = owner_state(m)
        if state != "dead":
            raise Refused(f"HELD {res} by {read_holder(d)} (lock run pid={m['pid']} {state}; "
                          f"it releases the lock when its command ends; cannot {verb})")
    if sub == "acquire":
        holder = full_holder("acquire")
        if d.is_dir():
            line = reclaim_if_dead(locks, res)
            if line:
                print(line)
        try:
            d.mkdir()
        except FileExistsError:
            cur = read_holder(d)
            run_owner("acquire")
            if acquired_holder(d) and holder_base(cur.split(" since ")[0]) == holder_base(holder):
                write_atomic(d / "holder", f"{holder} since {now()}\n")
                print(f"ACQUIRED {res} {holder} (already held by this holder)")
                return
            raise Refused(f"HELD {res} by {cur}")
        write_atomic(d / "holder", f"{holder} since {now()}\n")
        print(f"ACQUIRED {res} {holder}")
    elif sub == "release":
        holder = full_holder("release")
        if not d.exists():
            raise NotFound(f"NOT HELD {res}")
        cur = read_holder(d).split(" since ")[0].strip()
        run_owner("release")
        if holder_base(cur) != holder_base(holder):
            raise Refused(f"REFUSED {res} is held by {cur!r}, not {holder!r}")
        shutil.rmtree(d)
        print(f"RELEASED {res}")
    elif sub == "break":
        by = opt(args, "--by")
        no_rest(args)
        if not by:
            raise Usage("lock break <resource> --by H")
        if not d.exists():
            raise NotFound(f"NOT HELD {res}")
        was = read_holder(d)
        with open(locks / "broken.log", "a", encoding="utf-8") as fh:
            fh.write(f"{now()} {res} held by [{was}] broken by {by}\n")
        shutil.rmtree(d)
        print(f"BROKEN {res} (was {was})")
    else:
        raise Usage(f"unknown lock command {sub!r}")


CHUNK_KINDS = ("contract", "foundation", "impl", "assembly")


def parse_cut(path):
    """The cut file (references/decomposition.md, "The cut file"): one `## K<n> <kind> — <title>`
    block per chunk with `AREA:`, `AFTER:`, `ITEMS:` and `RESOURCES:` lines (a field may repeat,
    and an indented line after a field continues it), plus the free-text `DONE WHEN:` and
    `SEAMS:`. Anything else inside a chunk, and any `##`/`###` heading that is not a chunk, is
    refused: a line the parser skips is an area nobody checks (2026-11-15 audit: a heading without
    the dash vanished and its AREA was added to the chunk above)."""
    chunks, cur, bad = {}, None, []
    last = None                                     # the list field an indented line continues
    for no, line in enumerate(read_text(path).splitlines(), 1):
        if re.match(r"^#{2,}\s", line):
            m = re.match(r"^##\s+(K\d+)\s+(\S+)\s+[—–-]+\s*(.*)$", line)
            if not m or m.group(2) not in CHUNK_KINDS:
                bad.append(f"line {no}: a chunk heading is '## K<n> <{'|'.join(CHUNK_KINDS)}> — "
                           f"<title>', got {line.strip()!r}")
                cur, last = None, None
                continue
            cid = m.group(1)
            if cid in chunks:
                bad.append(f"line {no}: {cid} twice")
            cur = chunks[cid] = {"kind": m.group(2), "title": m.group(3).strip(), "area": [],
                                 "after": [], "items": [], "resources": []}
            last = None
            continue
        if cur is None or not line.strip():
            if not line.strip():
                last = None
            continue
        m = re.match(r"^(AREA|AFTER|ITEMS|RESOURCES):\s*(.*)$", line.strip())
        if m:
            last = m.group(1).lower()
            text = m.group(2)
        elif re.match(r"^(DONE WHEN|SEAMS):", line.strip()):
            last = None
            continue
        elif line[:1] in (" ", "\t") and last:
            text = line.strip()
        else:
            bad.append(f"line {no}: not a field of chunk {list(chunks)[-1]}: {line.strip()[:60]!r} "
                       f"(fields: AREA, AFTER, ITEMS, RESOURCES, DONE WHEN, SEAMS)")
            continue
        vals = [v.strip() for v in re.split(r"[,;]", text) if v.strip()]
        if [v.lower() for v in vals] == ["none"]:
            vals = []
        cur[last] += vals
    return chunks, bad


def area_glob_problem(g):
    """A glob verify-pr would read differently from what its author meant, or not at all."""
    if "{" in g or "}" in g:
        return "braces are not globs here; list each path"
    if "\\" in g:
        return "use / not \\"
    if g.startswith("./") or g.startswith("/"):
        return "paths are relative to the repository root, without ./ or /"
    if g.endswith("/"):
        return "a folder is <folder>/**"
    return None


def glob_prefix(g):
    m = re.search(r"[*?\[]", g)
    return g if not m else g[:m.start()]


def globs_may_overlap(a, b):
    """Could one path match both globs (fnmatch, as verify-pr reads AREA: `*` crosses `/`)?
    Conservative: a glob whose literal prefix is a prefix of the other's covers it."""
    a, b = a.lower(), b.lower()       # conservative: on a case-insensitive disk these are one file
    if a == b:
        return True       # conservative: on a case-insensitive disk these are one file
    sample = lambda g: re.sub(r"\[[^\]]*\]", "x", g).replace("**", "x").replace("*", "x").replace("?", "x")
    if fnmatchcase(sample(a), b) or fnmatchcase(sample(b), a):
        return True
    pa, pb = glob_prefix(a), glob_prefix(b)
    if pa != a and pb.startswith(pa):
        return True
    if pb != b and pa.startswith(pb):
        return True
    return False


def cmd_cut_check(args):
    """Can the chunks of a cut run in parallel without two lanes changing one file? Two chunks
    may share files only when one comes AFTER the other (its last PR merged first)."""
    repo = opt(args, "--repo")
    files_from = opt(args, "--files")
    max_lanes_s = opt(args, "--max-lanes")
    if len(args) != 1:
        raise Usage("cut-check <cut.md> [--repo R] [--files <list>] [--max-lanes N]")
    chunks, fails = parse_cut(args[0])
    notes = []
    if not chunks:
        fails.append("no chunks ('## K<n> <kind> — <title>')")
    prof = load_profile(repo)[1] if repo else {}
    max_lanes = int(max_lanes_s) if max_lanes_s and max_lanes_s.isdigit() else prof.get("max_lanes", 1)
    files = None
    if files_from:
        files = [l.strip() for l in read_text(files_from).splitlines() if l.strip()]
    elif prof.get("main_checkout"):
        r = subprocess.run(["git", "-C", prof["main_checkout"], "ls-files"], capture_output=True,
                           text=True, encoding="utf-8", errors="replace")
        if r.returncode == 0:
            files = r.stdout.split()
        else:
            notes.append(f"git ls-files failed in {prof['main_checkout']}: only globs compared")
    if files is None and not notes:
        notes.append("no file list (--files or a profile's main_checkout): only globs compared")

    if not repo or "max_lanes" not in prof:
        if not max_lanes_s:
            notes.append("no max_lanes in the profile: capped at 1 lane (set it in project.json)")
    for cid, c in chunks.items():
        if not c["area"]:
            fails.append(f"{cid} has no AREA")
        for g in c["area"]:
            why = area_glob_problem(g)
            if why:
                fails.append(f"{cid} AREA {g!r}: {why}")
        for a in c["after"]:
            if a not in chunks:
                fails.append(f"{cid} AFTER {a}: no such chunk")
        if files is not None:
            c["files"] = {p for p in files if any(fnmatchcase(p, g) for g in c["area"])}
            if not c["files"] and c["kind"] != "contract":
                notes.append(f"{cid}: AREA matches no existing file (new files only?)")
    # Transitive AFTER; a cycle is a cut no lane can start.
    before = {}
    def deps(cid, path=()):
        if cid in before:
            return before[cid]
        if cid in path:
            fails.append("AFTER cycle: " + " -> ".join(path + (cid,)))
            return set()
        out = set()
        for a in chunks.get(cid, {}).get("after", []):
            if a in chunks:
                out |= {a} | deps(a, path + (cid,))
        before[cid] = out
        return out
    for cid in chunks:
        deps(cid)

    ids = sorted(chunks, key=lambda k: int(k[1:]))
    seen_items = {}
    for cid in ids:
        for it in chunks[cid]["items"]:
            if it in seen_items:
                fails.append(f"item {it} in {seen_items[it]} and {cid}")
            seen_items[it] = cid
    for i, x in enumerate(ids):
        for y in ids[i + 1:]:
            if x in before[y] or y in before[x]:
                continue                      # one runs after the other: they may share files
            cx, cy = chunks[x], chunks[y]
            pairs = [f"{a} ~ {b}" for a in cx["area"] for b in cy["area"] if globs_may_overlap(a, b)]
            lx = {p.lower(): p for p in cx.get("files", set())}
            shared = sorted(lx[k] for k in lx.keys() & {p.lower() for p in cy.get("files", set())})
            if shared:
                more = f" (+{len(shared) - 3})" if len(shared) > 3 else ""
                fails.append(f"{x} and {y} run in parallel and both may change "
                             + ", ".join(shared[:3]) + more)
            elif pairs:
                fails.append(f"{x} and {y} run in parallel and their areas may overlap: "
                             + ", ".join(pairs[:3]))
            res = sorted(set(cx["resources"]) & set(cy["resources"]))
            if res:
                notes.append(f"{x} and {y} share {', '.join(res)}: they queue on its lock")
    # Waves: a chunk's wave is one more than the deepest chunk it comes after.
    wave = {}
    def depth(cid):
        if cid not in wave:
            wave[cid] = 0  # cycle guard
            wave[cid] = 1 + max((depth(a) for a in chunks[cid]["after"] if a in chunks), default=0)
        return wave[cid]
    waves = {}
    for cid in ids:
        waves.setdefault(depth(cid), []).append(cid)
    width = max((len(v) for v in waves.values()), default=0)
    # A "round" is one chunk's run on one lane; a wave of n chunks on L lanes takes ceil(n/L)
    # rounds, and the waves run one after another. Lanes past the widest wave buy nothing.
    rounds = lambda n_lanes: sum(-(-len(v) // n_lanes) for v in waves.values())
    options = []
    for n in range(1, width + 1):
        if not options or rounds(n) < options[-1][1]:
            options.append((n, rounds(n)))
    for cid in ids:
        c = chunks[cid]
        nf = f" files={len(c['files'])}" if "files" in c else ""
        print(f"CHUNK {cid} {c['kind']} wave={wave[cid]} after={','.join(c['after']) or 'none'}"
              f" area={','.join(c['area']) or 'none'}{nf}")
    print("WAVES " + " | ".join(f"{w}: {','.join(v)}" for w, v in sorted(waves.items()))
          + f" — parallel width {width}")
    for n in notes:
        print(f"NOTE {n}")
    if fails:
        raise Refused("CUT FAIL " + "; ".join(fails))
    if options:
        print("LANES " + " | ".join(f"{n} lane{'s' if n > 1 else ''}: {r} round{'s' if r > 1 else ''}"
                                    for n, r in options) + f" (fastest: {width})")
    print(f"CUT OK lanes={max(1, min(width, max_lanes))} (width {width}, max_lanes {max_lanes})")


PROJECTS = pathlib.Path(os.environ.get("LIPOK_PROJECTS_DIR",
                                       pathlib.Path.home() / ".claude" / "projects"))
# Relative cost of one token of each kind at Anthropic's list ratios (input = 1): enough to compare
# who in a task spent what, never a bill.
USAGE_WEIGHTS = {"in": 1.0, "cw": 1.25, "cr": 0.1, "out": 5.0}


def transcript_folder(value):
    """A transcript folder from a folder name under PROJECTS, a path to it, or a session's working
    directory (Claude Code names the folder after it, every non-alphanumeric character a '-')."""
    value = value.rstrip("/\\") or value                # a trailing slash used to drop the folder
    m = re.match(r"^/([A-Za-z])/(.*)$", value)          # Git Bash /c/Dev/x
    if m and os.name == "nt":
        value = f"{m.group(1).upper()}:/{m.group(2)}"
    p = pathlib.Path(value)
    # Only a folder right under PROJECTS is a transcript folder; a working directory that happens
    # to hold a *.jsonl is a working directory (2026-11-15 audit).
    if p.is_dir() and p.resolve().parent == PROJECTS.resolve():
        return p
    if not re.search(r"[/\\:]", value) and (PROJECTS / value).is_dir():   # a bare folder name
        return PROJECTS / value
    return PROJECTS / re.sub(r"[^A-Za-z0-9]", "-", value)


def usage_of(files, since, until, seen):
    """Token usage of the assistant messages in these transcripts inside [since, until]. A message
    is split over several records that repeat its usage: each message id counts once."""
    tot = {"turns": 0, "in": 0, "cw": 0, "cr": 0, "out": 0}
    lo, hi = parse_time(since), parse_time(until)        # times, not strings: ".500Z" > "Z"
    for f in files:
        try:
            fh = open(f, encoding="utf-8", errors="replace")
        except OSError:
            continue
        with fh:
            for line in fh:
                if '"usage"' not in line:
                    continue
                try:
                    r = json.loads(line)
                except json.JSONDecodeError:
                    continue
                try:
                    ts = parse_time(r.get("timestamp") or "")
                except ValueError:
                    continue
                if not (lo <= ts <= hi):
                    continue
                m = r.get("message")
                u = m.get("usage") if isinstance(m, dict) else None
                if not isinstance(u, dict):
                    continue
                mid = m.get("id") or f"{f}:{ts}"
                if mid in seen:
                    continue
                seen.add(mid)
                tot["turns"] += 1
                tot["in"] += u.get("input_tokens") or 0
                tot["cw"] += u.get("cache_creation_input_tokens") or 0
                tot["cr"] += u.get("cache_read_input_tokens") or 0
                tot["out"] += u.get("output_tokens") or 0
    tot["weight"] = sum(tot[k] * w for k, w in USAGE_WEIGHTS.items())
    return tot


def subagent_files(main_files):
    out = []
    for f in main_files:
        out += sorted((f.parent / f.stem / "subagents").glob("*.jsonl"))
    return out


def human(n):
    for unit, d in (("M", 1e6), ("k", 1e3)):
        if n >= d:
            return f"{n / d:.1f}{unit}"
    return str(int(n))


def cmd_usage(args):
    """Who in a task spent the tokens: the Manager (its turns and its own subagents, such as the
    chunk reviewer), the workers' own turns (leading the chunk), and the executors (the workers'
    subagents: item work and reviews). Read from the transcripts on disk; no model is called.
    Added 2026-11-14: the pilot's split was counted by hand (Manager 8%, worker 7%, executors 85%)."""
    managers = []
    while "--manager" in args:
        managers.append(opt(args, "--manager"))
    workers = []
    while "--worker" in args:
        workers.append(opt(args, "--worker"))
    since = opt(args, "--since")
    until = opt(args, "--until")
    if len(args) != 1:
        raise Usage("usage <task folder> [--manager <dir|file|cwd>]... [--worker <dir>]... "
                    "[--since T] [--until T]")
    t = pathlib.Path(args[0])
    tj = read_json(t / "task.json") if (t / "task.json").is_file() else None
    if tj is None:
        raise NotFound(f"NO TASK {show_path(t)}")
    tid = tj.get("id") or t.name
    since = since or tj.get("created") or "1970-01-01T00:00:00Z"
    until = until or tj.get("closed") or now()
    for name, v in (("--since", since), ("--until", until)):
        try:
            parse_time(v)
        except ValueError:
            raise Usage(f"{name} must be an ISO time like 2026-11-12T13:00:00Z, got {v!r}")
    # Transcripts that name this task's folder (any slash, JSON-escaped or not).
    marker = re.compile(re.escape(t.parent.parent.name) + r"[/\\]+tasks[/\\]+" + re.escape(tid)
                        + r"(?![A-Za-z0-9])")

    def names_task(f):
        try:
            with open(f, encoding="utf-8", errors="replace") as fh:
                return any(marker.search(line) for line in fh)
        except OSError:
            return False

    man_main = []
    for v in managers:
        if v.endswith(".jsonl"):
            if not pathlib.Path(v).is_file():
                raise NotFound(f"NO TRANSCRIPT {v}")
            man_main.append(pathlib.Path(v))
        else:
            d = transcript_folder(v)
            if not d.is_dir():
                raise NotFound(f"NO TRANSCRIPT FOLDER {show_path(d)}")
            man_main += [f for f in sorted(d.glob("*.jsonl")) if names_task(f)]

    # Worker folders: every lane's worker-dir, every earlier worker of a lane (the worktree folder
    # is lipok-<tid>-l<N>[-r<k>]-<hex> beside the current one), and any given with --worker.
    wdirs = []
    for s in sorted(t.glob("lanes/*/state.md")):
        wd = read_fields(s).get("worker-dir", "none")
        if wd in ("", "none"):
            continue
        d = transcript_folder(wd)
        wdirs.append(d)
        prefix = d.name.split("--claude-worktrees-")[0]
        for name in ("lipok", "archon"):         # archon-: worktrees from before the rename (2026-11-15)
            wdirs += sorted(PROJECTS.glob(f"{prefix}--claude-worktrees-{name}-{tid}-l*"))
    for v in workers:
        d = transcript_folder(v)
        if not d.is_dir():
            raise NotFound(f"NO TRANSCRIPT FOLDER {show_path(d)}")
        wdirs.append(d)
    wdirs = list(dict.fromkeys(d.resolve() for d in wdirs if d.is_dir()))
    wk_main = [f for d in wdirs for f in sorted(d.glob("*.jsonl"))]

    seen = set()
    rows = []
    if man_main:
        rows.append(("manager", usage_of(man_main + subagent_files(man_main), since, until, seen)))
    rows.append(("worker", usage_of(wk_main, since, until, seen)))
    rows.append(("executors", usage_of(subagent_files(wk_main), since, until, seen)))
    total = sum(r["weight"] for _, r in rows) or 1
    print(f"USAGE {tid} {since}..{until} lanes' worker folders={len(wdirs)}"
          f" manager transcripts={len(man_main)}")
    for name, r in rows:
        print(f"{name:<10} turns={r['turns']} out={human(r['out'])} cache-read={human(r['cr'])}"
              f" cache-write={human(r['cw'])} in={human(r['in'])} weight={human(r['weight'])}"
              f" share={100 * r['weight'] / total:.0f}%")
    if not man_main:
        print("manager    not counted: give --manager <the Manager's working directory>")
    coord = sum(r["weight"] for n, r in rows if n != "executors")
    print(f"COORDINATION {100 * coord / total:.0f}% (manager + workers' own turns; "
          f"weights in=1 cache-write=1.25 cache-read=0.1 out=5)")


GUARD_PEOPLE = ("set", "status", "enable", "disable", "resume")   # typed: words in, text out
GUARD_COMMANDS = ("publish", "stopped", "claim", "take")          # for programs: JSON in and out


def lane_paused(rec):
    """Whether the lane of a session's record is paused by hand: `paused: yes` in the Manager's state
    of the lane. False without a lane or a file of it; None when the file cannot be read now."""
    lane = rec["lane"]
    if rec["task"] is None or lane is None or not re.fullmatch(r"[A-Za-z0-9_-]+", lane):
        return False
    try:
        tdir = load_state().task_dir(rec["project"], rec["task"], HOME)
    except ValueError:   # not a project or a task of Lipok's
        return False
    path = tdir / "lanes" / lane / "state.md"
    for _ in range(3):   # not read_text, which waits 5 s: this runs under the account's lock
        try:
            return fields_in(path.read_text(encoding="utf-8-sig")).get("paused") == "yes"
        except (FileNotFoundError, NotADirectoryError):
            return False
        except PermissionError:   # Windows, for an instant while the file is replaced
            time.sleep(0.05)
        except (OSError, UnicodeDecodeError):
            return None
    return None


def guard_people(command, args):
    """lipok_usage.people: print its text, return its exit code. `--now TIME` at the end: a clock for
    tests."""
    try:
        usage = load_beside("lipok_usage")
    except Exception as e:
        raise Broken(f"ERROR lipok_usage.py cannot be loaded: {type(e).__name__}: {e}")
    at = time.time()
    if len(args) > 1 and args[-2] == "--now":
        args, at = args[:-2], usage.parse_time(args[-1])
        if at is None:
            raise Usage("--now needs an ISO 8601 time with a zone")
    code, text = usage.people(command, args, at, lane_paused, HOME)
    print(text)
    return code


def launch_gate(path):
    """"launch rules" for the lane of the state file `path` (either kind). Raises LaunchHeld when the
    guard allows no new work; writes no file. Whatever fails here is a warning: a fault of the guard
    never stops a launch."""
    try:
        (HOME / "config.json").stat()
    except (FileNotFoundError, NotADirectoryError):   # no settings: the guard is off, whatever usage/ holds
        return
    except OSError:
        pass   # it is there: load_config says what is wrong with it
    if not pathlib.Path(path).is_file():
        return   # the command's own NO STATE FILE
    held = None
    try:
        usage, at = load_beside("lipok_usage"), time.time()
        config = problem = None
        try:
            config = usage.load_config(HOME)
            if not config["enabled"]:
                return
        except usage.ConfigError as e:
            problem = e
        f = read_fields(path)
        worker = f.get("worker") if not is_item_state(path) else lane_worker(task_dir_of(path), f.get("lane"))
        gate = usage.session_gate(worker, at, HOME)   # no such session: claude's only account
        limits = {}
        if config and gate["state"] != "UNKNOWN":     # UNKNOWN: perhaps no such provider
            try:
                limits = usage.limits_for(config, usage.get_provider(gate["provider"]))
            except usage.ConfigError as e:
                problem = e
        if not gate["launch"] and (gate["suspension"] or not problem):
            held = held_text(usage, gate, config, limits, problem, at)
        elif problem:
            why = f"the settings cannot be used: {problem}"
        elif gate["state"] == "UNKNOWN":
            why = f"the usage is not known: {gate['reason']}"
        else:
            return
    except (Exception, SystemExit) as e:   # SystemExit: from the code of a provider's file
        why = f"it could not be asked: {type(e).__name__}: {e}"
    if held:
        raise LaunchHeld(" ".join(held.split()))
    try:
        if sys.stderr is not None:   # print(file=None) would write to stdout
            print("WARNING " + " ".join(f"usage-guard: {why}; the guard does not stop this launch".split()),
                  file=sys.stderr, flush=True)
    except (OSError, ValueError):
        pass


def held_text(usage, gate, config, limits, problem, at):
    """The refusal of a gate that allows no new work. No figure of the gate is in it: those are of
    when the limit was reached."""
    whose = f"{gate['provider']}/{gate['account']}"
    free = {}   # {window id: why it holds the suspension no more}
    if gate["suspension"]:
        windows, what = gate["windows"], "reached"
        free = {w["id"]: "reset confirmed" if w["confirmed"] else "its limit was raised or removed since"
                for w in windows if w["confirmed"] or not problem and usage._raised(w, limits.get(w["id"]))}
    else:   # DRAINING: the gate names no window
        try:
            state = usage.read_state(gate["provider"], gate["account"], HOME)[0]
        except (OSError, usage.Refused):   # it is refused all the same, with no window named
            state = None
        rows = usage.window_view(usage.get_provider(gate["provider"]), state, at)
        windows = [{**r, "confirmed": None} for r in rows if r["id"] in limits and r["status"] == "fresh"
                   and usage._level(r["used_percent"], limits[r["id"]], config) in ("DRAINING", "PAUSED_USAGE")]
        what = "nearly reached"
    text = "; ".join(f"{w['label']}: {what}, {free.get(w['id']) or usage._reset_text(w, at)}" for w in windows) \
        or "a limit is nearly reached"
    by_hand = ""
    if gate["suspension"]:
        by_hand = f", end the suspension by hand once no fresh reading is at a limit (usage-guard resume {whose})"
        if gate["suspension"]["ready"]:
            text += "; waits only for the resume by hand"
        elif not problem and len(free) == len(windows):
            text += "; the suspension is judged again at the account's next reading"
    way = (f"correct the settings first, they cannot be used: {problem}" if problem else
           f"change the limit (usage-guard set){by_hand} or turn the guard off (usage-guard disable)")
    return (f"REFUSED usage-guard: no new work on {whose}: {text}. Finished work can still be reported and "
            f"merged. --force does not pass this: {way}")


def cmd_config(args):
    return guard_people("config", args)


def cmd_usage_guard(args):
    """GUARD_PEOPLE: guard_people. GUARD_COMMANDS: lipok_usage.answer on stdin; once the command is
    known, stdout is one JSON line whatever happens."""
    if args and args[0] in GUARD_PEOPLE:
        return guard_people(args[0], args[1:])
    if not args or args[0] not in GUARD_COMMANDS:
        raise Usage(f"usage-guard {'|'.join(GUARD_PEOPLE)}, or for programs {'|'.join(GUARD_COMMANDS)} "
                    "[--now TIME] with one JSON object on stdin")
    command, rest, at = args[0], args[1:], time.time()
    try:
        usage = load_beside("lipok_usage")
        if len(rest) == 2 and rest[0] == "--now":
            rest, at = [], usage.parse_time(rest[1])
        if rest or at is None:
            code, out = 2, {"ok": False, "reason": "usage",
                            "detail": f"usage-guard {command} [--now TIME], one JSON object on stdin"}
        else:
            code, out = usage.answer(command, sys.stdin.buffer.read(), at, lane_paused, HOME)
    except Exception as e:   # lipok_usage.py cannot be loaded, or stdin cannot be read
        code, out = 1, {"ok": False, "reason": "failed", "detail": f"{type(e).__name__}: {e}"}
    print(json.dumps(out))
    return code


# --- gate-run: the profile's gate as an owned job, and its result record ----------------------

GATE_SUCCESS_LINE = "GATE PASS"   # the line a passing gate ends with; verify-pr reads the same one
GATE_OUTPUT = "gate.txt"
GATE_RECORD = "gate-result.json"
GATE_PROBE_SECONDS = 30           # each gate_probes command; one that runs over records TIMEOUT
GATE_RECORD_MODES = ("optional", "required")   # the profile's gate_record; absent = optional


def load_beside(name, file=None):
    """The module <name>.py (or `file`) beside this file, loaded by absolute path: `python -I`
    leaves the script folder off sys.path, so a plain import would not find it. sys.dont_write_bytecode is
    set first, so no __pycache__ is written beside the script (an installed skill folder stays
    as installed); it stays set for the rest of the process, which covers the modules a loaded
    one loads in turn."""
    import importlib.util
    if name in sys.modules:
        return sys.modules[name]
    path = pathlib.Path(__file__).resolve().parent / (file or f"{name}.py")
    spec = importlib.util.spec_from_file_location(name, path)
    mod = importlib.util.module_from_spec(spec)
    sys.dont_write_bytecode = True
    sys.modules[name] = mod
    try:
        spec.loader.exec_module(mod)
    except BaseException:
        del sys.modules[name]
        raise
    return mod


def load_runner():
    return load_beside("lipok_runner")


def load_hub():
    return load_beside("lipok_hub")


def cmd_hub(args):
    """`lipok.py hub <command> ...` is `lipok_hub.py <command> ...`: the arguments go through
    unchanged and lipok_hub.main's result is returned as it is. Called outside main's exception
    handling, so whatever lipok_hub.py does not catch ends the process as it would end that
    script."""
    try:
        hub = load_hub()
    except Exception as e:   # any failure of its module code: the file is not usable
        path = pathlib.Path(__file__).resolve().parent / "lipok_hub.py"
        print(f"ERROR cannot load {show_path(path)}: {type(e).__name__}: {e}")
        return 1
    return hub.main(["lipok_hub.py", *args])


def gate_words(cmd, out):
    """The gate's argument list: `shlex.split(cmd)` first, then <out> replaced inside each word,
    so an <out> with backslashes or spaces stays one argument."""
    return [w.replace("<out>", out) for w in shlex.split(cmd)]


def gate_cygpath():
    """Windows: Git for Windows' cygpath - the one on PATH, else the one in the Git folder of the
    git on PATH (<Git>/cmd/git.exe or <Git>/mingw64/bin/git.exe -> <Git>/usr/bin/cygpath.exe),
    so a session without Git Bash's PATH (a PowerShell one) still finds it. None when there is
    neither."""
    cyg = shutil.which("cygpath")
    if cyg:
        return cyg
    git = shutil.which("git")
    if git:
        for root in pathlib.Path(git).resolve().parents[1:3]:
            c = root / "usr" / "bin" / "cygpath.exe"
            if c.is_file():
                return str(c)
    return None


def gate_native_path(word):
    """A word of the gate as this OS names the file. On Windows an MSYS path, as Git Bash writes
    it, becomes a Windows one: /c/Users/... is C:/Users/... by the /<letter>/ rule (no process,
    so it reads the same in every session), and any other /... word (/tmp/..., /usr/...: the
    MSYS mounts) goes through Git for Windows' `cygpath -w` (gate_cygpath), left as written when
    there is none. Every other word, and every word on other systems, is returned as written."""
    if os.name != "nt" or not word.startswith("/") or word.startswith("//"):
        return word
    m = re.fullmatch(r"/([A-Za-z])(/.*)?", word)
    if m:
        return f"{m.group(1).upper()}:{m.group(2) or '/'}"
    cyg = gate_cygpath()
    if cyg:
        try:
            r = subprocess.run([cyg, "-w", word], capture_output=True, timeout=10)
            native = r.stdout.decode("utf-8", "replace").strip()
            if r.returncode == 0 and native:
                return native
        except (OSError, subprocess.TimeoutExpired):
            pass
    return word


def gate_config_sha256(cmd, cwd):
    """`config.sha256` of gate-result.json for the gate string `cmd` run in `cwd`: the sha256 of a
    manifest of "<name>\\0<sha256 hex>\\0" entries, first "cmd" for `cmd` (UTF-8), then every word
    of shlex.split(cmd) that names an existing regular file resolved against `cwd`, by that word
    as written, in the command's order (the schema comment in lipok_runner.py). On Windows an
    MSYS path word (/c/...) is turned into the file's Windows path first (gate_native_path); the
    manifest still names the word as written. `cmd` is the profile's gate as written, before
    <out> is filled in. The one place this hash is made: whoever compares a record with the
    current gate calls it with the current profile's gate (verify-pr: gate_config_at)."""
    def entry(name, data):
        return (name.encode("utf-8", "surrogateescape") + b"\0"
                + hashlib.sha256(data).hexdigest().encode() + b"\0")
    parts = [entry("cmd", cmd.encode("utf-8"))]
    for word in shlex.split(cmd):
        path = os.path.join(cwd, gate_native_path(word))
        if word and os.path.isfile(path):
            with open(path, "rb") as f:
                parts.append(entry(word, f.read()))
    return hashlib.sha256(b"".join(parts)).hexdigest()


def gate_config_at(prof, sha):
    """The config.sha256 the profile's current gate gets from gate-run in a clean worktree at
    commit `sha`, made by gate_config_sha256 itself. verify-pr has no such worktree: a word naming
    a file inside the worktree (./mvnw, scripts/gate.sh) is read at `sha` from the git objects of
    the profile's main_checkout, through the checkout filters (line ends) as git writes it into a
    worktree, with the head's own attributes, into a temporary folder that stands in for the
    worktree; a word that is an absolute path (an MSYS /c/... one included) names the same file
    on this machine for both. What cannot be rebuilt that way gets its own reason instead of a
    wrong hash: a word that is a symbolic link at the head, a word outside the worktree (../x),
    and a word that is no file at the head but one in the main checkout (ignored or built
    there, so gate-run's worktree may hold it too). The commit must be in the main checkout.
    Returns (hash, None), or (None, reason)."""
    cmd = prof.get("gate")
    if not isinstance(cmd, str) or not split_ok(cmd):
        return None, "the profile's gate is not a command string shlex can split"
    checkout = str(prof.get("main_checkout") or "")

    def git(*args, attr_source=None):
        env = dict(os.environ, GIT_OPTIONAL_LOCKS="0")
        if attr_source:
            env["GIT_ATTR_SOURCE"] = attr_source   # git 2.40+; older git ignores it
        return subprocess.run(["git", "-C", checkout, *args], capture_output=True, env=env)
    try:
        present = bool(checkout) and git("cat-file", "-e", f"{sha}^{{commit}}").returncode == 0
    except OSError:
        present = False
    if not present:
        return None, (f"the PR head {sha[:12]} is not in the main checkout {checkout or '(none)'}: "
                      f"fetch it there, then run verify-pr again (the gate's files are read at it)")
    tmp = tempfile.mkdtemp(prefix="lipok-gate-config-")
    try:
        for word in shlex.split(cmd):
            native = gate_native_path(word)
            if not word or os.path.isabs(native) or os.path.splitdrive(native)[0]:
                continue
            rel = posixpath.normpath(word.replace("\\", "/"))
            if rel == ".." or rel.startswith("../"):
                return None, (f"the gate names {word}, outside the worktree: verify-pr cannot read "
                              f"it at the PR head")
            if rel == ".":
                continue
            entry = git("ls-tree", sha, "--", rel).stdout.split(b"\t", 1)[0].split()
            if entry[:2] == [b"120000", b"blob"]:
                return None, (f"the gate names {word}, a symbolic link at the PR head: verify-pr "
                              f"cannot hash the file it points to")
            if entry[1:2] != [b"blob"]:
                if os.path.isfile(os.path.join(checkout, native)):
                    return None, (f"the gate names {word}, a file not tracked at the PR head "
                                  f"(ignored or built): verify-pr cannot rebuild its hash; name "
                                  f"a tracked file or an absolute path in the gate")
                continue
            # the attributes (line ends) of the PR head, not of the main checkout's working tree
            r = git("cat-file", "--filters", f"{sha}:{rel}", attr_source=sha)
            if r.returncode != 0:
                return None, (f"cannot read {word} at {sha[:12]} in the main checkout: "
                              f"{r.stderr.decode('utf-8', 'replace').strip()[:120]}")
            dest = os.path.join(tmp, rel)
            os.makedirs(os.path.dirname(dest), exist_ok=True)
            with open(dest, "wb") as f:
                f.write(r.stdout)
        return gate_config_sha256(cmd, tmp), None
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def gate_record_failures(path, head, prof):
    """What keeps gate-result.json at `path` from proving the gate passed on PR head `head` under
    the current profile: the shape of lipok_runner.GATE_RESULT_FIELDS and its schema; sha equal
    to the head, 40 hex; verdict PASS; tree.before and tree.after both clean; config.sha256 equal
    to gate_config_at(the current gate, head); output a file name in the record's folder whose
    sha256 is output_sha256. One failure string each; [] when the record holds."""
    try:
        record = read_json(path)
    except (OSError, Broken) as e:
        return [f"gate record {show_path(path)} cannot be read: {e}"]
    runner = load_runner()
    bad = gate_record_problems(record, runner.GATE_RESULT_FIELDS)
    if not bad and record["schema"] != runner.GATE_RESULT_SCHEMA:
        bad = [f"schema {record['schema']}"]
    if bad:
        return [f"gate record {show_path(path)} is not a schema-{runner.GATE_RESULT_SCHEMA} "
                f"record: {', '.join(bad[:4])}"]
    fails = []
    sha = record["sha"]
    if not (re.fullmatch(r"[0-9a-f]{40}", sha) and sha == head):
        fails.append(f"gate record is for {sha[:12] or '(no sha)'}, not the PR head {head[:12]}")
    if record["verdict"] != "PASS":
        fails.append(f"gate record verdict is {record['verdict']}, not PASS")
    for side in ("before", "after"):
        if record["tree"][side] != "clean":
            fails.append(f"gate record tree.{side} is {record['tree'][side][:20]}, not clean")
    current, why = gate_config_at(prof, head)
    if why:
        fails.append(why)
    elif record["config"]["sha256"] != current:
        what = ("the gate command changed" if record["config"]["cmd"] != prof.get("gate")
                else "a file the gate names changed")
        fails.append(f"gate record config {record['config']['sha256'][:12]} is not the current "
                     f"gate's {current[:12]} ({what})")
    name = record["output"]
    if name in ("", ".", "..") or "/" in name or "\\" in name or os.path.basename(name) != name:
        fails.append(f"gate record output {name!r} is not a file name in its folder")
    else:
        out = pathlib.Path(path).parent / name
        try:
            digest = hashlib.sha256(out.read_bytes()).hexdigest()
        except OSError:
            fails.append(f"gate output {show_path(out)} is missing")
        else:
            if digest != record["output_sha256"]:
                fails.append(f"gate output {show_path(out)} does not match the record's "
                             f"output_sha256 (changed after the run)")
    return fails


def gate_cleanup_commands(prof, job, top):
    """The profile's gate_cleanup as argument lists for runner.cleanup: each string split with
    shlex.split, then "{job}" replaced by the job id inside each word; on Windows the program is
    found as the gate's is (gate_program)."""
    cmds = []
    for command in prof.get("gate_cleanup") or []:
        argv = [w.replace("{job}", job) for w in shlex.split(command)]
        if os.name == "nt":
            argv[0] = gate_program(argv[0], top)
        cmds.append(argv)
    return cmds


def gate_record_problems(record, fields):
    """How `record` differs from `fields` (lipok_runner.GATE_RESULT_FIELDS): missing, extra and
    wrongly typed keys, as strings; [] when it has exactly that shape."""
    if not isinstance(record, dict):
        return ["not an object"]
    bad = [f"missing {k}" for k in fields if k not in record]
    bad += [f"extra {k}" for k in record if k not in fields]
    for k, kind in fields.items():
        if k not in record:
            continue
        if isinstance(kind, dict):
            bad += [f"{k}.{p}" for p in gate_record_problems(record[k], kind)]
        elif not isinstance(record[k], kind) or (isinstance(record[k], bool) and kind is not bool):
            bad.append(f"{k} is {type(record[k]).__name__}")
    return bad


def gate_verdict(stopped, timed_out, changed, code, last_line):
    """The verdict by lipok_runner's rule: KILLED, then TIMEOUT, then INVALID; otherwise the exit
    code and the last line, where only GATE_SUCCESS_LINE is a success line. A command that could
    not start (no exit code) is FAIL."""
    if stopped:
        return "KILLED"
    if timed_out:
        return "TIMEOUT"
    if changed:
        return "INVALID"
    if code is None:
        return "FAIL"
    exit_ok, line_ok = code == 0, last_line == GATE_SUCCESS_LINE
    if exit_ok and line_ok:
        return "PASS"
    return "RESULT MISMATCH" if exit_ok != line_ok else "FAIL"


def gate_program(word, top):
    """Windows: the file CreateProcess runs for a command's first word. A path (it holds a slash)
    is the worktree's, tried first with each PATHEXT extension CreateProcess starts itself
    (.com .exe .bat .cmd) when it has none of them, so ./mvnw runs mvnw.cmd and not the shell
    script of the same name beside it (shutil.which adds no PATHEXT to a path before Python
    3.12). A bare name goes through shutil.which (the current directory, then PATH), so `bash` is
    not System32's WSL launcher, which CreateProcess would find first."""
    if "/" not in word and "\\" not in word:
        return shutil.which(word) or word
    path = os.path.join(top, word)
    # only what CreateProcess starts itself (.js, .py and the like need their host)
    exts = [e for e in (x.strip() for x in os.environ.get("PATHEXT", ".COM;.EXE;.BAT;.CMD").split(";"))
            if e.upper() in (".COM", ".EXE", ".BAT", ".CMD")]
    if os.path.splitext(path)[1].upper() not in {e.upper() for e in exts}:
        for e in exts:
            if os.path.isfile(path + e):
                return path + e
    return path


def gate_env(prof, top):
    """`env`: the OS, the runner (its file's sha256 prefix: the code that ran), each gate_probes
    command's first non-blank output line (stdout and stderr together; "ERROR <reason>" or
    "TIMEOUT" when it cannot answer), and the gate_vars that are set (an unset one is left out)."""
    import platform
    osname = f"{platform.system()} {platform.version() if os.name == 'nt' else platform.release()}"
    runner = pathlib.Path(__file__).resolve().parent / "lipok_runner.py"
    probes = {}
    for name, command in (prof.get("gate_probes") or {}).items():
        try:
            argv = shlex.split(command)
            if os.name == "nt":
                argv[0] = gate_program(argv[0], top)
            r = subprocess.run(argv, cwd=top, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                               stderr=subprocess.STDOUT, timeout=GATE_PROBE_SECONDS)
            lines = [l.strip() for l in r.stdout.decode("utf-8", "replace").splitlines() if l.strip()]
            probes[name] = lines[0] if lines else ""
        except subprocess.TimeoutExpired:
            probes[name] = "TIMEOUT"
        except (OSError, ValueError, IndexError) as e:
            probes[name] = f"ERROR {e}"
    vars_ = {n: os.environ[n] for n in prof.get("gate_vars") or [] if n in os.environ}
    return {"os": osname,
            "runner": "lipok_runner " + hashlib.sha256(runner.read_bytes()).hexdigest()[:12],
            "probes": probes, "vars": vars_}


def gate_git(top, *args):
    r = subprocess.run(["git", *args], cwd=top, capture_output=True,
                       env=dict(os.environ, GIT_OPTIONAL_LOCKS="0"))
    if r.returncode != 0:
        raise Refused(f"REFUSED git {' '.join(args)}: {r.stderr.decode('utf-8', 'replace').strip()}")
    return r.stdout.decode("utf-8", "replace").strip()


def gate_setup(repo, out, dirty):
    """Everything gate-run checks before it runs anything; refuses with the reason."""
    _, prof = load_profile(repo)
    if prof.get("repo") and prof["repo"] != repo:
        raise Refused(f"PROFILE MISMATCH repo={prof['repo']} asked={repo}")
    bad = profile_problems(prof) + [k for k in PROFILE_REQUIRED if k not in prof]
    if bad:
        raise Refused(f"PROFILE INVALID {', '.join(bad)}")
    cmd = prof["gate"]
    if not isinstance(cmd, str):
        raise Refused("REFUSED the profile's gate is not a command string")
    try:
        words = shlex.split(cmd)
    except ValueError as e:
        raise Refused(f"REFUSED the profile's gate cannot be split: {e}")
    if not words:
        raise Refused("REFUSED the profile's gate is empty")
    try:
        top = subprocess.run(["git", "rev-parse", "--show-toplevel"], capture_output=True,
                             check=True).stdout.decode("utf-8").strip()
    except (OSError, subprocess.CalledProcessError):
        raise Refused("REFUSED gate-run runs inside the worktree it gates (no git worktree here)")
    out = os.path.abspath(out)
    real_top, real_out = (os.path.normcase(os.path.realpath(x)) for x in (top, out))
    try:
        inside = os.path.commonpath([real_top, real_out]) == real_top
    except ValueError:   # another drive
        inside = False
    if inside:
        for name in (GATE_OUTPUT, GATE_RECORD):
            r = subprocess.run(["git", "check-ignore", "-q", os.path.join(out, name)], cwd=top,
                               capture_output=True)
            if r.returncode != 0:
                raise Refused(f"REFUSED --out {show_path(out)} is inside the worktree and git does "
                              f"not ignore {name}: the record would make the tree dirty")
    # From here every end, a refusal included, leaves no record of an earlier run in DIR.
    pathlib.Path(out, GATE_RECORD).unlink(missing_ok=True)
    gate_git(top, "rev-parse", "--verify", "HEAD")
    runner = load_runner()
    before = runner._tree_state(top)
    if before != "clean" and not dirty:
        raise Refused(f"REFUSED the worktree is not clean ({before}): commit first, or pass "
                      f"--dirty for a preflight run (verify-pr never accepts it)")
    return prof, top, out, runner


def gate_stop_signals(flag_):
    """Turn SIGINT, SIGTERM, SIGHUP and SIGBREAK (Ctrl-Break) into a stop request; returns the
    old handlers for gate_restore_signals."""
    import signal

    def on_signal(signum, frame):
        flag_[0] = flag_[0] or signum
    old = {}
    for s in ("SIGINT", "SIGTERM", "SIGHUP", "SIGBREAK"):
        if hasattr(signal, s):
            try:
                old[s] = signal.signal(getattr(signal, s), on_signal)
            except (OSError, ValueError):
                pass
    return old


def gate_restore_signals(old):
    import signal
    for s, h in old.items():
        try:
            signal.signal(getattr(signal, s), h)
        except (OSError, ValueError, TypeError):
            pass


def cmd_gate_run(args):
    """gate-run --repo R --out DIR [--dirty]. --inner and --control are internal: the run
    re-enters itself under `lock run` with them (gate_run_locked)."""
    usage = "gate-run --repo R --out DIR [--dirty]"
    repo, out = opt(args, "--repo"), opt(args, "--out")
    dirty, inner = flag(args, "--dirty"), flag(args, "--inner")
    job, control = opt(args, "--job"), opt(args, "--control")
    no_rest(args)
    if not repo or not out or (inner and not (job and control)) or (not inner and (job or control)):
        raise Usage(usage)
    project_dir(repo)
    prof, top, out, runner = gate_setup(repo, out, dirty)
    if inner:
        return gate_run_job(prof, repo, top, out, runner, job, control)
    job = f"j-{datetime.now(timezone.utc):%Y%m%d-%H%M%S}-{os.urandom(2).hex()}"
    res = prof.get("gate_resources") or []
    if res:
        return gate_run_locked(repo, out, dirty, job, res)
    return gate_run_job(prof, repo, top, out, runner, job, None)


def gate_run_locked(repo, out, dirty, job, res):
    """Re-enter gate-run under `lock run <gate_resources>`, so the record is written while the
    locks are held and lock run's release covers every exit. A stop request (SIGINT, SIGTERM,
    SIGHUP, Ctrl-Break) reaches the inner run as a file in `control`, never as a signal: on Windows lock run would
    end it with TerminateProcess, and on POSIX kill it after 10 s, before it wrote the record. The inner run's stdout is printed
    after lock run has exited, so the gate's last line stays the last line even with 2>&1."""
    me = str(pathlib.Path(__file__).resolve())
    control = tempfile.mkdtemp(prefix="lipok-gate-run-")
    stop_file, started = os.path.join(control, "stop"), os.path.join(control, "started")
    inner = [sys.executable, "-I", me, "gate-run", "--repo", repo, "--out", out, "--inner",
             "--job", job, "--control", control] + (["--dirty"] if dirty else [])
    cmd = [sys.executable, "-I", me, "lock", "run", ",".join(res), "--holder", f"gate-run/{job}",
           "--repo", repo, "--"] + inner
    stop = [0]
    old = gate_stop_signals(stop)
    told = terminated = False
    try:
        with open(os.path.join(control, "stdout"), "wb") as so:
            # lock run and the inner run get no terminal or console signal: a new session on
            # POSIX; on Windows a new process group without the caller's console
            # (CREATE_NEW_PROCESS_GROUP | CREATE_NO_WINDOW), so a Ctrl-C or Ctrl-Break typed or
            # sent to the console cannot reach them. Every stop request comes through this run.
            if os.name == "nt":
                p = subprocess.Popen(cmd, stdout=so, creationflags=0x200 | 0x08000000)
            else:
                p = subprocess.Popen(cmd, stdout=so, start_new_session=True)
        while True:
            try:
                rc = p.wait(timeout=0.2)
                break
            except subprocess.TimeoutExpired:
                if stop[0] and not told:
                    told = True
                    pathlib.Path(stop_file).write_text("stop\n", encoding="utf-8")
                    if not os.path.exists(started):   # still waiting for a lock: end the wait
                        # Windows: TerminateProcess on lock run alone. An inner run that started
                        # meanwhile is its own process: it reads the stop file and still writes
                        # the record, and the lock names it (child_pid) until it exits.
                        # POSIX: SIGTERM, which lock run passes on to an inner run as SIGTERM.
                        p.terminate()
                        terminated = True
        sys.stdout.flush()
        with open(os.path.join(control, "stdout"), "rb") as f:
            sys.stdout.buffer.write(f.read())
        sys.stdout.flush()
    finally:
        gate_restore_signals(old)
        # On Windows an inner run that started just as lock run was terminated still needs the
        # stop file; that folder is left in TEMP. On POSIX lock run passes the SIGTERM on.
        if not (terminated and os.name == "nt"):
            shutil.rmtree(control, ignore_errors=True)
    try:
        record = read_json(pathlib.Path(out) / GATE_RECORD)
    except (OSError, Broken):
        record = None
    if not isinstance(record, dict) or record.get("job") != job:
        print(f"GATE-RUN no record from job {job} (lock run exit {rc})")
        return 4
    return 0 if rc == 0 and record.get("verdict") == "PASS" else 4


def gate_run_job(prof, repo, top, out, runner, job, control):
    """Run the gate once as job `job` and write gate.txt and gate-result.json into `out`."""
    stop = [0]
    old = gate_stop_signals(stop)
    try:
        stop_file = None
        if control:
            stop_file = os.path.join(control, "stop")
            pathlib.Path(control, "started").write_text("started\n", encoding="utf-8")

        def stopped():
            return bool(stop[0]) or (stop_file is not None and os.path.exists(stop_file))
        head = gate_git(top, "rev-parse", "HEAD")
        before = runner._tree_state(top)   # gate_setup has refused a dirty tree without --dirty
        kept = {k: v for k, v in runner._tree_manifest(top) if k in ("index", "diff")}
        env = gate_env(prof, top)
        cmd = prof["gate"]
        config = {"cmd": cmd, "sha256": gate_config_sha256(cmd, top)}
        if stopped():
            print(f"GATE-RUN stopped before the gate started (job {job}); no record")
            return 4
        os.makedirs(out, exist_ok=True)
        output = os.path.join(out, GATE_OUTPUT)
        argv = gate_words(cmd, out)
        if os.name == "nt":   # CreateProcess searches System32 before PATH (bash there is WSL's)
            argv[0] = gate_program(argv[0], top)
        limit = prof.get("gate_timeout_min")
        deadline = None if limit is None else time.monotonic() + float(limit) * 60
        started, handle, code, was_stopped, timed_out = now(), None, None, False, False
        try:
            try:
                handle = runner.spawn(argv, top, None, None, job=job, output=output)
            except OSError as e:
                print(f"GATE-RUN the gate could not start: {e}", file=sys.stderr)
            while handle is not None:
                code = runner.wait(handle, 0.2)
                if code is not None:
                    was_stopped = stopped()   # the gate may die of the same event first
                    break
                if stopped() or (deadline is not None and time.monotonic() >= deadline):
                    was_stopped = stopped()
                    timed_out = not was_stopped
                    runner.kill_tree(handle)
                    code = runner.wait(handle)
                    break
        finally:
            if handle is not None:
                runner.kill_tree(handle)   # descendants that outlived the root; idempotent
            # The runner's cleanup plus the profile's gate_cleanup commands, run from the
            # worktree's top folder as the gate was. Each command is time-boxed by the runner and
            # reported on stderr; gate.txt is not touched, the tree after the run is read after
            # them, and nothing raised here stops the record or the release of the locks.
            try:
                here = os.getcwd()
            except OSError:   # the gate removed the folder gate-run started in
                here = top
            try:
                os.chdir(top)
                lines = runner.cleanup({"id": job, "cleanup": gate_cleanup_commands(prof, job, top)})
            except Exception as e:
                lines = [f"FAILED cleanup: {type(e).__name__}: {e}"]
            try:
                os.chdir(here)
            except OSError:
                pass
            for line in lines:
                print(f"CLEANUP {line}", file=sys.stderr)
        ended = now()
        try:
            after = runner._tree_state(top)
            changed = (gate_git(top, "rev-parse", "HEAD") != head
                       or {k: v for k, v in runner._tree_manifest(top) if k in ("index", "diff")} != kept)
        except (subprocess.CalledProcessError, Refused, OSError) as e:
            print(f"GATE-RUN cannot read the tree after the run: {e}", file=sys.stderr)
            after, changed = "error", True   # the gate broke the repository: INVALID
        if not os.path.exists(output):
            pathlib.Path(output).write_bytes(b"")
        data = pathlib.Path(output).read_bytes()
        lines = [l.strip() for l in data.decode("utf-8", "replace").splitlines() if l.strip()]
        last = lines[-1] if lines else ""
        verdict = gate_verdict(was_stopped, timed_out, changed, code, last)
        record = {
            "schema": runner.GATE_RESULT_SCHEMA, "job": job, "repo": repo, "job_name": "gate",
            "sha": head, "tree": {"before": before, "after": after}, "config": config, "env": env,
            "exit_code": code, "last_line": last, "verdict": verdict, "started": started,
            "ended": ended, "output": GATE_OUTPUT, "output_sha256": hashlib.sha256(data).hexdigest(),
        }
        bad = gate_record_problems(record, runner.GATE_RESULT_FIELDS)
        if bad or verdict not in runner.GATE_RESULT_VERDICTS:
            raise Broken(f"ERROR the record does not match schema {runner.GATE_RESULT_SCHEMA}: "
                         f"{', '.join(bad) or verdict}")
        path = pathlib.Path(out) / GATE_RECORD
        write_atomic(path, json.dumps(record, ensure_ascii=False, indent=2) + "\n")
        record_gate(repo, verdict, head, job)   # before the lines below: the gate's line stays last
        print(f"GATE-RUN {verdict} exit={code} sha={head} job={job} record={show_path(path)}")
        print(last)
        return 0 if verdict == "PASS" else 4
    finally:
        gate_restore_signals(old)


def record_gate(repo, verdict, sha, job):
    """gate.passed or gate.failed (verdict, sha; key gate:<job>) in the log of the repository's
    active task; nothing when it has none (a gate run outside a task)."""
    try:
        t = active_task(repo)
    except NotFound:   # `active` names a task folder that is gone: no task to record in
        return
    except Exception as e:   # the gate's own result stands
        state_warn("gate-run", e)
        return
    if t is not None:
        record(state_log(t, "worker", "gate-run"), "gate", lambda log: log.emit(
            "gate.passed" if verdict == "PASS" else "gate.failed", f"gate:{job}", verdict=verdict, sha=sha))


# ---------------------------------------------------------------- plan: the live plan's commands
# show and next only read: plan.json when it is current (snapshot_plan, without loading the
# engine), else lipok_state.current_plan, which takes no lock and writes nothing. add, set and
# import write through lipok_state; for them an engine refusal is the result (REFUSED, exit 4).

PLAN_TASK_RE = re.compile(r"t[1-9][0-9]*")
PLAN_ID_RE = re.compile(r"[1-9][0-9]*(?:\.[1-9][0-9]*)*")
PLAN_CHUNK_RE = re.compile(r"K[0-9]+")
PLAN_ROLES = ("manager", "worker", "executor", "user")
PLAN_SET_OWN = ("working", "blocked", "decision", "dropped")   # what no other command sets
PLAN_SET_OTHERS = {"handed_out": "handed_out is set by chunk", "ready": "ready is set by verify-pr --lane",
                   "merged": "merged is set by book", "pending": "there is no return to pending"}
PLAN_STATUSES = ("merged", "ready", "working", "handed_out", "pending", "blocked", "decision", "dropped")
PLAN_LOG_WINDOW = 64   # bytes before the offset whose hash plan.json's log.tail holds (schema.md)


def id_sort(item_id):
    return tuple(int(p) for p in item_id.split("."))


def plan_task(args):
    """(repo, task folder) for --repo R [--task t<n>]: that task, else the active one."""
    repo, task = opt(args, "--repo"), opt(args, "--task")
    pdir = project_dir(repo)
    if task is None:
        return repo, need_active(repo)
    if not PLAN_TASK_RE.fullmatch(task):
        raise Usage(f"--task must be t<n>, got {task!r}")
    t = pdir / "tasks" / task
    if not (t / "task.json").is_file():
        raise NotFound(f"NO TASK {task} {show_path(t)}")
    return repo, t


def snapshot_plan(tdir):
    """plan.json of the task in `tdir` when it is current, read without the engine; None when it
    is not, or cannot be told (the caller then asks lipok_state.current_plan). Current, by the
    rules of docs/state/schema.md ("From the offset"): the canonical text its seal (log.plan)
    names, of this task, replayed by rules 1, at a position in segment 0 (a log not sealed yet:
    a later segment is left to the engine), whose events.jsonl ends at log.offset and whose 64
    bytes before it hash to log.tail."""
    try:
        raw = (tdir / "plan.json").read_bytes()
        plan = json.loads(raw.decode("utf-8"))
    except (OSError, ValueError):
        return None
    log = plan.get("log") if isinstance(plan, dict) else None
    if (not isinstance(log, dict) or plan.get("schema") != 1 or type(plan.get("schema")) is not int
            or plan.get("task") != tdir.name or not isinstance(plan.get("items"), list)
            or log.get("segment") != 0 or "base" in log or log.get("rules") != 1):
        return None
    seal, off = log.get("plan"), log.get("offset")
    if not (isinstance(seal, str) and re.fullmatch(r"[0-9a-f]{64}", seal)) or type(off) is not int or off < 0:
        return None
    hole = b'"plan": "' + b"0" * 64 + b'"'
    if hashlib.sha256(raw.replace(f'"plan": "{seal}"'.encode("ascii"), hole, 1)).hexdigest() != seal:
        return None
    try:
        with open(tdir / "events.jsonl", "rb") as f:
            if os.fstat(f.fileno()).st_size != off:
                return None
            f.seek(max(0, off - PLAN_LOG_WINDOW))
            tail = f.read(min(off, PLAN_LOG_WINDOW))
    except FileNotFoundError:
        if off:
            return None
        tail = b""
    except OSError:
        return None
    return plan if hashlib.sha256(tail).hexdigest() == log.get("tail") else None


def read_plan(repo, tdir):
    """The task's plan for a reader: snapshot_plan, else lipok_state.current_plan (no lock, no
    write). NotFound (NO PLAN, exit 3) when the task has no imported plan: a task of Lipok 1.1.0
    not migrated yet, or one whose log holds no plan.imported."""
    plan = snapshot_plan(tdir)
    if plan is None:
        try:
            st = load_state()
        except Exception as e:
            raise Broken(f"ERROR cannot load lipok_state.py: {type(e).__name__}: {e}")
        plan = st.current_plan(repo, tdir.name, tdir.parent.parent.parent.parent)[0]
    if plan.get("imported_at") is None and not plan.get("items"):
        raise NotFound(f"NO PLAN {tdir.name}: no plan imported yet; run `plan import`")
    return plan


def plan_version(tdir):
    try:
        v = read_json(tdir / "task.json").get("plan_version")
    except (OSError, Broken, AttributeError):
        return None
    return v if type(v) is int else None


def plan_counts(items):
    out = {s: 0 for s in PLAN_STATUSES}
    for it in items:
        out[it.get("status")] = out.get(it.get("status"), 0) + 1
    return out


def plan_text(it, depth):
    extra = []
    if it.get("chunk"):
        extra.append(it["chunk"] + (f" L{it['lane']}" if it.get("lane") else ""))
    if it.get("pr"):
        extra.append(f"PR #{it['pr']}")
    if it.get("deps"):
        extra.append("deps " + ",".join(it["deps"]))
    return f"{'  ' * depth}{it['id']} {it['status']} {it['title']}" + (f" ({'; '.join(extra)})" if extra else "")


def plan_json(obj):
    return json.dumps(obj, ensure_ascii=False, separators=(",", ":"))


def plan_show(args):
    repo, tdir = plan_task(args)
    item_id, chunk, as_json = opt(args, "--item"), opt(args, "--chunk"), flag(args, "--json")
    no_rest(args)
    if item_id is not None and chunk is not None:
        raise Usage("plan show takes --item or --chunk, not both")
    if item_id is not None and not PLAN_ID_RE.fullmatch(item_id):
        raise Usage(f"--item must be an id like 3 or 3.2, got {item_id!r}")
    if chunk is not None and not PLAN_CHUNK_RE.fullmatch(chunk):
        raise Usage(f"--chunk must be K<n>, got {chunk!r}")
    plan = read_plan(repo, tdir)
    items = sorted((i for i in plan["items"] if isinstance(i, dict)), key=lambda i: id_sort(i["id"]))
    by_id = {i["id"]: i for i in items}
    out = {"task": tdir.name, "plan_version": plan_version(tdir)}
    chain = []
    if item_id is not None:
        if item_id not in by_id:
            raise NotFound(f"NO ITEM {item_id} in {tdir.name}")
        cur = by_id[item_id]["parent"]
        while cur is not None and cur in by_id:
            chain.insert(0, by_id[cur])
            cur = by_id[cur]["parent"]
        items = [i for i in items if i["id"] == item_id or i["id"].startswith(item_id + ".")]
        out.update(scope="item", item=item_id, chain=chain)
    elif chunk is not None:
        entry = (plan.get("chunks") or {}).get(chunk)
        items = [i for i in items if i.get("chunk") == chunk]
        if entry is None and not items:
            raise NotFound(f"NO CHUNK {chunk} in {tdir.name}")
        out.update(scope="chunk", chunk=dict(entry or {}, id=chunk) if entry is not None else {"id": chunk})
    else:
        out.update(scope="all", chunks=plan.get("chunks") or {})
    shown = {x["id"] for x in items + chain}
    synth = [i for i in (plan.get("writer") or {}).get("synthesized") or () if i in shown]
    counts = plan_counts(items)
    out.update(items=items, progress=dict(counts, items=len(items)), synthesized=sorted(synth, key=id_sort))
    if as_json:
        print(plan_json(out))
        return 0
    if chunk is not None:   # "lane - -": a chunk its items name that was never handed out
        print(f"CHUNK {chunk} lane {out['chunk'].get('lane') or '-'} {out['chunk'].get('status') or '-'}")
    base = item_id.count(".") - len(chain) if item_id is not None else 0
    for it in chain + items:
        print(plan_text(it, max(0, it["id"].count(".") - base)))
    scope = {"all": "all", "item": f"item={item_id}", "chunk": f"chunk={chunk}"}[out["scope"]]
    print(f"PLAN {tdir.name} {scope} items={len(items)} "
          + " ".join(f"{s}={counts[s]}" for s in PLAN_STATUSES)
          + f" version={out['plan_version'] if out['plan_version'] is not None else '-'}")
    return 0


def plan_next(args):
    """Items not started whose deps are all merged: pending, every dep of it and of each of its
    parents merged, and no child that is not final (a parent's children are the work; they are
    listed instead, when they qualify)."""
    repo, tdir = plan_task(args)
    as_json = flag(args, "--json")
    no_rest(args)
    plan = read_plan(repo, tdir)
    items = sorted((i for i in plan["items"] if isinstance(i, dict)), key=lambda i: id_sort(i["id"]))
    by_id = {i["id"]: i for i in items}
    live_parents = {i["parent"] for i in items if i["status"] not in ("merged", "dropped")}

    def deps_merged(it):
        while it is not None:
            if any(by_id.get(d, {}).get("status") != "merged" for d in it.get("deps") or ()):
                return False
            it = by_id.get(it["parent"]) if it["parent"] is not None else None
        return True

    nxt = [i for i in items if i["status"] == "pending" and i["id"] not in live_parents and deps_merged(i)]
    if as_json:
        print(plan_json({"task": tdir.name, "next": nxt}))
        return 0
    for it in nxt:
        print(plan_text(it, 0))
    print(f"NEXT {tdir.name} {len(nxt)}" + (": " + " ".join(i["id"] for i in nxt) if nxt else ""))
    return 0


def plan_writer(args):
    """(repo, task folder, engine, home, role, session) for add, set and import."""
    role, session = opt(args, "--role", "manager"), opt(args, "--session")
    if role not in PLAN_ROLES:
        raise Usage(f"--role must be one of {', '.join(PLAN_ROLES)}, got {role!r}")
    repo, tdir = plan_task(args)
    try:
        st = load_state()
    except Exception as e:
        raise Broken(f"ERROR cannot load lipok_state.py: {type(e).__name__}: {e}")
    return repo, tdir, st, tdir.parent.parent.parent.parent, role, session


def plan_refused(e):
    return Refused(" ".join(f"REFUSED {e.reason}: {e.detail}".split()) if e.detail else f"REFUSED {e.reason}")


def plan_add_key(parent, title, deps, key):
    """The idempotency key of `plan add`: plan-add:key:<K> for --key K; else built from what the
    command names - the parent, the title and the deps (sorted) - so the same command retried
    finds the item it added, whatever happened in between."""
    if key is not None:
        return f"plan-add:key:{key}"
    text = "\n".join([parent or "-", title, ",".join(sorted(deps, key=id_sort))])
    return f"plan-add:{parent or '-'}:{hashlib.sha256(text.encode('utf-8')).hexdigest()[:32]}"


def added_by_key(st, tdir, key):
    """The item.added record whose key is `key` (the whole log, every segment), or None."""
    recs, _stats = st.read_events(tdir / "events.jsonl")
    for r in recs:
        if r.get("event") == "item.added" and r.get("key") == key and r.get("task") == tdir.name:
            return r
    return None


def plan_add(args):
    parent, deps_s, key = opt(args, "--parent"), opt(args, "--deps", ""), opt(args, "--key")
    if parent is None:
        raise Usage('plan add --parent <id|-> "title" [--deps a,b] [--key K]')
    if parent != "-" and not PLAN_ID_RE.fullmatch(parent):
        raise Usage(f"--parent must be an id or - (the top level), got {parent!r}")
    deps = list(dict.fromkeys(d for d in deps_s.split(",") if d)) if deps_s else []
    bad = [d for d in deps if not PLAN_ID_RE.fullmatch(d)]
    if bad:
        raise Usage(f"--deps must be ids, comma-separated, got {bad[0]!r}")
    if key is not None and not re.fullmatch(r"[\x21-\x7e]{1,180}", key):
        raise Usage(f"--key must be 1-180 printable ASCII characters without spaces, got {key!r}")
    repo, tdir, st, home, role, session = plan_writer(args)
    if len(args) != 1:
        raise Usage('plan add --parent <id|-> "title" [--deps a,b] [--key K]')
    title = args[0]
    parent = None if parent == "-" else parent
    read_plan(repo, tdir)   # NO PLAN before anything is written
    k = plan_add_key(parent, title, deps, key)
    try:
        new = st.add(repo, tdir.name, parent, title, deps, session=session, role=role, home=home, key=k)
    except st.Refused as e:
        raise plan_refused(e)
    if new == st.DUPLICATE:
        rec = added_by_key(st, tdir, k)
        if rec is None:
            raise Refused(f"REFUSED key taken: {k} is not an item.added's key")
        old = rec.get("id")
        if (rec.get("title"), rec.get("parent"), sorted(rec.get("deps") or (), key=id_sort)) \
                != (title, parent, sorted(deps, key=id_sort)):   # a --key used for another item
            raise Refused(f"REFUSED key taken: {k} added {old} {rec.get('title')!r}")
        item = next((i for i in read_plan(repo, tdir)["items"] if i.get("id") == old), {})
        final = item.get("status") in ("merged", "dropped")
        # the line a run that stopped after the add did not write; one that is there: nothing
        if not final and line_task(repo, tdir, st, old, parent, title):
            render_task(repo, tdir, st)
        print(f"ALREADY ADDED {old}" + (f" ({item['status']}: give --key to add it again)" if final else ""))
        return 0
    line_task(repo, tdir, st, new, parent, title)
    render_task(repo, tdir, st)
    print(f"ADDED {new} version={plan_version(tdir) or '-'}")
    return 0


def plan_set(args):
    repo, tdir, st, home, role, session = plan_writer(args)
    if len(args) != 2:
        raise Usage(f"plan set <id> <{'|'.join(PLAN_SET_OWN)}>")
    item_id, status = args
    if not PLAN_ID_RE.fullmatch(item_id):
        raise Usage(f"plan set: an id like 3 or 3.2, got {item_id!r}")
    if status in PLAN_SET_OTHERS:
        raise Refused(f"REFUSED not plan set's: {PLAN_SET_OTHERS[status]}")
    if status not in PLAN_SET_OWN:
        raise Usage(f"plan set: status must be one of {', '.join(PLAN_SET_OWN)}, got {status!r}")
    plan = read_plan(repo, tdir)
    item = next((i for i in plan["items"] if isinstance(i, dict) and i.get("id") == item_id), None)
    if item is None:
        raise NotFound(f"NO ITEM {item_id} in {tdir.name}")
    synth = (plan.get("writer") or {}).get("synthesized") or ()
    if item.get("status") == status and item_id not in synth:   # a retry: nothing recorded
        print(f"ALREADY {status.upper()} {item_id}")
        return 0
    try:   # the key names the log as this command read it: two runs at once record it once
        rec = st.set_status(repo, tdir.name, item_id, status, session=session, role=role, home=home,
                      key=f"plan-set:{item_id}:{status}:{plan.get('events')}")
    except st.Refused as e:
        raise plan_refused(e)
    if status == "dropped" and "." in item_id:   # perhaps the last open item of a stage
        record(state_log(tdir, role, "plan set"), "item.merged", record_parents, [item_id])
    render_task(repo, tdir, st)
    print(f"ALREADY {status.upper()} {item_id}" if rec == st.DUPLICATE else f"SET {item_id} {status}")
    return 0


def plan_import(args):
    """Import the task's checklist (--plan FILE, else the plan task.json names) into a log that
    has none, or migrate a task of Lipok 1.1.0 (no plan.imported yet): a migration finishes one
    that died. Run again it records nothing: ALREADY IMPORTED."""
    checklist = opt(args, "--plan")
    repo, tdir, st, home, role, session = plan_writer(args)
    no_rest(args)
    if checklist is not None:
        checklist = show_path(os.path.abspath(os.path.expanduser(checklist)))
        if not pathlib.Path(checklist).is_file():
            raise NotFound(f"NO FILE {checklist}")
    task = tdir.name
    try:
        plan = st.current_plan(repo, task, home)[0]
        w = plan.get("writer") or {}
        keys = set(plan.get("keys") or ())
        src = w.get("imported_source")
        # a migration that found no plan imported none: --plan FILE still imports one
        if src is not None or (f"migrate:plan.imported:{task}" in keys and checklist is None):
            if (checklist is not None and src is not None
                    and os.path.normcase(pathlib.Path(checklist).name) != os.path.normcase(src)):
                raise Refused(f"REFUSED already imported: {task} imported {src}")
            print(f"ALREADY IMPORTED {task} {src if src is not None else '(migrated)'}")
            return 0
        if plan.get("imported_at") is None and (not w.get("unfinished_import")
                                                or any(k.startswith("migrate:") for k in keys)):
            n = st.migrate(repo, task, session=session, role=role, home=home, checklist=checklist)[1]
            plan = st.current_plan(repo, task, home)[0]
            render_task(repo, tdir, st)
            print(f"MIGRATED {task} {n} records, {len(plan.get('items') or ())} items")
            return 0
        if checklist is None:
            data = read_json(tdir / "task.json")
            named = data.get("plan") if isinstance(data, dict) else None
            if not isinstance(named, str) or not named:
                raise Refused(f"REFUSED no plan: {task} names no plan file; give --plan FILE")
            if not pathlib.Path(named).is_absolute() or not pathlib.Path(named).is_file():
                raise Refused(f"REFUSED no plan: task.json names {named!r}, not an absolute path to "
                              f"a file; give --plan FILE")
            checklist = named
        plan = st.import_plan(repo, task, checklist, session=session, role=role, home=home)
    except st.Refused as e:
        raise plan_refused(e)
    print(f"IMPORTED {task} {len(plan.get('items') or ())} items from {pathlib.Path(checklist).name}")
    return 0


# ---------------------------------------------------------------- marks ("marks rules")

MARK_OF = {"pending": " ", "handed_out": "~", "working": "~", "blocked": "~", "decision": "~",
           "ready": ">", "merged": "x"}   # dropped, or a status not listed: the mark is kept
MARK_CONTEXT = 50   # lines above an item line its edit may take to be one place in the file


class MarksSkip(Exception):
    """No marks rendered. kind: "noplan" (no plan.json), "none" (no checklist was imported),
    "missing" (the checklist is not where task.json says), "unreadable", "refused"."""

    def __init__(self, kind, text):
        super().__init__(text)
        self.kind, self.text = kind, text


def read_bytes(path):
    """The file's bytes; a read Windows refuses for an instant (a replace under way) is retried."""
    for i in range(100):
        try:
            return pathlib.Path(path).read_bytes()
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


def marks_checklist(tdir, plan):
    """The checklist of the task in `tdir`: the absolute path task.json names, when its base name
    is the source the task's import read (plan.json writer.imported_source)."""
    source = (plan.get("writer") or {}).get("imported_source")
    if not isinstance(source, str) or source.startswith("briefs ("):   # a migration without one
        raise MarksSkip("none", f"{tdir.name} imported no checklist")
    try:
        named = read_json(tdir / "task.json").get("plan")
    except (OSError, Broken, AttributeError) as e:
        raise MarksSkip("unreadable", f"{show_path(tdir / 'task.json')}: {e}")
    if named in (None, ""):   # imported by plan import --plan FILE: no path kept to render to
        raise MarksSkip("none", f"{tdir.name} names no plan file")
    if not isinstance(named, str) or not os.path.isabs(named) \
            or os.path.normcase(pathlib.Path(named).name) != os.path.normcase(source):
        raise MarksSkip("missing", f"task.json names {named!r}, not the absolute path of the "
                                   f"imported {source}")
    return pathlib.Path(named)


def load_crlf():
    """crlf-replace.py beside this file, loaded only when a mark is to change."""
    return load_beside("crlf_replace", "crlf-replace.py")


def marks_edits(st, text, plan):
    """(edits, the text they give, set, kept, left) for checklist `text`: one crlf-replace edit
    per line whose mark is not its item's (MARK_OF), `left` the line numbers whose title is not
    their item's, or whose edit could not be made one place in the file. An id read from the
    line's own number is the line's; any other id is a position (the next free one under its
    parent, or the whole checklist read in file order), so once a line does not match its item
    (one added, removed or edited above it), every later line without its own number is left
    too: its title may repeat ("Tests" under each item) under an id that has moved."""
    try:
        entries = st.parse_checklist(text[1:] if text.startswith("\ufeff") else text)
    except st.Refused as e:
        raise MarksSkip("refused", f"{e.reason}: {e.detail}" if e.detail else e.reason)
    items = {i.get("id"): i for i in plan.get("items") or () if isinstance(i, dict)}
    lines = text.split("\n")   # as parse_checklist splits it: its "line" numbers count these
    starts, pos = [], 0
    for line in lines:
        starts.append(pos)
        pos += len(line) + 1
    bare = lambda s: s[:-1] if s.endswith("\r") else s
    cur, edits, done, kept, left, shifted = text, [], 0, 0, [], False
    for e in entries:
        if e.get("line") is None:   # a made-up parent: no line of the checklist
            continue
        n, it = e["line"] - 1, items.get(e["id"])
        num = st.NUMBER_RE.fullmatch(st.ITEM_LINE_RE.fullmatch(bare(lines[n])).group(3))
        own = num is not None and num.group(1) == e["id"] and bool(num.group(2) or "." in num.group(1))
        if it is None or it.get("title") != e["title"] or (shifted and not own):
            shifted = True
            left.append(e["line"])
            continue
        want = MARK_OF.get(it.get("status"))
        if want is None or e["mark"] == want or (want == "x" and e["mark"] == "X"):
            kept += 1
            continue
        at = st.ITEM_LINE_RE.fullmatch(bare(lines[n])).start(2)
        crlf, edit = load_crlf(), None
        for k in range(min(n, MARK_CONTEXT) + 1):
            old = "\n".join(bare(x) for x in lines[n - k:n + 1])
            i, _form, total = crlf.find_once(cur, old)
            if total == 1 and i == starts[n - k]:
                cut = len(old) - len(bare(lines[n])) + at
                edit = {"old": old, "new": old[:cut] + want + old[cut + 1:]}
                break
            if total <= 1:   # found nowhere else, or not here (line ends differ in the context)
                break
        if edit is None:
            left.append(e["line"])
            continue
        edits.append(edit)
        lines[n] = lines[n][:at] + want + lines[n][at + 1:]
        cur = cur[:starts[n] + at] + want + cur[starts[n] + at + 1:]
        done += 1
    return edits, cur, done, kept, left


def checklist_read(repo, tdir, st):
    """(plan, checklist path, its bytes, its text) of the task in `tdir`: the plan is plan.json
    when current (snapshot_plan), else lipok_state.current_plan (no lock, no write). MarksSkip
    when there is no checklist to read."""
    plan = snapshot_plan(tdir)
    if plan is None:
        plan = st.current_plan(repo, tdir.name, tdir.parent.parent.parent.parent)[0]
    path = marks_checklist(tdir, plan)
    try:
        raw = read_bytes(path)
        return plan, path, raw, raw.decode("utf-8")
    except FileNotFoundError:
        raise MarksSkip("missing", f"no checklist {show_path(path)}")
    except (OSError, UnicodeDecodeError) as e:
        raise MarksSkip("unreadable", f"{show_path(path)}: {type(e).__name__}: {e}")


def render_marks(repo, tdir, st):
    """Set the marks of the checklist of the task in `tdir` from its plan ("marks rules"):
    (file name, set, kept, the STATE text naming the lines left, or None). The plan is
    plan.json when current (snapshot_plan), else lipok_state.current_plan (no lock, no write).
    MarksSkip when nothing can be rendered."""
    if not (tdir / "plan.json").is_file():
        raise MarksSkip("noplan", f"{tdir.name} has no plan.json")
    with file_lock(tdir / "marks"):
        for _ in range(3):
            plan, path, raw, text = checklist_read(repo, tdir, st)
            edits, want, done, kept, left = marks_edits(st, text, plan)
            said = (f"{path.name} lines left as they are: {', '.join(map(str, left))}"
                    if left else None)
            if not edits:
                return path.name, 0, kept, len(left), said
            crlf = load_crlf()
            new, err = crlf.apply_edits(text, edits)
            if err is not None or new != want:   # never: only the marks may change
                raise MarksSkip("refused", f"{path.name}: the edits do not give the marks ({err})")
            if not os.access(path, os.W_OK):   # the user's read-only file stays as it is
                raise MarksSkip("refused", f"{path.name} is read-only")
            if read_bytes(path) != raw:   # edited while it was read: read and render again
                continue
            crlf.write_atomic(os.path.realpath(path), new.encode("utf-8"), keep_mode=True, retries=100)
            return path.name, done, kept, len(left), said
    raise MarksSkip("refused", f"{path.name} kept changing while its marks were rendered")


def line_with(st, text, item_id, parent, title, plan):
    """(checklist `text` with the line of item `item_id`, None) - the line `plan add` writes
    ("checklist line" in the usage); (None, None) when an item line of that id and title is
    there already; (None, the reason) when no line can be added that reads back as the item.
    The line goes after the last line of the parent's sub-items whose ids are lower (the
    parent's own line when it has none; for a top-level item the last item of the section;
    under the heading of a section with no item line), and after the lines that follow it
    with no checkbox, not blank and indented deeper than the new line (notes, of that line or
    of its parents). It copies the nearest sibling line up to the title (indent, bullet,
    spacing) with the mark [ ] - the parent's, its indent two spaces deeper, when it has no
    sibling line - and the sibling's numbering when the sibling's title starts with one
    ("<id><its . ) : or nothing> title"), else the title alone; with no sibling, "3.3 title"
    under a parent and "4. title" at the top. The text is kept whole: the line takes the line
    end of the line it follows (after a last line without one, that line gets the line end of
    the line above it, and the new line has none), a BOM and every other byte stay. Nothing is
    written when the parent's line or a line under it is not its item's in `plan` (its title
    edited, or ids moved by a line added by hand): the line would land under another item.
    Read back through parse_checklist, every other line must keep its id, title and mark and the new line must
    be the item, title as given: else the other form (numbered or not) is tried, then none
    (lipok_state.Refused propagates: a checklist that does not parse)."""
    body = text[1:] if text.startswith("\ufeff") else text
    entries = st.parse_checklist(body)
    same = next((e for e in entries if e["id"] == item_id), None)
    if same is not None:
        if same.get("line") is not None and same["title"] == title:
            return None, None
        return None, (f"line {same['line']} reads as {item_id} {same['title']!r}"
                      if same.get("line") is not None else f"{item_id} is a made-up parent")
    lines = text.split("\n")   # as parse_checklist splits it: its "line" numbers count these
    bare = lambda s: s[:-1] if s.endswith("\r") else s
    prefix = f"{parent}." if parent else ""
    child = lambda i: prefix + i[len(prefix):].split(".")[0]   # the child of parent i is under
    under = [e for e in entries if e.get("line") is not None and e["id"].startswith(prefix)
             and e["id"] != parent]
    before = [e for e in under if id_sort(child(e["id"])) < id_sort(item_id)]
    own = next((e for e in entries if e["id"] == parent), None) if parent else None
    # the renderer's rule (marks_edits): a line whose title is not its item's moves every later
    # line whose id is its place, not its own number; the parent's line and those under it, on
    # which the place depends, must be neither
    titles = {i.get("id"): i.get("title") for i in plan.get("items") or () if isinstance(i, dict)}
    moved, shifted = {}, False
    for e in entries:
        if e.get("line") is None:
            continue
        num = st.NUMBER_RE.fullmatch(st.ITEM_LINE_RE.fullmatch(bare(lines[e["line"] - 1])).group(3))
        numbered = num is not None and num.group(1) == e["id"] and bool(num.group(2) or "." in e["id"])
        if titles.get(e["id"]) != e["title"]:
            shifted = True
            if not numbered:
                moved[e["id"]] = e["line"]
        elif shifted and not numbered:
            moved[e["id"]] = e["line"]
    bad = [e for e in ([own] if own is not None and own.get("line") is not None else []) + under
           if e["id"] in moved]
    if bad:
        return None, f"line {bad[0]['line']} is not item {bad[0]['id']}'s"
    sibs = [e for e in under if "." not in e["id"][len(prefix):]]
    sib = ([e for e in sibs if e in before] or sibs or [None])[-1]
    if before:
        at = max(e["line"] for e in before) - 1
    elif own is not None and own.get("line") is not None:
        at = own["line"] - 1
    elif parent is None and not any(e.get("line") is not None for e in entries):
        at = st._progress_start(body.split("\n"))   # no item line: right under the heading
        if at is None:
            return None, "no '## Progress' heading"
    else:
        return None, f"its parent {parent} has no line" if parent else "no line to put it after"
    if sib is not None:
        model = bare(lines[sib["line"] - 1])
        lead = ""
    elif own is not None and own.get("line") is not None:
        model, lead = bare(lines[own["line"] - 1]), "  "
    else:
        model, lead = "- [ ] x", ""
    mm = st.ITEM_LINE_RE.fullmatch(model)
    start = (model[:mm.end(1)] + lead + model[mm.end(1):mm.start(2)] + " "
             + model[mm.start(2) + 1:mm.start(3)])
    width = lambda s: len(s.expandtabs(4)) - len(s.expandtabs(4).lstrip(" \t"))
    # the notes below: deeper than the new line, or than the parent's line when it is the one
    deeper = width(start) if before else width(bare(lines[at]))
    if st.ITEM_LINE_RE.fullmatch(bare(lines[at])):
        while at + 1 < len(lines):
            nxt = bare(lines[at + 1])
            if not nxt.strip() or st.ITEM_LINE_RE.fullmatch(nxt) or width(nxt) <= deeper:
                break
            at += 1
    num = st.NUMBER_RE.fullmatch(mm.group(3)) if sib is not None else None
    if num is not None and (num.group(2) or "." in num.group(1)):
        forms = [f"{item_id}{num.group(2) or ('' if '.' in item_id else '.')} {title}", title]
    elif sib is not None:
        forms = [title, f"{item_id}{'' if '.' in item_id else '.'} {title}"]
    else:
        forms = [f"{item_id}{'' if '.' in item_id else '.'} {title}", title]
    last = at == len(lines) - 1
    above = lines[at] if not last else lines[at - 1] if at > 0 else ""
    eol = "\r\n" if above.endswith("\r") else "\n"
    want = [(e["id"], e["title"], e["mark"]) for e in entries]
    for form in forms:
        new = list(lines)
        if last:   # the file ends on that line without a line end: so it ends on the new one
            new[at] += eol[:-1]
            new.append(start + form)
        else:
            new.insert(at + 1, start + form + eol[:-1])
        out = "\n".join(new)
        try:
            got = st.parse_checklist(out[1:] if out.startswith("\ufeff") else out)
        except st.Refused:
            continue
        mine = [e for e in got if e.get("line") == at + 2]
        if (len(mine) == 1 and (mine[0]["id"], mine[0]["title"]) == (item_id, title)
                and [(e["id"], e["title"], e["mark"]) for e in got if e is not mine[0]] == want):
            return out, None
    return None, "no line form reads back as the item"


def add_line(repo, tdir, st, item_id, parent, title):
    """Write the line of item `item_id` into the checklist of the task in `tdir` (line_with):
    (file name, True when written; False when the line is there already). Like render_marks:
    under <task>/marks.lock, the file read again before the replace and found as it was read
    (else read and done again), replaced atomically keeping its permission bits, a read-only
    file left. MarksSkip when nothing can be written."""
    if not (tdir / "plan.json").is_file():
        raise MarksSkip("noplan", f"{tdir.name} has no plan.json")
    with file_lock(tdir / "marks"):
        for _ in range(3):
            plan, path, raw, text = checklist_read(repo, tdir, st)
            try:
                new, why = line_with(st, text, item_id, parent, title, plan)
            except st.Refused as e:
                raise MarksSkip("refused", f"{e.reason}: {e.detail}" if e.detail else e.reason)
            if why is not None:
                raise MarksSkip("refused", f"{path.name}: no line written for {item_id}: {why}")
            if new is None:
                return path.name, False
            if not os.access(path, os.W_OK):
                raise MarksSkip("refused", f"{path.name} is read-only")
            if read_bytes(path) != raw:
                continue
            load_crlf().write_atomic(os.path.realpath(path), new.encode("utf-8"), keep_mode=True,
                                     retries=100)
            return path.name, True
    raise MarksSkip("refused", f"{path.name} kept changing while the line of {item_id} was written")


def line_task(repo, tdir, st, item_id, parent, title):
    """add_line after `plan add`; never the command's failure: what stops it is one STATE line,
    and no checklist imported is none. True when the line was written."""
    try:
        return add_line(repo, tdir, st, item_id, parent, title)[1]
    except MarksSkip as e:
        if e.kind != "none":
            state_warn("marks", e.text)
    except Exception as e:
        state_warn("marks", e)
    return False


def render_after(log):
    """The marks, after a command recorded through `log` (None: nothing; render_task)."""
    if log is not None:
        render_task(log.repo, log.tdir, log.st)


def render_task(repo, tdir, st):
    """The marks of the task in `tdir` after a command that changed its plan. Never the
    command's failure: what stops them is one STATE line, and no checklist imported is none."""
    try:
        name, _done, _kept, _left, said = render_marks(repo, tdir, st)
    except MarksSkip as e:
        if e.kind != "none":
            state_warn("marks", e.text)
        return
    except Exception as e:
        state_warn("marks", e)
        return
    if said:
        state_warn("marks", said)


def plan_render(args):
    repo, tdir = plan_task(args)
    no_rest(args)
    try:
        st = load_state()
    except Exception as e:
        raise Broken(f"ERROR cannot load lipok_state.py: {type(e).__name__}: {e}")
    try:
        name, done, kept, left, said = render_marks(repo, tdir, st)
    except MarksSkip as e:
        if e.kind == "noplan":
            raise NotFound(f"NO PLAN {tdir.name}: no plan.json; run `plan import`")
        if e.kind in ("none", "missing"):
            raise NotFound(f"NO CHECKLIST {tdir.name}: {e.text}")
        if e.kind == "unreadable":
            raise Broken(f"ERROR {e.text}")
        raise Refused(f"REFUSED {e.text}")
    except st.Refused as e:
        raise plan_refused(e)
    if said:
        state_warn("marks", said)
    print(f"MARKS {tdir.name} {name} set={done} kept={kept} left={left}")
    return 0


PLAN_COMMANDS = {"show": plan_show, "next": plan_next, "add": plan_add, "set": plan_set,
                 "import": plan_import, "render": plan_render}


def cmd_plan(args):
    if not args or args[0] not in PLAN_COMMANDS:
        raise Usage("plan show|next|add|set|import --repo R [--task t<n>] ...")
    return PLAN_COMMANDS[args[0]](args[1:])


COMMANDS = {
    "plan": cmd_plan,
    "usage": cmd_usage, "usage-guard": cmd_usage_guard, "config": cmd_config, "cut-check": cmd_cut_check,
    "profile-set": cmd_profile_set,
    "root": cmd_root, "profile": cmd_profile, "task-new": cmd_task_new,
    "task-active": cmd_task_active, "task-set": cmd_task_set, "task-close": cmd_task_close,
    "item": cmd_item, "bump": cmd_bump, "get": cmd_get, "set": cmd_set, "show": cmd_show,
    "lane-env": cmd_lane_env, "lock": cmd_lock, "chunk": cmd_chunk,
    "verify-pr": cmd_verify_pr, "stall-check": cmd_stall_check, "line": cmd_line,
    "book": cmd_book, "merge": cmd_merge, "required-checks": cmd_required_checks, "gate-run": cmd_gate_run,
}


def main(argv):
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if len(argv) >= 2 and argv[1] == "hub":
        return cmd_hub(list(argv[2:]))
    if len(argv) < 2 or argv[1] not in COMMANDS:
        print(__doc__)
        return 2
    try:
        rc = COMMANDS[argv[1]](list(argv[2:]))
        return rc if type(rc) is int else 0
    except Usage as e:
        print(f"USAGE {e}")
        return 2
    except NotFound as e:
        print(str(e))
        return 3
    except Refused as e:
        print(str(e))
        return 4
    except LaunchHeld as e:
        print(str(e))
        return 5
    except Broken as e:
        print(str(e))
        return 1
    except OSError as e:
        print(f"ERROR {type(e).__name__}: {e}")
        return 1


if __name__ == "__main__":
    sys.exit(main(sys.argv))
