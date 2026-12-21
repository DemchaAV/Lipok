"""lipok_watch.py - one watcher per Manager and task, and the registry of running watchers.
Run with `python -I`.

  python -I lipok_watch.py watch --repo R --task T --session S [--lanes 1,2] [--adopt]
                                 [--resume [--ack N]] [--every S] [--hours H]
                                 [--record-every S] [--once]
  python -I lipok_watch.py arm   (the same options as watch)
  python -I lipok_watch.py list
  python -I lipok_watch.py stop --repo R --task T [--grace S]

(R the repository owner/name, T the task t<n>, S the Manager's session id, under LIPOK_HOME.)

`watch` is meant to run in the background (the harness's run_in_background): it is no daemon and
opens no port. It registers itself, polls its sources every `--every` seconds (default 30, at least 0.1), and
exits on the first poll that finds something the Manager must act on, printing ONE line:

  WATCH <seq> <subject>:<EVENT> <ref> [report=<path>] · <subject>:<EVENT> <ref> ...      exit 0

`<seq>` is the notification's number in the watcher's cursor (below): 0 for the first one of a
Manager session and task, then one more for each, across every watcher process of that session
and task. `<subject>` and `<EVENT>` are letters, digits, `_` and `-` (at most 64 each);
`<subject>` names what changed (`lane<N>`, `pr<N>`), `<EVENT>` what happened, `<ref>` (no space,
no "·", at most 256 characters) an item key or a PR number, and `report=<path>`, when a part
has one, the item report it concerns: the lane-state's report for STALL-LOOP and UNSEEN-*, the
report of the lane-state naming the PR for pr<N> events. The path has a ref's escaping (each run
of white space and "·" becomes one "-") and is left out when longer than 256 characters after
it; the token only rides with its part - [event, ref] is what is compared, so a part whose report
changed is not news. A part without it (the form before the token, and every other event) still
parses, as `parse_batch` reads both. A batch too long for one task-log
record keeps its first parts and ends in `· +<K> more`; the K parts left out are notified in a
later batch (a standing state is reported again by the next poll; an occurrence waits in the
cursor's carry). It also exits, with nothing to act on, as

  WATCH END stopped | WATCH END hours <H> | WATCH END once | WATCH END closed     exit 0

(a stop request or a signal; `--hours` passed, default 12, with no open work; `--once` after one
poll; the task closed - its task.json's status is "closed", read at the start of every poll, a
stat when the file has not changed - so a watcher whose task `lipok.py task-close` closed ends by
itself on its next poll, its record removed, even when the stop task-close sends missed it).
At the `--hours` limit a watch whose task still has open work - a lane that is not idle by
the stall rule's idle test (below), or a PR a lane names that the Manager has not booked - starts
its clock again and goes on (its record and counters are written as before), and asks again when
the next `--hours` have passed: `WATCH END hours` comes only when nothing is open, so it never
wakes a Manager whose lanes still work; nor does it while the usage guard holds the watch (below).
A second token that is not a number marks an end line, never a batch. An error is

  ERROR <named reason>                                                   exit 2

and the duplicate guard's refusal is one: `ERROR duplicate <id> pid=<pid> ...`. Notes for a person
(an adopted or reclaimed record) go to stderr; stdout holds only the one line.

The registry is <LIPOK_HOME>/watchers/<id>.json, one record per running watcher, written with
lipok_state's write_atomic under its file_lock on <LIPOK_HOME>/watchers/registry (the lock file
`registry.lock`): schema 1, id, pid, pid_start (lipok_runner.process_start - the process's
creation time, so a reused PID never passes for the watcher), pid_space, session, project, task,
lanes, started, last_tick, every_s, hours, seq, took_over (the ids of the records it replaced),
rss_bytes, rss_peak_bytes, cpu_s (the watcher's own memory and CPU time, measured with the
standard library: GetProcessMemoryInfo and GetProcessTimes on Windows, /proc/self/statm and
resource.getrusage elsewhere; "n/a" where the facility is missing), counters (ticks, polls,
events, batches, record_writes) and sampling (the machine samples it takes, below). The record is written at start, then at most once per
`--record-every` seconds (default 60, at least 1), and removed by the watcher on every exit it gets to run.

A record is judged by identity, never by name: `live` when its pid runs with the recorded start
time in this pid space, `dead` when the pid is gone or runs with another start time (reused),
`unknown` when it was written in another pid space (another machine or container sharing the
folder), `broken` when the file cannot be read as a record.

Duplicate guard: `watch` refuses to start while a live watcher holds the same project, task and
Manager session (`ERROR duplicate ...`, exit 2); with `--adopt` it stops that watcher (by
identity, as `stop` does) and starts in its place. A dead record is reclaimed: removed, nothing
killed. The record's `seq` is the seq the watcher's next batch gets (from the cursor).

`arm` is the idempotent form, the one command that arms a task's watcher: it watches as `watch`
does (every option the same), unless a live watcher of the same project and task runs - of any
Manager session. Then it starts nothing, touches no cursor (an --ack is not appended: the running
watcher had no pending notification when it started) and prints one line, exit 0:

  WATCH RUNNING <id> pid=<pid> session=<its session>

(a second token that is not a number: an end line, never a batch). The check and the record are
written under the registry's lock, so of two arms at once one starts and the other names it.
`arm --adopt` stops every live watcher of the task by identity and starts in their place; dead
records of the task are reclaimed.

The cursor - nothing is lost between a watcher's exit, the Manager's wake and the re-arm. Each
Manager session and task has one cursor, <LIPOK_HOME>/watchers/<owner>-<repo>.<watcher>.cursor
(`<watcher>` is `<task>.<session>`, or `<task>.h<hash>` for a session id that is not a file name
or is too long), written whole with write_atomic, never removed by a watcher, and written only
by the watcher the duplicate guard registered for that session and task - the registration,
judged by process identity, is the cursor's lock, so a watcher killed mid-write leaves no lock
to wait out (within one pid space: a record from another machine sharing the folder is
`unknown`, neither a rival nor reclaimed, so such sharing is not supported): next_seq, acked (the last acknowledged seq), pending (the notification not
acknowledged yet: seq and batch), notified (the last notified state of each subject: its
[event, ref] pairs), carry (parts a truncated batch or the usage guard's hold left out), usage (only
while the usage guard has something to keep, below), sources (each named source's own
state, e.g. a file source's {path: {size, offset}}) and log (where the watcher stopped reading
the task log: lipok_state.read_events_from's end, tail and segment starts, so it goes on across
segments). Every watcher process of that session and task resumes it:

- On start the watcher reads the task log from that point and takes in its own `watch.notified`
  and `watch.acked` records (a record the cursor missed because the process died before writing
  it). A pending notification is then printed again, the same seq and text, instead of watching
  (while the usage guard holds the watch, once that ends).
- Level-triggered: every poll, the first one at start included, compares what the sources report
  now with `notified`, pair by pair: an [event, ref] a subject reports that is not among its
  notified pairs is in the batch; a pair reported as before is never notified again; a pair (or
  a subject) no longer reported is forgotten, so it is notified when it comes back. A change
  made while no watcher ran is found by the next start. A part's `report=` token is not part
  of its pair. A cursor write made by a poll carries
  the sources' state with it: what they read up to then is delivered or already notified.
- A batch is (1) appended to the task log as `watch.notified` {seq, batch, watcher} with the
  idempotency key `watch:<watcher>:<seq>`, (2) written to the cursor as pending, (3) printed,
  (4) followed by exit 0. A process killed after (1) leaves the record, which the next start
  takes as pending; one killed after (2) leaves pending; one killed after (3) was never
  acknowledged. Each way the next start prints the same notification again, and the log keeps
  one record per seq (emit returns `duplicate` for a key it holds). A source that reads again
  from an older point after such a kill reports what the batch showed once more; those pairs are
  notified already, so only what is new is notified.
- `--resume --ack <seq>` acknowledges and re-arms in one call: after the duplicate guard it
  appends `watch.acked` {seq, watcher} with the key `watch:<watcher>:ack:<seq>`, clears pending,
  then watches. The seq acknowledged last again is a no-op (nothing appended); any other seq is
  `ERROR ack-old <seq>: ...` (below the last acknowledged) or `ERROR ack-unknown <seq>: ...`,
  exit 2, nothing appended. `--resume` alone re-arms without acknowledging (any `watch` resumes
  the cursor; the flag states the intent).
- A broken cursor stops the watcher (`ERROR cursor-broken ...`); removing the file rebuilds it
  from the task log on the next start: seq, acked, pending and every pair any batch showed (the
  first poll forgets those no longer reported); the sources' own state and the carry start over.
  A record carrying the key `watch:<watcher>:<seq>` that is not this watcher's notification (a
  hand edit) stops it as `ERROR seq-taken <seq>: ...`.

Local sources - what `watch` polls, with the GitHub source below (the command line always;
watch(..., sources=None) polls nothing). One source over the task's lanes (--lanes, else every <task>/lanes/<N>/state.md): each
poll stats the files below and reads one only when its size or time changed, a transcript only from
where the last read ended (its path, size and offset go to the cursor with each batch, each
change of what is notified and each clean end); a lane that is quiet
also has its lock holders, the hub ledger and the hub queue read (below). It starts no process on
Windows or Linux (elsewhere lipok_runner's process_start asks `ps` for a lock's or a job's pid).
Per lane, subject `lane<N>`, ref in brackets:

- The worker's transcript, watch-session.sh's events and thresholds: the newest *.jsonl in the
  lane's `worker-dir` (a folder name under LIPOK_PROJECTS_DIR, default ~/.claude/projects, a path
  to one, or the worker's working directory, as lipok.py reads it). A transcript not read before
  is read from its last 4 MiB, its cut first line left out; then only whole lines it gained.
    SESSION-LIMIT / SESSION-ERROR [<stem>@<end of that record>]  the last user/assistant record is an API
        error (a usage limit, or another: rate limit, overload, context) and the transcript has
        been still for 2 minutes;
    SESSION-QUIET [<stem>@<epoch>]  nothing written - the transcript or its subagents'
        (<stem>/subagents/*.jsonl) - for the profile's quiet_window_min (default 20), counted
        from the later of the last write and the time this lane's transcript was first watched
        (kept in the cursor, so a watcher restarted after another lane's batch does not restart
        it; a new transcript or worker starts it again);
    SESSION-GONE [<stem> | <folder>]  the transcript read before vanished, the folder holds no
        other and no file of its name is in any project folder (one there, or a newer one in the
        folder, is followed), or the folder has held no transcript for 30 minutes.
  None of the four while the lane's chunk-status is DONE or DROPPED: the chunk is over, and its
  transcript record is dropped from the cursor, so a later chunk on the lane is watched afresh
  (a transcript that vanished meanwhile is then not SESSION-GONE: the folder's newest is read, and
  a worker that wrote nothing is SESSION-QUIET after the quiet window).
- The stall rule, `lipok.py stall-check`'s (the lane-state is the file state.md's `lane-state`
  names): STALL-LOOP [<item key>; with the lane-state's report=] (the lane-state's attempt past
  max_attempts above loop-ack, or past its planned attempts plus max_attempts - 1), STALL-QUIET
  [<the stamp>] (no progress-line - else last-line, else the lane-state's time - within
  progress_window_h); the profile's progress_window_h and max_attempts, else 3 and 3. Nothing while
  the lane is idle: paused, chunk-status none, DONE, DROPPED, PLAN, DECISION, BLOCKED or PAUSED, or
  pr-status READY (a PR waiting on the merge).
- Not quiet, not stalled: SESSION-QUIET (also nothing while the lane is idle) and STALL-QUIET are
  not reported while a live reason holds - read from disk, nothing written:
  an executor's transcript (subagents/) written within the quiet window;
  the lane-state's `watch` naming a PR watch (the worker waits on its own wait-pr.sh, which writes
  nothing until it exits) while the lane-state file is younger than wait-pr.sh's --hours default
  (12 h; the worker writes that file every turn, so an older one names a watch that has ended -
  so a worker that dies with a PR watch armed is reported as quiet up to 12 h late, unless
  SESSION-GONE, SESSION-LIMIT or SESSION-ERROR tells first);
  while the lane-state names a gate run (gate-run), a <chunk>/work/*/gate-*/gate.txt written
  within the quiet window, or a lock or lock-queue ticket (below) of a holder
  `<repo>:gate-run/<job>` - gate-run under the profile's gate_resources runs as such a lock run;
  the holder does not name the lane, so any gate run of the repository counts, and only while the
  lane-state says gate-run (without gate_resources a gate takes no lock: gate.txt alone tells);
  a lock under <LIPOK_HOME>/locks held for `<repo>:<task>/L<N>/...` whose lock run or command is
  alive by pid and start time (lipok_hub.why_lock); a ticket of such a holder in a lock queue
  (<LIPOK_HOME>/locks/.queue/<res>/: a lock run waiting its turn) whose owner is alive by pid and
  start time (lipok_hub.queue_tickets: liveness as lipok.py's live_tickets judges it; an owner
  that cannot be proven alive does not count; nothing removed) - a wait
  in a queue is live as long as its owner is, with no other bound; a hub
  ledger job whose pid is alive (lipok_hub.ledger_view) and whose output lies in the lane's chunk
  folder; a hub queue entry (a `hub run` waiting for admission) whose `output` lies in the lane's
  chunk folder and that the hub still keeps (lipok_hub.waiter_kept, admission's own drop rule:
  its owner alive by pid and start time, or not provably dead with a heartbeat within
  QUEUE_QUIET_S, 300 s; a waiter rewrites it every 15-30 s) - an entry without `output` (written
  before the field, or a reservation's) is not tied to a lane.
- Lines the Manager has not stamped (each with the lane-state's report=): UNSEEN-READY,
  UNSEEN-DECISION, UNSEEN-BLOCKED [<item key>]
  (the item report's STATUS DECISION or BLOCKED with the lane-state's key - it wins over a
  REVIEWED lane-state, since the worker raises BLOCKED after READY; else the lane-state's
  status REVIEWED, DECISION, BLOCKED), UNSEEN-CHUNK_DONE [<chunk key>] (the chunk's done.md while
  chunk-status is not DONE or DROPPED), reported 10 minutes after the change - the file's time
  when the change is first seen; a DECISION or BLOCKED raised after READY (state.md's pr-status
  READY for the lane-state's PR: the PR waits on the merge) on the first poll that sees it -
  while state.md holds nothing that line leaves: for READY and
  CHUNK_DONE a progress-line from 2 minutes before the change on, pr-status READY or REDIRECTED
  for the lane-state's PR, chunk-status DONE or DROPPED; for DECISION and BLOCKED an open
  decision wait or a chunk-status of the same name. A last-line alone (ALIVE, LANE) answers
  nothing. A line once answered stays answered while the lane shows the same line and key (an
  ANSWERED that closes the wait does not bring it back). A line whose stamp state.md cannot tell
  apart from a later one (a PLAN or MERGED after it, a READY sent again for the same key and PR)
  is taken as stamped.

Events one poll finds wait COALESCE_S (5 s) for others, then go out in one batch; a state already
notified is not notified again while it stands (the cursor's pairs); a state that stops being
reported - a live reason holds a quiet lane back for a while - is forgotten and notified again
when it comes back. Occurrences a poll took during the wait go to the cursor's carry if the
watch ends first. Test-only variables, in seconds, replace the
windows: LIPOK_WATCH_ERROR_STILL_S, LIPOK_WATCH_QUIET_S, LIPOK_WATCH_WAIT_DIR_S,
LIPOK_WATCH_PROGRESS_S, LIPOK_WATCH_UNSEEN_S, LIPOK_WATCH_SEEN_SLACK_S, LIPOK_WATCH_COALESCE_S
(another value is `ERROR usage: ...`). A lane state that exists but cannot be read ends the watch
with `ERROR unreadable <path>: ...`.

The GitHub source - every PR the task's lanes name that the Manager has not booked (state.md's
`pr`, the lane-state's `pr`; none listed in state.md's `booked`), read in ONE `gh api graphql`
call per read ($LIPOK_GH, for tests, replaces gh): each PR's state, merge commit, head and its
check runs and status contexts (statusCheckRollup, the first 100), and the rate limit's state.
No PR, no call. Between reads the last answer is the source's answer (a cache): a read is due
GH_FAST_S (60 s) after the last one while a PR is READY in state.md (a merge is expected; its CI
is reported), GH_SLOW_S (300 s) otherwise, and at once when a lane names a PR the last read did
not hold or a PR became READY since it (unless a backoff holds reads back; a read made before a
PR was READY is never taken as a sight of its CI). A failed read waits the interval times
2^<failures in a row>, at most GH_BACKOFF_MAX_S (900 s), and says the last answer again
meanwhile; the last events, the failures in a row and the time before which no read is made are
kept in the cursor, so a re-arm forgets nothing and keeps a backoff or a rate-limit wait (it
reads at once otherwise: the answer itself is not kept). One call waits at most 8 s (less than
`stop`'s grace; on Windows a gh that leaves a child holding its pipes can hold it longer).
Under 100 points left, the next read waits for the limit's reset (at most an hour). An error on
one PR's part of the answer keeps that PR's last events and the others' new ones. What stops
GitHub from being read is reported, not fatal - the local sources go on - as the standing event
`github:ERROR <reason>`: no-gh (gh cannot be started), auth (gh is not signed in or its token is
refused: said at the first such read), repository-not-found, reads-failing (10 failed reads in a
row, or 30 minutes since the first of them - a read is made when they are up - wait-pr.sh's 10
reads of 3 minutes; a rate-limit failure neither counts nor starts the clock), and profile-unreadable (a READY PR's CI cannot be judged without the profile's
required_checks - wait-pr.sh never reads that as "none" - so its last CI events stand; merges
and closes are still read). profile-unreadable ends with the next read of the profile; the
others end only after a run of good reads - GH_CLEAR_READS (3) in a row, the first of them at
least GH_CLEAR_S (10 minutes) before the last - so an error that flaps (error, good read, error)
stays one standing event, notified once; a failed read (not the rate limit) starts the run
again, and a different
reason meanwhile is a new event. Per PR, subject `pr<N>` (with the report of the lane-state
naming that PR, when one does), wait-pr.sh's events and counting (checks past the first 100
count as running, never as green):

    MERGED [<merge sha> | -]  merged, GH_SETTLE_S (60 s) after the merge (GitHub's mergedAt or
        when first seen, the earlier): a merge the Manager made books it within that time, and
        a booked PR is no longer read. A merge said as "-" (GitHub gave no merge commit yet)
        stays "-" when the sha appears: the same merge, no second wake (the Manager has the
        sha from its own merge and from `lipok.py book`);
    CLOSED [<N>]              closed without a merge;
    NOT-FOUND [<N>]           GitHub has no such PR (the lane names a wrong number);
and for a READY PR only - the worker's own wait-pr.sh answers for its PR until it is READY:
    CI-FAIL [<head, 9>]       every check finished, one or more failed;
    CI-GREEN [<head, 9>]      every check finished, none failed, every required check among
        them - not for the head the item report names (`HEAD:`, the head `verify-pr` checked
        the PR's against) until this watcher has seen that head other than green: that green
        is the Manager's own finding; another head, or no head in the report, is news;
    CI-MISSING [<head, 9>]    nothing failed or runs, but a required check has not registered
        for GH_MISSING_S (20 minutes) on that head.
Latency with the defaults, reads that succeed and the rate limit not low: a CI change or a merge of a READY PR is seen
within GH_FAST_S + one poll + the call + the coalescing (at most about 105 s); of another PR within
GH_SLOW_S + the same. Test-only variables replace these windows: LIPOK_WATCH_GH_FAST_S,
LIPOK_WATCH_GH_SLOW_S, LIPOK_WATCH_GH_BACKOFF_MAX_S, LIPOK_WATCH_GH_SETTLE_S,
LIPOK_WATCH_GH_MISSING_S.

The usage guard (lipok_usage.py, docs/usage-guard/core.md) - while the account that the Manager's
session (`--session`) runs on has a suspension, waking the Manager would spend what is not there, so the
watch HOLDS. A lane suspended on another provider or account holds nothing. Without a config.json and
without a usage/ folder none of this exists: a few stats a poll, lipok_usage.py is not loaded.

- The hold starts and ends only by a file really read: it ends on a gate that has no suspension (the
  Manager's account again, or the one it has moved to), or when the guard is off, which is asked first,
  since a gate on disk outlives the switch. No time ends it, and no file that is missing, broken or
  locked: what was known last stands, held or not. Settings that cannot be used neither end a hold nor,
  since they may have said that the guard is off, start one. The hold is in the cursor (`usage`: held
  {provider, account}), so a re-arm goes on with it.
- While it holds no batch goes out, no `WATCH END hours` (the clock starts again), and a pending
  notification is not printed again. The sources are polled as ever: a standing state is read again when
  the hold ends, so one that came and went meanwhile is not told; an occurrence waits in the carry; a
  source that raises is tried again on the next poll and does not end the watch. `stopped`, `once` and
  `closed` end the watch as ever.
- A notification that was pending goes out first when the hold ends, the same seq and text.
- Then one batch: what was held back, and who was resumed. It waits until no session of this task is
  left to resume in any account's gate, since the sessions may come back by themselves, and at most
  until USAGE_WAIT_S (10 minutes) after the suspension's `ended_at` (`usage`: ended). Meanwhile the
  watch is as quiet as in the hold. The end alone is no event: with nothing held back and nobody resumed
  here nothing is printed and the watch goes on.
- A session of this task still to be resumed USAGE_WAIT_S after the suspension of its account ended, the
  Manager's or another, is resumed here, whether or not this watch held: `claim` under this watcher's
  own holder, then `take`, for this task's sessions only (the registry's project and task, and the
  Manager itself). Each one the core gives out is an occurrence

    USAGE-RESUME [<session id>]  the Manager is to tell this session to go on (subject `lane<N>`, its
        lane, or `usage` for the Manager's own and one without a numbered lane).

  A lane paused by hand (lipok.py's lane_paused), a session that ended and one that has worked since are
  left out by the core. `claimed` (another caller resumes them) and `locked` are asked again on the next
  poll; a session that must wait, or whose `take` failed, after USAGE_RETRY_S (5 minutes). `take` uses a
  session's one message up, so the cursor gets the intent first (`usage`: intents), and the taken
  session goes to the carry in the write that drops the intent. After a crash between the two the core's
  history says whether `take` had marked it as sent to this watcher (when the history lost the line, its
  state, which says only that it was sent since): then it is told, unless the task log says it was; else
  it is still to be resumed. So it is told once.
- Time spent suspended is no silence: for SESSION-QUIET and STALL-QUIET the clock starts at the
  `ended_at` of the last suspension of the lane's account, when that is later than what they count from.
  It is read when an alarm is due, from the state (or the history, once the state names no end) of
  the account the lane's worker session (state.md's `worker`) last published or stopped on, of its own
  provider - so a lane on another account than the Manager's has its own clock, and one whose account is
  not known (several, and it never published) has none. An `ended_at` in the future counts as the moment
  it was read. Nothing else in the alarms changes: a lane whose account is suspended while the Manager's
  is not is still reported as quiet.

The files are statted each poll and read when one has changed (each poll while one cannot be used). A
fault of the guard is a `WATCH usage-guard: ...` line on stderr, each text once, never an end of the
watch.

Machine samples - while a watch runs it also keeps the Resource Hub's machine record: it calls
lipok_hub.sample_once(<LIPOK_HOME>, min_interval_s=<29/30 of the period>, categories=True) (lipok_hub.py
loaded by path from this file's folder, as lipok_state is) once every SAMPLE_EVERY_S (300 s) on
its own monotonic clock, the first after the first poll, each next one a period after the start
of the pass that took the last (so the time a poll's work takes never adds up). A sample is taken
only on the pass that polled, right after the poll's work (so the next poll waits for it only
when --every is shorter than the sample, about 0.6 s, 1.4 s for the first while lipok_hub.py
loads), never while a coalescing poll holds a batch and never once a stop is requested;
one takes about 0.6 s when written (a stop requested meanwhile is seen on the next pass,
within about a second after it) and a few ms when skipped. sample_once is machine-wide: of the
watchers (and dashboards) of one LIPOK_HOME, one writes the period's sample - another
holding the sampler lock gives `locked`, a sample younger than that floor (290 s, a little
under the period, so that drift never skips a period) gives `rate`. Both are normal outcomes; an
`error` result, or an exception (lipok_hub.py missing or broken included), is counted and the
watch goes on. The record's `sampling` holds on (whether this watcher samples), every_s,
written, locked, rate, error, last (the last outcome), last_at, last_ms (its duration) and
last_error (the last error's text, at most 300 characters). `watch --once` takes no sample (on:
false); an `arm` that finds a running watcher takes none and writes no record. LIPOK_WATCH_SAMPLE=0
turns sampling off (for tests and constrained machines; 1, empty or unset: on; anything else is
`ERROR usage: ...`).
Test-only: LIPOK_WATCH_SAMPLE_S=<seconds> replaces the period (the floor stays 29/30 of it).

Test-only: LIPOK_WATCH_CRASH=<point> ends the process with os._exit(70) at one point of the steps
above - before-emit, after-emit, after-cursor, after-print (the line flushed) or after-ack-emit, and
of a resume after-intent, after-take or after-taken (the carry written) -
to prove that each crash leads to exactly one delivery. Nothing else reads it.

`stop` stops the task's watchers: for each record of the project and task, a live one is asked to
stop (the file <id>.stop beside its record, and SIGTERM where there is one), given `--grace`
seconds (default 10), then ended (TerminateProcess on a handle whose creation time was checked on
that same handle; SIGKILL after a fresh identity check, through a pidfd where the OS has one). A
dead record is removed and nothing is killed. It prints `STOPPED <id> pid=<pid>`, `RECLAIMED <id>
pid=<pid>` or `FAILED <id> pid=<pid>: <why>` per record, then `STOPPED <n> reclaimed=<m>`; exit 0,
or 4 when one could not be stopped. `list` prints one line per record, then
`WATCHERS <n> live=<a> dead=<d>`.

For other modules: list_watchers(home=None) and stop_task_watchers(repo, task, home=None,
grace=STOP_GRACE_S). The seam for what later work adds: a source is any object with
`poll(now) -> list of (subject, event, ref)` or (subject, event, ref, report) (what it reports
now; the report is the part's `report=` token, None for none), polled once per poll
(watch(..., sources=[...])). A source that reports occurrences rather than a standing state (each
one once, on the poll that finds it) says so with `occurrences = True`, so that what a truncated
batch leaves out of it waits in the carry, and gives each occurrence its own ref, since a pair
reported as before is not notified again. A source that cannot read what it watches raises
(the watch ends with ERROR) rather than report nothing: nothing reported forgets what was
notified, and the same state is notified again once it is read. One with a `name` (letters, digits, `_`, `-`) and `restore(state)` /
`save() -> state` keeps a JSON state in the cursor: restore gets the saved state (or None) before
the first poll, and save's result is written with each batch and each clean end. One with
`open_work() -> bool` is asked at the `--hours` limit whether the task still has open work (the
local source: a lane not idle; the GitHub source: a PR a lane names that is not booked, closed
ones included until the lane clears its `pr`); a source without it has none.

Importing this module is safe on every OS and under `python -I`: it imports only the standard
library modules every platform has. lipok_state.py, lipok_runner.py, lipok_hub.py, lipok_usage.py
and, for a claim, lipok.py are loaded by absolute path from this file's folder on first use; ctypes
and resource only inside the functions that measure.
"""
import argparse
import datetime
import json
import os
import pathlib
import re
import shlex
import signal
import subprocess
import sys
import time

SCHEMA = 1
DEFAULT_EVERY_S = 30.0      # seconds between polls
DEFAULT_HOURS = 12.0        # with no open work, a watch ends this long after its (re)start
RECORD_EVERY_S = 60.0       # the record is rewritten at most this often (a tick is not a write)
STOP_GRACE_S = 10.0         # how long stop waits for a watcher to end itself before ending it
KILL_WAIT_S = 5.0           # how long it waits for an ended process to be gone
SLICE_S = 1.0               # the loop's sleep: a stop request is seen within this long
SAMPLE_EVERY_S = 300.0      # a running watch's machine sample (lipok_hub.sample_once), this often
SAMPLE_ENV = "LIPOK_WATCH_SAMPLE"       # "0": no machine samples
SAMPLE_EVERY_ENV = "LIPOK_WATCH_SAMPLE_S"   # test-only: the period in seconds
SAMPLE_OUTCOMES = ("written", "locked", "rate", "error")
LOCK_TIMEOUT_S = 10

REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
TASK_RE = re.compile(r"t[0-9]+")
SESSION_RE = re.compile(r"[A-Za-z0-9_.:-]{1,128}")
NAME_RE = re.compile(r"[A-Za-z0-9_-]+")   # a batch's subject and event
TOKEN_RE = re.compile(r"[^\s·]+")         # a batch's ref
NAME_MAX, REF_MAX = 64, 256   # the longest subject or event, and the longest ref
PART_RE = re.compile(r"([A-Za-z0-9_-]+):([A-Za-z0-9_-]+) ([^\s·]+)(?: report=([^\s·]+))?")   # one part
SEP = " · "
CRASH_ENV = "LIPOK_WATCH_CRASH"   # test-only: the point where the process ends itself
CRASH_EXIT = 70
CRASH_POINTS = ("before-emit", "after-emit", "after-cursor", "after-print", "after-ack-emit",
                "after-intent", "after-take", "after-taken")
MIN_EVERY_S = 0.1           # the floor of --every
MIN_RECORD_EVERY_S = 1.0    # the floor of --record-every
NA = "n/a"


class Broken(Exception):
    """An error with a named reason: the CLI prints "ERROR <reason>" and exits 2."""


class Running(Exception):
    """`arm` found a live watcher of the task: nothing is started. `rec` is its record."""

    def __init__(self, rec):
        super().__init__(rec.get("id"))
        self.rec = rec


# --- the modules this one uses, loaded by path ---------------------------------------------------

def _load(name):
    """The script <name>.py from this file's folder, loaded by path on first use (`python
    -I` leaves the folder off sys.path) and registered in sys.modules, as lipok_hub loads them;
    no bytecode is written beside them."""
    import importlib.util
    if name in sys.modules:
        return sys.modules[name]
    path = pathlib.Path(__file__).resolve().parent / f"{name}.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
        return mod
    except (Exception, SystemExit) as e:   # missing, or any failure of its module code
        sys.modules.pop(name, None)
        raise Broken(f"cannot load {path.as_posix()}: {type(e).__name__}: {e}")
    finally:
        sys.dont_write_bytecode = keep


def _state():
    return _load("lipok_state")


def _runner():
    return _load("lipok_runner")


def lipok_home(home=None):
    """<LIPOK_HOME>: `home` when given, else the variable, else ~/.lipok (read at each call)."""
    if home is not None:
        return pathlib.Path(home)
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def registry_dir(home=None):
    return lipok_home(home) / "watchers"


def _now_iso(t=None):
    t = time.time() if t is None else t
    return datetime.datetime.fromtimestamp(t, datetime.timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ")


def pid_space():
    """lipok.py's pid_space(), the same text: a pid recorded under another one proves nothing."""
    import socket
    host = socket.gethostname()
    if os.name == "nt":
        return f"nt {host}"
    try:
        return f"linux {host} " + os.readlink("/proc/self/ns/pid")
    except OSError:
        return f"{sys.platform} {host}"


# --- self-measured memory and CPU ----------------------------------------------------------------

_WIN_USAGE = None


def _win_usage_api():
    """kernel32's GetCurrentProcess, K32GetProcessMemoryInfo and GetProcessTimes (Windows only),
    built on first use."""
    global _WIN_USAGE
    if _WIN_USAGE is None:
        import ctypes
        from ctypes import wintypes as w

        class Counters(ctypes.Structure):
            _fields_ = [("cb", w.DWORD), ("PageFaultCount", w.DWORD)] + [
                (n, ctypes.c_size_t) for n in (
                    "PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage",
                    "QuotaPagedPoolUsage", "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage",
                    "PagefileUsage", "PeakPagefileUsage")]

        k32 = ctypes.WinDLL("kernel32", use_last_error=True)
        k32.GetCurrentProcess.restype = w.HANDLE
        k32.GetCurrentProcess.argtypes = []
        k32.K32GetProcessMemoryInfo.restype = w.BOOL
        k32.K32GetProcessMemoryInfo.argtypes = [w.HANDLE, ctypes.c_void_p, w.DWORD]
        k32.GetProcessTimes.restype = w.BOOL
        k32.GetProcessTimes.argtypes = [w.HANDLE] + [ctypes.c_void_p] * 4
        _WIN_USAGE = (ctypes, w, k32, Counters)
    return _WIN_USAGE


def _native_usage():
    """(rss_bytes, rss_peak_bytes, cpu_s) of this process; a value the OS cannot give is NA.
    Raises OSError (or ImportError, AttributeError) when the facility itself is missing."""
    if os.name == "nt":
        ctypes, w, k32, Counters = _win_usage_api()
        me = k32.GetCurrentProcess()
        pmc = Counters()
        pmc.cb = ctypes.sizeof(pmc)
        if not k32.K32GetProcessMemoryInfo(me, ctypes.byref(pmc), pmc.cb):
            raise OSError("K32GetProcessMemoryInfo failed")
        times = [w.FILETIME() for _ in range(4)]
        if not k32.GetProcessTimes(me, *[ctypes.byref(t) for t in times]):
            raise OSError("GetProcessTimes failed")
        ticks = sum((t.dwHighDateTime << 32) | t.dwLowDateTime for t in times[2:])   # kernel + user
        return int(pmc.WorkingSetSize), int(pmc.PeakWorkingSetSize), round(ticks / 1e7, 3)
    import resource
    ru = resource.getrusage(resource.RUSAGE_SELF)
    peak = int(ru.ru_maxrss) * (1 if sys.platform == "darwin" else 1024)   # bytes on macOS, KiB else
    rss = NA
    try:
        with open("/proc/self/statm", "rb") as f:
            rss = int(f.read().split()[1]) * os.sysconf("SC_PAGE_SIZE")
    except (OSError, ValueError, IndexError):
        pass
    return rss, peak, round(ru.ru_utime + ru.ru_stime, 3)


def self_usage():
    """{"rss_bytes", "rss_peak_bytes", "cpu_s"}: numbers, or "n/a" where they cannot be measured."""
    try:
        rss, peak, cpu = _native_usage()
    except (OSError, ImportError, AttributeError, ValueError):
        rss = peak = cpu = NA
    return {"rss_bytes": rss, "rss_peak_bytes": peak, "cpu_s": cpu}


# --- identity ------------------------------------------------------------------------------------

def _identity_ok(rec):
    pid, start = rec.get("pid"), rec.get("pid_start")
    return type(pid) is int and pid > 0 and type(start) is int


def judge(rec, runner=None, space=None):
    """"live", "dead", "unknown" or "broken" for one record (see the module text)."""
    if not isinstance(rec, dict) or not _identity_ok(rec):
        return "broken"
    if rec.get("pid_space") != (space if space is not None else pid_space()):
        return "unknown"
    runner = runner or _runner()
    try:
        started = runner.process_start(rec["pid"])
    except (OSError, ValueError, OverflowError):
        return "unknown"
    # None: no such process, or one this account may not open - which cannot be a watcher this
    # account started, so the recorded process is gone either way.
    return "live" if started is not None and started == rec["pid_start"] else "dead"


def _signal_identity(pid, start, sig, runner):
    """POSIX: send `sig` to `pid` only while it runs with creation time `start`. Through a pidfd
    where the OS has one (the check and the signal then name the same process); True when sent."""
    fd = None
    if hasattr(os, "pidfd_open"):
        try:
            fd = os.pidfd_open(pid)
        except ProcessLookupError:
            return False
        except OSError:
            fd = None
    try:
        if runner.process_start(pid) != start:
            return False
        if fd is not None:
            signal.pidfd_send_signal(fd, sig)
        else:
            os.kill(pid, sig)
        return True
    except (ProcessLookupError, PermissionError):
        return False
    finally:
        if fd is not None:
            os.close(fd)


def _terminate_identity(pid, start, runner):
    """End `pid` only while it runs with creation time `start`; True when it was ended here.
    Windows: one handle opened with PROCESS_TERMINATE, its creation time read on that same handle
    (lipok_runner's), then TerminateProcess - the runner's own way of ending a process. POSIX:
    SIGKILL after a fresh identity check."""
    if os.name != "nt":
        return _signal_identity(pid, start, signal.SIGKILL, runner)
    w = runner._win()
    terminate = 0x0001
    handle = w.k32.OpenProcess(terminate | w.QUERY_LIMITED | w.SYNCHRONIZE, False, pid)
    if not handle:
        return False
    try:
        if w.k32.WaitForSingleObject(handle, 0) == w.WAIT_OBJECT_0:
            return False   # exited already
        if runner._win_created(handle) != start:
            return False   # another process now holds the pid
        if not w.k32.TerminateProcess(handle, w.KILLED_EXIT_CODE):
            return False
        w.k32.WaitForSingleObject(handle, int(KILL_WAIT_S * 1000))
        return True
    finally:
        w.k32.CloseHandle(handle)


def _gone(rec, runner, wait_s):
    """True once the recorded process no longer runs with its identity (waits up to wait_s)."""
    end = time.monotonic() + wait_s
    while True:
        if runner.process_start(rec["pid"]) != rec["pid_start"]:
            return True
        if time.monotonic() >= end:
            return False
        time.sleep(0.1)


# --- the registry --------------------------------------------------------------------------------

def _lock(home):
    return _state().file_lock(registry_dir(home) / "registry", timeout=LOCK_TIMEOUT_S)


def _retry(fn):
    """fn(), retried for 5 s while Windows refuses it because another process has the file open
    (write_atomic's rule); the last PermissionError is raised."""
    for i in range(100):
        try:
            return fn()
        except PermissionError:
            if i == 99:
                raise
            time.sleep(0.05)


def _read(path):
    try:
        rec = json.loads(_retry(lambda: pathlib.Path(path).read_text(encoding="utf-8")))
    except (OSError, ValueError):
        return None
    return rec if isinstance(rec, dict) else None


def _records(home):
    """[(path, record or None)] for every <id>.json in the registry, sorted by name."""
    folder = registry_dir(home)
    try:
        paths = sorted(p for p in folder.iterdir() if p.suffix == ".json" and p.is_file())
    except FileNotFoundError:
        return []
    out = []
    for p in paths:
        rec = _read(p)
        if rec is not None or p.exists():   # one removed since the listing is left out
            out.append((p, rec))
    return out


def _same(a, b):
    return isinstance(a, dict) and isinstance(b, dict) and a.get("pid") == b.get("pid") \
        and a.get("pid_start") == b.get("pid_start") and a.get("id") == b.get("id")


def _remove(path, expect=None):
    """Remove a record and its stop file when the record still is `expect` (None: whatever it
    is); a record already gone leaves nothing behind either. False when another record is there."""
    path = pathlib.Path(path)
    current = _read(path)
    if expect is not None and current is not None and not _same(current, expect):
        return False
    for p in (path, path.with_suffix(".stop")):
        try:
            _retry(p.unlink)
        except FileNotFoundError:
            pass
    return True


def list_watchers(home=None):
    """Every record in the registry, each a dict of its fields plus "state" (live, dead, unknown,
    broken) and "file" (the record's path); a broken one has only those two and "id" (the file
    name without .json). Read only: nothing is reclaimed or written."""
    runner, space = _runner(), pid_space()
    out = []
    for path, rec in _records(home):
        state = judge(rec, runner, space)
        item = dict(rec) if state != "broken" else {"id": path.stem}
        item.update(state=state, file=path.as_posix())
        out.append(item)
    return out


def _stop_one(path, rec, grace, runner):
    """Ask one live watcher to stop, then end it by identity; "stopped" or "failed: <why>"."""
    try:
        path.with_suffix(".stop").write_text("stop\n", encoding="utf-8")
    except OSError:
        pass   # the signal and the kill below still reach it
    if os.name != "nt":
        _signal_identity(rec["pid"], rec["pid_start"], signal.SIGTERM, runner)
    if not _gone(rec, runner, grace):
        _terminate_identity(rec["pid"], rec["pid_start"], runner)
        if not _gone(rec, runner, KILL_WAIT_S):
            return "failed: still running"
    try:
        with _lock(path.parent.parent):
            _remove(path, rec)
    except _state().Refused:
        # a lock left by the process just ended (it is stale only after 120 s): the record is
        # ended either way, and removed only while it still names that process
        _remove(path, rec)
    return "stopped"


def stop_task_watchers(repo, task, home=None, grace=STOP_GRACE_S):
    """Stop the watchers of project `repo` and task `task`, each by identity: {"stopped": [records],
    "reclaimed": [records], "failed": [(record, why)]}. A live one is asked to stop and given `grace`
    seconds, then ended - only while its pid still runs with the recorded start time. A dead one
    (pid gone or reused) is removed and nothing is killed. One from another pid space is left."""
    runner, space = _runner(), pid_space()
    result = {"stopped": [], "reclaimed": [], "failed": []}
    live = []
    with _lock(home):
        for path, rec in _records(home):
            if not isinstance(rec, dict) or rec.get("project") != repo or rec.get("task") != task:
                continue
            state = judge(rec, runner, space)
            if state == "dead":
                _remove(path, rec)
                result["reclaimed"].append(rec)
            elif state == "live":
                live.append((path, rec))
    for path, rec in live:   # outside the lock: the watcher takes it to remove its own record
        done = _stop_one(path, rec, grace, runner)
        if done == "stopped":
            result["stopped"].append(rec)
        else:
            result["failed"].append((rec, done.split(": ", 1)[1]))
    return result


# --- one watch -----------------------------------------------------------------------------------

def _part(subject, event, ref, report=None):
    """`<subject>:<EVENT> <ref>`, and ` report=<report>` when a report is given; a subject or
    event other than 1 to NAME_MAX letters, digits, _ and -, or a ref or report with a space or a
    "·" or longer than REF_MAX, is refused (ValueError): the line is parsed by splitting, and
    every part fits one task-log record."""
    toks = [(subject, NAME_RE, NAME_MAX), (event, NAME_RE, NAME_MAX), (ref, TOKEN_RE, REF_MAX)]
    if report is not None:
        toks.append((report, TOKEN_RE, REF_MAX))
    for tok, rule, most in toks:
        if not isinstance(tok, str) or not rule.fullmatch(tok) or len(tok) > most:
            raise ValueError(f"bad batch token {tok!r}")
    return f"{subject}:{event} {ref}" + (f" report={report}" if report is not None else "")


def format_batch(seq, events):
    """`WATCH <seq> <subject>:<EVENT> <ref> [report=<path>] · ...` (each event a (subject, event,
    ref) or (subject, event, ref, report), each part checked as _part checks it)."""
    parts = [_part(*e) for e in events]
    if not parts:
        raise ValueError("an empty batch")
    return f"WATCH {seq} " + SEP.join(parts)


def parse_batch(batch, reports=False):
    """The (subject, event, ref) parts of a batch's text, in order - with `reports`, (subject,
    event, ref, report or None); a part with or without its `report=` token is read, and a part
    of another shape (the `+<K> more` of a truncated batch) is left out."""
    out = []
    for part in batch.split(SEP):
        mt = PART_RE.fullmatch(part)
        if mt:
            out.append(mt.groups() if reports else mt.groups()[:3])
    return out


def _escape(text):
    """A ref's escaping: each run of white space and "·" becomes one "-"."""
    return re.sub(r"[\s·]+", "-", text)


def report_token(path):
    """The `report=` value for a report path: the path with a ref's escaping, or None for none or
    one longer than REF_MAX after it (a cut path names no file)."""
    if not isinstance(path, str) or _none(path):
        return None
    text = _escape(path.strip())
    return text if text and len(text) <= REF_MAX else None


def _with_report(event, report):
    """The event (subject, event, ref) with its report appended when there is one."""
    return tuple(event[:3]) + ((report,) if report is not None else ())


def watcher_id(task, session):
    """The watcher's name in the task log and the cursor's file name: `<task>.<session>`, or
    `<task>.h<24 hex of the session's SHA-256>` when the session id is not a file name of
    lipok_state's shape or the name would pass WATCHER_MAX."""
    import hashlib
    st = _state()
    name = f"{task}.{session}"
    if len(name) <= st.WATCHER_MAX and st.NAME_RE.fullmatch(name):
        return name
    return f"{task}.h" + hashlib.sha256(session.encode("utf-8")).hexdigest()[:24]


def _crash(point):
    """Test-only: end the process here when CRASH_ENV names this point (the module text)."""
    if os.environ.get(CRASH_ENV) == point:
        try:
            sys.stdout.flush()
        finally:
            os._exit(CRASH_EXIT)


def _escaped(text):
    return len(json.dumps(text, ensure_ascii=True))


class Cursor:
    """One Manager session's cursor on one task (the module text, "The cursor"), written whole
    (write_atomic) and only by the watcher the duplicate guard registered for that session and
    task: that registration, checked by process identity, is its lock."""

    def __init__(self, home, repo, task, session):
        self.home, self.repo, self.task, self.session = home, repo, task, session
        self.watcher = watcher_id(task, session)
        self.path = registry_dir(home) / f"{repo.replace('/', '-')}.{self.watcher}.cursor"
        self.data = None

    def _fresh(self):
        return {"schema": SCHEMA, "project": self.repo, "task": self.task, "session": self.session,
                "watcher": self.watcher, "next_seq": 0, "acked": None, "pending": None,
                "notified": {}, "carry": [], "sources": {},
                "log": {"end": 0, "tail": None, "starts": None}, "updated": _now_iso()}

    def load(self):
        """Read the cursor (a fresh one when there is none); Broken for one that is not a cursor
        of this session and task."""
        try:
            text = _retry(lambda: self.path.read_text(encoding="utf-8"))
        except FileNotFoundError:
            self.data = self._fresh()
            return self.data
        except OSError as e:
            raise Broken(f"cursor-broken {self.path.as_posix()}: {e}")
        try:
            d = json.loads(text)
            ok = (isinstance(d, dict) and d.get("schema") == SCHEMA
                  and (d.get("project"), d.get("task"), d.get("session"), d.get("watcher"))
                  == (self.repo, self.task, self.session, self.watcher)
                  and type(d.get("next_seq")) is int and d["next_seq"] >= 0
                  and (d.get("acked") is None or type(d.get("acked")) is int)
                  and (d.get("pending") is None or (
                      isinstance(d["pending"], dict) and type(d["pending"].get("seq")) is int
                      and isinstance(d["pending"].get("batch"), str)))
                  and isinstance(d.get("notified"), dict) and isinstance(d.get("carry"), list)
                  and isinstance(d.get("sources"), dict) and isinstance(d.get("log"), dict)
                  and type(d["log"].get("end")) is int
                  and _usage_ok(d.get("usage", {})))
        except ValueError:
            ok = False
        if not ok:
            raise Broken(f"cursor-broken {self.path.as_posix()}: not a cursor of session "
                         f"{self.session} task {self.task} (remove it to rebuild from the task log)")
        self.data = d
        return d

    def save(self):
        self.data["updated"] = _now_iso()
        _state().write_atomic(self.path, json.dumps(self.data, indent=1, sort_keys=True) + "\n")

    def reconcile(self):
        """Take in this watcher's own watch.notified / watch.acked records appended to the task
        log since the cursor last read it (read_events_from, across segments); a log that no
        longer holds what was read is read from its start. True when the cursor changed."""
        st, d = _state(), self.data
        path = st.events_path(self.repo, self.task, self.home)
        log = d["log"]
        starts = log.get("starts")
        starts = {int(k): v for k, v in starts.items()} if isinstance(starts, dict) else None
        recs, _stats, end, now_starts, tail = st.read_events_from(path, log["end"], log.get("tail"), starts)
        if end is None:
            recs, _stats, end, now_starts, tail = st.read_events_from(path, 0)
        before = json.dumps(d, sort_keys=True)
        for r in recs:
            if r.get("task") != self.task or r.get("watcher") != self.watcher:
                continue
            seq = r.get("seq")
            if type(seq) is not int or seq < 0:
                continue
            if r.get("event") == "watch.notified" and isinstance(r.get("batch"), str):
                if seq >= d["next_seq"]:
                    d["next_seq"] = seq + 1
                    if d["acked"] is None or seq > d["acked"]:
                        d["pending"] = {"seq": seq, "batch": r["batch"]}
                        self._mark(r["batch"])
            elif r.get("event") == "watch.acked":
                if d["acked"] is None or seq > d["acked"]:
                    d["acked"] = seq
                    d["next_seq"] = max(d["next_seq"], seq + 1)
                if d["pending"] is not None and d["pending"]["seq"] <= seq:
                    d["pending"] = None
        d["log"] = {"end": end, "tail": tail, "starts": {str(k): v for k, v in now_starts.items()}}
        return json.dumps(d, sort_keys=True) != before

    def _mark(self, batch):
        """Every pair the batch shows joins its subject's notified pairs."""
        for subject, event, ref in parse_batch(batch):
            pairs = self.data["notified"].setdefault(subject, [])
            if [event, ref] not in pairs:
                pairs.append([event, ref])

    def changes(self, events):
        """(new parts, notified): the (subject, event, ref) the sources report now (with the carry
        merged in) that are not among their subject's notified pairs, in report order; and the
        notified pairs that are still reported, by subject - a pair or a subject no longer
        reported is forgotten, so it is notified again when it comes back. A part's report (its
        fourth item, when there is one) rides with it and is no part of what is compared."""
        d = self.data
        now, reps = {}, {}
        for p in list(events) + [tuple(c) for c in d["carry"]
                                 if isinstance(c, list) and len(c) in (3, 4)]:
            if not isinstance(p, (tuple, list)) or len(p) not in (3, 4):
                raise ValueError(f"bad batch event {p!r}")
            _part(*p)
            subject, event, ref = p[:3]
            pairs = now.setdefault(subject, [])
            if [event, ref] not in pairs:
                pairs.append([event, ref])
            if len(p) > 3 and p[3] is not None:
                reps.setdefault((subject, event, ref), p[3])
        new, kept = [], {}
        for subject, pairs in now.items():
            old = d["notified"].get(subject) or []
            new += [_with_report((subject, e, r), reps.get((subject, e, r)))
                    for e, r in pairs if [e, r] not in old]
            still = [p for p in old if p in pairs]
            if still:
                kept[subject] = still
        return new, kept

    def bound(self, seq, parts):
        """(batch, shown): the parts' text, cut to its first parts and `+<K> more` when the
        watch.notified record would pass BATCH_MAX characters or MAX_LINE bytes."""
        st = _state()
        key = f"watch:{self.watcher}:{seq}"
        probe = st.make_record(self.task, "watch.notified", self.session, "manager", seq=seq,
                               batch="x", watcher=self.watcher, key=key)
        room = st.MAX_LINE - 1 - (len(json.dumps(probe, ensure_ascii=True, separators=(",", ":"))) - 3)
        texts = [_part(*p) for p in parts]
        n, best, chars, esc = len(texts), 0, 0, 2   # esc counts the two quotes once
        for k in range(1, n + 1):   # JSON escapes character by character: lengths add up
            glue = SEP if k > 1 else ""
            chars += len(glue) + len(texts[k - 1])
            esc += _escaped(glue + texts[k - 1]) - 2
            if chars > st.BATCH_MAX or esc > room:
                break   # a longer prefix only grows
            tail = f"{SEP}+{n - k} more" if k < n else ""
            if chars + len(tail) <= st.BATCH_MAX and esc + _escaped(tail) - 2 <= room:
                best = k
        if not best:
            raise Broken(f"batch-too-long: {texts[0][:80]}")
        return SEP.join(texts[:best]) + (f"{SEP}+{n - best} more" if best < n else ""), best

    def commit(self, events_parts, sources, occurrences=()):
        """Notify one batch: (1) watch.notified in the task log, (2) the cursor, then the caller
        prints. Returns the line to print (the log's own record of that seq when the key was
        taken already). Parts left out of the batch that are in `occurrences` (reported once)
        wait in the carry; a standing state's parts are reported again by the next poll."""
        st, d = _state(), self.data
        seq = d["next_seq"]
        batch, k = self.bound(seq, events_parts)
        _crash("before-emit")
        got = st.emit(self.repo, self.task, "watch.notified", self.session, "manager",
                      self.home, seq=seq, batch=batch, watcher=self.watcher,
                      key=f"watch:{self.watcher}:{seq}")
        _crash("after-emit")
        if got == st.DUPLICATE:   # a record of this seq is in the log already: it is the batch
            self.reconcile()
            if d["pending"] is None:
                raise Broken(f"seq-taken {seq}: watch:{self.watcher}:{seq} is in the task log "
                             "but no pending notification follows from it")
            shown = set(parse_batch(d["pending"]["batch"]))
            left = [p for p in events_parts if tuple(p[:3]) not in shown]
        else:
            d["next_seq"] = seq + 1
            d["pending"] = {"seq": seq, "batch": batch}
            self._mark(batch)
            left = events_parts[k:]
        occ = {tuple(p[:3]) for p in occurrences}
        d["carry"] = [list(p) for p in left if tuple(p[:3]) in occ]
        self.keep_sources(sources)
        try:
            self.save()
        except OSError as e:   # the log record makes it pending for the next start: print it now
            print(f"WATCH cannot write {self.path.as_posix()}: {e}", file=sys.stderr)
        _crash("after-cursor")
        return self.line()

    def line(self):
        p = self.data["pending"]
        return f"WATCH {p['seq']} {p['batch']}"

    def ack(self, seq):
        """Acknowledge `seq` (the module text, `--resume --ack`); Broken for a seq that is neither
        the pending one nor the one acknowledged last."""
        st, d = _state(), self.data
        p = d["pending"]
        if p is not None and seq == p["seq"]:
            st.emit(self.repo, self.task, "watch.acked", self.session, "manager", self.home,
                    seq=seq, watcher=self.watcher, key=f"watch:{self.watcher}:ack:{seq}")
            _crash("after-ack-emit")
            d["acked"], d["pending"] = seq, None
            self.save()
            return
        if d["acked"] is not None and seq == d["acked"]:
            return   # acknowledged already: nothing appended
        if d["acked"] is not None and seq < d["acked"]:
            raise Broken(f"ack-old {seq}: {d['acked']} is acknowledged already")
        pend = f"the pending notification is {p['seq']}" if p is not None else \
            "nothing is pending" + (f" (last acknowledged {d['acked']})" if d["acked"] is not None else "")
        raise Broken(f"ack-unknown {seq}: {pend}")

    def keep_sources(self, sources):
        for s in sources:
            name = getattr(s, "name", None)
            if isinstance(name, str) and NAME_RE.fullmatch(name) and hasattr(s, "save"):
                self.data["sources"][name] = s.save()

    def keep_quiet(self, new, kept, occurrences, sources, failed):
        """A poll that may not notify (the module text, "The usage guard"): the new parts that are
        occurrences wait in the carry, what is no longer reported is forgotten as on any poll - but
        not when a source failed, whose standing states are then only unread. True when it changed: the
        caller writes it."""
        occ = {tuple(p[:3]) for p in occurrences}
        carry = [list(p) for p in new if tuple(p[:3]) in occ]
        kept = self.data["notified"] if failed else kept
        changed = carry != self.data["carry"] or kept != self.data["notified"]
        if changed:
            self.data.update(carry=carry, notified=kept)
            self.keep_sources(sources)
        return changed

    def give_sources(self, sources):
        for s in sources:
            name = getattr(s, "name", None)
            if isinstance(name, str) and NAME_RE.fullmatch(name) and hasattr(s, "restore"):
                s.restore(self.data["sources"].get(name))


class _Watch:
    def __init__(self, home, rec, runner, record_every, stop):
        self.home, self.rec, self.runner = home, rec, runner
        self.path = registry_dir(home) / f"{rec['id']}.json"
        self.record_every = record_every
        self.stop = stop

    def stop_requested(self):
        return bool(self.stop[0]) or self.path.with_suffix(".stop").exists()

    def write(self):
        """Rewrite the record when it is still ours; False when it is gone (stopped or reclaimed)."""
        st = _state()
        self.rec.update(last_tick=_now_iso(), **self_usage())
        try:
            with _lock(self.home):
                if not _same(_read(self.path), self.rec):
                    return False
                self.rec["counters"]["record_writes"] += 1
                st.write_atomic(self.path, json.dumps(self.rec, indent=1, sort_keys=True) + "\n")
        except (st.Refused, OSError):
            pass   # the registry is busy, or the file held open: the next write carries this one
        return True

    def remove(self):
        try:
            with _lock(self.home):
                _remove(self.path, self.rec)
        except _state().Refused:
            _remove(self.path, self.rec)


def _new_id(now):
    return time.strftime("%Y%m%dT%H%M%SZ", time.gmtime(now)) + f"-{os.getpid()}"


def register(home, repo, task, session, lanes, every, hours, adopt, runner=None, arm=False,
             sample_every=None):
    """Write this process's record after the duplicate guard; the record, or Broken. Its `seq`
    is 0 until the watcher has read its cursor and rewritten the record. With `arm` the guard
    covers the whole task, every session: a live watcher of the project and task raises Running
    (nothing written, nothing stopped) unless `adopt`, which stops each one by identity; a dead
    record of the task is reclaimed."""
    st, runner = _state(), runner or _runner()
    space, me = pid_space(), os.getpid()
    start = runner.process_start(me)
    if type(start) is not int:
        raise Broken("no-identity: the OS gives no start time for this process")
    took = []
    for _ in range(3):
        rivals = []
        with _lock(home):
            for path, rec in _records(home):
                if not isinstance(rec, dict) or (rec.get("project"), rec.get("task")) != (repo, task) \
                        or (not arm and rec.get("session") != session):
                    continue
                state = judge(rec, runner, space)
                if state == "dead":
                    _remove(path, rec)
                    took.append(rec.get("id"))
                    print(f"WATCH reclaimed {rec.get('id')} pid={rec.get('pid')} (not running)",
                          file=sys.stderr)
                elif state == "live":
                    rivals.append((path, rec))
            if not rivals:
                now = time.time()
                rec = {"schema": SCHEMA, "id": _new_id(now), "pid": me, "pid_start": start,
                       "pid_space": space, "session": session, "project": repo, "task": task,
                       "lanes": lanes, "started": _now_iso(now), "last_tick": _now_iso(now),
                       "every_s": every, "hours": hours, "seq": 0, "took_over": took,
                       "counters": {"ticks": 0, "polls": 0, "events": 0, "batches": 0,
                                    "record_writes": 1},
                       "sampling": dict({k: 0 for k in SAMPLE_OUTCOMES}, on=sample_every is not None,
                                        every_s=sample_every, last=None, last_at=None,
                                        last_ms=None, last_error=None)}
                rec.update(self_usage())
                st.write_atomic(registry_dir(home) / f"{rec['id']}.json",
                                json.dumps(rec, indent=1, sort_keys=True) + "\n")
                return rec
        path, rival = rivals[0]
        if arm and not adopt:   # this session's own first: the one a re-arm most likely meets
            raise Running(next((r for _p, r in rivals if r.get("session") == session), rival))
        if not adopt:
            raise Broken(f"duplicate {rival.get('id')} pid={rival.get('pid')} (a live watcher "
                         f"holds session {session} task {task}; --adopt takes it over)")
        for path, rival in rivals:
            if _stop_one(path, rival, STOP_GRACE_S, runner) != "stopped":
                raise Broken(f"adopt-failed {rival.get('id')} pid={rival.get('pid')}: still running")
            took.append(rival.get("id"))
            print(f"WATCH adopted {rival.get('id')} pid={rival.get('pid')}", file=sys.stderr)
    raise Broken("duplicate: another watcher keeps starting for this session and task")


def _stop_signals(flag):
    """SIGINT, SIGTERM, SIGHUP (POSIX) and Ctrl-Break (Windows) set flag[0]; the old handlers."""
    def on(signum, frame):
        flag[0] = signum
    old = {}
    for name in ("SIGINT", "SIGTERM", "SIGHUP", "SIGBREAK"):
        sig = getattr(signal, name, None)
        if sig is not None:
            try:
                old[sig] = signal.signal(sig, on)
            except (OSError, ValueError):
                pass
    return old


def watch(home, repo, task, session, lanes=(), every=DEFAULT_EVERY_S, hours=DEFAULT_HOURS,
          adopt=False, once=False, record_every=RECORD_EVERY_S, sources=None, emit=None,
          ack=None, arm=False):
    """One watch, as `watch` runs it: (exit code, the one line). `sources` are polled each poll;
    `ack` is the seq `--resume --ack` acknowledges. After the duplicate guard the cursor is read
    and brought up to date from the task log, the ack (if any) is appended, and a pending
    notification is the line at once; otherwise the sources are watched. The stop signals are
    caught from before the record exists until after `emit(line)` ran (when given), so a stop that
    crosses the watcher's own exit neither leaves its record nor kills it before its line is out.
    While the usage guard holds the watch, a pending notification waits too.
    `arm`: the task-wide guard (register); a live watcher of the task raises Running."""
    runner = _runner()
    period = sample_period()
    stop = [0]
    old = _stop_signals(stop)
    sources = list(sources or [])
    try:
        rec = register(home, repo, task, session, list(lanes), every, hours, adopt, runner, arm,
                       sample_every=None if once else period)
        w = _Watch(home, rec, runner, record_every, stop)
        try:
            cur = Cursor(home, repo, task, session)
            cur.load()
            if cur.reconcile():
                cur.save()
            if ack is not None:
                cur.ack(ack)
            rec["seq"] = cur.data["next_seq"]
            w.write()
            hold = UsageHold(home, repo, task, session, cur)
            hold.quiet(time.time())
            if cur.data["pending"] is not None and not hold.held:
                code, line = 0, cur.line()
            else:
                cur.give_sources(sources)
                sampler = _Sampler(home, rec) if rec["sampling"]["on"] else None
                code, line = _loop(w, rec, cur, sources, every, hours, once, record_every, hold,
                                   closed=TaskClosed(home, repo, task), sampler=sampler)
        finally:
            try:
                w.remove()
            except OSError as e:   # never instead of the line: a record left is reclaimed later
                print(f"WATCH cannot remove {w.path.as_posix()}: {e}", file=sys.stderr)
        if emit is not None:
            emit(line)
            if line.split(" ", 2)[1].isdigit():
                _crash("after-print")
        return code, line
    finally:
        for sig, handler in old.items():
            try:
                signal.signal(sig, handler)
            except (OSError, ValueError, TypeError):
                pass


def _end(cur, sources, line, held=None):
    """A clean end without a batch: the sources' state is kept in the cursor, and occurrences a
    coalescing poll took (`held`) wait in its carry; a cursor that cannot be written is said on
    stderr (the sources then read again from where they were)."""
    try:
        for p in held or ():
            if list(p) not in cur.data["carry"]:
                cur.data["carry"].append(list(p))
        cur.keep_sources(sources)
        cur.save()
    except OSError as e:
        print(f"WATCH cannot write {cur.path.as_posix()}: {e}", file=sys.stderr)
    return 0, line


def _open_work(sources):
    """True when a source says the task still has open work (its `open_work()`): a watch that
    reached --hours then goes on."""
    return any(getattr(s, "open_work", None) is not None and s.open_work() for s in sources)


class TaskClosed:
    """Whether the task is closed: its task.json's `status` is "closed" (lipok.py task-close
    writes it after it stops the task's watchers, so this ends one armed while the task was
    closing). Each call stats the file and reads it only when its size or time changed; a
    missing or unreadable file is not closed."""

    def __init__(self, home, repo, task):
        try:
            self.path = _state().task_dir(repo, task, home) / "task.json"
        except ValueError:
            self.path = None
        self.seen, self.closed = None, False

    def __call__(self):
        if self.path is None:
            return False
        try:
            st = os.stat(self.path)
        except OSError:
            return False
        sig = (st.st_mtime_ns, st.st_size)
        if sig != self.seen:
            data = _read(self.path)
            if data is None:   # being replaced, or broken: read again on the next pass
                return self.closed
            self.seen, self.closed = sig, data.get("status") == "closed"
        return self.closed


def sample_period():
    """The machine sample's period in seconds, or None when LIPOK_WATCH_SAMPLE=0 turns it off."""
    raw = os.environ.get(SAMPLE_ENV)
    if raw not in (None, "", "0", "1"):
        raise Broken(f"usage: {SAMPLE_ENV} must be 0 (off) or 1 (on), got {raw!r}")
    if raw == "0":
        return None
    raw = os.environ.get(SAMPLE_EVERY_ENV)
    if raw is None:
        return SAMPLE_EVERY_S
    try:
        v = float(raw)
        if 0 < v < float("inf"):
            return v
    except ValueError:
        pass
    raise Broken(f"usage: {SAMPLE_EVERY_ENV} must be a number of seconds above 0, got {raw!r}")


class _Sampler:
    """The running watch's machine sample: lipok_hub.sample_once on its own monotonic clock,
    due at once (the loop takes it after the first poll), then every `every_s` of the record's
    `sampling`, whose counters it keeps. An outcome is counted, never raised."""

    def __init__(self, home, rec):
        self.home, self.stats = home, rec["sampling"]
        self.every = self.stats["every_s"]
        self.next = time.monotonic()

    def take(self, now):
        """The sample, on the pass that began at `now` (the next is due a period after it)."""
        start = time.monotonic()
        self.next = now + self.every
        error = None
        try:
            got = _load("lipok_hub").sample_once(self.home, min_interval_s=self.every * 29 / 30,
                                                 categories=True)
            status = "written" if got.get("written") is True else got.get("skip")
            if status == "error":
                error = str(got.get("error"))
            elif status not in SAMPLE_OUTCOMES:
                status, error = "error", f"unexpected result {got!r}"
        except Exception as e:   # Broken (lipok_hub.py missing or broken) included: the watch goes on
            status, error = "error", f"{type(e).__name__}: {e}"
        s = self.stats
        s[status] += 1
        s.update(last=status, last_at=_now_iso(), last_ms=round((time.monotonic() - start) * 1000))
        if error is not None:
            s["last_error"] = error[:300]
        return status


def _loop(w, rec, cur, sources, every, hours, once, record_every, hold, coalesce=None, closed=None,
          sampler=None):
    t0 = time.monotonic()
    next_poll, next_write = t0, t0 + record_every
    coalesce = window("coalesce") if coalesce is None else coalesce
    held = None   # while coalescing: the occurrences the first poll took (their sources moved on)
    while True:
        now = time.monotonic()
        polled = False   # this pass polled and found nothing to send: the sample's moment
        if w.stop_requested():
            return _end(cur, sources, "WATCH END stopped", held)
        if now - t0 >= hours * 3600:
            if not (hold.waits or hold.quiet(time.time())) and not _open_work(sources):
                return _end(cur, sources, f"WATCH END hours {hours:g}", held)
            t0 = now   # quiet, or work is still open: the clock starts again, the watch goes on
        if now >= next_poll:
            if closed is not None and closed():   # the task is over: nothing left to watch
                return _end(cur, sources, "WATCH END closed", held)
            rec["counters"]["polls"] += 1
            quiet = hold.quiet(time.time())
            if cur.data["pending"] is not None and not hold.held:
                return 0, cur.line()   # from before the hold: it goes out first
            hold.settle(time.time(), quiet)
            events, occurrences, failed = [], [tuple(c) for c in cur.data["carry"]], False
            for s in sources:
                try:
                    got = list(s.poll(time.time()))
                except Exception as e:
                    if not quiet:
                        raise
                    failed = True   # an ERROR line would wake the Manager: tried again next poll
                    hold.note(f"a source failed, it is tried again: {type(e).__name__}: {e}")
                    continue
                events.extend(got)
                if getattr(s, "occurrences", False) is True:
                    occurrences.extend(got)
            if held is not None:   # the second poll of a coalesced batch: nothing taken is lost
                events += [p for p in held if p not in events]
                occurrences += [p for p in held if p not in occurrences]
            new, kept = cur.changes(events)
            resumed = any(e == "USAGE-RESUME" for _s, e, *_r in new)   # no hold may come before it is told
            if new and held is None and coalesce > 0 and not once and not quiet and not resumed:
                # Coalesce: what else turns up within `coalesce` seconds goes out in this batch.
                held = [tuple(p) for p in occurrences]
                next_poll = now + coalesce
                continue
            held = None
            if quiet:
                hold.unsaved |= cur.keep_quiet(new, kept, occurrences, sources, failed)
                hold.save()
                new = dirty = False
            else:
                dirty = kept != cur.data["notified"] or bool(cur.data["carry"])
                cur.data["notified"] = kept
            if new:
                rec["counters"]["events"] += len(new)
                rec["counters"]["batches"] += 1
                line = cur.commit(new, sources, occurrences)
                rec["seq"] = cur.data["next_seq"]
                return 0, line
            if dirty:   # what the sources read is delivered: their state goes with the change
                cur.data["carry"] = []
                cur.keep_sources(sources)
                cur.save()
            if once:
                return _end(cur, sources, "WATCH END once")
            next_poll = now + every
            polled = True
        # The machine sample: right after a poll's work (a coalescing poll holding a batch went on
        # above, so never then), never once a stop is requested.
        if sampler is not None and polled and now >= sampler.next and not w.stop_requested():
            sampler.take(now)
        rec["counters"]["ticks"] += 1
        if now >= next_write:
            if not w.write():   # the record is gone (stopped or reclaimed): the cursor is not ours
                return 0, "WATCH END stopped"
            next_write = now + record_every
        time.sleep(max(0.0, min(SLICE_S, next_poll - time.monotonic(),
                                next_write - time.monotonic())) or 0.05)


# --- the usage guard -----------------------------------------------------------------------------

USAGE_WAIT_S = 600.0        # after a suspension ends: how long its sessions may come back by themselves
USAGE_RETRY_S = 300.0       # between two claims that leave the same sessions of this task pending


def _usage_ok(u):
    """Whether `u` is the cursor's `usage` object (UsageHold)."""
    def texts(x, keys):
        return isinstance(x, dict) and all(isinstance(x.get(k), str) and x[k] for k in keys)
    return (isinstance(u, dict) and ("held" not in u or texts(u["held"], ("provider", "account")))
            and ("ended" not in u or type(u["ended"]) in (int, float))
            and isinstance(u.get("intents", []), list)
            and all(texts(i, ("provider", "account", "suspension", "session", "subject", "at"))
                    and NAME_RE.fullmatch(i["subject"]) and TOKEN_RE.fullmatch(i["session"])
                    for i in u.get("intents", [])))


def _sig(path):
    """(mtime, size, inode) of a file, None when there is none; an object equal to nothing when the OS does
    not say, so that it counts as changed."""
    try:
        st = os.stat(path)
    except (FileNotFoundError, NotADirectoryError):
        return None
    except OSError:
        return object()
    return st.st_mtime_ns, st.st_size, st.st_ino


class UsageGuard:
    """What the usage guard's files say (docs/usage-guard/core.md), through lipok_usage.py, which is
    loaded only when there is a config.json or a usage/ folder. Each look() stats the files and reads
    them only when one changed; while one cannot be used they are read each time. It writes nothing
    and raises nothing: `error` says what went wrong in the last look(), and what was known stays."""

    def __init__(self, home):
        self.home = pathlib.Path(home)
        self.seen = None
        self.on = False        # the switch; None while the settings cannot be used
        self.gates = {}        # {(provider, account): gate}, only those really read
        self.unread = set()    # the accounts whose files are there and give no gate
        self.ends = {}         # {(provider, account): (when its last suspension ended as written, the
                               # same but not later than when it was first read here)}
        self.accounts, self.records = {}, {}
        self.known = {}        # {session: whose() when it could last be told}
        self.error = None

    def _files(self):
        """{file: its _sig} of config.json and each account's two files; None without either."""
        config, folder = self.home / "config.json", self.home / "usage"
        out = {"config": _sig(config)}
        try:
            with os.scandir(folder) as it:
                providers = [e.path for e in it if e.is_dir()]
        except (FileNotFoundError, NotADirectoryError):
            return out if out["config"] is not None else None
        for provider in providers:
            with os.scandir(provider) as it:
                for e in it:
                    if e.is_dir():
                        for name in ("state.json", "gate.json"):
                            out[e.path, name] = _sig(os.path.join(e.path, name))
        return out

    def look(self, now):
        self.error = None
        try:
            files = self._files()
            if files is None:
                self.seen, self.on = None, False
                self.gates, self.unread, self.ends, self.accounts = {}, set(), {}, {}
            elif files != self.seen:
                self._read(files, now)
        except (Exception, SystemExit) as e:   # SystemExit: from the code of a provider's file
            self.seen, self.error = None, f"{type(e).__name__}: {e}"

    def _read(self, files, now):
        usage = _load("lipok_usage")
        whole = True
        try:
            on = bool(usage.guard_switch(self.home))
        except usage.ConfigError:
            on, whole = None, False
        gates, unread, ends = {}, set(), {}
        for key in usage.all_accounts(self.home):
            gate = usage.read_gate(key[0], now, account=key[1], home=self.home)
            if gate["updated_at"] is None:   # made up, not read
                folder = usage.account_dir(*key, self.home)
                if any((folder / name).exists() for name in ("state.json", "gate.json")):
                    unread.add(key)
                    ends[key] = self.ends.get(key)
                continue
            gates[key] = gate
            try:
                state = usage.read_state(*key, self.home)[0]
            except (OSError, usage.Refused):
                state = None
            resume, before = state["resume"] if state else gate["resume"], self.ends.get(key)
            if resume:
                end = usage.parse_time(resume["ended_at"])
                ends[key] = before if before and before[0] == end else (end, min(end, now))
            elif state:   # the next suspension has begun, or it was restored from its gate
                ends[key] = self._ended(usage, key, now, before)
            elif state is None:   # unread; gate.json names an end only while a session is still to resume
                ends[key] = before
        self.on, self.gates, self.unread, self.accounts = on, gates, unread, {}
        self.ends = {key: end for key, end in ends.items() if end}
        self.seen = files if whole and not unread else None

    def _ended(self, usage, key, now, before):
        """The end of the account's last suspension by its history, `before` when that names no later one."""
        try:
            ends = [h["ts"] for h in usage.read_history(*key, self.home)
                    if h.get("event") == "suspension.ended"]
            end = usage.parse_time(ends[-1])
        except (OSError, LookupError, TypeError, ValueError):
            return before
        return before if before and before[0] >= end else (end, min(end, now))

    def record(self, session):
        """(its record in the registry or None, whether that is certain)."""
        st = _state()
        try:
            path = st.session_path(session, self.home)
        except ValueError:   # no session id: it has none
            return None, True
        sig = _sig(path)
        hit = self.records.get(session)
        if hit is None or hit[0] != sig:
            rec, why = st.read_session(path)
            hit = self.records[session] = (sig, rec, rec is not None or why == "missing")
            if not hit[2]:
                del self.records[session]
        return hit[1:]

    def whose(self, session, provider=None):
        """(provider, account) the session runs on; the account None when it is not known, and None
        for both while a file that would tell cannot be read. `provider` is for a session without a
        record (None: the core's default)."""
        usage = _load("lipok_usage")
        rec, sure = self.record(session)
        if not sure:
            return None
        if rec is not None or provider is None:
            provider = usage.session_provider(rec or {})
        if any(p == provider for p, _ in self.unread):
            return None
        if (provider, session) not in self.accounts:
            self.accounts[provider, session] = usage.session_account(provider, session, self.home)
        self.known[session] = provider, self.accounts[provider, session]
        return self.known[session]

    def end(self, account):
        """When the last suspension of the account (provider, id) ended; None when that is not known."""
        return self.ends.get(account, (None, None))[1]

    def last_end(self, session, now):
        """end() of the account the session runs on."""
        self.look(now)
        try:
            return self.end(self.whose(session) or self.known.get(session)) if self.ends else None
        except (Exception, SystemExit):
            return None


class UsageHold:
    """The hold of one watch (the module text, "The usage guard"). What it must not forget is the
    cursor's `usage`, which is there only while it says something: `held` {provider, account}, the
    suspended account the Manager runs on; `ended`, when that hold ended, until what waited for it may
    go out; `intents`, the sessions resume_take is being asked for."""

    def __init__(self, home, repo, task, session, cur):
        self.home, self.repo, self.task, self.session, self.cur = home, repo, task, session, cur
        self.guard = UsageGuard(home)
        self.holder = f"lipok-watch {cur.watcher}"
        self.unsaved = False
        self.asked = {}    # {(account's key, suspension, sessions): when to claim again}
        self.said = set()

    @property
    def data(self):
        return self.cur.data.get("usage", {})

    @property
    def held(self):
        return "held" in self.data

    @property
    def waits(self):
        """Whether the last look left something that waits: a hold, or what follows its end."""
        return "held" in self.data or "ended" in self.data

    def note(self, text):
        """A line for a person on stderr, each once."""
        if text not in self.said:
            self.said.add(text)
            print(f"WATCH usage-guard: {text}", file=sys.stderr)

    def _set(self, **fields):
        """Change `usage` (None removes a field) and write the cursor; False when it cannot be written,
        which the next poll tries again."""
        data = {k: v for k, v in {**self.data, **fields}.items() if v is not None and v != []}
        if data != self.data:
            self.cur.data["usage"] = data
            self.unsaved = True
        if not data:
            self.cur.data.pop("usage", None)
        return self.save()

    def save(self):
        if self.unsaved:
            try:
                self.cur.save()
                self.unsaved = False
            except OSError as e:
                self.note(f"cannot write {self.cur.path.as_posix()}: {e}")
        return not self.unsaved

    def quiet(self, now):
        """Whether nothing may be notified now: held, or the sessions of a hold that ended may still
        come back by themselves."""
        self.guard.look(now)
        try:
            self._judge(now)
        except (Exception, SystemExit) as e:   # what was known stays
            self.guard.error = self.guard.error or f"{type(e).__name__}: {e}"
        if self.guard.error:
            self.note(f"it could not be read, what was known stays: {self.guard.error}")
        for provider, account in sorted(self.guard.unread):
            self.note(f"the files of {provider}/{account} cannot be used, what was known stays")
        held = self.data.get("held")
        key = held and (held["provider"], held["account"])
        if key and key not in self.guard.gates and key not in self.guard.unread and not self.guard.error:
            self.note(f"the files of {'/'.join(key)} are missing, the hold stays until they are back "
                      "or the guard is off")
        self.save()
        if self.held:
            return True
        if "ended" not in self.data:
            return False
        guard = self.guard
        left = guard.error or guard.unread or any(self._ours(g) and not self._due(key, now)
                                                  for key, g in guard.gates.items())
        if left and now < self.data["ended"] + USAGE_WAIT_S:
            return True
        self._set(ended=None)
        return False

    def _judge(self, now):
        """Start or end the hold by the gate of the Manager's account."""
        guard, held = self.guard, self.data.get("held")
        if guard.error:
            return
        if guard.on is False:
            if held:
                self._end(held, now)
            return
        whose = guard.whose(self.session, held and held["provider"])
        if whose is None:
            return
        gate = guard.gates.get(whose)
        if gate and gate["suspension"]:
            if guard.on is None and not held:
                return   # a gate outlives the switch: whether this one holds is not known
            self._set(held={"provider": whose[0], "account": whose[1]}, ended=None)
        elif held:
            before = guard.gates.get((held["provider"], held["account"]))
            # the held account must have been read too: with its files gone the Manager would only
            # seem to run on another one. An account that is not known ends nothing by itself.
            if before and (gate or not before["suspension"]):
                self._end(held, now)

    def _end(self, held, now):
        key = held["provider"], held["account"]
        gate, end = self.guard.gates.get(key), None
        if gate and not gate["suspension"]:
            end = self.guard.end(key)
        self._set(held=None, ended=now if end is None else end)

    def _due(self, key, now):
        """Whether the sessions of the account had their time to come back by themselves."""
        return now >= (self.guard.end(key) or now) + USAGE_WAIT_S

    def _is_ours(self, sid, rec):
        return sid == self.session or (rec["project"], rec["task"]) == (self.repo, self.task)

    def _ours(self, gate):
        """The sessions of this task that the gate still names as to be resumed; one whose record
        cannot be read now counts."""
        out = []
        for sid in gate["resume"]["pending"] if gate["resume"] else ():
            rec, sure = self.guard.record(sid)
            if not sure or rec and self._is_ours(sid, rec):
                out.append(sid)
        return out

    def settle(self, now, quiet):
        """Bring the carry up to date with the resumes: the intents a crash left, then, unless
        `quiet`, the sessions of this task whose suspension ended USAGE_WAIT_S ago and that nobody
        has resumed."""
        try:
            if self.data.get("intents"):
                self._recall()
            for key, gate in () if quiet else self.guard.gates.items():
                if self.data.get("intents"):
                    break   # one is open (another account's too): the next poll settles it first
                ours = self._ours(gate)
                if ours and self._due(key, now):
                    ask = key, gate["resume"]["suspension"], tuple(ours)
                    if now >= self.asked.get(ask, 0):
                        self._resume(key, ask, now)
        except (Exception, SystemExit) as e:
            self.note(f"the sessions to resume could not be asked for: {type(e).__name__}: {e}")

    def _answer(self, command, key, now, **more):
        """lipok_usage.answer, which waits only seconds for a lock and raises nothing."""
        usage, lipok = _load("lipok_usage"), _load("lipok")
        lipok.HOME = pathlib.Path(self.home)
        message = {"provider": key[0], "account": key[1], "holder": self.holder, **more}
        return usage.answer(command, json.dumps(message).encode(), now, lipok.lane_paused, self.home)

    def _resume(self, key, ask, now):
        self.asked[ask] = now + USAGE_RETRY_S
        code, got = self._answer("claim", key, now)
        if code:
            del self.asked[ask]   # claimed or locked: the next poll
            if got["reason"] not in ("claimed", "locked"):
                self.note(f"claim: {got['reason']}: {got['detail']}")
            return
        claim = got["claim"] or {"sessions": []}
        same = {"provider": key[0], "account": key[1], "at": _load("lipok_usage").iso(now)}
        intents = [{**same, "suspension": claim["suspension"], "session": s["id"], "subject": self._subject(s)}
                   for s in claim["sessions"] if self._is_ours(s["id"], s)]
        if not intents:
            return
        # The pair of an earlier resume of the same session is no longer notified, or this one would
        # be no news; and one that is notified while an intent is open was told for it.
        for i in intents:
            self._forget(i)
        if not self._set(intents=intents):   # settle: there are no others
            self._set(intents=None)
            del self.asked[ask]
            return   # nothing was taken: it would be lost with this process
        _crash("after-intent")
        sent, open_ = [], []
        for i in intents:
            code, got = self._answer("take", key, now, session=i["session"])
            if code == 1:      # it may be marked: _recall
                open_.append(i)
            elif code:         # locked, or the claim has passed to another: the next poll
                self.asked.pop(ask, None)
                break          # each other one would wait for the same lock
            elif got["send"]:
                sent.append(i)
        _crash("after-take")
        self._carry(sent, open_)
        _crash("after-taken")

    def _subject(self, s):
        if s["id"] != self.session and re.fullmatch(r"[0-9]{1,9}", s["lane"] or ""):
            return f"lane{s['lane']}"
        return "usage"

    def _carry(self, sent, left):
        """The sessions taken go to the carry, in the same write that drops their intents."""
        self.cur.data["carry"] += [[i["subject"], "USAGE-RESUME", i["session"]] for i in sent]
        self.unsaved = True
        self._set(intents=left)

    def _forget(self, i):
        notified = self.cur.data["notified"]
        pairs = [p for p in notified.pop(i["subject"], []) if p != ["USAGE-RESUME", i["session"]]]
        if pairs:
            notified[i["subject"]] = pairs

    def _recall(self):
        """The intents that were open when a process died, or whose take did not answer: those the
        core has marked as sent to this watcher go to the carry, the others were not taken. One the
        task log says was told (the cursor could not be written since) is among the notified pairs."""
        usage = _load("lipok_usage")
        sent, left = [], []
        for i in self.data["intents"]:
            key = i["provider"], i["account"]
            if ["USAGE-RESUME", i["session"]] in self.cur.data["notified"].get(i["subject"], []):
                continue   # told already (_resume)
            try:
                want = "resume.sent", i["suspension"], i["session"]
                marks = [h.get("by") for h in usage.read_history(*key, self.home)
                         if (h.get("event"), h.get("suspension"), h.get("session")) == want]
                if marks:
                    mine = self.holder in marks
                else:   # a line the core could not write is dropped: its state says when it was sent
                    state, why = usage.read_state(*key, self.home)
                    if state is None and why != "missing":
                        raise OSError(why)
                    mine = bool(state) and state["resumed"].get(i["session"], "") >= i["at"]
            except (OSError, usage.Refused) as e:
                self.note(f"whether {i['session']} was resumed cannot be read yet: {e}")
                left.append(i)
                continue
            if mine:
                sent.append(i)
        self._carry(sent, left)


# --- the local sources ---------------------------------------------------------------------------
# What the 1.1.0 watches saw one process per lane each (watch-session.sh on the worker's transcript,
# `lipok.py stall-check --watch` on the lane state) plus the lines a Manager has not stamped, read
# here in the watcher's own process: a stat of each file every poll, and a file read only when its
# size or time changed (a transcript only from where the last read ended). No process is started.

ERROR_STILL_S = 120           # watch-session.sh: an API error counts once the transcript is still 2 min
QUIET_MIN_DEFAULT = 20        # watch-session.sh's --quiet-min, when the profile has no quiet_window_min
WAIT_DIR_S = 1800             # watch-session.sh's --wait-dir: a transcript folder may appear this late
PROGRESS_WINDOW_H = 3.0       # lipok.py stall-check's defaults (the profile's progress_window_h,
MAX_ATTEMPTS = 3              # max_attempts)
UNSEEN_S = 600                # a worker's line the Manager has not stamped after this long is UNSEEN
SEEN_SLACK_S = 120            # a stamp this much before the status change still answers it (the worker
                              # sends the line and writes its lane-state in one turn, either order)
COALESCE_S = 5.0              # events found within this long of the first go out as one batch
TAIL_BYTES = 4 * 1024 * 1024  # watch-session.sh reads the last 4 MB of a transcript it has not read
IDLE_STATUS = {"none", "DONE", "DROPPED", "PLAN", "DECISION", "BLOCKED", "PAUSED"}
ENDED_STATUS = {"DONE", "DROPPED"}   # a chunk over: its worker's session is no longer watched
PR_WATCH_S = 12 * 3600        # wait-pr.sh's --hours default: a `watch` older than this has ended
UNSEEN_OF = {"REVIEWED": "READY", "DECISION": "DECISION", "BLOCKED": "BLOCKED"}
USAGE_RE = re.compile(r"usage limit|hit your [\w-]+ limit|(session|weekly|daily|monthly|5-hour|opus|"
                      r"sonnet) limit|limit reached|limit will reset|resets? at")
OTHER_RE = re.compile(r"rate.?limit|context|max_tokens|too long|\b429\b")
# Test-only: these variables replace the windows above (seconds) so the tests run in seconds.
WINDOW_ENV = {"error_still": ("LIPOK_WATCH_ERROR_STILL_S", ERROR_STILL_S),
              "quiet": ("LIPOK_WATCH_QUIET_S", None), "wait_dir": ("LIPOK_WATCH_WAIT_DIR_S", WAIT_DIR_S),
              "progress": ("LIPOK_WATCH_PROGRESS_S", None), "unseen": ("LIPOK_WATCH_UNSEEN_S", UNSEEN_S),
              "slack": ("LIPOK_WATCH_SEEN_SLACK_S", SEEN_SLACK_S),
              "coalesce": ("LIPOK_WATCH_COALESCE_S", COALESCE_S)}
# The GitHub source's windows (below), replaced the same way in tests.
GH_FAST_S = 60.0              # between reads while a READY PR waits on its merge
GH_SLOW_S = 300.0             # between reads while no PR is READY
GH_BACKOFF_MAX_S = 900.0      # the longest wait after failed reads
GH_SETTLE_S = 60.0            # a merge this fresh may still be booked by the Manager that made it
GH_MISSING_S = 1200.0         # wait-pr.sh's --missing-min default (20 minutes)
WINDOW_ENV.update({"gh_fast": ("LIPOK_WATCH_GH_FAST_S", GH_FAST_S),
                   "gh_slow": ("LIPOK_WATCH_GH_SLOW_S", GH_SLOW_S),
                   "gh_backoff_max": ("LIPOK_WATCH_GH_BACKOFF_MAX_S", GH_BACKOFF_MAX_S),
                   "gh_settle": ("LIPOK_WATCH_GH_SETTLE_S", GH_SETTLE_S),
                   "gh_missing": ("LIPOK_WATCH_GH_MISSING_S", GH_MISSING_S)})


def window(name):
    """A window in seconds: its test-only variable when set to a number from 0, else the default
    (None for the two the profile gives)."""
    var, default = WINDOW_ENV[name]
    raw = os.environ.get(var)
    if raw is not None:
        try:
            v = float(raw)
            if 0 <= v < float("inf"):
                return v
        except ValueError:
            pass
        raise Broken(f"usage: {var} must be a number of seconds from 0, got {raw!r}")
    return default


def projects_dir():
    """The transcripts' root: LIPOK_PROJECTS_DIR, else ~/.claude/projects (as watch-session.sh)."""
    return pathlib.Path(os.environ.get("LIPOK_PROJECTS_DIR", pathlib.Path.home() / ".claude" / "projects"))


def transcript_folder(value, base=None):
    """lipok.py's transcript_folder(): a folder name under the projects root, a path to such a
    folder, or a session's working directory (every character other than a letter or digit a -)."""
    base = base or projects_dir()
    value = value.rstrip("/\\") or value
    m = re.match(r"^/([A-Za-z])/(.*)$", value)
    if m and os.name == "nt":
        value = f"{m.group(1).upper()}:/{m.group(2)}"
    p = pathlib.Path(value)
    try:
        if p.is_dir() and p.resolve().parent == base.resolve():
            return p
    except OSError:
        pass
    if not re.search(r"[/\\:]", value) and (base / value).is_dir():
        return base / value
    return base / re.sub(r"[^A-Za-z0-9]", "-", value)


def parse_stamp(s):
    """An ISO stamp as lipok.py writes it, as epoch seconds; None when it does not parse."""
    try:
        t = datetime.datetime.fromisoformat(str(s).strip().replace("Z", "+00:00"))
    except ValueError:
        return None
    if t.tzinfo is None:
        t = t.replace(tzinfo=datetime.timezone.utc)
    return t.timestamp()


def _none(v):
    return v in (None, "", "none")


def api_error(record):
    """"LIMIT" or "ERROR" for a transcript record the app marked as an API error, else None -
    watch-session.sh's check, the same words (its text is not kept)."""
    if not (isinstance(record, dict) and record.get("type") == "assistant"
            and record.get("isApiErrorMessage")):
        return None
    c = (record.get("message") or {}).get("content") if isinstance(record.get("message"), dict) else None
    if isinstance(c, list):
        text = " ".join(str(x.get("text", "")) for x in c if isinstance(x, dict))
    else:
        text = str(c)
    low = text.lower()
    return "LIMIT" if USAGE_RE.search(low) and not OTHER_RE.search(low) else "ERROR"


class _Fields:
    """`key: value` files (lane states, report headers) read again only when their size or time
    changed."""

    def __init__(self):
        self.cache = {}

    def read(self, path):
        """The fields, or None when the file does not exist; Broken when it cannot be read."""
        key = str(path)
        try:
            st = _retry(lambda: os.stat(path))
        except FileNotFoundError:
            self.cache.pop(key, None)
            return None
        except OSError as e:
            raise Broken(f"unreadable {pathlib.Path(path).as_posix()}: {e}")
        sig = (st.st_size, st.st_mtime_ns)
        hit = self.cache.get(key)
        if hit and hit[0] == sig:
            return hit[1]
        try:
            text = _retry(lambda: pathlib.Path(path).read_text(encoding="utf-8-sig", errors="replace"))
        except FileNotFoundError:
            return None
        except OSError as e:
            raise Broken(f"unreadable {pathlib.Path(path).as_posix()}: {e}")
        fields = {}
        for line in text.splitlines():
            if line.strip() == "---":
                break   # a report: its header ends here
            if not line.strip() or line.lstrip().startswith("#"):
                continue
            k, sep, v = line.partition(":")
            if sep:
                fields[k.strip()] = v.strip()
        self.cache[key] = (sig, fields, st.st_mtime)
        return fields

    def mtime(self, path):
        hit = self.cache.get(str(path))
        return hit[2] if hit else None


def _newest(folder, suffix=".jsonl"):
    """(path, mtime) of the newest file with `suffix` right in `folder`, or (None, None)."""
    best, best_t = None, None
    try:
        with os.scandir(folder) as it:
            for e in it:
                if not e.name.endswith(suffix):
                    continue
                try:
                    if not e.is_file():
                        continue
                    t = e.stat().st_mtime
                except OSError:
                    continue
                if best_t is None or t > best_t or (t == best_t and e.name > best.name):
                    best, best_t = e, t
    except (FileNotFoundError, NotADirectoryError):
        return None, None
    return (pathlib.Path(best.path), best_t) if best else (None, None)


def _lane_numbers(tdir, lanes=()):
    """The lanes given, else every <task>/lanes/<N> folder."""
    if lanes:
        return list(lanes)
    out = []
    try:
        with os.scandir(pathlib.Path(tdir) / "lanes") as it:
            for e in it:
                if e.name.isdigit() and int(e.name) > 0 and e.is_dir():
                    out.append(int(e.name))
    except (FileNotFoundError, NotADirectoryError):
        pass
    return sorted(out)


class LocalSource:
    """The task's lanes, read on this machine (the module text, "Local sources"). Its state in the
    cursor: per lane the transcript it reads (path, size, offset, the last user/assistant record's
    error), the moment a transcript folder was first missing, and the status changes it is timing."""

    name = "local"

    def __init__(self, home, repo, task, lanes=(), runner=None):
        self.home, self.repo, self.task = pathlib.Path(home), repo, task
        self.guard = UsageGuard(home)
        self.lanes = list(lanes)
        self.tdir = self.home / "projects" / repo.replace("/", "-") / "tasks" / task
        self.armed = time.time()
        self.fields = _Fields()
        self.runner = runner
        self.state = {"transcripts": {}, "missing": {}, "lines": {}}
        self.w = {k: window(k) for k in WINDOW_ENV}

    # cursor state
    def restore(self, state):
        if not isinstance(state, dict):
            return
        for k in self.state:
            if isinstance(state.get(k), dict):
                self.state[k] = state[k]

    def save(self):
        return json.loads(json.dumps(self.state))

    # the lanes and the profile
    def lane_numbers(self):
        return _lane_numbers(self.tdir, self.lanes)

    def profile(self):
        p = self.home / "projects" / self.repo.replace("/", "-") / "project.json"
        try:
            st = os.stat(p)
        except FileNotFoundError:
            return {}
        except OSError:   # held by a writer this poll: the last profile read, read again next poll
            return self._prof[1] if getattr(self, "_prof", None) else {}
        sig = (st.st_size, st.st_mtime_ns)
        if getattr(self, "_prof", None) and self._prof[0] == sig:
            return self._prof[1]
        try:
            d = json.loads(_retry(lambda: p.read_text(encoding="utf-8-sig")))
        except OSError:
            return self._prof[1] if getattr(self, "_prof", None) else {}   # read again next poll
        except ValueError:
            d = {}
        d = d if isinstance(d, dict) else {}
        self._prof = (sig, d)
        return d

    def windows(self):
        prof = self.profile()

        def num(v, default):
            return v if type(v) in (int, float) and not isinstance(v, bool) and v > 0 else default
        quiet = self.w["quiet"]
        if quiet is None:
            quiet = 60 * num(prof.get("quiet_window_min"), QUIET_MIN_DEFAULT)
        progress = self.w["progress"]
        if progress is None:
            progress = 3600 * num(prof.get("progress_window_h"), PROGRESS_WINDOW_H)
        maxa = prof.get("max_attempts")
        maxa = maxa if type(maxa) is int and maxa > 0 else MAX_ATTEMPTS
        return quiet, progress, maxa

    # one poll
    def poll(self, now):
        quiet_s, progress_s, maxa = self.windows()
        out = []
        for n in self.lane_numbers():
            out += self._lane(n, now, quiet_s, progress_s, maxa)
        return out

    def _lane(self, n, now, quiet_s, progress_s, maxa):
        subject = f"lane{n}"
        f = self.fields.read(self.tdir / "lanes" / str(n) / "state.md")
        if f is None:
            return []   # the lane has no state yet: nothing to watch
        ls_path = pathlib.Path(f["lane-state"]) if not _none(f.get("lane-state")) else None
        g = self.fields.read(ls_path) if ls_path else None
        events = []
        report = report_token(g.get("report")) if g is not None else None   # the item's report
        stall = self._stall(f, g, ls_path, now, progress_s, maxa)
        idle = stall[0] == "IDLE"
        if stall[0] == "LOOP":
            events.append((subject, "STALL-LOOP", stall[1], report))
        if f.get("chunk-status", "none") in ENDED_STATUS:
            # the chunk is over: no SESSION-* for it, and a later chunk on the lane starts afresh
            self.state["transcripts"].pop(str(n), None)
            self.state["missing"].pop(str(n), None)
            session = None
        else:
            session = self._session(n, f, now, quiet_s)
        if session and session[0] != "SESSION-QUIET":
            events.append((subject,) + session)
        # A quiet session counted its executors' writes already; a quiet stall counts them here.
        quiet = session is not None and session[0] == "SESSION-QUIET"
        busy = []   # the live reason, read at most once per lane and poll

        def live():
            if not busy:
                busy.append(self._busy(n, f, g, ls_path, now, quiet_s))
            return busy[0]
        if quiet and not idle and not live():
            events.append((subject,) + session)
        if stall[0] == "QUIET" and not self._executor(n, now, quiet_s) and not live():
            events.append((subject, "STALL-QUIET", stall[1]))
        events += [(subject,) + u + (report,) for u in self._unseen(n, f, g, ls_path, now)]
        return [_with_report(e, e[3] if len(e) > 3 else None) for e in events]

    @staticmethod
    def _idle(f):
        """The stall rule's idle lane: paused, a chunk-status in IDLE_STATUS, or a READY PR
        waiting on the merge."""
        return f.get("paused") == "yes" or f.get("chunk-status", "none") in IDLE_STATUS \
            or f.get("pr-status") == "READY"

    def open_work(self):
        """True while a lane of the task is not idle (the stall rule's idle test): its worker
        still has work, so the watch goes on past --hours."""
        for n in self.lane_numbers():
            f = self.fields.read(self.tdir / "lanes" / str(n) / "state.md")
            if f is not None and not self._idle(f):
                return True
        return False

    # the stall rule: lipok.py stall_line(), the same order and words
    def _stall(self, f, g, ls_path, now, progress_s, maxa):
        if self._idle(f):
            return ("IDLE", None)   # waits on the user, the Manager or the merge, or is done
        if g is not None:
            a, key = g.get("attempt", "0"), g.get("key", "none")
            ack = 0
            la = f.get("loop-ack", "none")
            if not _none(la) and not _none(key) and la.rsplit("#", 1)[0] == key.rsplit("#", 1)[0]:
                tail = la.rsplit("#", 1)[-1]
                ack = int(tail) if tail.isdigit() else 0
            pa = g.get("planned-attempts", "none")
            planned = int(pa) if pa.isdigit() and int(pa) > 0 else 1
            limit = ack + maxa if ack else maxa + planned - 1
            if a.isdigit() and int(a) > limit:
                return ("LOOP", self._ref(key))
        last = f.get("progress-line", "none")
        if _none(last):
            last = f.get("last-line", "none")
        if _none(last):
            if g is None:
                return ("OK", None)
            ref_t = self.fields.mtime(ls_path)
            last = _now_iso(ref_t)
        else:
            ref_t = parse_stamp(last)
            if ref_t is None:
                return ("QUIET", "unreadable-progress-line")
        if now - ref_t > progress_s and now - max(ref_t, self._resumed(f, now)) > progress_s:
            return ("QUIET", last if TOKEN_RE.fullmatch(last) and len(last) <= REF_MAX else "unreadable-progress-line")
        return ("OK", None)

    # the worker's transcript: watch-session.sh's events
    def _session(self, n, f, now, quiet_s):
        key = str(n)
        wd = f.get("worker-dir", "none")
        tr = self.state["transcripts"]
        if _none(wd):
            tr.pop(key, None)
            self.state["missing"].pop(key, None)
            return None
        base = projects_dir()
        folder = transcript_folder(wd, base)
        rec = tr.get(key) if isinstance(tr.get(key), dict) else None
        if rec is not None and rec.get("folder") != folder.as_posix():
            rec = None   # the lane has another worker now
        newest, _ = _newest(folder)
        path = None
        if rec is not None and rec.get("path"):
            old = pathlib.Path(rec["path"])
            if old.is_file():
                path = old
                if newest is not None and newest != old:
                    path = newest   # a newer transcript in the folder: the session went on there
            elif newest is not None:
                path = newest
            else:
                moved = self._moved(base, old.name)
                if moved is None:
                    return ("SESSION-GONE", self._ref(old.stem))
                path = moved
        else:
            path = newest
        if path is None:
            miss = self.state["missing"].get(key)
            if not (isinstance(miss, dict) and miss.get("folder") == folder.as_posix()
                    and type(miss.get("since")) in (int, float)):
                miss = self.state["missing"][key] = {"folder": folder.as_posix(), "since": now}
            if now - miss["since"] >= self.w["wait_dir"]:
                return ("SESSION-GONE", self._ref(folder.name))
            return None
        self.state["missing"].pop(key, None)
        if rec is None or rec.get("path") != path.as_posix():
            rec = {"folder": folder.as_posix(), "path": path.as_posix(), "size": -1, "offset": None,
                   "mtime_ns": None, "error": None, "armed": now}
            tr[key] = rec
        if type(rec.get("armed")) not in (int, float):
            rec["armed"] = self.armed   # a record saved before the lane kept its own arming
        try:
            st = _retry(lambda: os.stat(path))
        except FileNotFoundError:
            return ("SESSION-GONE", self._ref(path.stem))
        except OSError as e:
            raise Broken(f"unreadable {path.as_posix()}: {e}")
        if st.st_size != rec.get("size") or st.st_mtime_ns != rec.get("mtime_ns"):
            self._read_new(path, rec, st)
        still = now - st.st_mtime
        active = st.st_mtime
        _sub, sub_t = _newest(path.with_suffix("") / "subagents")
        if sub_t is not None and sub_t > active:
            active = sub_t
        active = max(active, rec["armed"])
        if still >= self.w["error_still"] and rec.get("error") in ("LIMIT", "ERROR"):
            return ("SESSION-" + rec["error"], self._ref(f"{path.stem}@{rec.get('at')}"))
        if now - active >= quiet_s:
            active = max(active, self._resumed(f, now))
        if now - active >= quiet_s:
            return ("SESSION-QUIET", self._ref(f"{path.stem}@{int(active)}"))
        return None

    def _resumed(self, f, now):
        """When the last suspension of the account of the lane's worker ended (its clocks start
        there), 0 when there was none or it cannot be told."""
        return self.guard.last_end(None if _none(f.get("worker")) else f["worker"], now) or 0

    @staticmethod
    def _ref(text):
        return (_escape(text) or "-")[:REF_MAX]

    @staticmethod
    def _moved(base, name):
        """watch-session.sh's check: a vanished transcript of that name in any project folder."""
        best, best_t = None, None
        try:
            folders = [e.path for e in os.scandir(base) if e.is_dir()]
        except OSError:
            return None
        for d in folders:
            p = pathlib.Path(d) / name
            try:
                t = p.stat().st_mtime
            except OSError:
                continue
            if best_t is None or t > best_t:
                best, best_t = p, t
        return best

    def _read_new(self, path, rec, st):
        """Read what the transcript gained since `offset` (whole lines only) and keep the error of
        its last user/assistant record. A transcript not read before, or one that shrank, is read
        from its last TAIL_BYTES, its first (cut) line left out, as watch-session.sh reads it."""
        size, off = st.st_size, rec.get("offset")
        fresh = type(off) is not int or off > size or off < 0
        start = max(0, size - TAIL_BYTES) if fresh else off
        try:
            with open(path, "rb") as fh:
                fh.seek(start)
                data = fh.read(size - start)
        except FileNotFoundError:
            return
        except OSError as e:
            raise Broken(f"unreadable {path.as_posix()}: {e}")
        cut = data.rfind(b"\n") + 1   # a line still being written waits for the next read
        whole = data[:cut]
        lines = whole.split(b"\n")[:-1]   # whole lines (the last element is after the last newline)
        if fresh and start > 0 and lines:
            lines = lines[1:]
        if fresh:
            rec["error"], rec["at"] = None, None
        pos = start + cut   # walked back to where each line ends
        ends = []
        for line in reversed(lines):
            ends.append(pos)
            pos -= len(line) + 1
        for line, end in zip(lines, reversed(ends)):
            if b'"type"' not in line:
                continue
            try:
                d = json.loads(line.decode("utf-8", errors="replace"))
            except ValueError:
                continue
            if isinstance(d, dict) and d.get("type") in ("user", "assistant"):
                rec["error"] = api_error(d)   # the kind only: no transcript text is kept
                rec["at"] = end   # the end of the last user/assistant record: the error's ref
        rec["offset"] = start + cut
        rec["size"], rec["mtime_ns"] = size, st.st_mtime_ns

    # the live reasons a quiet lane is not stalled
    def _executor(self, n, now, quiet_s):
        """True when one of the worker's subagent (executor) transcripts was written within the
        quiet window."""
        tr = self.state["transcripts"].get(str(n))
        if isinstance(tr, dict) and tr.get("path"):
            _sub, sub_t = _newest(pathlib.Path(tr["path"]).with_suffix("") / "subagents")
            return sub_t is not None and now - sub_t < quiet_s
        return False

    def _busy(self, n, f, g, ls_path, now, quiet_s):
        """The first live reason other than an executor the lane is working though nothing it
        writes moved, or "": its PR watch armed, its gate run writing output or holding (or
        waiting for) its locks, a lock of the lane held or waited for by a live process, a hub
        job of the lane running or waiting in the hub queue."""
        chunk = f.get("chunk", "none")
        if g is not None and not _none(g.get("watch")):
            # the worker waits on its own wait-pr.sh, which writes nothing until it exits; that
            # watch ends within its --hours (12 by default), and the worker writes its lane-state
            # every turn, so a lane-state older than that names a watch that has ended
            t = self.fields.mtime(ls_path)
            if t is not None and now - t < PR_WATCH_S:
                return "watch"
        gate = g is not None and not _none(g.get("gate-run"))
        if not _none(chunk) and gate:
            # gate-run names the worker's background task; the run writes <work>/<slug>/gate-<pr>/
            # gate.txt under the chunk's folder (references/worker.md, "To READY")
            work = self.tdir / "chunks" / chunk / "work"
            try:
                with os.scandir(work) as slugs:
                    dirs = [d.path for d in slugs if d.is_dir()]
            except OSError:
                dirs = []
            for d in dirs:
                try:
                    with os.scandir(d) as it:
                        outs = [e.path for e in it if e.name.startswith("gate-") and e.is_dir()]
                except OSError:
                    continue   # gone mid-scan: the other slugs are still read
                for o in outs:
                    try:
                        if now - os.stat(os.path.join(o, "gate.txt")).st_mtime < quiet_s:
                            return "gate-run"
                    except OSError:
                        pass
        holders = [f"{self.repo}:{self.task}/L{n}/"]
        if gate:
            # gate-run under gate_resources runs as `lock run --holder gate-run/<job>`: a gate
            # that prints nothing for a while is live while that lock run or its command is
            # (any gate run of the repository: the holder does not name the lane)
            holders.append(f"{self.repo}:gate-run/")
        if self._lock_live(holders):
            return "lock"
        if not _none(chunk) and self._hub_live(chunk):
            return "hub"
        return ""

    def _lock_live(self, holders):
        """A lock under <LIPOK_HOME>/locks whose holder starts with one of `holders` and whose
        lock run (or its command) is alive by pid and start time (lipok_hub.why_lock), or a
        ticket of such a holder in a lock queue (locks/.queue/<res>/: a lock run waiting its
        turn) whose owner is alive by pid and start time (lipok_hub.queue_tickets, liveness as
        lipok.py's live_tickets judges it; nothing is removed)."""
        locks = self.home / "locks"
        prefix = tuple(holders)
        try:
            names = [e.name for e in os.scandir(locks) if e.is_dir() and not e.name.startswith(".")]
        except (FileNotFoundError, NotADirectoryError):
            return False
        hub = None
        for name in sorted(names):
            try:
                holder = (locks / name / "holder").read_text(encoding="utf-8", errors="replace")
            except OSError:
                continue
            if not holder.strip().startswith(prefix):
                continue
            hub = hub or _load("lipok_hub")
            try:
                rec, _queue = hub.why_lock(locks, name)
            except Exception:
                continue   # gone or unreadable since the listing
            o = (rec or {}).get("owner") or {}
            if "alive" in (o.get("state"), o.get("child_state")):
                return True
        try:
            queues = sorted(e.path for e in os.scandir(locks / ".queue") if e.is_dir())
        except OSError:
            queues = []
        runner = space = None
        for q in queues:
            try:
                if not os.listdir(q):   # lock run leaves an empty queue folder behind
                    continue
            except OSError:
                continue
            if hub is None:
                hub = _load("lipok_hub")
            if runner is None:
                runner, space = self.runner or _runner(), hub.pid_space()
            try:
                tickets = hub.queue_tickets(pathlib.Path(q), lambda: runner, space, time.time())
            except Exception:
                continue   # gone or unreadable since the listing
            for t in tickets:
                if t.get("state") == "alive" and str(t.get("holder", "")).startswith(prefix):
                    return True
        return False

    def _hub_live(self, chunk):
        """A running job in the hub ledger (lipok_hub.ledger_view) with a pid proven alive whose
        output lies in this lane's chunk folder (an executor's `hub run --out <work>/...`), or a
        job waiting in the hub queue whose entry's output lies there and that the hub still keeps
        (lipok_hub.waiter_kept)."""
        ledger, queue = self.home / "hub" / "ledger", self.home / "hub" / "queue"

        def jsons(d):
            try:
                return sorted(p for p in d.iterdir() if p.suffix == ".json")
            except (FileNotFoundError, NotADirectoryError):
                return []
        # the queue is listed first: admission writes the ledger entry before it removes the
        # queue entry, so a job admitted between the two listings is in one of them
        waiters, entries = jsons(queue), jsons(ledger)
        if not entries and not waiters:
            return False
        hub = _load("lipok_hub")
        runner, space = self.runner or _runner(), hub.pid_space()
        fold = (lambda t: t.lower()) if os.name == "nt" else (lambda t: t)
        root = fold((self.tdir / "chunks" / chunk).resolve().as_posix().rstrip("/") + "/")

        def here(out):
            try:
                return isinstance(out, str) and fold(pathlib.Path(out).resolve().as_posix()).startswith(root)
            except (OSError, ValueError):
                return False
        for p in waiters:
            q = _read(p)
            if q is not None and here(q.get("output")):
                try:
                    if hub.waiter_kept(q, runner, space, time.time()):
                        return True
                except Exception:
                    continue   # a broken entry is not a reason
        # the ledger is read again here, not from `entries`: a waiter admitted since the listing
        # has left the queue and is in the ledger now
        view = hub.ledger_view(self.home, time.time(), runner, space)
        for e in view.get("running", []):
            if not e.get("alive_pids") or not isinstance(e.get("job"), str):
                continue
            rec = _read(ledger / f"{e['job']}.json") or {}
            if here(rec.get("output")):
                return True
        return False

    # lines the Manager has not stamped
    def _unseen(self, n, f, g, ls_path, now):
        """UNSEEN-<line> <key> for a READY, DECISION, BLOCKED or CHUNK_DONE the worker's files show
        and the Manager's state.md has not stamped UNSEEN_S after the change was first seen (a
        DECISION or BLOCKED raised after READY at once)."""
        key = str(n)
        lines = self.state["lines"]
        kind, ref, path = None, None, None
        chunk = f.get("chunk", "none")
        done = self.tdir / "chunks" / chunk / "done.md" if not _none(chunk) else None
        if done is not None and done.is_file():
            ck = f.get("chunk-key", "none")
            kind, ref, path = "CHUNK_DONE", ck if not _none(ck) else f"{self.task}/L{n}/{chunk}", done
        elif g is not None and not _none(g.get("key")):
            # the report's DECISION or BLOCKED first: after READY the worker raises BLOCKED in
            # the report while the lane-state still says REVIEWED
            r = self.fields.read(pathlib.Path(g["report"])) if not _none(g.get("report")) else None
            if r and r.get("STATUS") in ("DECISION", "BLOCKED") and r.get("KEY") == g["key"]:
                kind, ref, path = r["STATUS"], g["key"], pathlib.Path(g["report"])
            elif g.get("status") in UNSEEN_OF:
                kind, ref, path = UNSEEN_OF[g["status"]], g["key"], None
        if kind is None or _none(ref) or not TOKEN_RE.fullmatch(ref):
            lines.pop(key, None)
            return []
        rec = lines.get(key)
        if not (isinstance(rec, dict) and rec.get("kind") == kind and rec.get("ref") == ref
                and type(rec.get("since")) in (int, float)):
            path = path or ls_path
            try:
                since = min(os.stat(path).st_mtime, now)
            except OSError:
                since = now
            rec = lines[key] = {"kind": kind, "ref": ref, "since": since}
        if rec.get("seen") is True:
            return []   # answered once: an ANSWERED that closed the wait does not make it unseen
        if self._seen(kind, f, g, rec["since"]):
            rec["seen"] = True
            return []
        # A DECISION or BLOCKED raised after READY (the Manager's pr-status READY for the
        # lane-state's PR) is told at once: the PR it stands on is waiting on the merge.
        after_ready = kind in ("DECISION", "BLOCKED") and f.get("pr-status") == "READY" \
            and g is not None and not _none(f.get("pr")) and f.get("pr") == g.get("pr")
        if now - rec["since"] < self.w["unseen"] and not after_ready:
            return []
        return [("UNSEEN-" + kind, ref[:REF_MAX])]

    def _seen(self, kind, f, g, since):
        """The Manager's state.md answers the line with what `lipok.py line` (or the step after it)
        leaves for that line only: for READY and CHUNK_DONE a progress-line from the change on (less
        SEEN_SLACK_S; ALIVE and LANE stamp only last-line, so they answer nothing), pr-status READY
        or REDIRECTED for the lane-state's PR, chunk-status DONE or DROPPED; for DECISION and
        BLOCKED an open decision wait or a chunk-status of the same name."""
        if kind in ("READY", "CHUNK_DONE"):
            pl = f.get("progress-line", "none")
            stamp = None if _none(pl) else parse_stamp(pl)
            if stamp is not None and stamp >= since - self.w["slack"]:
                return True
        if kind == "READY":
            return f.get("pr-status") in ("READY", "REDIRECTED") and g is not None and \
                not _none(f.get("pr")) and f.get("pr") == g.get("pr")
        if kind in ("DECISION", "BLOCKED"):
            return f.get("wait-kind") == "decision" or f.get("chunk-status") == kind
        return f.get("chunk-status") in ("DONE", "DROPPED")


def local_sources(home, repo, task, lanes=()):
    """One LocalSource over the task's lanes."""
    return [LocalSource(home, repo, task, lanes)]


# --- the GitHub source ---------------------------------------------------------------------------
# What the 1.1.0 watches read with one `gh pr view` per PR every 3 minutes (wait-pr.sh, one process
# per lane), read here for every open PR of the task's lanes in one `gh api graphql` call.

GH_MAX_FAILS = 10             # wait-pr.sh: 10 failed reads in a row are an error...
GH_FAIL_S = 1800.0            # ...as are failed reads for 30 minutes (wait-pr.sh's 10 x 3 min)
GH_RATE_LOW = 100             # fewer points left than this: no read before the rate limit resets
GH_RATE_WAIT_MAX_S = 3600.0   # the longest wait for a reset
GH_TIMEOUT_S = 8              # one call's limit: below STOP_GRACE_S (no stop request is seen meanwhile)
GH_CLEAR_READS = 3            # a standing github:ERROR ends after this many good reads in a row...
GH_CLEAR_S = 600.0            # ...the first of them at least this long ago (a flap is one error)
AUTH_RE = re.compile(r"http 401|bad credentials|gh auth login|authentication required", re.I)
FAILED_CONCLUSIONS = {"FAILURE", "TIMED_OUT", "CANCELLED", "ACTION_REQUIRED", "STARTUP_FAILURE"}
PR_FIELDS = ("number state mergedAt mergeCommit{oid} headRefOid commits(last:1){nodes{commit{"
             "statusCheckRollup{contexts(first:100){totalCount nodes{__typename ... on CheckRun{name status "
             "conclusion} ... on StatusContext{context state}}}}}}}")
REPORT_HEAD_RE = re.compile(r"(?:^|\s)HEAD:\s*([0-9a-f]{7,40})\b")


def gh_query(numbers):
    """The one GraphQL query for these PR numbers: each PR under the alias p<N>, and the rate
    limit's state in the same call."""
    prs = " ".join(f"p{n}: pullRequest(number:{n}){{{PR_FIELDS}}}" for n in numbers)
    return ("query($owner:String!,$name:String!){rateLimit{remaining limit resetAt cost} "
            f"repository(owner:$owner,name:$name){{{prs}}}}}")


def rollup(pr):
    """(checks, pending, failed names, every name) of a PR node's statusCheckRollup, counted as
    wait-pr.sh counts them: a check run not COMPLETED or a status PENDING or EXPECTED pends; a
    conclusion in FAILED_CONCLUSIONS or a status FAILURE or ERROR failed. Checks past the first
    100 are not read: they count as pending, never as green."""
    nodes, total = [], 0
    try:
        commit = pr["commits"]["nodes"][-1]["commit"]
        ctx = (commit.get("statusCheckRollup") or {}).get("contexts") or {}
        nodes = ctx.get("nodes") or []
        total = ctx.get("totalCount") if type(ctx.get("totalCount")) is int else 0
    except (KeyError, IndexError, TypeError, AttributeError):
        pass
    pending, failed, names = (1 if total > len(nodes) else 0), [], []
    for c in nodes:
        if not isinstance(c, dict):
            continue
        name = c.get("name") or c.get("context") or ""
        names.append(name)
        status, state = c.get("status") or "COMPLETED", c.get("state") or ""
        if status != "COMPLETED" or state in ("PENDING", "EXPECTED"):
            pending += 1
        if (c.get("conclusion") or "") in FAILED_CONCLUSIONS or state in ("FAILURE", "ERROR"):
            failed.append(name)
    return len(names), pending, failed, names


class _Keep:
    """A PR whose part of the answer failed: its last events stand."""


class GitHubSource:
    """Every open PR of the task's lanes, read from GitHub (the module text, "The GitHub source").
    Its state in the cursor: the head on which a READY PR was last seen not green, when a
    required check was first found missing on a head, when each merge was first seen, the last
    events reported (said again while a read fails), and the reads' backoff (failures in a row,
    no read before)."""

    name = "github"

    def __init__(self, home, repo, task, lanes=()):
        self.home, self.repo, self.task = pathlib.Path(home), repo, task
        self.lanes = list(lanes)
        self.tdir = self.home / "projects" / repo.replace("/", "-") / "tasks" / task
        self.fields = _Fields()
        self.w = {k: window(k) for k in ("gh_fast", "gh_slow", "gh_backoff_max", "gh_settle",
                                         "gh_missing")}
        self.state = {"spoiled": {}, "missing": {}, "merged": {}, "merged_ref": {}, "last": []}
        self.cache = None        # (the PR numbers read, {number: node, None or _Keep}) of the last read
        self.read_at = None      # when that read was made
        self.wait_until = None   # no read before this (a backoff or a rate limit)
        self.fails = 0           # failed reads in a row
        self.hard = 0            # of them, the ones that were not the rate limit
        self.first_fail = None   # when the first hard one was made
        self.error = None       # why GitHub cannot be read (github:ERROR <reason>), or None
        self.good = 0            # good reads in a row while that error stands
        self.good_since = None   # when the first of them was made
        self.reports = {}        # {number: the report token of the lane-state naming that PR}
        self._prof = None

    def restore(self, state):
        if not isinstance(state, dict):
            return
        for k in ("spoiled", "missing", "merged", "merged_ref"):
            if isinstance(state.get(k), dict):
                self.state[k] = state[k]
        if isinstance(state.get("last"), list):
            self.state["last"] = [list(e) for e in state["last"]
                                  if isinstance(e, list) and len(e) == 3 and all(isinstance(x, str) for x in e)]
        r = state.get("reads")
        if isinstance(r, dict):
            for k in ("wait_until", "first_fail", "good_since"):
                if type(r.get(k)) in (int, float):
                    setattr(self, k, r[k])
            for k in ("fails", "hard", "good"):
                if type(r.get(k)) is int and r[k] >= 0:
                    setattr(self, k, r[k])
            if isinstance(r.get("error"), str) and TOKEN_RE.fullmatch(r["error"]):
                self.error = r["error"]

    def save(self):
        d = json.loads(json.dumps(self.state))
        d["reads"] = {"wait_until": self.wait_until, "fails": self.fails, "hard": self.hard,
                      "first_fail": self.first_fail, "error": self.error, "good": self.good,
                      "good_since": self.good_since}
        return d

    def open_work(self):
        """True while a lane names a PR the Manager has not booked (what the next read reads)."""
        return bool(self.prs())

    # what to read
    def prs(self):
        """{number: (READY?, the head its report names or None)} for every PR a lane names that
        the Manager has not booked: state.md's pr (READY when its pr-status is READY) and the
        lane-state's pr. The report's HEAD is the head verify-pr checked against the PR. Each
        PR's report token (the report of the lane-state naming it) goes to self.reports."""
        out = {}
        self.reports = {}
        for n in _lane_numbers(self.tdir, self.lanes):
            f = self.fields.read(self.tdir / "lanes" / str(n) / "state.md")
            if f is None:
                continue
            booked = {int(b) for b in f.get("booked", "none").replace(" ", "").split(",")
                      if b.isascii() and b.isdigit()}
            g = self.fields.read(pathlib.Path(f["lane-state"])) if not _none(f.get("lane-state")) else None
            for pr, ready in ((f.get("pr", "none"), f.get("pr-status") == "READY"),
                              ((g or {}).get("pr", "none"), False)):
                if not (pr.isascii() and pr.isdigit() and int(pr) > 0) or int(pr) in booked:
                    continue
                if g is not None and g.get("pr") == pr and int(pr) not in self.reports:
                    rt = report_token(g.get("report"))
                    if rt is not None:
                        self.reports[int(pr)] = rt
                was = out.get(int(pr), (False, None))
                head = was[1]
                if ready and g is not None and g.get("pr") == pr and not _none(g.get("report")):
                    try:
                        r = self.fields.read(pathlib.Path(g["report"])) or {}
                    except Broken:   # a report that cannot be read names no head: green is news
                        r = {}
                    # `BRANCH: <b>   HEAD: <sha>` is one line of the report: its field is BRANCH
                    mt = REPORT_HEAD_RE.search(" ".join(f"{k}: {r[k]}" for k in ("BRANCH", "HEAD") if k in r))
                    head = mt.group(1) if mt else head
                out[int(pr)] = (was[0] or ready, head)
        return out

    def required(self):
        """The profile's required_checks, [] when the project has no profile, None when the
        profile cannot be read (wait-pr.sh: an unreadable profile is never "none")."""
        p = self.home / "projects" / self.repo.replace("/", "-") / "project.json"
        try:
            st = os.stat(p)
        except FileNotFoundError:
            return []
        except OSError:
            return self._prof[1] if self._prof else None
        sig = (st.st_size, st.st_mtime_ns)
        if self._prof and self._prof[0] == sig:
            return self._prof[1]
        try:
            d = json.loads(_retry(lambda: p.read_text(encoding="utf-8-sig")))
        except OSError:
            return self._prof[1] if self._prof else None
        except ValueError:
            return None
        if not isinstance(d, dict):
            return None
        req = d.get("required_checks")
        if req is not None and not isinstance(req, list):
            return None
        req = [x.strip() for x in req or [] if isinstance(x, str) and x.strip()]
        self._prof = (sig, req)
        return req

    def _last(self, subjects):
        return [tuple(e) for e in self.state["last"] if e[0] in subjects]

    # one poll
    def poll(self, now):
        prs = self.prs()
        if not prs:   # nothing to read: no call
            self.cache, self.read_at, self.error, self.good, self.good_since = None, None, None, 0, None
            self.state.update(spoiled={}, missing={}, merged={}, merged_ref={}, last=[])
            return []
        req = self.required() if any(r for r, _h in prs.values()) else []
        interval = self.w["gh_fast"] if any(r for r, _h in prs.values()) else self.w["gh_slow"]
        ready = {n for n, (r, _h) in prs.items() if r}
        # due: a new PR, a PR READY since the last read (its CI is judged from now on), or the time
        due = self.cache is None or not set(prs) <= set(self.cache[0]) or not ready <= self.cache[2] \
            or self.read_at is None or now >= self.read_at + interval
        if self.wait_until is not None and now < self.wait_until:
            due = False
        if due:
            self._read(sorted(prs), now, interval, ready)
        tail = [("github", "ERROR", self.error)] if self.error else []
        if req is None:   # a READY PR's CI cannot be judged without the profile
            tail.append(("github", "ERROR", "profile-unreadable"))
        if self.cache is None:   # no read has worked yet: what was reported before stands
            return self._reported(self._last({f"pr{n}" for n in prs})) + tail
        events = []
        for n in sorted(prs):
            node = self.cache[1].get(n, _Keep)
            if node is not _Keep and req is None and prs[n][0] and isinstance(node, dict) \
                    and node.get("state") == "OPEN":
                node = _Keep   # its CI events: what was said stands
            if node is _Keep:
                events += self._last({f"pr{n}"})
            else:
                events += self._events(n, node, prs[n], req, now, n in self.cache[2])
        for k in ("spoiled", "missing", "merged", "merged_ref"):
            for key in [k2 for k2 in self.state[k] if not (k2.isdigit() and int(k2) in prs)]:
                del self.state[k][key]
        self.state["last"] = [list(e) for e in events]
        return self._reported(events) + tail

    def _reported(self, events):
        """The events, each pr<N> one with the report of the lane-state naming PR N appended."""
        return [_with_report(e, self.reports.get(int(e[0][2:])) if e[0][2:].isdigit() else None)
                for e in events]

    def _fail(self, now, interval, msg, rate=False, error=None):
        """A failed read: the backoff, the count, and the standing error once it is one (a run of
        good reads toward its end starts again, unless the failure is the rate limit)."""
        self.fails += 1
        if not rate:
            self.good, self.good_since = 0, None
            self.hard += 1
            if self.first_fail is None:
                self.first_fail = now
        if error:
            self.error = error
        elif AUTH_RE.search(msg):
            self.error = "auth"   # gh is not signed in, or its token was refused: no retry mends it
        elif self.hard >= GH_MAX_FAILS or (self.hard and now - self.first_fail >= GH_FAIL_S):
            self.error = "reads-failing"
        self.wait_until = now + min(interval * 2 ** min(self.fails, 30),
                                    max(self.w["gh_backoff_max"], interval))
        if self.first_fail is not None and not self.error and self.first_fail + GH_FAIL_S > now:
            # the read that judges the 30 minutes comes when they are up, not a backoff later
            self.wait_until = min(self.wait_until, self.first_fail + GH_FAIL_S)
        print(f"WATCH github read failed ({error or ('rate limit' if rate else self.hard)}): {msg}",
              file=sys.stderr)

    def _read(self, numbers, now, interval, ready=frozenset()):
        """One `gh api graphql` call for every PR; the cache, or a backoff on failure. LIPOK_GH is
        split as a POSIX shell would (lipok.py's way): a Windows path in it takes forward slashes."""
        cmd = shlex.split(os.environ.get("LIPOK_GH", "gh")) + [
            "api", "graphql", "-f", f"query={gh_query(numbers)}",
            "-f", f"owner={self.repo.split('/')[0]}", "-f", f"name={self.repo.split('/')[1]}"]
        try:
            p = subprocess.run(cmd, capture_output=True, text=True, encoding="utf-8",
                               errors="replace", timeout=GH_TIMEOUT_S, stdin=subprocess.DEVNULL)
            out, err = p.stdout, p.stderr
        except OSError as e:
            return self._fail(now, interval, f"cannot run {cmd[0]}: {e}", error="no-gh")
        except subprocess.TimeoutExpired:
            out, err = "", f"no answer in {GH_TIMEOUT_S} s"
        try:
            d = json.loads(out)
        except ValueError:
            d = None
        data = d.get("data") if isinstance(d, dict) else None
        errors = [e for e in (d.get("errors") or []) if isinstance(e, dict)] if isinstance(d, dict) else []
        repo = data.get("repository") if isinstance(data, dict) else None
        if isinstance(data, dict) and repo is None and any(
                e.get("type") == "NOT_FOUND" and (e.get("path") or [None])[0] == "repository" for e in errors):
            return self._fail(now, interval, f"repository {self.repo} not found",
                              error="repository-not-found")
        # an error on one PR's part (path repository.p<N>...) spoils that PR only
        per_pr, others = {}, []
        for e in errors:
            path = e.get("path") or []
            alias = path[1] if len(path) > 1 and path[0] == "repository" else None
            if isinstance(alias, str) and re.fullmatch(r"p[0-9]+", alias) and int(alias[1:]) in numbers:
                per_pr.setdefault(int(alias[1:]), []).append(e)
            else:
                others.append(e)
        if isinstance(repo, dict) and not others:
            nodes = {}
            for n in numbers:
                errs = per_pr.get(n, [])
                if errs and not all(e.get("type") == "NOT_FOUND" for e in errs):
                    nodes[n] = _Keep
                    print(f"WATCH github PR {n}: " + " ".join(str(e.get("message", "")) for e in errs)[:200],
                          file=sys.stderr)
                else:
                    nodes[n] = repo.get(f"p{n}")
            self.cache = (list(numbers), nodes, set(ready))   # the PRs READY when read
            self.read_at, self.wait_until, self.fails, self.hard = now, None, 0, 0
            self.first_fail = None
            if self.error is not None:
                # a standing error ends only after a run of good reads: one that flaps (error,
                # good read, error) stays one error, notified once
                self.good += 1
                if self.good_since is None:
                    self.good_since = now
                if self.good >= GH_CLEAR_READS and now - self.good_since >= GH_CLEAR_S:
                    self.error, self.good, self.good_since = None, 0, None
            rl = data.get("rateLimit") if isinstance(data.get("rateLimit"), dict) else {}
            left, reset = rl.get("remaining"), parse_stamp(rl.get("resetAt")) if rl.get("resetAt") else None
            if type(left) is int and left < GH_RATE_LOW and reset is not None:
                self.wait_until = min(max(reset, now + interval), now + GH_RATE_WAIT_MAX_S)
            return
        msg = " ".join(str(e.get("message", "")) for e in others) or (err or out).strip()
        msg = re.sub(r"\s+", " ", msg)[:200] or "no output"
        rate = "rate limit" in msg.lower() or any(e.get("type") == "RATE_LIMITED" for e in others)
        self._fail(now, interval, msg, rate=rate)

    def _events(self, n, pr, ready_head, req, now, read_ready=True):
        """wait-pr.sh's events for one PR (subject pr<N>): MERGED and CLOSED for every PR, the CI
        events only for a READY one."""
        ready, verified = ready_head
        s, key = f"pr{n}", str(n)
        if not isinstance(pr, dict):
            return [(s, "NOT-FOUND", key)]
        state = pr.get("state")
        if state == "MERGED":
            seen = self.state["merged"].setdefault(key, now)
            at = parse_stamp(pr.get("mergedAt")) if pr.get("mergedAt") else None
            since = min(seen, at) if at is not None else seen
            if now - since < self.w["gh_settle"]:
                return []
            oid = (pr.get("mergeCommit") or {}).get("oid") or "-"
            ref = oid if TOKEN_RE.fullmatch(oid) else "-"
            if self.state["merged_ref"].get(key) == "-":
                ref = "-"   # said without its sha (GitHub had none yet): the sha is the same merge
            elif ref == "-":
                self.state["merged_ref"][key] = "-"
            return [(s, "MERGED", ref)]
        self.state["merged"].pop(key, None)
        self.state["merged_ref"].pop(key, None)
        if state == "CLOSED":
            return [(s, "CLOSED", key)]
        head = pr.get("headRefOid") or ""
        if not ready or not re.fullmatch(r"[0-9a-f]{7,40}", head):
            self.state["spoiled"].pop(key, None)
            self.state["missing"].pop(key, None)
            return []
        checks, pending, failed, names = rollup(pr)
        missing = [r for r in req if r not in names]
        short = head[:9]
        if read_ready and not (checks > 0 and not pending and not failed and not missing):
            self.state["spoiled"][key] = head
        if missing and not failed and pending == 0:
            m = self.state["missing"].get(key)
            if not (isinstance(m, list) and len(m) == 2 and m[0] == head and type(m[1]) in (int, float)):
                m = self.state["missing"][key] = [head, now]
            return [(s, "CI-MISSING", short)] if now - m[1] >= self.w["gh_missing"] else []
        self.state["missing"].pop(key, None)
        if checks == 0 or pending:
            return []
        if failed:
            return [(s, "CI-FAIL", short)]
        # Green on the head the report names (the head verify-pr checked) is the Manager's own
        # finding while this watcher has not seen that head other than green: no wake.
        if verified and head.startswith(verified) and self.state["spoiled"].get(key) != head:
            return []
        return [(s, "CI-GREEN", short)]


def github_sources(home, repo, task, lanes=()):
    """One GitHubSource over the task's lanes."""
    return [GitHubSource(home, repo, task, lanes)]


# --- the command line ----------------------------------------------------------------------------

class _Parser(argparse.ArgumentParser):
    def error(self, message):
        raise Broken(f"usage: {message}")


def _at_least(floor):
    """An argparse type: a finite number above 0 and at least `floor`."""
    def check(text):
        try:
            v = float(text)
        except ValueError:
            raise argparse.ArgumentTypeError(f"not a number: {text}")
        if not (v > 0 and v >= floor) or v == float("inf"):
            raise argparse.ArgumentTypeError(f"below {floor:g}: {text}" if floor else f"not above 0: {text}")
        return v
    return check


_positive = _at_least(0)


def _lanes(text):
    try:
        lanes = [int(x) for x in text.split(",") if x.strip()]
    except ValueError:
        raise argparse.ArgumentTypeError(f"lanes are whole numbers separated by commas: {text}")
    if any(n <= 0 for n in lanes) or len(set(lanes)) != len(lanes):
        raise argparse.ArgumentTypeError(f"lanes are distinct numbers above 0: {text}")
    return lanes


def _seq(text):
    if not (text.isascii() and text.isdigit()):
        raise argparse.ArgumentTypeError(f"a seq is a whole number from 0: {text}")
    return int(text)


def _watch_args(w):
    """The options of `watch` and `arm`."""
    w.add_argument("--repo", required=True)
    w.add_argument("--task", required=True)
    w.add_argument("--session", required=True, help="the Manager's session id")
    w.add_argument("--lanes", type=_lanes, default=[], help="lane numbers, e.g. 1,2")
    w.add_argument("--adopt", action="store_true", help="take over a live watcher of this session and "
                   "task (arm: of the task)")
    w.add_argument("--every", type=_at_least(MIN_EVERY_S), default=DEFAULT_EVERY_S, help="seconds between polls")
    w.add_argument("--hours", type=_positive, default=DEFAULT_HOURS, help="after this long a watch with no open work ends; with open work its clock "
                   "starts again")
    w.add_argument("--record-every", type=_at_least(MIN_RECORD_EVERY_S), default=RECORD_EVERY_S,
                   help="seconds between record writes (at least this long apart)")
    w.add_argument("--once", action="store_true", help="poll once, then end")
    w.add_argument("--resume", action="store_true", help="re-arm after a notification")
    w.add_argument("--ack", type=_seq, default=None,
                   help="with --resume: the seq of the notification read (appends watch.acked)")


def _parser():
    p = _Parser(prog="lipok_watch.py", description=__doc__.split("\n\n")[0],
                formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = p.add_subparsers(dest="cmd", parser_class=_Parser)
    sub.required = True
    for name, text in (("watch", "watch one task for one Manager session until a batch"),
                       ("arm", "watch as `watch` does, unless a live watcher of the task runs "
                               "(any session): then start nothing and name it")):
        _watch_args(sub.add_parser(name, help=text))
    sub.add_parser("list", help="the registered watchers")
    s = sub.add_parser("stop", help="stop a task's watchers, by identity")
    s.add_argument("--repo", required=True)
    s.add_argument("--task", required=True)
    s.add_argument("--grace", type=_positive, default=STOP_GRACE_S,
                   help="seconds a watcher gets to end itself")
    return p


def _check_ids(a):
    if not REPO_RE.fullmatch(a.repo):
        raise Broken(f"bad --repo {a.repo!r}: owner/name")
    if not TASK_RE.fullmatch(a.task):
        raise Broken(f"bad --task {a.task!r}: t<n>")
    if getattr(a, "session", None) is not None and not SESSION_RE.fullmatch(a.session):
        raise Broken(f"bad --session {a.session!r}: letters, digits and . _ : - only")


def _fmt(v):
    return "-" if v in (None, "", []) else ",".join(map(str, v)) if isinstance(v, list) else str(v)


def main(argv=None, sources=None):
    try:   # the line holds "·" and a ref may hold any character: UTF-8 whatever the console's code page
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    try:
        a = _parser().parse_args(argv)
        if a.cmd in ("watch", "arm"):
            _check_ids(a)
            if a.ack is not None and not a.resume:
                raise Broken("usage: --ack needs --resume")
            if sources is None:
                sources = (local_sources(lipok_home(), a.repo, a.task, a.lanes)
                           + github_sources(lipok_home(), a.repo, a.task, a.lanes))
            try:
                code, _ = watch(lipok_home(), a.repo, a.task, a.session, a.lanes, a.every, a.hours,
                                a.adopt, a.once, a.record_every, sources,
                                emit=lambda line: print(line, flush=True), ack=a.ack,
                                arm=a.cmd == "arm")
            except Running as r:
                print(f"WATCH RUNNING {r.rec.get('id')} pid={r.rec.get('pid')} "
                      f"session={_fmt(r.rec.get('session'))}", flush=True)
                return 0
            return code
        if a.cmd == "list":
            items = list_watchers()
            for r in items:
                if r["state"] == "broken":
                    print(f"{r['id']} broken file={r['file']}")
                    continue
                print(f"{r.get('id')} {r['state']} pid={r.get('pid')} project={_fmt(r.get('project'))} "
                      f"task={_fmt(r.get('task'))} session={_fmt(r.get('session'))} "
                      f"lanes={_fmt(r.get('lanes'))} seq={_fmt(r.get('seq'))} "
                      f"last_tick={_fmt(r.get('last_tick'))} rss={_fmt(r.get('rss_bytes'))} "
                      f"cpu={_fmt(r.get('cpu_s'))}")
            live = sum(r["state"] == "live" for r in items)
            dead = sum(r["state"] == "dead" for r in items)
            print(f"WATCHERS {len(items)} live={live} dead={dead}")
            return 0
        _check_ids(a)
        res = stop_task_watchers(a.repo, a.task, grace=a.grace)
        for r in res["stopped"]:
            print(f"STOPPED {r.get('id')} pid={r.get('pid')}")
        for r in res["reclaimed"]:
            print(f"RECLAIMED {r.get('id')} pid={r.get('pid')}")
        for r, why in res["failed"]:
            print(f"FAILED {r.get('id')} pid={r.get('pid')}: {why}")
        print(f"STOPPED {len(res['stopped'])} reclaimed={len(res['reclaimed'])}")
        return 4 if res["failed"] else 0
    except Broken as e:
        print(f"ERROR {e}", flush=True)
        return 2
    except Exception as e:   # lipok_state's Refused (a lock held too long) and anything unforeseen
        print(f"ERROR {type(e).__name__.lower()}: {e}", flush=True)
        return 2


if __name__ == "__main__":
    sys.exit(main())
