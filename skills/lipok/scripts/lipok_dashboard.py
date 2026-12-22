"""lipok_dashboard.py - Lipok's dashboard page. Run with
`python -I lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>]`, or
`python -I lipok_dashboard.py --serve [--idle-min N] [--max-hours N] [--port-file FILE]
[--port N] [--allow-host NAME]... [--repo OWNER/NAME] [--task t<n>]`, or as `lipok_hub.py
dashboard ...` (lipok.py hub dashboard ...) with the same arguments.

It reads <LIPOK_HOME> (the environment variable, else ~/.lipok) and writes one static HTML page
(--html), or serves it (--serve, below); it starts no process and changes or creates no file
under <LIPOK_HOME> but, with --serve, its default port file and, while a tab is open, the machine
samples lipok_hub.sample_once writes (below). (A process that a lock or watcher record names is judged by its
identity only on Windows and on Linux with /proc, where that starts nothing; elsewhere those
records count as not judged.)
  projects  projects/<owner>-<repo>/, each with its tasks
  tasks     projects/<owner>-<repo>/tasks/t<n>/: task.json (title, status, created, read with
            .get; without a title, the title of the log's first task.created), and its state files read through lipok_state.py beside this file (loaded by
            path): the plan is plan.json when load_plan reads it and its "events" count equals
            the records read_events gives for events.jsonl; otherwise the log is replayed in
            memory (replay), and plan.json is never written. A task with neither file (one from
            before the state engine) shows only its lanes and chunks
  summary   the counts (summary_model): tasks running (a PR waiting on the merge not
            counted), waiting review, ready to close, agents working, PRs in progress, ready to
            merge, need you (the lines of needs_groups, below)
  needs     what waits for the user, each with the answer it waits for (Now names the first three, Inbox lists all): plan items in
            decision or blocked; a chunk whose
            lane-state.md, or the report of its current key, says DECISION or BLOCKED; a lane
            whose chunk-status says so; a stalled lane
            (lipok.py stall-check's rule from the files: not paused, idle or waiting on a READY
            PR, and no progress-line, else last-line, for the window, or its item past the
            attempts plus its planned ones; the window and the attempts are the project's
            project.json progress_window_h and max_attempts, else lipok.py's defaults STALL_H
            and MAX_ATTEMPTS); a lost session; a finished task (every live plan leaf merged, no lane
            holding a chunk, the task open); an idle one (items left, no lane holding a chunk, no session of the task
            active). A CI failure or a failed gate is the worker's to fix and shows on its lane.
            A closed task adds nothing; with nothing, "nothing needs you". The page shows the
            entries grouped by project and task (needs_groups:
            [{folder, tasks: [{id, title, href, entries, collapsed}]}], a lost session under its
            task), where a task quiet for longer than NEEDS_STALE_H hours folds all its entries into
            one line with the count and how long it has been quiet (the page: a row
            under Inbox's "Inactive", with the quiet time, the answer and every folded entry). Quiet is per task (t["activity"]: the newest of its own last log event (none when
            lipok_state.py cannot be loaded), its lanes' progress-line, last-line and wait-since,
            its chunks' lane-state turn and its sessions' last_seen, ended ones included, a stamp
            more than FUTURE_S ahead left out; for a task not on the page, its sessions'): in a task
            with activity within the threshold nothing folds, an unanswered DECISION or BLOCKED of
            any age included. The summary's need you counts the groups' lines (need_lines), not the
            flat entries
  board     each task's state (lane_view and board_task: Running, Waiting for CI, Waiting for
            resources, Waiting for review, Idle, Blocked, Stalled, Stale, Ready to close,
            Completed, else Unknown), the rule that gave it, its group (t["state_group"],
            STATE_GROUP: running, waiting, attention, idle, done), its "Now:" text, a chip per
            lane (chunk, PR and its link, stage,
            state), progress over the plan's leaves (dropped ones out of the total; a task without
            a plan over its chunk plans' marks), the plan tree with sub-items, open deps and the
            items added during the run (who works on it is agents, below; the Unified Watcher's
            records come from lipok_watch.list_watchers, loaded by path). A lane is Stalled when lipok.py stall-check's rule (stall, under needs) calls
            it stalled, ranked right after Blocked; a task with every live plan leaf merged and
            no lane holding a chunk is Ready to close (a closed task's lanes are never Stalled).
            Stale only from a session file (lipok_state.session_state); a live lock run or
            lock-queue ticket of the lane (<LIPOK_HOME>/locks, judged by its process identity)
            makes it Running or Waiting for resources, and so does a hub queue entry of the lane
            (hub_queue_model: a `hub run` waiting for admission whose output lies in the lane's
            chunk folder, or an entry whose job_name is a key of the lane; only while the hub
            still keeps it, lipok_hub.waiter_kept's rule); what the files cannot tell is Unknown
  plan      the items as a tree of <details> (an item with open sub-items opens by itself), each
            with its sub-items' progress (merged of the live ones below it), PR, sha, last gate
            run and pr.verified, and its own events (item.*, pr.*, gate.* naming it, newest
            first, at most ITEM_EVENTS); the count per status; active items (handed out, working,
            ready, blocked, decision) and merged ones with their PR and sha
  roles     the Manager (task.json manager), each lane's worker and the executors (the chunk
            reports, then active items started with no report): state, current action, time
            since it, PR and checks (a report's CI, GATE and TESTS lines; gate.* and pr.verified)
  agents    the model of the Agents view (agents_model, after the board and the machine): t["agents"]
            = {manager, workers, loose, watchers, watchers_why}, who works on the task as a tree:
            the Manager (task.json manager; None without one), a worker per lane (lanes/<N>/
            state.md; who None when it names none), each with its executors: the lane's current
            key (its chunk's lane-state.md key, while the lane holds a chunk), then the active plan
            items (handed out, working, ready, blocked, decision) whose last item.started has no
            report and is no lane's current item, under their item's lane (loose: an item with no
            lane, or a lane with no lanes/<N> folder). Each node {role (manager, worker, executor),
            who (session id, or the executor's attempt key <chunk key>/<slug>#<n>, else "item <id>
            attempt <n>"), lane, state, waiting, doing, since, duration_s, last_activity,
            last_activity_age, why}; an executor also {item (its plan id: from the item.started
            whose key is its own), attempt}.
              state     AGENT_STATES: working, waiting, idle, paused, lost, ended, or "no data"
                        when the files cannot tell (no session file, or no worker named; a report
                        or lane-state status that is no executor state; nothing at all): silence
                        is never read as finished. A worker: paused (its state.md), idle (it holds
                        no chunk), lost or ended (its session file, lipok_state.session_state),
                        waiting (below), working (its session file says active, or a live lock
                        run of the lane, which also outranks a lost or ended session, as in
                        lane_view), else no data. Unlike the lane chip, a lost or ended session
                        comes before a wait (the wait stays in waiting) The Manager: from its session file. An
                        executor: from its chunk's lane-state.md status when that says MERGED,
                        CLOSED or DROPPED, or WORKING over a REVIEWED report (a PR sent back: the
                        worker records these there and leaves the report),
                        else its report's STATUS, else its chunk's lane-state.md status
                        (REPORT_STATE: WORKING working; DECISION, BLOCKED, REVIEWED waiting;
                        PAUSED paused; MERGED, CLOSED, DROPPED ended), else, with neither, its
                        plan item's status (ITEM_STATE); working turns waiting while it waits; on
                        a paused lane, working or waiting is paused
              waiting   WAIT_KINDS, what it waits for, apart from the session (a lost worker keeps
                        it), the first that holds (lane_waiting, lane_view's order): decision or
                        blocked (chunk-status, its chunk's lane-state.md, the current report),
                        review (pr-status READY), stalled (stall), resources (a live lock-queue
                        ticket of the lane, or a hub queue entry of the lane, as on the chip:
                        hub_queue_model, queue_hits), manager (chunk-status PLAN: the plan waits
                        for the Manager's GO; the chip keeps its session's state there, stage
                        "plan sent, waits for GO"), none while a live lock run of the lane holds a
                        lock (lane_view's Running), ci (its chunk's lane-state.md names a PR
                        watch), else none. An executor: DECISION or BLOCKED of its own status (as
                        for its state), its own lock-queue ticket, its lane's wait, review for a
                        REVIEWED report; a started item with no report: ready review, blocked,
                        decision (ITEM_WAIT), else its lane's wait. The Manager, a paused
                        or idle worker: none
              doing     the worker's lane stage (lane_view); the executor's item and title and its
                        report's STATUS; the Manager's last event of its session
              since, duration_s  when the current work began, the stamp as its file gives it,
                        and the seconds since (None when it is not a time or is more than
                        FUTURE_S ahead of the clock): the Manager since task.json created; a worker since its wait
                        for the merge, a decision or a block began (wait-since, by lipok.py's
                        wait-kind: merge, or decision for both; None without wait-since or while a
                        wait of another kind is open, as a block after READY), for the Manager's
                        GO since its progress-line (the PLAN line's stamp; None when older than
                        the chunk's last chunk.handed_out or not a time), else its chunk's last
                        chunk.handed_out; an executor since its attempt's start, its duration the
                        attempt's working seconds (durations_model: the attempt's row and its
                        resumed rows, open ones to now)
              last_activity, last_activity_age  the newest stamp that records it (newest): the
                        Manager's last event and last_seen; a worker's progress-line, last-line,
                        wait-since, its chunk's turn and last_seen; an executor's report TURN, its
                        chunk's turn (its current key) and item.started (a started item with no
                        report: its item.started and its item's events); None when none
              why       the file that gave the state or the wait, in words
            watchers: the Unified Watcher apart from the tree, the task's records of
            lipok_watch.list_watchers (watcher_row: id, project, task, session, state, started,
            last_tick and its age, rss_bytes, cpu_s, notified, seq; None with watchers_why
            where they cannot be judged). rec["watchers_model"] is the Watchers panel's model
            (watchers_panel: every watcher on the page; a task view's "Who is working" renders
            agents). The field roles stays as it was
  attempts  executor attempts: the report header of each chunks/<K>/reports/<slug>.md (STATUS,
            KEY <ck>/<slug>#<attempt>, PR, BRANCH, HEAD, TURN) first, then the item.started events
  lanes     lanes/<N>/state.md (key: value lines); chunks/<K>/plan.md with its marks counted
            ([ ] not started, [~] handed out, [>] ready, [x] merged) and chunks/<K>/lane-state.md
  history   the log's events, newest first, at most HISTORY_ROWS, and the count of the rest; per
            session of the task (a session file whose project and task are this task's, or a
            session id the log names) its own events, at most SESSION_ROWS. What the page takes
            from the whole log (per session, per item, the attempts, the last gate run and
            pr.verified, the title, the newest stamp) is one LogAgg per log and task, which walks
            only the records it has not walked yet
  durations the model's, not shown yet (durations_model): from this task's status events naming
            an item (STATUS_EVENTS: the item.* events that set its status, and a pr.merged naming
            it), in file order. An attempt runs from an item.started to the item's next status
            event (item.ready, item.blocked, item.decision, the next item.started, item.merged,
            pr.merged, item.dropped, item.handed_out); an item.answered (working again after a
            block or a decision, the same executor going on) resumes it, as a row of its own with
            the same attempt number and resumed true; a wait for the merge from an item.ready to
            its next status event other than item.ready (merged, or back to work, blocked,
            dropped). Each plan tree node's "durations": {working_s, waiting_merge_s, attempts
            [{attempt (the item.started's positive int attempt, else one past the highest so
            far), started, ended, end_event, working_s, open, resumed}] (oldest first, the last
            ATTEMPT_ROWS), attempts_total (the rows), open (an attempt still runs), waiting_open
            (a wait still runs)},
            None when the log has no status event of it with a time (t["item_durations"] holds
            them by item id, items not in the plan included); the task's t["durations"]:
            {first_event, last_event ({ts, event}: its first and last record with a time, in
            file order, a stamp ahead of the clock included), working_s, waiting_merge_s (its
            items' sums), bad_ts (status events whose ts is not a time: left out, counted)}, None when no record of the task has a
            time and none was left out. Open intervals are measured to the build's clock (now);
            an edge before its start counts 0 seconds. They extend with the log (LogAgg.spans).
            Limits: a status event left out for its ts closes nothing (an attempt it would have
            ended stays open); a migrated event (an import's) counts from the import's stamp;
            attempt is a label (a re-hand-out may start again at 1), not a key of the rows
  activity  the model's feed (rec["activity"], activity_model), the Activity view's table: the newest
            ACTIVITY_ROWS events across the page's tasks, newest first by ts, merged from each
            task's last ACTIVITY_ROWS records, never the whole history; each {ts, project (the
            folder), task, event, type (item, plan, pr, gate, chunk, task, session, lane, watch, else other), role,
            session, agent (role, lane and the executor's attempt key, those present), what
            (event_row's), href (the task's anchor)}
  sessions  sessions/<id>.json through lipok_state.list_sessions; a session is ended, stale (its
            last_seen more than lipok_hub.SESSION_STALE_MIN minutes old, or not a time) or
            active (session_state), and is shown in four groups: active, paused (not ended, and
            its lane's state.md says paused: yes), lost (stale) and ended (folded). Projects with
            an active session come first. Each row links to its task's section, where that
            session is highlighted (the :target of its anchor) above its own history
  machine   from lipok_hub.py beside this file (loaded by path unless the hub hands itself
            over): the running jobs, reservations and queue of ledger_view (owner liveness is
            not judged: no process is started), and the newest machine sample in
            hub/samples/ (physical memory, commit against its limit, CPU). Without the hub's
            files, or without lipok_hub.py, the panel says "no hub data". Above it the figures
            (machine_figures): Lipok's overhead (the live watchers' own RSS and CPU), the hub's
            builds, its Docker and WSL jobs (from the ledger: no docker or wsl is started), and
            the free disk under LIPOK_HOME; each Not available where nothing records it.
            Below them the watchers (watchers_panel): one row per record of
            lipok_watch.list_watchers (the records of the tasks on the page with --repo or
            --task; a broken record, which names no task, only without them) - its id, project
            and task, state (live, dead, unknown, broken), started, last tick and its age, RSS,
            CPU, notifications (its counters' batches: this run's) and seq (the next
            notification's number), only as the record carries them, else Not available.
            The Resources view's record, machine["resources"] (resources_model): the series of
            CPU percent and memory in use per period (PERIODS: 1h, 3h, 24h, 7d; series_model,
            period_model), at most CHART_POINTS points each as lipok_hub.read_series gives them
            (thinned and with its gaps by read_series' own rules, from the samples read_series
            read: SeriesRows, below), clipped at the page's clock, its gaps kept as read_series
            marks them; a period is offered only when its window holds two points or more and
            starts within COVER of the period (the history covers it), with average, current and
            peak; the newest sample's categories block (categories_model: per category its
            processes, private working set, commit and CPU only where measured, "lipok" =
            watchers + dashboard + hub); the hub's builds by project (builds_model: running and
            queued now, the runs of the last BUILDS_WINDOW_S from hub/history); and the free space
            of each local fixed drive (drives_model, list_drives: no process, no network drive)
  usage     the usage guard's record, rec["usage"] (usage_model): from lipok_usage.py beside this
            file (loaded by path) and only through its functions - the settings (load_config: an
            error when they cannot be used, never "off"; guard_switch: off because enabled was
            never set, or is false), and per account (all_accounts; its id, the folder's hash or "default") its gate
            as a caller reads it at the page's clock (read_gate: state, reason, suspension, resume)
            and each window of window_view with its limit and thresholds (usage_marks, the rule of
            lipok_usage._level); the two remaining figures only from a fresh reading. Its resets,
            each reading's last fresh second and the gate's fresh_until are wake turns; a reset
            time that has passed reads as passed, also in the reason written before it (usage_reason).
            The sessions its suspension holds or left to resume (usage_affected: state.json's, with
            their project, task and lane; gate.json's ids when state.json cannot be read), each
            with its state now from the registry (usage_live; one left to resume that has ended, or
            has gone on without it - usage_gone_on -, is listed, not counted), and its suspensions
            and resumes from read_history (usage_history: newest first, the newest USAGE_HISTORY).
            The suspension's confirmed resets and the resume's ended_at are read in _usage_compat
A log's torn, glued, invalid and other-schema lines are counted on the page and never stop it;
a file that cannot be read is named in the page's notes. Of a report only its header's STATUS,
KEY, TURN, PR, BRANCH/HEAD, CI, GATE and TESTS are shown, of a lane state the fields named above:
never a report body, a brief, a note, a session's folder or a transcript. Every value taken from
a file is HTML-escaped, and what looks like a secret in it (a private key, a GitHub, sk-, Slack
or AWS key, a Bearer value, a token=/password: assignment, a long random run) is shown as
[redacted]; the served page's token is never in its body. An anchor (an id) built from such a
value is R<12 hex of an HMAC-SHA256 under a key drawn at random when the module loads
(ANCHOR_KEY): stable within one process, never on the page, so no anchor can be checked against
a guessed value. The page is self-contained (inline CSS; with --html no script, font or network
request: its Content-Security-Policy forbids them; the served page adds one script, below),
in a dark and a light theme (System, the default, follows the system's colour scheme) and from a
phone's width up.

The layout (page): a sidebar with a link per view (inline icons), the theme switch and when the
page was built; one view shown at a time, chosen by radio inputs and CSS (no script): Now (the
task chosen by a radio nt-<anchor>, an active one first: its state, its plan items done as a twig
of leaves and, apart, its PRs merged; the first three decisions; the execution timeline
(timeline_model, timeline_html): a lane per worker, a run per plan item from its start to its merge
with its waits, full gates and end, each merge a leaf on main, CPU and memory under it, the lanes
waiting for the user first, then the working ones, the idle ones under main, close merges one leaf
with their count, the range by radios tr-<h>; the chosen run's details with what it needs and
unblocks; the plan tree and the newest events), Inbox (what waits for the user on the left, the
inactive tasks under it, the chosen one's question, entries and lanes on the right, by radios
ib-<id>), Analytics (per task its counts, the machine over it, waits, time per lane and a row per
run; then every task), Tasks (filters by project and task state, also radio inputs and CSS, their
ids from the project's folder and the state's name; every open task a row with its state, "Now:"
and progress, the completed ones folded), Projects (the same rows in a block per project, the one
with an active session first, its completed ones folded under "History"), Agents (per open task
the Manager, its workers and their executors, each with its state and what it waits for - "no
data" where the files cannot tell, never shown as ended -, its current work, duration and last
activity; the Unified Watcher apart; the sessions), Activity (the activity feed, newest first, with
filters by project, task, agent and type on radio inputs and CSS; a choice of the filters on Tasks,
Projects or Activity that leaves the view nothing shows one "nothing matches this filter" line)
and Resources (first the Subscription usage
(usage_html): the guard off with how to turn it on, an error, or the limits in force; a panel per
account with its state's pill (USAGE_STATE, one for each of the seven), reason, last measurement,
auto-resume, suspension and sessions left to resume, and per window its freshness, reset countdown,
a bar a fresh reading fills with the limit and thresholds marked, and the figures - a window not
fresh shows its last reading marked old, never as current; then the sessions it affects, counted
by distinct session and project and folded with their state now, and its suspensions and resumes,
folded, newest first; Now has one line linking there, with those counts,
when an account is in another state than NORMAL or DISABLED or has sessions still to resume, or
the settings cannot be used; then resources_html: the sample's state -
live, stale with its age, or "awaiting telemetry" -, CPU, memory, disk and Lipok's overhead as
large tiles, the CPU and memory charts in inline SVG for the periods the history covers, chosen
by radio inputs pe-<period> and CSS, a stretch with no sample a shaded band where the line
breaks, never interpolated or drawn as 0; machine total against Lipok's overhead and the
processes by category, CPU "not measured" where the sample has none and "partial" where it
covers fewer processes; builds by project; memory detail; free space per drive; the build queue
and the limits; the watchers and the hub's jobs folded; a part with nothing to show left out);
and one view per task, its own radio of name "view" (task_view_html): its title and state, lane
chips with their PR links, "Now:", the whole plan tree (each item a <details>: mark, id, title,
added during the run, deps not merged yet, PR link, sub-items merged of live, working time,
status; inside it the whole title when long, deps, chunk, lane, owner, sha, checks, its
durations and attempt rows, its events), who is working (the Agents view's nodes of the task), the task's durations, recent events,
the executor attempts (per task, labelled apart from an item's attempt rows, the ATTEMPT_ROWS cut
said where it applies), the history, and its technical details, folded. The seven task states a
reader tells apart - Running, Waiting (for CI, resources or the merge), Blocked, Stalled, Idle,
Ready to close, Completed - each have their own pill colour (STATE_PILL). A section with nothing to
show is left out. An event's text from a file longer than LONG_TEXT is folded in a <details>
(long_text); an item's title that long is cut in its plan row's summary and shown whole in the
row's body, redacted before the cut either way. Under 1100 px the sidebar is a bar at
the bottom; under 700 px the timeline is a list of runs with their joins to main, the drawing
itself one button away.

Every <details> has an id from what it shows, never from its place: a plan row anchor("i",
folder, task, item id), a project's history hist-<project>, a folded text text_id's (its place,
task and an HMAC of the text), the others a fixed name or the task's anchor with a suffix, so the
served page can put each one's open state back after an update. Navigation is by the view radios
only, so it works with no script: a link inside a view to an element in the same view is an <a
href="#id">; a link to an element in another view is a <label class="go" for="v-<view>"
data-to="<id>"> (go), which checks that view's radio - an <a> would change the address and leave
the view hidden. A task's view is the radio v-<the task's anchor>, its head the element with the
task's anchor as its id: a row, a project in the sidebar, a task in Inbox, a session and an event link there by a
label. The served page's script also opens and scrolls to data-to.

render(home, now, repo=None, task=None, hub=None, live=False) returns the page as a string
(build, then page); live is the served page.

Options: one of --html and --serve. --html and --out FILE go together; --repo OWNER/NAME limits
the page to one project (its folder name, matched exactly, case included); --task t<n> to that
task (in every project, or in --repo's).

--serve: an HTTP server on 127.0.0.1 only, on a port the system picks (--port N: on port N, 1 to
65535; when N is taken - something answers on it at 127.0.0.1 or [::1], a listener on every
address included - or cannot be used, `REFUSED --port N on 127.0.0.1 ...` and exit 4 - never
another port), writing only its port file (the default one's folder too) and, while a tab is
open, the machine samples through lipok_hub.sample_once (below), until the first of: Ctrl-C;
--idle-min N minutes (default 30) with no request open and none ended in that time, an open
event stream counting as an open request (an open tab is never idle, even with nothing changing;
it is idle from its stream's end); --max-hours N hours since it started (default 12), whatever
it serves; and every task the page shows closed (task.json status "closed", looked at about
every CLOSED_SEC, each task.json read again only when it changes) once one of them was seen
open - a page of tasks that were all closed when it started stops only by the other rules, and
an empty one shows no task to close.
It prints `DASHBOARD SERVE http://127.0.0.1:<port>/?t=<token>` once it listens, and writes the
same line's URL to its port file (atomically, as --out): --port-file FILE when given, else
<LIPOK_HOME>/dashboard/serve[-<owner>+<name>][@t<n>].url (default_port_file: one per --repo and
--task - on a file system that folds case, --repo A/B and a/b share one -; its folder made
owner-only, 0700 on POSIX, and removed on stop when empty). One server per port file: a --serve whose port
file names a server that answers (live_url: a HEAD of its event stream with its token, within
PROBE_SEC; no page is built, and no tab counts) starts nothing and prints that server's
`DASHBOARD SERVE <URL>` and `DASHBOARD LIVE <port file>`, exit 0; a port file naming nothing that
answers (a server killed hard, another program on the port) or holding no URL line is stale and
written over. Two started at the same moment can both start (the last port file written wins; the
other is still removed only by its own server); the hub's sampler lock keeps their samples to one
per period anyway. The token is random
(secrets.token_urlsafe) and is the session's secret: every request needs it as t=<token> (else
403), and nothing logs a request. The Host header must be 127.0.0.1:<port> or localhost:<port>
(else 400: a DNS-rebinding guard), or a name given by --allow-host NAME (repeatable; a host name:
letters, digits, '-' and '.', no scheme, path, port or space, else a usage error; matched in lower
case), alone or as NAME:<port> - for a proxy on the same machine that keeps the name it was asked
for, such as `tailscale serve` (README, "Phone through Tailscale"); the token is still required,
and the server still binds 127.0.0.1 only. A second --serve that finds the live server of its port
file reports it only when that server is on its --port (when given) and accepts each of its
--allow-host names; else `REFUSED ...`, exit 4, and nothing is started.
Only GET and HEAD are answered (else 405). `/` is the page,
built fresh on each request, with one inline script (allowed by its hash in the
Content-Security-Policy, the only script it allows) that opens `/events` and, on `changed`,
fetches `/` again and puts each view whose content changed (data-h) in the old one's place - never
a reload, which blinks (LIVE_JS) -
keeping the view, the theme, the filters, which <details> are open (each has an id) and the
scroll position, and the timeline's zoom, place and chosen run. `/events` is a server-sent event stream: while one is open, one watcher (Watcher)
compares the sizes and modification times of the files the page reads about every POLL_SEC - every
poll for the tasks with recent changes or an open session, once a minute for the rest - and each
stream sends `changed` when they differ, and a keep-alive comment every KEEPALIVE_SEC. The page is
rebuilt from a cache (Cache) that reads a file again only when it changed, and of a task log only
the bytes appended since the last read; it walks and replays only the records appended since
(LogAgg, and lipok_state's _State, the replay's own step, kept per log and task), and the
charts' samples (SeriesRows: a day file of hub/samples read again only when it changed, from
where it was when only the newest grew). The page updates on file changes, and once when an alert of the "Needs
you" panel comes due or folds with no file changing (a session turning lost, a lane turning
stalled, a task with entries turning quiet for longer than NEEDS_STALE_H: the
page's build gives that time, "wake"); other ages on it ("seen ... ago") move on the next update.
A change of the newest two day files of hub/samples alone wakes the page at most once per sample
period (Server.look; a change of anything else at once).

While a tab is open the server samples the machine (Sampler): one background thread calls
lipok_hub.sample_once(<LIPOK_HOME>, min_interval_s=14) at once and every SAMPLE_EVERY_S (15)
seconds - in this process, no child process -, so the Resources view has its history; the hub's
machine-wide sampler lock and the 14 s floor keep it to one sample per period whoever else samples
(the Unified Watcher's every 5 minutes, `hub sample`, a second server), and an outcome ("written",
"rate", "locked", "error") is counted, never raised. A tab is open while its event stream is, and
for TAB_PERIODS (3) periods after a page request or a stream's end (a reload, a dropped stream);
when none is, the thread ends (it looks before each call and at least once a second between
them), and the next tab starts it again; the server's stop joins it. A HEAD request is no tab.
LIPOK_DASHBOARD_SAMPLE=0 turns it off (tests, constrained machines; 1, empty or unset: on);
LIPOK_DASHBOARD_SAMPLE_S=<seconds> (test-only) replaces the period, the floor staying 14/15 of
it; any other value of either is a usage error (2). Without lipok_hub.py, or when
<LIPOK_HOME> is not a folder (sample_once would make it; the dashboard never does), there is no
sample.
Closing the dashboard, or killing it, stops only its own sampling: agents and the watcher go on.
Responses carry
Cache-Control: no-store and Referrer-Policy: no-referrer. The port file is created owner-only
(0600 on POSIX) and removed on stop. Agents never talk to the server, and tasks run the same with
it running, stopped or killed. --idle-sec N (for tests) is the idle limit in seconds instead of
--idle-min, and --max-sec N the lifetime in seconds instead of --max-hours. The watcher also
looks at the names in <LIPOK_HOME>/watchers/ (a watcher started or gone updates the page; a
record's own periodic rewrite does not).

Exit codes (Lipok's): 0 done (--serve: also when a live server was found), 1 the page could not be
written (--serve: cannot listen, or the port file cannot be written), 2 usage (also a bad
LIPOK_DASHBOARD_SAMPLE or LIPOK_DASHBOARD_SAMPLE_S with --serve), 4 refused (--out or --port-file is a folder, or inside
<LIPOK_HOME>). The page is written to a temporary file beside FILE and moved over it, so FILE is
never left half written. Last line: `DASHBOARD <FILE> tasks=<n> sessions=<m>` (the tasks and the
session files on the page); --serve's `DASHBOARD STOPPED interrupt` (Ctrl-C),
`DASHBOARD STOPPED idle`, `DASHBOARD STOPPED lifetime` (--max-hours), `DASHBOARD STOPPED
closed` (every task it shows closed) or `DASHBOARD LIVE <port file>` (a live server found).
"""
import base64
import bisect
import contextlib
import copy
import errno
import functools
import gzip
import hashlib
import hmac
import html
import http.client
import http.server
import importlib.util
import json
import math
import os
import pathlib
import re
import secrets
import select
import shutil
import socket
import socketserver
import stat
import sys
import threading
import time
import urllib.parse
import zlib
from datetime import datetime, timedelta, timezone

HISTORY_ROWS = 200      # events of a task's history shown, newest first
ACTIVITY_ROWS = 200     # events of the page's activity feed (rec["activity"]), newest first
SESSION_ROWS = 50       # events shown per session under its task
ITEM_ROWS = 1000        # plan items shown in the tree
ATTEMPT_ROWS = 100      # executor attempts shown per task
ROWS = 200              # rows of any other list (lanes, chunks, reports, notes)
STALE_MIN = 360         # lipok_hub.SESSION_STALE_MIN, used when lipok_hub.py cannot be loaded
HEAD_BYTES = 16384      # bytes read from the head of a report or a lane state
SAMPLE_TAIL = 1 << 20   # bytes read from the end of the newest samples file
TASK_RE = re.compile(r"t[1-9][0-9]*")
REPO_RE = re.compile(r"[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+")
# --allow-host NAME: a host name as a browser sends it in Host - dot-separated labels of letters,
# digits and inner hyphens, at most 253 characters; no scheme, path, port or space
HOST_RE = re.compile(r"(?=.{1,253}\Z)[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?"
                     r"(?:\.[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?)*")
SAMPLES_NAME = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}\.jsonl")
MARK_RE = re.compile(r"^[ \t]*[-*][ \t]+\[([ ~>xX])\]", re.M)
KV_RE = re.compile(r"^([A-Za-z][A-Za-z0-9_-]*):[ \t]*(.*?)[ \t]*$")
ACTIVE = ("handed_out", "working", "ready", "blocked", "decision")
MARKS = (" ", "~", ">", "x")
LANE_KEYS = ("chunk", "chunk-status", "pr", "pr-status", "worker", "paused", "last-line")
LANE_MORE = ("progress-line", "wait-since", "wait-kind", "loop-ack")   # read for the views, not shown as columns
ITEM_EVENTS = 20        # events shown per plan item, newest first
# the events that set an item's status (lipok_state.ITEM_STATUS, and a pr.merged naming it): the
# edges of its durations (LogAgg.spans)
STATUS_EVENTS = frozenset(("item.handed_out", "item.started", "item.ready", "item.merged", "item.blocked",
                           "item.decision", "item.answered", "item.dropped", "pr.merged"))
# the events the execution timeline is drawn from (LogAgg.flow, timeline_model)
FLOW_EVENTS = STATUS_EVENTS | {"pr.verified", "pr.merged", "gate.passed", "gate.failed", "chunk.handed_out", "chunk.done"}
FLOW_ROWS = 6000        # of those events, the newest a timeline is drawn from
RUN_ROWS = 400          # runs drawn on a task's timeline, the newest
STALL_H = 3             # lipok.py stall-check's default window (hours without a progress line)
MAX_ATTEMPTS = 3        # lipok.py stall-check's default attempts before an item counts as a loop
NEEDS_STALE_H = 72      # a task quiet for longer than this (hours: no event, lane line, chunk turn or
                        # session seen) folds its "Needs you" entries into one "abandoned task?" line
FUTURE_S = 300          # a task's activity stamp further ahead of the clock than this is not taken
DEFAULT_RULE = (STALL_H, MAX_ATTEMPTS, "lipok.py's defaults")
ANCHOR_KEY = secrets.token_bytes(32)   # the key of a redacted anchor's HMAC: never on the page
LANE_IDLE = ("none", "DONE", "DROPPED", "PLAN", "DECISION", "BLOCKED", "PAUSED")   # not stalled
WAITS = ("DECISION", "BLOCKED")
# A CI line with failures: "2 failed", "1 failing", "fail 1", "failed: 3", "FAIL=1", "CI-FAIL", or
# one that starts with the word itself ("fail - jobs with 0 steps"); never "0 failed", "fail 0",
# "FAIL=0", "PASS=12 FAIL=0", "pass 12 fail 0", or a range's end ("attempts 1-2 failed").
CI_FAIL_RE = re.compile(r"(?<![-.])\b[1-9][0-9]*[ \t]+(?:failed|failing|failures?|fail)\b(?![ \t]*[=:]?[ \t]*[0-9])"
                        r"|\b(?:failed|failing|failures?|fail)\b[ \t]*[=:]?[ \t]*[1-9]"
                        r"|\bCI-FAIL\b|^[ \t]*(?:failed|failing|failure|fail)\b(?![ \t]*[=:]?[ \t]*[0-9])",
                        re.I)
NEEDS = ("DECISION", "BLOCKED", "stall", "lost session", "finished", "idle", "abandoned")
DIGITS = re.compile(r"[0-9]+")   # ASCII digits only: str.isdigit() takes "²", which int() refuses
TS_RE = re.compile(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z")   # lipok_state's stamp


class Usage(Exception):
    pass


# --- reading ---------------------------------------------------------------------------------

def lipok_home():
    """<LIPOK_HOME>, resolved as lipok.py resolves it."""
    return pathlib.Path(os.environ.get("LIPOK_HOME", pathlib.Path.home() / ".lipok"))


def load_module(name):
    """(module, None) or (None, why): <name>.py from this file's folder, loaded by path (`python
    -I` leaves the folder off sys.path) and registered in sys.modules, as lipok_hub loads
    lipok_state; one already loaded is reused. No bytecode is written beside it."""
    if name in sys.modules:
        return sys.modules[name], None
    path = pathlib.Path(__file__).resolve().parent / f"{name}.py"
    keep = sys.dont_write_bytecode
    try:
        sys.dont_write_bytecode = True
        spec = importlib.util.spec_from_file_location(name, path)
        mod = importlib.util.module_from_spec(spec)
        sys.modules[name] = mod
        spec.loader.exec_module(mod)
        return mod, None
    except (Exception, SystemExit) as e:   # missing, or any failure of its module code
        sys.modules.pop(name, None)
        return None, f"cannot load {path}: {type(e).__name__}: {e}"
    finally:
        sys.dont_write_bytecode = keep


def read_head(path, limit=HEAD_BYTES):
    """The first `limit` bytes of a text file as str (UTF-8, a BOM dropped, bad bytes replaced),
    or None when it cannot be read."""
    try:
        with open(path, "rb") as f:
            data = f.read(limit)
    except OSError:
        return None
    return data.decode("utf-8", "replace").lstrip("﻿")


def key_values(text, header=False):
    """{key: value} of `key: value` lines, the first of each key; with header, only the lines
    before the first `---` line (a report's header)."""
    out = {}
    for line in (text or "").splitlines():
        if header and line.strip() == "---":
            break
        m = KV_RE.match(line)
        if m and m[1] not in out:
            out[m[1]] = m[2]
    return out


def read_json(path):
    """(dict, None), or (None, why) for a file that is missing, unreadable, not JSON or not an
    object."""
    try:
        text = pathlib.Path(path).read_bytes().decode("utf-8-sig")
    except FileNotFoundError:
        return None, "missing"
    except (OSError, UnicodeDecodeError) as e:
        return None, f"unreadable: {type(e).__name__}"
    try:
        v = json.loads(text)
    except (ValueError, RecursionError):
        return None, "not JSON"
    return (v, None) if isinstance(v, dict) else (None, "not an object")


def listdir(folder, notes):
    """Names in `folder`, sorted; [] when it is missing; a note when it cannot be listed."""
    try:
        return sorted(p.name for p in pathlib.Path(folder).iterdir())
    except FileNotFoundError:
        return []
    except OSError as e:   # NotADirectoryError included
        notes.append(f"{folder}: cannot be listed ({type(e).__name__})")
        return []


def natural(name):
    """Sort key: K2 before K10, 2 before 10."""
    return [(0, int(p), "") if p.isdigit() and p.isascii() else (1, 0, p) for p in re.split(r"([0-9]+)", name)]


def text(v):
    """A short value from a file as text, or None (objects and lists are not text)."""
    if v is None or isinstance(v, (dict, list)):
        return None
    return str(v)


def parse_ts(st, v):
    """Seconds since the epoch of a YYYY-MM-DDTHH:MM:SSZ string (lipok_state.parse_ts; the same
    format read here when it cannot be loaded), or None."""
    return stamp_s(st, v) if isinstance(v, str) else None


@functools.lru_cache(maxsize=1 << 15)   # a log's stamps are read again on every build
def stamp_s(st, v):
    if st is not None:
        return st.parse_ts(v)
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z", v):
        return None
    try:
        return datetime.strptime(v, "%Y-%m-%dT%H:%M:%SZ").replace(tzinfo=timezone.utc).timestamp()
    except (TypeError, ValueError):
        return None


def ago(seconds):
    if seconds is None:
        return "?"
    s = max(0, int(seconds))
    if s < 60:
        return f"{s}s"
    if s < 3600:
        return f"{s // 60}m"
    if s < 86400:
        return f"{s // 3600}h{s % 3600 // 60:02d}m"
    return f"{s // 86400}d{s % 86400 // 3600:02d}h"


# What looks like a secret: a private key block, the token formats of GitHub, OpenAI/Anthropic
# style `sk-` keys, Slack, AWS access key ids, an Authorization value, a `token=`/`password:`
# assignment, and any run of 32 or more [A-Za-z0-9_+=-] holding an upper case letter, a lower
# case letter and a digit (a random token: the served page's own one included). Hex (a sha, a
# session id) has no upper case letter and is kept; a long mixed-case name with digits (a branch
# such as feat/Fix-Py311-...) is redacted too: a false alarm is the safe side.
SECRET_RE = re.compile(
    r"-----BEGIN[A-Z0-9 ]*PRIVATE KEY-----(?:.*?-----END[A-Z0-9 ]*PRIVATE KEY-----)?"
    r"|\b(?:gh[pousr]_[A-Za-z0-9]{16,}|github_pat_[A-Za-z0-9_]{16,})"
    r"|\bsk-[A-Za-z0-9_-]{16,}"
    r"|\bxox[abeprs]-[A-Za-z0-9-]{8,}"
    r"|\b(?:AKIA|ASIA)[0-9A-Z]{12,}"
    r"|\b(?:[Bb]earer|[Bb]asic)[ \t]+[A-Za-z0-9._~+/=-]{8,}"
    r"|(?i:(?<![A-Za-z0-9])[A-Za-z0-9_]*(?:token|secret|password|passwd|api[_-]?key|access[_-]?key)[ \t]*[=:][ \t]*[^\s,;&\"'<>]{6,})"
    r"|(?P<run>[A-Za-z0-9_+=-]{32,})", re.S)
REDACTED = "[redacted]"


def redact(s):
    """`s` with every run SECRET_RE finds replaced by REDACTED (the last alternative only when it
    mixes upper case, lower case and digits)."""
    def one(m):
        v = m["run"]
        if v is not None and not (re.search(r"[A-Z]", v) and re.search(r"[a-z]", v) and re.search(r"[0-9]", v)):
            return v
        return REDACTED
    return SECRET_RE.sub(one, s)


# An absolute path of this computer in a file's text (a report's gate folder, a note): never on the
# page, which people send to each other. The user's folder, in any spelling, is written ~; of any
# other absolute path the last name stays. A drive alone (C:, Resources) and a URL are left alone.
_SEG = r"""[^\\/\s"'`<>|:*?,;()\[\]{}]+"""
HOME_RE = re.compile(r"(?:(?<![A-Za-z0-9])(?:[\\/]{2}\?[\\/])?[A-Za-z]:[\\/]+Users|(?<![\w.~/:-])(?:(?:/mnt)?/[A-Za-z]/Users|/home|/Users))[\\/]+"
                     + _SEG + r"|(?<![\w-])[A-Za-z]--Users-[^-\s\\/]+", re.I)
ABS_RE = re.compile(r"(?:(?<![A-Za-z0-9])(?:[\\/]{2}\?[\\/])?[A-Za-z]:[\\/]+|(?<![\w.~/:\\-])(?:\\\\|/mnt/|/[A-Za-z]/|/(?=(?:tmp|var|opt|root|private|etc|usr|srv)/)))(?:"
                    + _SEG + r"[\\/]+)*(?=" + _SEG + ")")
OWN_HOME_RE = re.compile("|".join(r"[\\/]+".join(re.escape(x) for x in re.split(r"[\\/]+", h)) for h in {str(pathlib.Path.home())} if len(h) > 3)
                         or r"(?!)", re.I)   # a name with a space in it, or a home elsewhere


def clean(s):
    """`s` as the page may show it: secrets redacted (redact), no absolute path of this computer."""
    s = redact(s)
    if "/" in s or "\\" in s or "--" in s:
        s = ABS_RE.sub("\u2026/", HOME_RE.sub("~", OWN_HOME_RE.sub("~", s)))
    return s


def anchor(*parts):
    """An id attribute built from file names and ids, joined by '-': each character outside
    [A-Za-z0-9_] ('-' included) written as .xx. (its code point in hex), so the parts of two
    different anchors never run together into one. A part that holds what looks like a secret
    (redact) is written as R<12 hex of its HMAC-SHA256 under ANCHOR_KEY> instead: the same part
    gives the same anchor within one process, and neither the value nor a plain hash of it (which
    a guessed value could be checked against) reaches the page. When the joined anchor still
    holds what looks like a secret (a run formed across its parts: '-' joins them), all after
    its first part is written that way, as one."""
    def keyed(v):
        return "R" + hmac.new(ANCHOR_KEY, v.encode("utf-8", "replace"), hashlib.sha256).hexdigest()[:12]

    def one(p):
        p = str(p)
        if redact(p) != p:
            return keyed(p)
        return re.sub(r"[^A-Za-z0-9_]", lambda m: f".{ord(m[0]):x}.", p)
    out = [one(p) for p in parts]
    whole = "-".join(out)
    if redact(whole) != whole:
        return f"{out[0]}-{keyed(whole)}" if redact(out[0]) == out[0] else keyed(whole)
    return whole


# --- the model -------------------------------------------------------------------------------

def sessions_model(st, home, now, stale_min, notes):
    if st is None:
        return [], []
    try:
        records, skipped = st.list_sessions(home)
    except Exception as e:   # unreadable folder, or a reader that fails: the page goes on
        notes.append(f"sessions cannot be read: {type(e).__name__}: {e}")
        return [], []
    rows = []
    for r in records:
        seen = parse_ts(st, r.get("last_seen"))
        rows.append({"id": text(r.get("id")), "role": text(r.get("role")),
                     "project": text(r.get("project")), "task": text(r.get("task")),
                     "lane": text(r.get("lane")), "last_seen": text(r.get("last_seen")),
                     "ended": text(r.get("ended")),
                     "state": st.session_state(r, now, stale_min * 60),
                     "age": None if seen is None else now - seen})
    return rows, [{"file": n, "why": w} for n, w in skipped]


def report_rows(d, notes):
    """The executor attempts the chunk reports record: one row per chunks/<K>/reports/*.md."""
    rows = []
    for k in sorted(listdir(d / "chunks", notes), key=natural):
        rdir = d / "chunks" / k / "reports"
        if not rdir.is_dir():
            continue
        for name in listdir(rdir, notes):
            if not name.endswith(".md"):
                continue
            head = read_head(rdir / name)
            if head is None:
                notes.append(f"{k}/reports/{name}: cannot be read")
                continue
            kv = key_values(head, header=True)
            branch = (kv.get("BRANCH") or "").partition(" ")[0]
            m = re.search(r"\bHEAD:[ \t]*(\S+)", kv.get("BRANCH") or "")
            key = kv.get("KEY")
            a = re.search(r"#([0-9]+)$", key or "")
            pr = re.match(r"#?([0-9]+)\b", kv.get("PR") or "")
            rows.append({"source": "report", "chunk": k, "item": name[:-3],
                         "attempt": int(a[1]) if a else None, "status": kv.get("STATUS"),
                         "pr": int(pr[1]) if pr else None, "branch": branch or None,
                         "head": m[1] if m else None, "when": kv.get("TURN"), "key": key,
                         "session": None, "ci": kv.get("CI"), "gate": kv.get("GATE"),
                         "tests": kv.get("TESTS")})
    return rows


def lanes_model(d, notes):
    lanes = []
    for n in sorted(listdir(d / "lanes", notes), key=natural):
        kv = key_values(read_head(d / "lanes" / n / "state.md"))
        if kv or (d / "lanes" / n).is_dir():
            lanes.append({"lane": n, **{k: kv.get(k) for k in LANE_KEYS + LANE_MORE}})
    chunks = []
    for k in sorted(listdir(d / "chunks", notes), key=natural):
        if not (d / "chunks" / k).is_dir():
            continue
        plan = read_head(d / "chunks" / k / "plan.md", 1 << 20)
        counts = {m: 0 for m in MARKS}
        for m in MARK_RE.findall(plan or ""):
            counts[m.lower()] += 1
        ls = key_values(read_head(d / "chunks" / k / "lane-state.md"))
        chunks.append({"chunk": k, "plan": plan is not None, "marks": counts,
                       "status": ls.get("status"), "key": ls.get("key"),
                       "attempt": ls.get("attempt"), "pr": ls.get("pr"), "turn": ls.get("turn"),
                       "planned": ls.get("planned-attempts"), "watch": ls.get("watch"),
                       "gate-run": ls.get("gate-run")})
    return lanes, chunks


def plan_model(st, d, tid, notes):
    """(plan or None, source, log stats or None, records)."""
    ep, pp = d / "events.jsonl", d / "plan.json"
    records, stats, log_error = [], None, None
    try:
        records, stats = st.read_events(ep)
    except OSError as e:
        log_error = f"events.jsonl cannot be read: {type(e).__name__}"
        notes.append(f"{tid}: {log_error}")
    plan, why = st.load_plan(pp)
    if plan is not None and stats is not None and plan["events"] == stats["records"]:
        return plan, "plan.json", stats, records
    if stats is None:
        if plan is not None:
            return plan, f"plan.json ({log_error}: not checked against the log)", stats, records
        return None, f"no plan: plan.json {why}, {log_error}", stats, records
    reason = (f"plan.json {why}" if plan is None else
              f"plan.json is stale: it has {plan['events']} events, the log {stats['records']}")
    try:
        return st.replay(records, tid), f"replayed from events.jsonl in memory ({reason})", stats, records
    except Exception as e:   # a reader that fails: the page goes on
        notes.append(f"{tid}: replay failed: {type(e).__name__}: {e}")
        return None, f"no plan: replay failed ({reason})", stats, records


def stall_rule(home, folder, notes, cache=None):
    """(window hours, attempts, where from) of lipok.py stall-check for the project in `folder`:
    its project.json progress_window_h and max_attempts (float and int, as stall-check takes
    them) where present, else lipok.py's defaults (DEFAULT_RULE). Unlike stall-check, which
    stops with a usage error on a value it cannot read and takes zero or a negative as given, a
    page goes on: a profile that cannot be read, or a value that is not a positive number, gives
    the defaults and a note. With `cache` (the server's Cache) the file is read again only when
    it changed."""
    path = home / "projects" / folder / "project.json"
    prof, why = cache.memo("profile", path, read_json) if cache is not None else read_json(path)
    if prof is None:
        if why != "missing":
            notes.append(f"{folder}/project.json: {why}: the stall rule uses lipok.py's defaults")
        return DEFAULT_RULE
    if "progress_window_h" not in prof and "max_attempts" not in prof:
        return DEFAULT_RULE
    try:
        w = prof.get("progress_window_h", STALL_H)
        m = prof.get("max_attempts", MAX_ATTEMPTS)
        if isinstance(w, bool) or isinstance(m, bool):
            raise ValueError
        w, m = float(w), int(m)
        if not (0 < w < 1e6) or m < 1:
            raise ValueError
    except (TypeError, ValueError, OverflowError):
        notes.append(f"{folder}/project.json: progress_window_h or max_attempts is not a positive"
                     " number: the stall rule uses lipok.py's defaults")
        return DEFAULT_RULE
    return (int(w) if w == int(w) else w, m, "project.json")


class LogAgg:
    """task_model's pass over one task log's records, kept so that it goes on: add(st, records)
    walks records[count:] only, so a log that grew by one record costs that record (the server's
    Cache keeps one per log and task, Cache.aggregate; without a cache each build makes one from
    empty, the same code). For task `tid` it holds, as indexes into the records:
      per       session id -> its records (any task's: the log is this task's)
      started   the item.started records with an id; attempts: id -> {count, last} (the number of
                them, the highest positive int attempt or None)
      by_item   item id -> this task's item.*, pr.* and gate.* records naming it
      gates, verified  item id (None: the task's) -> this task's last gate.passed or gate.failed,
                and last pr.verified
      title     the title of the first task.created that has one (None: none)
      stamped   this task's records whose ts has a stamp's form (TS_RE), for the newest
      spans     item id -> the raw edges of its durations, from this task's status events naming
                it (STATUS_EVENTS) in file order, each ts parsed once: {attempts: [[attempt,
                started, its seconds, ended, its seconds, end_event, resumed]] (ended None:
                still open),
                work, wait (the seconds of its closed attempts and closed waits for the merge),
                wait_from ((ts, seconds) of the item.ready a wait still open began at, or None)}.
                An attempt runs from an item.started, or resumes (a row of its own, resumed)
                from an item.answered, to the item's next status event; a wait
                for the merge from an item.ready to its next status event other than item.ready.
                A closed edge before its start counts 0 seconds. Open edges are measured to
                the build's clock by durations_model, never here
      bad_ts    this task's status events naming an item whose ts is not a time: left out of
                the spans, counted
      keys      an executor's attempt key (an item.started's key item:<chunk key>/<slug>#<n>, the
                part after item:) -> its item.started records (one per plan item it started)
      last_started  item id -> its last item.started
      handed    chunk -> this task's last chunk.handed_out naming it
      flow      what the execution timeline is drawn from (timeline_model): one tuple (seconds,
                event, id, lane, chunk, attempt, pr, sha, key) per record of this task whose event
                is one of FLOW_EVENTS and whose ts is a time, in file order
    `count` is the number of records it covers; `walked` the records it has walked (for tests)."""

    def __init__(self, tid):
        self.tid, self.count, self.walked = tid, 0, 0
        self.per, self.started, self.attempts, self.by_item = {}, [], {}, {}
        self.gates, self.verified, self.title, self.stamped = {}, {}, None, []
        self.spans, self.bad_ts = {}, 0
        self.keys, self.last_started, self.handed = {}, {}, {}
        self.flow = []
        self.merged = set()   # the PRs its pr.merged events name: the count, whatever the timeline leaves out

    def span(self, st, r, ev, iid):
        """One status event `r` (`ev`) of item `iid` into its spans."""
        ts = r.get("ts")
        x = parse_ts(st, ts)
        if x is None:
            self.bad_ts += 1
            return
        d = self.spans.get(iid)
        if d is None:
            d = self.spans[iid] = {"attempts": [], "work": 0.0, "wait": 0.0, "wait_from": None}
        a = d["attempts"]
        if a and a[-1][3] is None:   # the open attempt ends here
            a[-1][3:6] = [ts, x, ev]
            d["work"] += max(0.0, x - a[-1][2])
        if d["wait_from"] is not None and ev != "item.ready":   # back to work, merged, dropped ...
            d["wait"] += max(0.0, x - d["wait_from"][1])
            d["wait_from"] = None
        if ev == "item.started":
            n = r.get("attempt")
            a.append([n if type(n) is int and n > 0 else max((p[0] for p in a), default=0) + 1,
                      ts, x, None, None, None, False])
        elif ev == "item.answered":   # working again after a block or a decision: the attempt resumes
            a.append([a[-1][0] if a else 1, ts, x, None, None, None, True])
        elif ev == "item.ready" and d["wait_from"] is None:
            d["wait_from"] = (ts, x)

    def add(self, st, records):
        """Walk records[count:], the records not walked yet; `records` begins with the ones
        walked before (the caller's to make sure)."""
        tid = self.tid
        for i in range(self.count, len(records)):
            r = records[i]
            sid = r.get("session")
            if isinstance(sid, str) and sid:
                self.per.setdefault(sid, []).append(i)
            ev, iid = r.get("event"), r.get("id")
            if ev == "item.started" and isinstance(iid, str):
                self.started.append(i)
                a = r.get("attempt")
                c = self.attempts.setdefault(iid, {"count": 0, "last": None})
                c["count"] += 1
                if type(a) is int and a > 0:
                    c["last"] = max(c["last"] or 0, a)
                self.last_started[iid] = i
                k = ATTEMPT_KEY_RE.fullmatch(r["key"]) if isinstance(r.get("key"), str) else None
                if k:
                    self.keys.setdefault(k[1], []).append(i)
            if self.title is None and ev == "task.created" and isinstance(r.get("title"), str) and r["title"]:
                self.title = r["title"]
            if r.get("task") != tid:
                continue
            ts = r.get("ts")
            if isinstance(ts, str) and TS_RE.fullmatch(ts):   # parsed (newest) only when looked at
                self.stamped.append(i)
            if not isinstance(ev, str):   # replay reads only this task's
                continue
            if ev in FLOW_EVENTS:
                x = parse_ts(st, ts)
                if x is not None:
                    n, pr = r.get("attempt"), r.get("pr")
                    if ev == "pr.merged" and type(pr) is int:
                        self.merged.add(pr)
                    self.flow.append((x, ev, text(iid), text(r.get("lane")), text(r.get("chunk")),
                                      n if type(n) is int and n > 0 else None, pr if type(pr) is int else None,
                                      text(r.get("sha")), text(r.get("key"))))
            if isinstance(iid, str) and ev.startswith(("item.", "pr.", "gate.")):
                self.by_item.setdefault(iid, []).append(i)
                if ev in STATUS_EVENTS:
                    self.span(st, r, ev, iid)
            if ev in ("gate.passed", "gate.failed"):
                self.gates[iid if isinstance(iid, str) else None] = i
            elif ev == "pr.verified":
                self.verified[iid if isinstance(iid, str) else None] = i
            elif ev == "chunk.handed_out" and isinstance(r.get("chunk"), str):
                self.handed[r["chunk"]] = i
        self.walked += max(0, len(records) - self.count)
        self.count = max(self.count, len(records))


def task_model(st, home, folder, tid, sessions, notes, every=(), now=0, rule=DEFAULT_RULE):
    d = home / "projects" / folder / "tasks" / tid
    info, why = read_json(d / "task.json")
    if info is None and why != "missing":
        notes.append(f"{folder}/{tid}/task.json: {why}")
    info = info or {}
    t = {"folder": folder, "id": tid, "anchor": anchor("task", folder, tid),
         "title": text(info.get("title")), "status": text(info.get("status")),
         "created": text(info.get("created")), "repo": text(info.get("repo")),
         "manager": text(info.get("manager")), "closed": text(info.get("closed")),
         "has_state": (d / "events.jsonl").exists() or (d / "plan.json").exists(),
         "plan": None, "source": None, "stats": None, "history": [], "history_total": 0,
         "attempts": [], "attempts_total": 0, "started": {}, "sessions": [], "rule": rule}
    records = []
    if t["has_state"] and st is not None:
        t["plan"], t["source"], t["stats"], records = plan_model(st, d, tid, notes)
    elif t["has_state"]:
        t["source"] = "no plan: lipok_state.py cannot be loaded"
    t["lanes"], t["chunks"] = lanes_model(d, notes)
    reports = report_rows(d, notes)
    # the task's sessions: its session files, then ids only the log names
    mine = [s for s in sessions if s["task"] == tid
            and (s["project"] or "").replace("/", "-") == folder]
    known = {s["id"] for s in mine}
    files = {s["id"]: s for s in every}
    rows = [dict(s, file=True) for s in mine]
    # the log's aggregate (LogAgg): kept and extended by the server's Cache, which a concurrent
    # build may extend past these records, so what this build takes from it (bounded slices,
    # never a whole index) is copied under the cache's lock; else one pass
    served = isinstance(st, Cache)
    # what agents_model takes from the log: the lanes' current keys and the active plan items
    lane_keys = {c["key"] for c in t["chunks"] if c["key"] not in (None, "", "none")}
    active = {text(i.get("id")) for i in (t["plan"] or {}).get("items", [])
              if isinstance(i, dict) and text(i.get("status")) in ACTIVE}

    def start(i):
        r = records[i]
        k = ATTEMPT_KEY_RE.fullmatch(r["key"]) if isinstance(r.get("key"), str) else None
        return {"id": text(r.get("id")), "key": k[1] if k else None, "ts": text(r.get("ts")),
                "attempt": r.get("attempt") if type(r.get("attempt")) is int else None}
    with st.lock if served else contextlib.nullcontext():
        if served:
            agg = st.aggregate(d / "events.jsonl", tid, records)
        else:
            agg = LogAgg(tid)
            agg.add(st, records)
        title, started_total = agg.title, len(agg.started)
        started = agg.started[-ATTEMPT_ROWS:]
        t["started"] = {iid: dict(c) for iid, c in agg.attempts.items()}
        per = {sid: (len(idx), idx[-SESSION_ROWS:]) for sid, idx in agg.per.items()}
        by_item = {iid: (len(idx), idx[-ITEM_EVENTS:]) for iid, idx in agg.by_item.items()}
        gates, verified = dict(agg.gates), dict(agg.verified)
        # the log is append-only: its last record of this task with a usable stamp is its newest
        last = next((records[i].get("ts") for i in reversed(agg.stamped)
                     if newest(st, now, [records[i].get("ts")])[0] is not None), None)
        # the durations' raw edges (the open ones measured to `now` below, outside the lock)
        spans = {iid: (d["work"], d["wait"], d["wait_from"], [list(a) for a in d["attempts"][-ATTEMPT_ROWS:]],
                       len(d["attempts"])) for iid, d in agg.spans.items()}
        ends = [next(((records[i].get("ts"), records[i].get("event")) for i in idx
                      if parse_ts(st, records[i].get("ts")) is not None), None)
                for idx in (agg.stamped, reversed(agg.stamped))]
        bad_ts = agg.bad_ts
        t["flow"], t["flow_total"], t["merged_prs"] = agg.flow[-FLOW_ROWS:], len(agg.flow), len(agg.merged)   # for timeline_model
        t["agent_src"] = {"keys": {k: [start(i) for i in agg.keys[k]] for k in lane_keys if k in agg.keys},
                          "starts": {k: start(agg.last_started[k]) for k in active if k in agg.last_started},
                          "handed": {k: text(records[i].get("ts")) for k, i in agg.handed.items()}}
    t["run_reports"] = [a for a in reports if a["key"]]   # for timeline_model, likewise
    t["agent_src"]["reports"] = {a["key"]: a for a in reports if a["key"]}   # every report, uncut by ATTEMPT_ROWS
    t["item_durations"], t["durations"] = durations_model(spans, ends, bad_ts, now)
    if not t["title"] and title:   # a task.json without a title: the log's task.created names it
        t["title"] = title
    t["history_total"] = len(records)
    t["history"] = [event_row(r) for r in records[:-HISTORY_ROWS - 1:-1]]
    attempts = [
        {"source": "event", "chunk": text(records[i].get("chunk")), "item": records[i]["id"],
         "attempt": records[i].get("attempt") if type(records[i].get("attempt")) is int else None,
         "status": "started" + (" (migrated)" if records[i].get("migrated") is True else ""),
         "pr": None, "branch": None, "head": None, "when": text(records[i].get("ts")),
         "key": None, "session": text(records[i].get("session"))}
        for i in reversed(started)]
    t["attempts_total"] = len(reports) + started_total
    t["attempts"] = (reports + attempts)[:ATTEMPT_ROWS]
    for sid in sorted(per):   # ids only the log names: a file elsewhere, or none at all
        if sid in known:
            continue
        f = files.get(sid)
        if f is None:
            rows.append({"id": sid, "role": None, "state": "no session file", "lane": None,
                         "last_seen": None, "age": None, "file": False})
        else:
            rows.append(dict(f, file=True, state=f"{f['state']}, its file names "
                             f"{f['project'] or '-'} {f['task'] or '-'}"))
    total, rows = len(rows), rows[:ROWS]   # file-backed first, then the ids only the log names
    for s in rows:
        n, idx = per.get(s["id"], (0, []))
        s["anchor"] = anchor("s", folder, tid, s["id"])
        s["events_total"] = n
        s["events"] = [event_row(records[i]) for i in reversed(idx)]
        s["last"] = event_row(records[idx[-1]]) if idx else None
    t["sessions_total"], t["sessions"] = total, rows
    t["item_events"] = {iid: (n, [event_row(records[i]) for i in reversed(idx)])
                        for iid, (n, idx) in by_item.items()}
    t["checks"] = {k: checks_text(records, gates.get(k), verified.get(k)) for k in set(gates) | set(verified)}
    t["tail"] = records[-ACTIVITY_ROWS:]   # for activity_model, which takes it off
    paused = {ln["lane"] for ln in t["lanes"] if ln.get("paused") == "yes"}
    for s in rows:
        s["view"] = view_of(s["state"], s.get("lane") in paused and s.get("task") == tid)
    t["roles"] = roles_model(st, t, rows, now)
    t["needs"] = needs_model(st, t, now)
    t["activity"] = newest(st, now, [last]
                           + [ln.get(k) for ln in t["lanes"] for k in ("progress-line", "last-line", "wait-since")]
                           + [c["turn"] for c in t["chunks"]] + [s["last_seen"] for s in mine])
    return t


def durations_model(spans, ends, bad_ts, now):
    """(item id -> its durations, the task's) from a LogAgg's spans (copied: item id -> (work,
    wait, wait_from, its last ATTEMPT_ROWS attempts, their total)), `ends` (the (ts, event) of
    the task's first and last record with a time, or None) and bad_ts, with the open edges
    measured to `now` (one before its start counts 0). An item: {working_s (its attempts'
    seconds), waiting_merge_s (its waits for the merge), attempts [{attempt, started, ended,
    end_event, working_s, open, resumed}] (oldest first), attempts_total (the rows), open (an
    attempt still runs),
    waiting_open (a wait for the merge still runs)}. The task: {first_event, last_event ({ts,
    event} or None), working_s, waiting_merge_s (its items' sums), bad_ts}, or None when its log
    has no record with a time and nothing was left out."""
    items, work, wait = {}, 0.0, 0.0
    for iid, (w, q, wait_from, attempts, total) in spans.items():
        rows = []
        for n, started, x0, ended, x1, end_event, resumed in attempts:
            rows.append({"attempt": n, "started": started, "ended": ended, "end_event": end_event,
                         "working_s": max(0.0, (now if ended is None else x1) - x0), "open": ended is None,
                         "resumed": resumed})
        running = bool(rows) and rows[-1]["open"]
        w += rows[-1]["working_s"] if running else 0
        q += max(0.0, now - wait_from[1]) if wait_from is not None else 0
        items[iid] = {"working_s": w, "waiting_merge_s": q, "attempts": rows, "attempts_total": total,
                      "open": running, "waiting_open": wait_from is not None}
        work, wait = work + w, wait + q
    first, last = ({"ts": e[0], "event": text(e[1])} if e else None for e in ends)
    if first is None and not items and not bad_ts:
        return items, None
    return items, {"first_event": first, "last_event": last, "working_s": work, "waiting_merge_s": wait,
                   "bad_ts": bad_ts}


def newest(st, now, stamps):
    """(the newest stamp that is a time, its age in seconds), or (None, None) when none is. A
    stamp more than FUTURE_S past `now` (a clock ahead, a hand edit) is not taken: it would keep
    a task live for as long as it stays in the future."""
    best = None
    for v in stamps:
        x = parse_ts(st, v)
        if x is not None and x <= now + FUTURE_S and (best is None or x > best[0]):
            best = (x, v)
    return (best[1], now - best[0]) if best else (None, None)


def checks_text(records, gate, verified):
    """The last gate run and pr.verified of an item (or of the task), as one short text."""
    out = []
    if gate is not None:
        r = records[gate]
        out.append(f"gate {r['event'][5:]}" + (f" {text(r.get('verdict'))}" if text(r.get("verdict")) else "")
                   + f" ({text(r.get('ts'))})")
    if verified is not None:
        r = records[verified]
        out.append(f"PR #{text(r.get('pr'))} verified {text(r.get('verdict')) or ''}".rstrip()
                   + f" ({text(r.get('ts'))})")
    return "; ".join(out)


def view_of(state, paused):
    """A session's state on the page: ended; paused (its lane's state.md says paused: yes); lost
    (stale: lipok_state.session_state past the threshold); active. Any other state (a log id
    without a file) as it is."""
    if state == "ended":
        return "ended"
    if paused and state in ("active", "stale"):
        return "paused"
    return {"stale": "lost"}.get(state, state)


def since(st, now, *stamps):
    """(the first stamp that is a time, its age in seconds) or (the first stamp given, None)."""
    for v in stamps:
        ts = parse_ts(st, v)
        if ts is not None:
            return v, now - ts
    return next((v for v in stamps if v not in (None, "", "none")), None), None


def stall(st, lane, chunk, now, rule=DEFAULT_RULE):
    """Why a lane counts as stalled, or None: lipok.py stall-check's rule with the window (hours)
    and attempts of `rule` (stall_rule: the project's, else lipok.py's defaults), from the files
    at `now`. Not a lane that is paused, idle (chunk-status none, DONE, DROPPED, PLAN, DECISION,
    BLOCKED, PAUSED) or waiting on the merge of a READY PR; a loop when its item's attempt in the
    chunk's lane-state.md is past the attempts plus its planned attempts less one (past
    loop-ack's attempt plus the attempts when that names the item); else quiet when its
    progress-line (else last-line) is more than the window old. Where stall-check differs: with
    neither line it looks at the lane-state file's modification time, which the page does not
    (no stall then); and a progress-line that is not a time is reported here as such, not
    passed over for last-line; a stamp is read as the state engine writes it (parse_ts:
    YYYY-MM-DDTHH:MM:SSZ), where stall-check takes any ISO time."""
    window_h, max_attempts = rule[0], rule[1]
    status = lane.get("chunk-status")
    status = "none" if status is None else status
    if lane.get("paused") == "yes" or status in LANE_IDLE or lane.get("pr-status") == "READY":
        return None
    if chunk is not None and DIGITS.fullmatch(chunk.get("attempt") or ""):
        key, a = chunk.get("key") or "none", int(chunk["attempt"])
        planned = int(chunk["planned"]) if DIGITS.fullmatch(chunk.get("planned") or "") and int(chunk["planned"]) > 0 else 1
        ack, la = 0, lane.get("loop-ack") or "none"
        if la != "none" and key != "none" and la.rsplit("#", 1)[0] == key.rsplit("#", 1)[0]:
            tail = la.rsplit("#", 1)[-1]
            ack = int(tail) if DIGITS.fullmatch(tail) else 0
        limit = ack + max_attempts if ack else max_attempts + planned - 1
        if a > limit:
            return f"a loop: {key} is at attempt {a}, past {limit}"
    last = lane.get("progress-line")
    if last in (None, "", "none"):
        last = lane.get("last-line")
    if last in (None, "", "none"):
        return None
    ts = parse_ts(st, last)
    if ts is None:
        return f"no progress: its stamp {last} is not a time"
    if now - ts > window_h * 3600:
        return f"no progress line for {ago(now - ts)} (since {last}, chunk-status {status})"
    return None


def roles_model(st, t, sessions, now):
    """The task's Manager (task.json manager), its workers (each lane's state.md) and executors
    (the chunk reports, then items started with no report): who, state, current action, since
    when, PR and checks."""
    by_id = {s["id"]: s for s in sessions}
    rows = []
    def session_bits(sid):
        s = by_id.get(sid)
        return (s["view"] if s else "no session file"), s
    if t["manager"]:
        view, s = session_bits(t["manager"])
        last = s and s.get("last")
        at, age = since(st, now, last and last["ts"], s and s.get("last_seen"))
        rows.append({"role": "manager", "who": t["manager"], "state": view,
                     "action": f"{last['event']} {last['what']}".strip() if last else "no event in the log",
                     "at": at, "age": age, "pr": None, "checks": t["checks"].get(None)})
    chunks = {c["chunk"]: c for c in t["chunks"]}
    reports = {a["key"]: a for a in t["attempts"] if a["source"] == "report" and a["key"]}
    for ln in t["lanes"]:
        w = ln.get("worker")
        view, s = session_bits(w) if w not in (None, "", "none") else ("no worker", None)
        c = chunks.get(ln.get("chunk") or "")
        action = f"chunk {ln.get('chunk') or 'none'} {ln.get('chunk-status') or 'none'}"
        if c and c["key"] not in (None, "", "none"):
            action += f"; item {c['key']} {c['status'] or '?'}"
        at, age = since(st, now, ln.get("progress-line"), ln.get("last-line"))
        r = reports.get(c["key"]) if c else None
        pr = ln.get("pr") if ln.get("pr") not in (None, "", "none") else None
        rows.append({"role": f"worker, lane {ln['lane']}", "who": w or "-", "state": view,
                     "action": action, "at": at, "age": age,
                     "pr": f"#{pr} {ln.get('pr-status') or ''}".strip() if pr else None,
                     "checks": report_checks(r) if r else None})
    with_report = set()
    for a in t["attempts"]:
        if a["source"] != "report":
            continue
        with_report.add((a["chunk"], a["item"]))
        at, age = since(st, now, a["when"])
        rows.append({"role": "executor", "who": a["key"] or f"{a['chunk']}/{a['item']}",
                     "state": a["status"] or "?", "action": f"report {a['status'] or '?'}",
                     "at": at, "age": age, "pr": f"#{a['pr']}" if a["pr"] else None,
                     "checks": report_checks(a)})
    items = {text(i.get("id")): i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)}
    seen = set()
    for a in t["attempts"]:   # newest first: the last started attempt of each active item
        i = items.get(a["item"])
        if a["source"] != "event" or a["item"] in seen or i is None or text(i.get("status")) not in ACTIVE:
            continue
        seen.add(a["item"])
        at, age = since(st, now, a["when"])
        rows.append({"role": "executor", "who": f"item {a['item']}" + (f" attempt {a['attempt']}" if a["attempt"] else ""),
                     "state": text(i.get("status")), "action": a["status"], "at": at, "age": age,
                     "pr": f"#{i['pr']}" if type(i.get("pr")) is int else None,
                     "checks": t["checks"].get(a["item"])})
    return rows


def report_checks(a):
    return "; ".join(f"{k} {a[k]}" for k in ("ci", "gate", "tests") if a.get(k)) or None


def needs_model(st, t, now):
    """What needs the user in this task (none when task.json says closed): plan items in decision
    or blocked; a chunk whose lane-state.md, or the report of its current key, says DECISION or
    BLOCKED (a chunk a lane holds, its chunk-status not none, DONE or DROPPED); a lane whose
    chunk-status says so (its chunk not counted already); a stalled lane (stall). A CI failure or
    a failed gate is not here: the worker fixes it (a new attempt, a re-run), and it reaches the
    user only as the BLOCKED it sends when it cannot; the lane's stage shows it (lane_view). The
    task-level situations (finished, idle) are board_task's. Each entry carries the answer it
    waits for (ANSWERS)."""
    if t["status"] == "closed":
        return []
    out = []
    def add(kind, what, at, age=None):
        if age is None and at is not None:
            age = since(st, now, at)[1]
        out.append({"kind": kind, "what": what, "at": at, "age": age, "answer": ANSWERS[kind]})
    items = [i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)]
    for i in items:
        s = text(i.get("status"))
        if s in ("decision", "blocked"):
            ev = [e for e in t["item_events"].get(text(i.get("id")), (0, []))[1] if e["event"] == "item." + s]
            add(s.upper(), f"item {text(i.get('id'))} {text(i.get('title')) or ''}".strip(),
                ev[0]["ts"] if ev else None)
    reports = {a["key"]: a for a in t["attempts"] if a["source"] == "report" and a["key"]}
    held = {ln.get("chunk") for ln in t["lanes"] if ln.get("chunk-status") not in (None, "", "none", "DONE", "DROPPED")}
    waiting = set()
    for c in t["chunks"]:
        if c["chunk"] not in held:   # a finished or dropped chunk keeps its last state: not counted
            continue
        r = reports.get(c["key"]) if c["key"] not in (None, "", "none") else None
        for status, src, at in ((c["status"], "lane-state.md", c["turn"]),
                                (r and r["status"], "report", r and r["when"])):
            if status in WAITS:
                add(status, f"chunk {c['chunk']}, {c['key']} ({src})", at)
                waiting.add(c["chunk"])
                break
    chunks = {c["chunk"]: c for c in t["chunks"]}
    for ln in t["lanes"]:
        if ln.get("chunk-status") in WAITS and ln.get("chunk") not in waiting:
            add(ln["chunk-status"], f"lane {ln['lane']}, chunk {ln.get('chunk') or '-'}",
                ln.get("wait-since") if ln.get("wait-since") not in (None, "none") else ln.get("last-line"))
        why = stall(st, ln, chunks.get(ln.get("chunk") or ""), now, t["rule"])
        if why:
            at, age = since(st, now, ln.get("progress-line"), ln.get("last-line"))
            add("stall", f"lane {ln['lane']}, chunk {ln.get('chunk') or '-'}: {why}", at, age)
    return out


# --- the board: each task's state, "Now:", lanes, progress and tree ---------------------------

def can_judge():
    """True where a process can be judged by its identity without starting one (Windows; Linux
    with /proc): elsewhere lipok_runner.process_start asks `ps`, and the page starts no process."""
    return sys.platform == "win32" or os.path.isdir("/proc/self")


def prober(hub):
    """A function alive(record, owner=False) giving 'alive', 'dead' or 'unknown' for a record's
    {pid, pid_start, pid_space}, with lipok_runner.process_start as the clock: a queue ticket by
    lipok_hub.liveness, a lock's meta.json (owner=True) by lipok_hub.owner_state (the lock run or
    its command alive), as lipok.py judges them; or None: on a system where judging starts a
    process (can_judge), or without lipok_hub.py or lipok_runner.py."""
    if not can_judge() or hub is None or not all(callable(getattr(hub, n, None))
                                                 for n in ("liveness", "owner_state", "pid_space")):
        return None
    runner, _ = load_module("lipok_runner")
    if runner is None:
        return None
    space = hub.pid_space()

    def alive(m, owner=False):
        return hub.owner_state(m, runner, space)[0] if owner else hub.liveness(m, runner, space)
    return alive


HOLDER_RE = re.compile(r"([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+):(t[1-9][0-9]*)/L([0-9]+)/(\S+)")


def locks_model(home, alive, notes):
    """The live lock-run holders and lock-queue waiters of <home>/locks that name a lane: a held
    lock (<res>/holder and its meta.json) and a ticket (.queue/<res>/<stamp>) whose process is
    proven alive by its identity (alive: a held lock's run or its command). Each {res, kind ('holds' or 'waits'), folder (the
    holder's repository as a project folder), task, lane, key}. A lock taken by lock acquire has
    no process to judge (no meta.json) and is not counted; without `alive` (prober) nothing is."""
    out = []
    if alive is None:
        return out
    locks = home / "locks"
    def add(res, kind, holder):
        m = HOLDER_RE.fullmatch((holder or "").split(" since ")[0].strip())
        if m:
            out.append({"res": res, "kind": kind, "folder": m[1].replace("/", "-"), "task": m[2],
                        "lane": str(int(m[3])), "key": f"{m[2]}/L{m[3]}/{m[4]}"})
    for res in listdir(locks, notes):
        if res.startswith(".") or not (locks / res).is_dir():
            continue
        meta, _ = read_json(locks / res / "meta.json")
        if meta is not None and alive(meta, owner=True) == "alive":
            add(res, "holds", read_head(locks / res / "holder", 4096))
    queue = locks / ".queue"
    for res in listdir(queue, notes):
        if not (queue / res).is_dir():
            continue
        for n in listdir(queue / res, notes)[:ROWS]:
            if n.endswith(".tmp"):
                continue
            ticket, _ = read_json(queue / res / n)
            if ticket is not None and alive(ticket) == "alive":
                add(res, "waits", text(ticket.get("holder")))
    return out


def watchers_model(home, notes):
    """(the registry's records as lipok_watch.list_watchers gives them, None), or (None, why):
    where judging a record would start a process (can_judge), without lipok_watch.py, or when the
    registry cannot be read."""
    if not can_judge():
        return None, "judging a watcher by its identity would start ps on this system"
    w, why = load_module("lipok_watch")
    if w is None:
        return None, f"lipok_watch.py: {why}"
    try:
        return [r for r in w.list_watchers(home) if isinstance(r, dict)], None
    except Exception as e:   # an unreadable folder, or a reader that fails: the page goes on
        notes.append(f"the watcher registry cannot be read: {type(e).__name__}: {e}")
        return None, f"the registry cannot be read: {type(e).__name__}"


def count(v):
    """A whole number of a record (not a bool, not negative), or None."""
    return v if type(v) is int and v >= 0 else None


def watchers_panel(st, watchers, watchers_why, now, repo=None, task=None):
    """The Watchers panel: {"rows": [...], "total": n} with one row per record of
    lipok_watch.list_watchers - those of --repo's project and --task's task when given (a broken
    record names no task: only without them) - in the registry's order, at most ROWS: id, project,
    task, session, state, started, last_tick and its age at `now`, rss_bytes, cpu_s, notified (its
    counters' batches: this run's notifications) and seq (the next one's number). Only what the
    record carries: a field absent or of another shape is None (Not available), never measured.
    Without the registry {"rows": None, "why": why}."""
    if watchers is None:
        return {"rows": None, "why": watchers_why or "no watcher registry"}
    rows = [watcher_row(st, r, now) for r in watchers
            if not ((repo is not None and r.get("project") != repo) or (task is not None and r.get("task") != task))]
    return {"rows": rows[:ROWS], "total": len(rows)}


def watcher_row(st, r, now):
    """One record of lipok_watch.list_watchers as watchers_panel and agents_model show it: only
    what the record carries, a field absent or of another shape None."""
    proj, tk = r.get("project"), r.get("task")
    lt = r.get("last_tick") if isinstance(r.get("last_tick"), str) else None
    at = parse_ts(st, lt) if lt else None
    c = r.get("counters") if isinstance(r.get("counters"), dict) else {}
    return {"id": text(r.get("id")), "project": proj if isinstance(proj, str) else None,
            "task": tk if isinstance(tk, str) else None,
            "session": r.get("session") if isinstance(r.get("session"), str) else None,
            "state": text(r.get("state")) or "unknown",
            "started": r.get("started") if isinstance(r.get("started"), str) else None,
            "last_tick": lt, "age": now - at if at is not None else None,
            "rss_bytes": count(r.get("rss_bytes")),
            "cpu_s": r.get("cpu_s") if num(r.get("cpu_s")) and r.get("cpu_s") >= 0 else None,
            "notified": count(c.get("batches")), "seq": count(r.get("seq"))}


FREE = ("none", "", "DONE", "DROPPED")   # a lane that holds no chunk
NONE = (None, "", "none")
# The answer each "Needs you" entry waits for.
ANSWERS = {"DECISION": "your decision", "BLOCKED": "what unblocks it",
           "lost session": "resume the session, or close the task?",
           "stall": "look at the lane: resume it or stop it?",
           "finished": "close the task?", "idle": "hand out the next chunk, or close the task?",
           "abandoned": "close the task, or resume it?"}
# A task's state is the first of these its lanes have (a task with a blocked plan item is
# Blocked); with no lane holding a chunk it is Ready to close when every live plan leaf is merged,
# else Idle; a closed task is Completed.
LANE_ORDER = ("Blocked", "Stalled", "Running", "Stale", "Unknown", "Waiting for resources",
              "Waiting for CI", "Waiting for review", "Idle")
STATES = LANE_ORDER + ("Ready to close", "Completed")
# The tasks counted as running (summary tasks_running): a PR that waits on the merge is not.
IN_FLIGHT = ("Running", "Waiting for resources", "Waiting for CI")
# Each task state's group, for filters: running, waiting (on CI, a resource or the merge),
# attention (the user or a look is wanted: blocked, stalled, a stale or unknown lane, a task
# ready to close), idle, done.
STATE_GROUP = {"Running": "running", "Waiting for resources": "waiting", "Waiting for CI": "waiting",
               "Waiting for review": "waiting", "Blocked": "attention", "Stalled": "attention",
               "Stale": "attention", "Unknown": "attention", "Ready to close": "attention",
               "Idle": "idle", "Completed": "done"}


def pr_url(repo, pr):
    return f"https://github.com/{repo}/pull/{pr}" if repo and pr else None


def lane_view(ln, c, report, session, locks, repo, stalled=None, hits=()):
    """One lane's chip: {lane, chunk, key, pr, pr_url, held, stage, state, why}. The state, the
    first rule that holds:
      Idle                   it holds no chunk (chunk-status none, DONE, DROPPED), or is paused
      Blocked                its chunk-status, its chunk's lane-state.md or the current key's
                             report says DECISION or BLOCKED
      Waiting for review     pr-status READY: its PR waits on the merge
      Stalled                `stalled`, the reason stall gives for this lane (lipok.py
                             stall-check's rule), is not None
      Waiting for resources  a live lock-queue ticket of this lane (locks_model), or a hub
                             queue entry of it that the hub still keeps (`hits`, queue_hits)
      Stale                  its worker's session file says ended, or stale past the threshold
                             (lipok_state.session_state), and no live lock run of this lane
      Running                a live lock run of this lane holds a lock
      Waiting for CI         its chunk's lane-state.md names a PR watch (watch)
      Running                its worker's session file says active
      Unknown                otherwise: no worker named, or no session file for it (a quiet lane is
                             never taken for a dead one)
    The stage is the step it is at, in words, from the same files."""
    status = ln.get("chunk-status") or "none"
    chunk = ln.get("chunk") if ln.get("chunk") not in NONE else None
    pr = next((v for v in (ln.get("pr"), c and c.get("pr")) if v and DIGITS.fullmatch(v)), None)
    key = c.get("key") if c and c.get("key") not in NONE else None
    v = {"lane": ln["lane"], "chunk": chunk, "key": key, "pr": int(pr) if pr else None,
         "pr_url": pr_url(repo, int(pr) if pr else None), "held": status not in FREE}
    def done(state, stage, why):
        v.update(state=state, stage=stage, why=why)
        return v
    if not v["held"]:
        return done("Idle", "no chunk" if chunk is None or status in NONE else f"chunk {chunk} {status.lower()}",
                    f"chunk-status {status}")
    if ln.get("paused") == "yes":
        return done("Idle", "paused", "its state.md says paused: yes")
    for s, src in ((status, "chunk-status"), (c and c.get("status"), "its chunk's lane-state.md"),
                   (report and report["status"], "the current report")):
        if s in WAITS:
            return done("Blocked", "waits on a decision" if s == "DECISION" else "blocked", f"{src} says {s}")
    if ln.get("pr-status") == "READY":
        return done("Waiting for review", f"PR #{pr} ready to merge" if pr else "ready to merge",
                    "pr-status READY: the PR waits on the merge")
    if status == "PLAN":
        stage = "plan sent, waits for GO"
    elif status == "BRIEFED":
        stage = "chunk briefed, no plan yet"
    elif key:
        a = (c.get("attempt") or "") if c else ""
        stage = f"item {key.rsplit('/', 1)[-1].split('#')[0]}" + (f", attempt {a}" if DIGITS.fullmatch(a) else "")
        if report and report["status"]:
            stage += f", report {report['status']}"
    else:
        stage = f"chunk {chunk or '-'} {status.lower()}"
    if c and c.get("gate-run") not in NONE:
        stage += ", gate running"
    if c and c.get("watch") not in NONE:
        stage += ", PR watch armed"
    if report and report["ci"] and CI_FAIL_RE.search(report["ci"]):
        stage += f", CI failed ({report['ci']})"
    wait = next((x for x in locks if x["kind"] == "waits"), None)
    hold = next((x for x in locks if x["kind"] == "holds"), None)
    if stalled:   # the lock it waits for or holds stays on its stage: why it may be quiet
        return done("Stalled", stage + (f", waits for the lock {wait['res']}" if wait else "")
                    + (f", holds the lock {hold['res']}" if hold else ""), f"stall-check's rule: {stalled}")
    if wait:
        return done("Waiting for resources", f"{stage}, waits for the lock {wait['res']}",
                    f"a live lock-queue ticket of {wait['key']}")
    if hits:
        return done("Waiting for resources", f"{stage}, queued in the hub ({hits[0]['job_name'] or hits[0]['job']})",
                    queue_why(hits[0]))
    w = ln.get("worker")
    if session is not None and session["state"] in ("ended", "stale") and hold is None:
        return done("Stale", stage, f"worker {w}'s session file says {session['state']}")
    if hold:
        return done("Running", f"{stage}, holds the lock {hold['res']}", f"a live lock run of {hold['key']}")
    if c and c.get("watch") not in NONE:
        return done("Waiting for CI", stage, "its chunk's lane-state.md names a PR watch")
    if session is not None and session["state"] == "active":
        return done("Running", stage, f"worker {w}'s session file says active")
    return done("Unknown", stage, "no worker named in its state.md" if w in NONE
                else f"no session file for worker {w}")


def tree_model(t, items, repo):
    """The plan as a list of nodes in tree order (an item, then its sub-items): {id, title,
    status, depth, parent, leaf, deps, open_deps (deps not merged or dropped), added (True for
    an item added after the plan's import, by its added_at against the plan's imported_at; None
    when either is not a time), pr, pr_url, merged and live (merged and not dropped items at any
    depth below it), open (it has a sub-item not merged or dropped), durations (its entry of
    t["item_durations"], durations_model's; None when the log has no status event of it with a
    time)}. An item whose parent is not in the plan is at the top. Built without recursion (ids
    may nest deep)."""
    ids = {text(i.get("id")) for i in items}
    durations = t.get("item_durations") or {}
    status = {text(i.get("id")): text(i.get("status")) for i in items}
    kids, top = {}, []
    for i in items:
        par = text(i.get("parent"))
        (kids.setdefault(par, []) if par in ids and par != text(i.get("id")) else top).append(i)
    # stamps compared as text: in the one format the engine writes (TS_RE), text order is time
    # order, and no stamp is parsed per item
    imported = (t["plan"] or {}).get("imported_at")
    imported = imported if isinstance(imported, str) and TS_RE.fullmatch(imported) else None
    below, order = {}, []
    stack = [(i, 0, False) for i in reversed(top)]
    seen = set()
    while stack:   # pre-order for the list, post-order for the counts below each item
        i, depth, back = stack.pop()
        k = text(i.get("id"))
        if back:
            m = n = 0
            for c in kids.get(k, []):
                cm, cn = below.get(text(c.get("id")), (0, 0))
                m += cm + (status.get(text(c.get("id"))) == "merged")
                n += cn + (status.get(text(c.get("id"))) != "dropped")
            below[k] = (m, n)
            continue
        if k in seen:
            continue
        seen.add(k)
        order.append((i, depth))
        stack.append((i, depth, True))
        stack += [(c, depth + 1, False) for c in reversed(kids.get(k, []))]
    nodes = []
    for i, depth in order:
        k = text(i.get("id")) or "?"
        sub = kids.get(k, [])
        deps = [x for x in (i.get("deps") if isinstance(i.get("deps"), list) else []) if isinstance(x, str)]
        added = i.get("added_at") if isinstance(i.get("added_at"), str) and TS_RE.fullmatch(i["added_at"]) else None
        pr = i["pr"] if type(i.get("pr")) is int else None
        m, n = below.get(k, (0, 0))
        nodes.append({"id": k, "title": text(i.get("title")), "status": text(i.get("status")),
                      "depth": depth, "parent": text(i.get("parent")), "leaf": not sub,
                      "deps": deps, "open_deps": [d for d in deps if status.get(d) not in ("merged", "dropped")],
                      "added": None if added is None or imported is None else added > imported,
                      "pr": pr, "pr_url": pr_url(repo, pr), "merged": m, "live": n,
                      "open": any(text(c.get("status")) not in ("merged", "dropped") for c in sub),
                      "durations": durations.get(k)})
    return nodes


def progress_model(t, nodes):
    """{done, total, dropped, source} or None: over the plan's leaves (an item with no sub-item),
    a dropped one out of the total; for a task without a plan, over its chunk plans' marks ([x]
    of every mark)."""
    if nodes:
        leaves = [n for n in nodes if n["leaf"]]
        dropped = sum(n["status"] == "dropped" for n in leaves)
        return {"done": sum(n["status"] == "merged" for n in leaves), "total": len(leaves) - dropped,
                "dropped": dropped, "source": "plan leaves"}
    marks = [c["marks"] for c in t["chunks"] if c["plan"]]
    if t["plan"] is None and marks:
        return {"done": sum(m["x"] for m in marks), "total": sum(sum(m.values()) for m in marks),
                "dropped": 0, "source": "chunk plan marks"}
    return None


def session_views(t, every):
    """Every session file by id, each with its view on task t's page (view_of: paused when its lane
    of this task says paused: yes)."""
    paused = {ln["lane"] for ln in t["lanes"] if ln.get("paused") == "yes"}
    return {s["id"]: dict(s, view=view_of(s["state"], s["lane"] in paused and s["task"] == t["id"]
                                          and (s["project"] or "").replace("/", "-") == t["folder"]))
            for s in every}


def board_task(st, t, every, locks, now, queue=()):
    """The task's board fields: chips (lane_view per lane, each given its stall reason), state
    (Ready to close instead of Idle when every live leaf is merged), state_group (STATE_GROUP)
    and why, now (the "Now:" text),
    progress and tree; and its task-level
    "Needs you" entries appended to t["needs"] (finished: every live leaf merged; idle: no lane
    holds a chunk, items are left, and no session of the task is active). Read only."""
    repo = t["repo"] if t["repo"] and REPO_RE.fullmatch(t["repo"]) else None
    by_id = session_views(t, every)
    chunks = {c["chunk"]: c for c in t["chunks"]}
    reports = {a["key"]: a for a in t["attempts"] if a["source"] == "report" and a["key"]}
    mine = [x for x in locks if x["folder"] == t["folder"] and x["task"] == t["id"]]
    chips = []
    for ln in t["lanes"]:
        c = chunks.get(ln.get("chunk") or "")
        key = c.get("key") if c and c.get("key") not in NONE else None
        w = ln.get("worker")
        chips.append(lane_view(ln, c, reports.get(key) if key else None,
                               by_id.get(w) if w not in NONE else None,
                               [x for x in mine if x["lane"] == ln["lane"]], repo,
                               None if t["status"] == "closed" else stall(st, ln, c, now, t["rule"]),
                               queue_hits(queue, t, ln)))
    items = [i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)]
    nodes = tree_model(t, items, repo)
    progress = progress_model(t, nodes)
    held = [c for c in chips if c["held"]]
    stuck = [i for i in items if text(i.get("status")) in ("decision", "blocked")]
    finished = (progress is not None and progress["source"] == "plan leaves" and progress["total"] > 0
                and progress["done"] == progress["total"])
    if t["status"] == "closed":
        state, why = "Completed", "task.json says closed" + (f" ({t['closed']})" if t["closed"] else "")
    elif stuck:
        state, why = "Blocked", f"item {text(stuck[0].get('id'))} is in {text(stuck[0].get('status'))}"
    elif held:
        best = min(held, key=lambda c: LANE_ORDER.index(c["state"]))
        state, why = best["state"], f"lane {best['lane']}: {best['why']}"
    else:
        state = "Ready to close" if finished else "Idle"
        why = ("no lane holds a chunk" + (f"; all {progress['total']} items merged" if finished else "")
               + ("" if t["lanes"] else " (no lane)"))
    # "Now:": the titles of the items being worked on, else of those handed out, else the
    # current items of the lanes, else what the state says
    def titles(s):
        return [f"{x['title'] or x['id']}" for x in nodes if x["status"] == s and x["leaf"]]
    work = titles("working") or titles("handed_out") or [
        f"item {c['key'].rsplit('/', 1)[-1].split('#')[0]}" for c in held if c["key"]]
    if state == "Completed":
        now_ = "closed" + (f" {t['closed']}" if t["closed"] else "")
    elif work:
        now_ = " · ".join(work[:3]) + (f" · +{len(work) - 3} more" if len(work) > 3 else "")
    elif state == "Blocked":
        now_ = "waits on you"
    elif finished:
        now_ = "every item merged"
    elif state == "Idle":
        now_ = "nothing in progress"
    else:
        now_ = held[0]["stage"] if held else "nothing in progress"
    t.update(chips=chips, state=state, state_group=STATE_GROUP[state], why=why, now=now_,
             progress=progress, tree=nodes)
    if t["status"] == "closed":
        return
    if finished and not held:
        t["needs"].append({"kind": "finished", "what": f"all {progress['total']} items merged; the task is still open",
                           "at": None, "age": None, "answer": ANSWERS["finished"]})
    elif state == "Idle" and progress is not None and progress["done"] < progress["total"] \
            and not any(s["view"] == "active" for s in t["sessions"]) \
            and not any(ln.get("paused") == "yes" for ln in t["lanes"]):
        t["needs"].append({"kind": "idle", "what": f"{progress['done']} of {progress['total']} done;"
                           " no lane holds a chunk and no session of the task is active",
                           "at": None, "age": None, "answer": ANSWERS["idle"]})


# An agent's state (agents_model), and what it waits for.
AGENT_STATES = ("working", "waiting", "idle", "paused", "lost", "ended", "no data")
WAIT_KINDS = ("ci", "resources", "review", "manager", "blocked", "decision", "stalled", "none")
# An executor's state from its report's STATUS (else its chunk's lane-state.md status)
REPORT_STATE = {"WORKING": "working", "DECISION": "waiting", "BLOCKED": "waiting", "REVIEWED": "waiting",
                "PAUSED": "paused", "MERGED": "ended", "CLOSED": "ended", "DROPPED": "ended"}
# ... and of an active plan item started with no report, from its status
ITEM_STATE = {"handed_out": "working", "working": "working", "ready": "waiting", "blocked": "waiting",
              "decision": "waiting"}
ITEM_WAIT = {"ready": "review", "blocked": "blocked", "decision": "decision"}
QUEUE_KEY_RE = re.compile(r"(?:([A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+):)?(t[1-9][0-9]*)/L([0-9]+)/\S+")


def agent_node(role, who, lane, state, waiting, doing, since_, duration, activity, why, **more):
    """One node of agents_model: activity is newest's (stamp, age)."""
    return dict({"role": role, "who": who, "lane": lane, "state": state, "waiting": waiting, "doing": doing,
                 "since": since_, "duration_s": duration, "last_activity": activity[0],
                 "last_activity_age": activity[1], "why": why}, **more)


def by_session(s, sid):
    """(state, why) of a Manager or a worker from its session file (s, session_views's)."""
    if s is None:
        return "no data", f"no session file for {sid}"
    v = s["view"]
    if v in ("ended", "lost", "paused"):
        return v, f"its session file says {s['state']}" + ("" if v == "ended" else
                                                         ", its lane says paused: yes" if v == "paused" else
                                                         ": no sign of life past the threshold")
    if v == "active":
        return "working", "its session file says active"
    return "no data", f"its session file says {s['state']}"


QUEUE_QUIET_S = 300     # lipok_hub.QUEUE_QUIET_S, used when lipok_hub.py cannot be loaded


def hub_queue_model(st, home, hub, alive, now, notes):
    """The hub queue's waiters that name a lane, read from <home>/hub/queue/*.json (the files
    ledger_view reads; read only, nothing dropped): an entry whose `output` lies in a chunk folder
    <home>/projects/<folder>/tasks/<tid>/chunks/<K>/ (an executor's `hub run --out <work>/...`,
    queue_chunk: the paths compared as written and resolved, case folded on Windows), or whose job_name is
    a key of a lane, <tid>/L<n>/... after <owner/repo>: or alone with the entry's repo (a
    reservation's holder). Only the entries the hub still keeps, by lipok_hub.waiter_kept's rule:
    its owner (pid, pid_start, pid_space) not proven dead (alive, prober's; without it, unknown),
    and proven alive or its heartbeat within QUEUE_QUIET_S. Each {job, job_name, folder, task,
    chunk (None for a job_name tie), lane (None for an output tie), until (its heartbeat plus
    QUEUE_QUIET_S, epoch seconds: when the page judges it again, a waiter not proven alive then
    dropped; None without a heartbeat that is a time)}."""
    out = []
    folder = home / "hub" / "queue"
    if not folder.is_dir():
        return out
    quiet_s = getattr(hub, "QUEUE_QUIET_S", QUEUE_QUIET_S)
    if type(quiet_s) not in (int, float) or quiet_s <= 0:
        quiet_s = QUEUE_QUIET_S
    roots = queue_roots(home)
    if not roots:
        return out
    for n in listdir(folder, notes)[:ROWS]:
        if not n.endswith(".json"):
            continue
        q, _ = read_json(folder / n)
        if q is None:
            continue
        tie = None
        if isinstance(q.get("output"), str) and q["output"]:
            tie = queue_chunk(q["output"], roots)
        if tie is None and isinstance(q.get("job_name"), str):
            m = QUEUE_KEY_RE.fullmatch(q["job_name"].strip())
            repo = (m and m[1]) or (q.get("repo") if isinstance(q.get("repo"), str) else "")
            if m and REPO_RE.fullmatch(repo or ""):
                tie = {"folder": fold(repo.replace("/", "-")), "task": m[2], "chunk": None, "lane": str(int(m[3]))}
        if tie is None:
            continue
        state = "unknown" if alive is None else alive({"pid": q.get("pid"), "pid_start": q.get("pid_start"),
                                                         "pid_space": q.get("pid_space")})
        beat = parse_ts(st, q["heartbeat"]) if isinstance(q.get("heartbeat"), str) else None
        quiet = not isinstance(q.get("heartbeat"), str) or (beat is not None and now - beat > quiet_s)
        if state == "dead" or (state != "alive" and quiet):
            continue
        until = None if beat is None else beat + quiet_s
        out.append(dict(tie, job=text(q.get("job")) or n[:-5], job_name=text(q.get("job_name")), until=until))
    return out


def queue_roots(home):
    """<home>/projects as a hub queue entry's output may name it (queue_chunk): as written
    (absolute, normalised) and resolved (os.path.realpath: links and junctions followed, a missing
    part tolerated, no process started); none when neither can be made."""
    roots = []
    for f in (os.path.abspath, os.path.realpath):
        try:
            r = os.path.normpath(f(home / "projects"))
        except (OSError, ValueError):
            continue
        if r not in roots:
            roots.append(r)
    return roots


def queue_chunk(output, roots):
    """The chunk folder a hub queue entry's `output` lies in, {folder, task, chunk, lane: None}
    (names as fold gives them, as queue_hits compares them), or None. The output and
    the roots (queue_roots) are compared as written and as resolved, each side either way, by
    path components (os.path.relpath, case-blind on Windows: chunk K1 never takes K10's output,
    nor a folder beside <home>/projects): the Lipok home reached through a link, and a lane or a
    gate writing through the other name, still tie, and so does a task folder that is itself a
    link when the output names it through the link. A relative output never ties: lipok_hub
    writes it absolute (os.path.abspath of --out) and the entry records no cwd to resolve it
    against."""
    if not os.path.isabs(output):
        return None
    outs = []
    for f in (os.path.normpath, os.path.realpath):
        try:
            o = f(output)
        except (OSError, ValueError):
            continue
        if o not in outs:
            outs.append(o)
    for o in outs:
        for r in roots:
            try:
                rel = os.path.relpath(o, r)
            except ValueError:   # another drive
                continue
            parts = pathlib.PurePath(rel).parts
            if len(parts) >= 6 and parts[0] != os.pardir and fold(parts[1]) == "tasks" and fold(parts[3]) == "chunks":
                return {"folder": fold(parts[0]), "task": fold(parts[2]), "chunk": fold(parts[4]), "lane": None}
    return None


def fold(v):
    """A path or a folder name as the file system compares it: case folded on Windows."""
    return v.lower() if os.name == "nt" else v


def queue_hits(queue, t, ln):
    """The hub queue's waiters (hub_queue_model) of lane `ln` of task t: tied to its key, or to
    the chunk it holds (names compared as the file system does: fold; a chunk tie carries the
    chunk as the lane names it)."""
    chunk = ln.get("chunk") if ln.get("chunk") not in NONE else None
    return [dict(q, chunk=chunk) if q["chunk"] is not None else q for q in queue
            if q["folder"] == fold(t["folder"]) and q["task"] == fold(t["id"])
            and (q["lane"] == ln["lane"] or (q["chunk"] is not None and chunk is not None and q["chunk"] == fold(chunk)))]


def queue_why(q):
    """Why a lane waits on hub queue entry q, in words."""
    if q["chunk"] is not None:
        return f"a hub queue entry {q['job']} ({q['job_name'] or q['job']}) writes to chunk {q['chunk']}"
    return f"a hub queue entry {q['job']} names {q['job_name']}"


def lane_waiting(ln, c, report, locks, hits, stalled):
    """(kind, why) of what a lane that holds a chunk waits for (WAIT_KINDS), the first that holds,
    in lane_view's order: decision or blocked (its chunk-status, its chunk's lane-state.md, the
    current report); review (pr-status READY); stalled (stall's reason); resources (a live
    lock-queue ticket of the lane, or a hub queue entry of the lane: queue_hits); manager
    (chunk-status PLAN: its plan waits for the Manager's GO, where the chip keeps its
    session's state with stage "plan sent, waits for GO"); none while a
    live lock run of the lane holds a lock (lane_view's Running); ci (its chunk's lane-state.md
    names a PR watch); else none. Read from the files apart from the worker's session, so a lost
    worker still shows what its lane waits for."""
    for s, src in ((ln.get("chunk-status"), "its chunk-status"), (c and c.get("status"), "its chunk's lane-state.md"),
                   (report and report["status"], "the current report")):
        if s in WAITS:
            return s.lower(), f"{src} says {s}"
    if ln.get("pr-status") == "READY":
        return "review", "pr-status READY: the PR waits on the merge"
    if stalled:
        return "stalled", f"stall-check's rule: {stalled}"
    wait = next((x for x in locks if x["kind"] == "waits"), None)
    if wait:
        return "resources", f"a live lock-queue ticket of {wait['key']} for {wait['res']}"
    if hits:
        return "resources", queue_why(hits[0])
    if ln.get("chunk-status") == "PLAN":   # lane_view: Running or by its session, stage "plan sent, waits for GO"
        return "manager", "chunk-status PLAN: the plan waits for the Manager's GO"
    if any(x["kind"] == "holds" for x in locks):   # lane_view: a live lock run is Running, before a PR watch
        return "none", None
    if c and c.get("watch") not in NONE:
        return "ci", "its chunk's lane-state.md names a PR watch"
    return "none", None


def attempt_span(d, n):
    """(started, working seconds) of attempt n (None: the last) in an item's durations: its last
    row with that number that is not resumed, and the resumed rows right after it; (None, None)
    when it has none."""
    rows = d["attempts"] if d else []
    at = next((i for i in range(len(rows) - 1, -1, -1)
               if not rows[i]["resumed"] and (n is None or rows[i]["attempt"] == n)), None)
    if at is None:
        return None, None
    seg = [rows[at]]
    for r in rows[at + 1:]:
        if not r["resumed"] or r["attempt"] != rows[at]["attempt"]:
            break
        seg.append(r)
    return rows[at]["started"], sum(r["working_s"] for r in seg)


def agents_model(st, t, every, locks, queue, watchers, watchers_why, now):
    """t["agents"]: who works on task t, as a tree, from the files only (never a model call):
    {manager, workers, loose, watchers, watchers_why}. Each node {role, who, lane, state, waiting,
    doing, since, duration_s, last_activity, last_activity_age, why}; see the module docstring."""
    src = t.pop("agent_src", None) or {"keys": {}, "starts": {}, "handed": {}, "reports": {}}
    views = session_views(t, every)
    rows = {s["id"]: s for s in t["sessions"]}
    closed = t["status"] == "closed"
    items = {text(i.get("id")): i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)}
    durations = t.get("item_durations") or {}

    def age_of(stamp):   # newest's rule: a stamp more than FUTURE_S ahead of the clock is not taken
        x = parse_ts(st, stamp)
        return None if x is None or x > now + FUTURE_S else now - x

    manager = None
    if t["manager"]:
        s = views.get(t["manager"])
        last = (rows.get(t["manager"]) or {}).get("last")
        state, why = by_session(s, t["manager"])
        act = newest(st, now, [last and last["ts"], s and s["last_seen"]])
        if state == "no data" and act[0] is None:
            why += "; no event of its session in the log"
        manager = agent_node("manager", t["manager"], None, state, "none",
                        f"{last['event']} {last['what']}".strip() if last else "no event in the log",
                        t["created"] or None, age_of(t["created"]), act, why)
    chunks = {c["chunk"]: c for c in t["chunks"]}
    reports = src["reports"]
    chips = {c["lane"]: c for c in t.get("chips") or []}
    mine = [x for x in locks if x["folder"] == t["folder"] and x["task"] == t["id"]]

    def executor(key, lane, report, c, wait):
        starts = src["keys"].get(key, [])
        ids = [x["id"] for x in starts if x["id"]]
        iid = next((i for i in ids if i in durations), ids[0] if ids else None)
        n = re.search(r"#([0-9]+)$", key)
        n = int(n[1]) if n else None
        ls = c.get("status") if c and c.get("key") == key and c.get("status") not in NONE else None
        # the worker records a merge, a close or a drop in lane-state.md, and a PR sent back after
        # READY as WORKING there, and leaves the report as it was (REVIEWED): there lane-state.md's
        # status wins; otherwise the report's (an executor's DECISION or BLOCKED), then lane-state.md's
        back = ls == "WORKING" and report and report["status"] == "REVIEWED"
        status, from_ = ((ls, "its chunk's lane-state.md") if ls in ("MERGED", "CLOSED", "DROPPED") or back else
                         (report["status"], "its report") if report and report["status"] else
                         (ls, "its chunk's lane-state.md") if ls else (None, None))
        own = next((x for x in mine if x["kind"] == "waits" and x["key"] == key), None)
        state, why, item_wait = REPORT_STATE.get(status), f"{from_} says {status}" if status else None, None
        if status is None and iid in items and text(items[iid].get("status")) in ITEM_STATE:
            s_ = text(items[iid].get("status"))
            state, why, item_wait = ITEM_STATE[s_], f"no report; its plan item {iid} is {s_}", ITEM_WAIT.get(s_)
        live = state in ("working", "waiting")
        if status in WAITS:
            waiting = status.lower()
        elif item_wait:
            waiting = item_wait
        elif live and own:
            waiting, why = "resources", f"a live lock-queue ticket of {key} for {own['res']}"
        elif live and wait[0] != "none":
            waiting, why = wait[0], f"its lane waits: {wait[1]}"
        elif status == "REVIEWED":
            waiting, why = "review", f"{from_} says REVIEWED: the PR waits on verification and the merge"
        else:
            waiting = "none"
        if live:
            state = "waiting" if waiting != "none" else "working"
        act = newest(st, now, [report and report["when"], c and c.get("key") == key and c.get("turn")]
                     + [x["ts"] for x in starts])
        if state is None:
            state, why = "no data", (f"{from_} says {status}, which is no executor state" if status else
                                     "no report, and nothing in the log or its lane-state.md says what it does")
        begun, took = attempt_span(durations.get(iid), n)
        if begun is None and starts:
            begun = starts[-1]["ts"]
        title = text(items[iid].get("title")) if iid in items else None
        slug = key.rsplit("/", 1)[-1].split("#")[0]
        doing = (f"item {iid}" + (f" {title}" if title else "") if iid else f"item {slug}") \
            + (f", report {report['status']}" if report and report["status"] else "")
        return agent_node("executor", key, lane, state, waiting, doing, begun, took, act, why,
                     item=iid, attempt=n)

    workers, cur_ids, cur_keys, waits = [], set(), set(), {}
    for ln in t["lanes"]:
        c = chunks.get(ln.get("chunk") or "")
        chip = chips.get(ln["lane"])
        status = ln.get("chunk-status") or "none"
        held = chip["held"] if chip else status not in FREE
        key = c.get("key") if c and c.get("key") not in NONE else None
        report = reports.get(key) if key else None
        locks_ = [x for x in mine if x["lane"] == ln["lane"]]
        stalled = None if closed else stall(st, ln, c, now, t["rule"])
        wait = lane_waiting(ln, c, report, locks_, queue_hits(queue, t, ln), stalled) if held else ("none", None)
        waits[ln["lane"]] = wait
        w = ln.get("worker") if ln.get("worker") not in NONE else None
        s = views.get(w) if w else None
        act = newest(st, now, [ln.get(k) for k in ("progress-line", "last-line", "wait-since")]
                     + [c and c.get("turn"), s and s["last_seen"]])
        if ln.get("paused") == "yes":
            state, why = "paused", "its state.md says paused: yes"
        elif not held:
            state, why = "idle", f"chunk-status {status}: it holds no chunk"
        else:
            state, why = by_session(s, w) if w else ("no data", "no worker named in its state.md")
            hold = any(x["kind"] == "holds" for x in locks_)
            if state in ("lost", "ended") and not hold:   # lane_view: a live lock run is no Stale lane
                pass
            elif wait[0] != "none":
                state, why = "waiting", wait[1]
            elif state == "working":
                pass
            elif hold:
                state, why = "working", "a live lock run of the lane holds a lock"
            elif state == "no data":
                why += ("; nothing on the lane records activity" if act[0] is None else
                        f"; the lane's last stamp is {act[0]}, which does not say it works")
        # since: its wait for the merge or a decision (wait-since), for the Manager's GO (its
        # progress-line: the PLAN line's stamp), else its chunk's hand-out
        ws = ln.get("wait-since") if ln.get("wait-since") not in NONE else None
        kind = {"review": "merge", "decision": "decision", "blocked": "decision"}.get(wait[0])   # lipok.py's wait-kind
        if not held:
            begun = None
        elif wait[0] == "manager":   # a progress-line older than the chunk's hand-out is not its PLAN line
            pl, ho = ln.get("progress-line"), src["handed"].get(ln.get("chunk"))
            x, h = parse_ts(st, pl), parse_ts(st, ho)
            begun = pl if x is not None and (h is None or x >= h) else None
        elif kind:   # no wait-since, or one of another kind open (a block after READY keeps merge): not told
            begun = ws if ws and ln.get("wait-kind") in (kind, None) else None
        else:
            begun = src["handed"].get(ln.get("chunk"))
        node = agent_node("worker", w, ln["lane"], state, wait[0] if held and ln.get("paused") != "yes" else "none",
                     chip["stage"] if chip else f"chunk {ln.get('chunk') or '-'} {status.lower()}",
                     begun, age_of(begun), act, why, executors=[])
        if held and key and ln.get("paused") != "yes":
            node["executors"].append(executor(key, ln["lane"], report, c, wait))
        elif held and key:   # a paused lane's executor: paused with it
            e = executor(key, ln["lane"], report, c, ("none", None))
            if e["state"] in ("working", "waiting"):
                e.update(state="paused", waiting="none", why="its lane's state.md says paused: yes")
            node["executors"].append(e)
        if held and key:
            cur_ids.update(x["id"] for x in src["keys"].get(key, []))
            cur_keys.add(key)
        workers.append(node)
    # active plan items started with no report, not a lane's current item: under their lane's
    # worker, else loose
    by_lane = {n["lane"]: n for n in workers}
    loose = []
    for iid, x in sorted(src["starts"].items(), key=lambda kv: natural(kv[0])):
        if iid in cur_ids or x["key"] in cur_keys or x["key"] in reports:
            continue
        i = items.get(iid) or {}
        s_ = text(i.get("status"))
        lane = text(i.get("lane")) or None
        d = durations.get(iid)
        begun, took = attempt_span(d, x["attempt"])
        node = agent_node("executor", x["key"] or f"item {iid}" + (f" attempt {x['attempt']}" if x["attempt"] else ""),
                     lane, ITEM_STATE.get(s_, "no data"), ITEM_WAIT.get(s_, "none"),
                     f"item {iid}" + (f" {text(i.get('title'))}" if text(i.get("title")) else ""),
                     begun or x["ts"], took, newest(st, now, [x["ts"]] + [e["ts"] for e in t["item_events"].get(iid, (0, []))[1]]),
                     f"no report; its plan item {iid} is {s_}", item=iid, attempt=x["attempt"])
        lw = waits.get(lane, ("none", None))
        if node["state"] == "working" and lw[0] != "none":   # its lane's wait, as the lane's current executor
            node.update(state="waiting", waiting=lw[0], why=f"its lane waits: {lw[1]}")
        if lane in by_lane and by_lane[lane]["state"] == "paused" and node["state"] in ("working", "waiting"):
            node.update(state="paused", waiting="none", why="its lane's state.md says paused: yes")
        (by_lane[lane]["executors"] if lane in by_lane else loose).append(node)
    rows_ = None if watchers is None else [watcher_row(st, r, now) for r in watchers
                                           if isinstance(r.get("project"), str)
                                           and r["project"].replace("/", "-") == t["folder"] and r.get("task") == t["id"]]
    t["agents"] = {"manager": manager, "workers": workers, "loose": loose, "watchers": rows_,
                   "watchers_why": watchers_why if watchers is None else None}


RUN_KEY_RE = re.compile(r"(?:item:)?((?:\S+/)?L([0-9]+)/(\S+?)/(\S+?))#([0-9]+)")   # <task>/L<lane>/<chunk>/<slug>#<n>
GATE_KEY_RE = re.compile(r"gate:j-([0-9]{8})-([0-9]{6})-\S+")   # a gate's job id: when it began, UTC
# a lane's chip state (STATES) as a run's: what its open run is doing now
RUN_STATE = {"Running": "running", "Waiting for CI": "waiting", "Waiting for resources": "waiting",
             "Waiting for review": "review", "Blocked": "decision", "Stalled": "stalled", "Stale": "stalled",
             "Idle": "idle", "Unknown": "unknown"}
RUN_ATTENTION = ("decision", "review", "stalled")


def timeline_model(st, t, now):
    """t's execution timeline, from what its log (LogAgg.flow) and its chunk reports record:
    {start, end (seconds; the log's first event and now, or the last event of a closed task), live
    (now is on it), quiet_s, lanes, split, runs, gates, merges, loose (merges no run is known for),
    dropped_runs (older ones left out), waited_s, worked_s (of the runs whose start the log has), merged
    (the PRs the whole log says merged), cut (older events left out: FLOW_ROWS)}. Nothing is guessed silently:
      a run    one executor item on one lane, from its first item.started to its merge: {n (its
               place), key (its name on the page, from its executor key and start), name (the slug of its key, else the item's id), title, ids (its plan items), lane, chunk,
               attempts, start, end (None: still open), state (merged, dropped, or RUN_STATE of
               its lane; "open" when the log never ended it and its lane is not on it), waits [[a,
               b, kind]] (review: ready to merge; decision, blocked: until answered), gates [[at,
               passed]], pr, pr_url, est (its start is not in the log: a run known only from its
               report is drawn from its chunk's hand-out or the lane's previous run's end), needs
               and unblocks (places of the runs of the items its plan items wait for, by the
               plan's own deps - nothing when the plan records none)}
      a gate   [began (from its job id, else None), ended, passed, the run it is of or None]: by
               the commit it ran on, which a pr.verified or item.ready of the run names
      a lane   {lane, state (RUN_STATE), stage, why, since (its open run's start, else its last run's
               end), run (its open run's place), runs (how many)}
    More than MANY_LANES lanes are ordered by what they need: awaiting a decision and stalled ones,
    then running and waiting ones, then the idle; `split` is how many stand above main."""
    flow = t.get("flow") or []
    out = {"start": None, "end": None, "live": False, "quiet_s": None, "lanes": [], "split": 0, "runs": [],
           "gates": [], "merges": [], "loose": 0, "dropped_runs": 0, "waited_s": 0.0, "worked_s": 0.0, "merged": t.get("merged_prs", 0), "cut": t.get("flow_total", 0) - len(flow)}
    chips = {c["lane"]: c for c in t.get("chips") or []}
    repo = t["repo"] if t["repo"] and REPO_RE.fullmatch(t["repo"]) else None
    flow = [e for e in flow if e[0] <= now + FUTURE_S]
    runs, cur, owner, by_pr, handed, shas, gates, orphans, landed = [], {}, {}, {}, {}, {}, [], [], set()

    def close(r, x, state):
        if r["wait"]:
            r["waits"].append([r["wait"][0], max(x, r["wait"][0]), r["wait"][1]])
            r["wait"] = None
        if state:
            r["end"], r["state"] = max(x, r["start"]), state

    def new(base, name, lane, chunk, x, est=False):
        r = {"name": name, "ids": [], "lane": lane, "chunk": chunk, "attempts": 1, "start": x, "end": None,
             "state": "open", "waits": [], "wait": None, "gates": [], "pr": None, "est": est, "base": base, "last": x}
        runs.append(r)
        cur[base] = r
        return r
    for x, ev, iid, lane, chunk, n, pr, sha, key in flow:
        r = owner.get(iid) if iid else None
        if ev == "chunk.handed_out" and lane:
            handed.setdefault((lane, chunk), x)
        elif ev == "item.started":
            m = RUN_KEY_RE.fullmatch(key) if key else None
            base = m[1] if m else f"{lane}/{chunk}/{iid}"
            r = cur.get(base)
            if r is None or r["end"] is not None:
                r = new(base, m[4] if m else iid or "?", lane or (m and m[2]) or None, chunk or (m and m[3]) or None, x)
            else:
                close(r, x, None)
            if iid:
                owner[iid] = r
                if iid not in r["ids"]:
                    r["ids"].append(iid)
            r["attempts"] = max(r["attempts"], n or (int(m[5]) if m else 1))
        elif ev in ("item.ready", "item.blocked", "item.decision") and r and r["end"] is None:
            close(r, x, None)
            r["wait"] = (x, "review" if ev == "item.ready" else ev[5:])
        elif ev == "item.answered" and r and r["end"] is None:
            close(r, x, None)
        elif ev in ("item.merged", "item.dropped") and r and r["end"] is None:
            if ev == "item.merged" and pr is not None and r["pr"] is None:
                r["pr"] = pr
                by_pr[pr] = r
            close(r, x, "merged" if ev == "item.merged" else "dropped")
        elif ev in ("gate.passed", "gate.failed"):
            m = GATE_KEY_RE.fullmatch(key) if key else None
            began = parse_ts(st, "{}-{}-{}T{}:{}:{}Z".format(m[1][:4], m[1][4:6], m[1][6:], m[2][:2], m[2][2:4], m[2][4:])) if m else None
            gates.append([began if began is not None and began <= x else None, x, ev == "gate.passed", sha])
        if r:
            r["last"] = max(r["last"], x)
        if ev in ("item.ready", "pr.verified"):
            if sha:
                shas[sha] = (r, pr)
            if r and pr is not None and r["pr"] is None:
                r["pr"] = pr
                by_pr[pr] = r
        elif ev == "pr.merged" and pr is not None and pr not in landed:
            landed.add(pr)
            r = by_pr.get(pr)
            if r is not None and r["end"] is None:
                close(r, x, "merged")
            out["merges"].append([x, pr, r])
            if r is None:
                orphans.append(out["merges"][-1])
    # a PR no item.* event names: the chunk report that names it says whose it was
    reports = {}
    for a in t.get("run_reports") or []:
        if a["pr"] is not None and RUN_KEY_RE.fullmatch(a["key"]):
            reports.setdefault(a["pr"], a)
    for m_ in orphans:
        x, pr, _ = m_
        a = reports.get(pr)
        r = by_pr.get(pr)
        if r is None and a is not None:
            k = RUN_KEY_RE.fullmatch(a["key"])
            r = cur.get(k[1])
            if r is None:
                begun = max([v for (ln, c), v in handed.items() if ln == k[2] and c == k[3] and v <= x]
                            + [q["end"] for q in runs if q["lane"] == k[2] and q["end"] is not None and q["end"] <= x],
                            default=None)
                if begun is not None:
                    r = new(k[1], k[4], k[2], k[3], begun, est=True)
                    r["attempts"] = int(k[5])
            if r is not None and r["end"] is None:
                r["pr"] = pr
                by_pr[pr] = r
                close(r, x, "merged")
        m_[2] = r
    for g in gates:
        r, pr = shas.get(g[3]) or (None, None)
        r = r or by_pr.get(pr)
        if r is not None and g[1] >= r["start"]:
            r["gates"].append([g[1], g[2]])
        else:
            r = None
        out["gates"].append([g[0], g[1], g[2], r])
    # the runs still open: each lane's newest is what the lane is on now, when it holds a chunk
    closed = t["status"] == "closed"
    newest_open, items = {}, {n["id"]: n for n in t.get("tree") or []}
    for r in runs:
        if r["end"] is None:
            newest_open[r["lane"]] = r
    for r in runs:
        if r["end"] is not None:
            continue
        c = chips.get(r["lane"])
        held = not closed and c is not None and c["held"] and newest_open[r["lane"]] is r and (not c["chunk"] or not r["chunk"] or c["chunk"] == r["chunk"])
        if held:
            r["state"] = RUN_STATE.get(c["state"], "unknown")
            r["open"] = True
        elif not closed and c is not None and r["wait"] and any(items.get(i, {}).get("status") == {"review": "ready"}.get(r["wait"][1], r["wait"][1]) for i in r["ids"]):
            r["state"] = "review" if r["wait"][1] == "review" else "decision"   # its lane went on, its plan item still waits
            r["open"] = True
        else:   # the log never ended it and nothing works on it: drawn to its last event
            close(r, r["last"], None)
            r["end"] = r["last"]
    if flow:
        first, last = min(e[0] for e in flow), max(e[0] for e in flow)
        live = not closed and (any(r.get("open") for r in runs) or now - last <= NEEDS_STALE_H * 3600)
        out.update(start=first, end=now if live else last, live=live, quiet_s=max(0.0, now - last))
        for m_ in [r for r in runs if r["est"]]:
            out["start"] = min(out["start"], m_["start"])
    runs.sort(key=lambda r: (r["start"], r["end"] is None, r["end"] or 0))
    if len(runs) > RUN_ROWS:
        keep = [r for r in runs[:-RUN_ROWS] if r["end"] is None] + runs[-RUN_ROWS:]
        out["dropped_runs"], runs = len(runs) - len(keep), keep
    place, used = {}, set()
    for i, r in enumerate(runs):
        r["n"] = i
        # its name on the page: from what it is, never its place, so an update keeps the chosen one
        k = hashlib.sha256(f"{r['base']}@{'est' if r['est'] else int(r['start'])}".encode("utf-8", "replace")).hexdigest()[:10]
        r["key"] = k if k not in used else f"{k}{i}"
        used.add(r["key"])
        for iid in r["ids"]:
            place.setdefault(iid, []).append(i)
    for r in runs:
        end = now if r["end"] is None else r["end"]
        if r["wait"]:
            r["waits"].append([r["wait"][0], end, r["wait"][1]])
        w = sum(b - a for a, b, _ in r["waits"])
        r["waited_s"], r["worked_s"] = w, max(0.0, end - r["start"] - w)
        out["waited_s"] += w
        if r["est"]:   # when it began is taken from the lane, not measured
            r["worked_s"] = 0.0
        out["worked_s"] += r["worked_s"]
        r["pr_url"] = pr_url(repo, r["pr"])
        r["needs"] = sorted({i for iid in r["ids"] for d in (items.get(iid) or {}).get("deps", ()) for i in place.get(d, ())} - {r["n"]})
        r["unblocks"] = []
        n = items.get(r["ids"][0]) if r["ids"] else None
        r["title"] = n["title"] if n else None
    for r in runs:
        for i in r["needs"]:
            runs[i]["unblocks"].append(r["n"])
    kept = {id(r) for r in runs}
    names = {ln["lane"] for ln in t["lanes"]} | {r["lane"] for r in runs if r["lane"]}
    lanes = []
    for name in sorted(names, key=natural):
        mine = [r for r in runs if r["lane"] == name]
        c, op = chips.get(name), next((r for r in reversed(mine) if r["end"] is None), None)
        state = "idle" if closed or c is None or not c["held"] else RUN_STATE.get(c["state"], "unknown")
        lanes.append({"lane": name, "state": state, "stage": c["stage"] if c else "not in the task's lanes",
                      "why": c["why"] if c else None, "run": op["n"] if op else None, "runs": len(mine),
                      "since": op["start"] if op else max((r["end"] for r in mine if r["end"] is not None), default=None)})
    up = -(-len(lanes) // 2)
    if len(lanes) > MANY_LANES:
        rank = lambda ln: 0 if ln["state"] in RUN_ATTENTION else 2 if ln["state"] in ("idle",) else 1
        lanes.sort(key=rank)
        busy = sum(rank(ln) < 2 for ln in lanes)
        up = busy if 1 < busy < len(lanes) - 1 else up
    out["lanes"], out["split"] = lanes, up
    for m_ in out["merges"]:
        out["loose"] += m_[2] is None   # one whose run is only left out (RUN_ROWS) is not loose
        m_[2] = m_[2]["n"] if m_[2] is not None and id(m_[2]) in kept else None
    for g in out["gates"]:
        g[3] = g[3]["n"] if g[3] is not None and id(g[3]) in kept else None
    for r in runs:
        for k in ("wait", "base", "last"):
            r.pop(k)
        r["open"] = r.get("open", False)
    out["runs"] = runs
    return out


MANY_LANES = 6          # more lanes than this: ordered by what they need, in tighter rows


def event_row(r):
    what = []
    for k in ("id", "chunk", "lane", "attempt", "pr", "sha", "verdict", "sid", "title", "owner",
              "source", "items"):
        v = r.get(k)
        if v is not None and not isinstance(v, (dict, list)):
            what.append(f"{k} {v}")
    if r.get("migrated") is True:
        what.append("migrated")
    return {"ts": text(r.get("ts")), "event": text(r.get("event")),
            "session": text(r.get("session")), "role": text(r.get("role")),
            "what": ", ".join(what),
            "f": {k: text(r.get(k)) for k in ("id", "chunk", "lane", "pr", "sha") if text(r.get(k))}}


FAMILIES = ("item", "plan", "pr", "gate", "chunk", "task", "session", "lane", "watch")   # an activity row's type; else other
ATTEMPT_KEY_RE = re.compile(r"item:(\S+#[0-9]+)")   # an item.started's key: the executor's attempt


def activity_model(st, projects, now):
    """The page's activity feed: the newest ACTIVITY_ROWS events across its tasks, newest first by
    ts (a ts that is not a time, or one more than FUTURE_S ahead of `now`, last; equal ones in the
    page's task order, each task's newest first), from each task's last ACTIVITY_ROWS records (task_model's t["tail"], taken off here),
    never the whole history. Each row: {ts, project (the folder), task (the task whose log holds it), event, type (the event's
    family: item, plan, pr, gate, chunk, task, session, lane, watch, else other), role, session, agent (the record's
    role, "lane <n>" and the executor's attempt key "<chunk key>/<slug>#<n>" of an item:<...> key,
    those present, space-separated; None when none is), what (event_row's), href (the task's
    anchor)}."""
    rows = []
    for p in projects:
        for t in p["tasks"]:
            for r in reversed(t.pop("tail", None) or []):
                e = event_row(r)
                ev, lane = e["event"] or "", text(r.get("lane"))
                key = ATTEMPT_KEY_RE.fullmatch(r["key"]) if isinstance(r.get("key"), str) else None
                agent = " ".join(x for x in (e["role"], f"lane {lane}" if lane else None,
                                             key.group(1) if key else None) if x)
                fam = ev.split(".", 1)[0]
                rows.append({"ts": e["ts"], "project": p["folder"], "task": t["id"], "event": e["event"],
                             "type": fam if fam in FAMILIES else "other", "role": e["role"],
                             "session": e["session"], "agent": agent or None, "what": e["what"],
                             "href": t["anchor"]})
    def stamp(x):   # a ts that is not a time, or more than FUTURE_S ahead of now (newest's rule): last
        v = parse_ts(st, x["ts"]) if x["ts"] and TS_RE.fullmatch(x["ts"]) else None
        return x["ts"] if v is not None and v <= now + FUTURE_S else ""
    rows.sort(key=stamp, reverse=True)
    return rows[:ACTIVITY_ROWS]


def latest_sample(folder, notes):
    """The newest schema-1 sample record (a record without schema counts as 1, as the hub's
    report reads them) from the last lines of the newest samples files, or None."""
    names = [n for n in listdir(folder, notes) if SAMPLES_NAME.fullmatch(n)]
    for name in reversed(names[-2:]):
        try:
            with open(folder / name, "rb") as f:
                f.seek(0, os.SEEK_END)
                size = f.tell()
                f.seek(max(0, size - SAMPLE_TAIL))
                data = f.read()
        except OSError as e:
            notes.append(f"hub/samples/{name}: cannot be read ({type(e).__name__})")
            continue
        for line in reversed(data.split(b"\n")):
            try:
                rec = json.loads(line.decode("utf-8"))
            except (ValueError, RecursionError):   # UnicodeDecodeError is a ValueError
                continue
            s = rec.get("schema", 1) if isinstance(rec, dict) else None
            if type(s) is int and s == 1:
                return rec
    return None


def machine_model(home, now, hub, hub_why, notes, watchers=None, watchers_why=None):
    """The Machine panel: the hub's ledger view and newest sample ("empty" with why without
    them), and on every path its figures (machine_figures)."""
    view, sample, out = None, None, None
    if hub is None:
        out = {"empty": True, "why": f"lipok_hub.py: {hub_why}"}
    elif not (home / "hub").is_dir():
        out = {"empty": True, "why": f"no hub folder ({home / 'hub'})"}
    else:
        view = {"running": [], "reservations": [], "queue": []}
        try:
            view = hub.ledger_view(home, now)
        except Exception as e:   # a reader that fails: the panel degrades, the page goes on
            notes.append(f"hub ledger cannot be read: {type(e).__name__}: {e}")
            view = None
        sample = latest_sample(home / "hub" / "samples", notes)
        if not (view and (view["running"] or view["reservations"] or view["queue"])) and sample is None:
            out = {"empty": True, "why": "no ledger entry, queue entry or sample"}
        else:
            out = {"empty": False, "view": view or {"running": [], "reservations": [], "queue": []},
                   "sample": sample}
    try:
        out["figures"] = machine_figures(home, hub, view, watchers, watchers_why, notes)
    except Exception as e:   # a file of a shape no check foresaw: the figures only
        notes.append(f"the machine figures cannot be read: {type(e).__name__}: {e}")
        out["figures"] = {k: {"na": f"cannot be read ({type(e).__name__})"}
                          for k in ("lipok", "builds", "docker", "wsl", "disk")}
    return out


NA = "Not available"


def machine_figures(home, hub, view, watchers, watchers_why, notes):
    """What the page can say about the machine without measuring anything itself; each figure a
    dict of numbers, or {"na": why} (shown as Not available):
      lipok    Lipok's own processes that measure themselves: the live watchers (their registry
               records' rss_bytes and cpu_s, added); the agent sessions record no cost
      builds   the hub ledger's running jobs and reservations and the hub queue's waiters
      docker   the running hub jobs of that backend (their ledger entries' backend_limit) and
      wsl      their memory limits added; what Docker or WSL itself uses is not recorded
      disk     free and total bytes of the disk LIPOK_HOME is on (shutil.disk_usage)
    No process is started (GO: never docker or wsl to measure)."""
    f = {}
    if watchers is None:
        f["lipok"] = {"na": watchers_why or "no watcher registry"}
    else:
        live = [r for r in watchers if r.get("state") == "live"]
        rss = [r["rss_bytes"] for r in live if type(r.get("rss_bytes")) is int]
        cpu = [r["cpu_s"] for r in live if isinstance(r.get("cpu_s"), (int, float)) and not isinstance(r.get("cpu_s"), bool)]
        f["lipok"] = {"watchers": len(live), "rss_bytes": sum(rss) if rss else None,
                      "cpu_s": round(sum(cpu), 1) if cpu else None}
    if view is None:
        f["builds"] = f["docker"] = f["wsl"] = {"na": "no hub data"}
    else:
        running = [e for e in view["running"] if not e.get("unreadable")]
        f["builds"] = {"running": len(running), "reserved": len(view["reservations"]),
                       "queued": len(view["queue"])}
        backends = {"docker": [], "wsl": []}
        reserved = getattr(hub, "is_reservation", None)
        for path in sorted((home / "hub" / "ledger").glob("*.json")):
            rec, _ = read_json(path)
            if rec is None or (reserved(rec) if callable(reserved) else rec.get("reservation") is True):
                continue
            bl = rec.get("backend_limit") if isinstance(rec.get("backend_limit"), dict) else {}
            b = next((x for x in (bl.get("backend"), rec.get("backend")) if isinstance(x, str) and x in backends), None)
            if b is not None:
                m = bl.get("memory_bytes")
                backends[b].append(m if type(m) is int else None)
        for b, mems in backends.items():
            known = [m for m in mems if m is not None]
            f[b] = {"jobs": len(mems), "memory_limit_bytes": sum(known) if known else None}
    p = home
    while not p.exists() and p.parent != p:
        p = p.parent
    try:
        du = shutil.disk_usage(p)
        f["disk"] = {"free": du.free, "total": du.total}
    except OSError as e:
        f["disk"] = {"na": f"cannot be read ({type(e).__name__})"}
    return f


# --- the Resources view's model: series, categories, builds by project, drives ---------------

PERIODS = (("1h", 3600), ("3h", 3 * 3600), ("24h", 24 * 3600), ("7d", 7 * 24 * 3600))
PERIOD_PREFER = ("3h", "1h", "24h", "7d")   # the period shown first, of the offered ones
CHART_POINTS = 120      # read_series' points per chart: the page's size stays bounded
COVER = 0.1             # a period is offered when its first sample is this share of it, at most, after its start
CATEGORIES = ("claude-code", "claude-desktop", "java-gradle", "docker", "wsl", "lipok-watchers",
              "lipok-dashboard", "lipok-hub", "hub-builds", "other")   # lipok_hub.CATEGORIES
CATEGORY_LABEL = {"claude-code": "Claude Code", "claude-desktop": "Claude desktop app",
                  "java-gradle": "Java / Gradle (all JVMs)", "docker": "Docker", "wsl": "WSL",
                  "lipok-watchers": "Lipok watchers", "lipok-dashboard": "Lipok dashboard",
                  "lipok-hub": "Lipok hub", "hub-builds": "Hub builds", "other": "Other"}
BUILDS_WINDOW_S = 24 * 3600   # the hub's finished builds counted per project
HISTORY_TAIL = 1 << 20  # bytes read from the end of each of the hub's two newest history files
DRIVES_MAX = 26         # drives listed


def stat_of(vals, pick):
    """max / mean / last of the numbers in `vals` (None in it skipped), None when it has none."""
    v = [x for x in vals if num(x)]
    if not v:
        return None
    return max(v) if pick == "peak" else v[-1] if pick == "last" else sum(v) / len(v)


def last_of(ts, vals):
    """(t, value) of the newest number in `vals` (stamps `ts`), or (None, None)."""
    return next(((t, v) for t, v in zip(reversed(ts), reversed(vals)) if num(v)), (None, None))


def period_model(hub, home, now, key, span, start=None):
    """One period of the CPU and memory charts, from `hub`.read_series (series_model's SeriesView:
    read_series' result from the samples it keeps): CPU percent thinned by its maximum (a peak stays visible), memory in use as
    physical_total - physical_available thinned by the minimum available. Points stamped after
    `now` are dropped (the chart ends at now); a sample stamped more than FUTURE_S ahead makes
    the period unavailable, since read_series spreads its buckets up to the newest sample and
    the window's own points would collapse into a few. The gaps are read_series' own (computed
    on the samples, never interpolated; the same for both reads, which read the same lines),
    cut to the window. Offered when the window holds two points or more and the history covers
    it: its first sample - `start` when a longer read saw one earlier (series_model), else the
    end of the gap from the window's start when read_series marks one (exact), else the first
    point - is at most COVER of the period after the start; a stretch with no sample across the
    start is then a gap, not where the history begins. The peak from the thinned points (a
    bucket's max or min keeps the extreme); the average and the current value from the samples
    themselves when read_series did not thin them, else from a third read thinned by the last
    value (a bucket's own sample, not its extreme: the mean of those), the current one with its
    own sample's time (last_at; when thinned, from the newest bucket read again unthinned). "few" marks a window with fewer than two samples,
    "first" is its first sample."""
    since = now - span
    cpu = hub.read_series(home, since, ["cpu.percent"], CHART_POINTS, "max", now)
    mem = hub.read_series(home, since, ["memory.physical_total", "memory.physical_available"],
                          CHART_POINTS, "min", now)

    def clip(r, fields):
        keep = [i for i, x in enumerate(r["t"]) if x <= now]
        return [r["t"][i] for i in keep], {f: [r["values"][f][i] for i in keep] for f in fields}

    def used(v):
        return [a - b if num(a) and num(b) else None
                for a, b in zip(v["memory.physical_total"], v["memory.physical_available"])]
    ct, cv = clip(cpu, ["cpu.percent"])
    mt, mv = clip(mem, ["memory.physical_total", "memory.physical_available"])
    pts = ct   # both reads thin the same samples: the same stamps
    out = {"key": key, "span": span, "since": since, "offered": False, "why": None,
           "notes": list(dict.fromkeys(cpu["notes"] + mem["notes"]))}
    ahead = max(cpu["t"], default=now) - now
    if ahead > FUTURE_S:
        out["why"] = f"a sample is stamped {ago(ahead)} ahead of the clock"
        return out
    if len(pts) < 2:
        out.update(few=True, why=f"{'no sample' if not pts else 'one sample'} in the last {key}")
        return out
    out["first"] = next((b for a, b in cpu["gaps"] if a == since), pts[0])
    gaps = sorted([max(a, since), min(b, now)] for a, b in cpu["gaps"] if min(b, now) > max(a, since))
    mu = used(mv)
    # a window the history does not cover is no period to choose, but the timeline draws what it holds
    out.update(gaps=gaps, total=stat_of(mv["memory.physical_total"], "last"), cpu={"t": ct, "v": cv["cpu.percent"]}, mem={"t": mt, "v": mu})
    first = out["first"] if start is None else min(start, out["first"])
    if first - since > span * COVER:
        out["why"] = f"history starts {ago(now - first)} ago"
        return out
    lt, lc, lm = ct, cv["cpu.percent"], mu   # each bucket's own sample: the mean and the current value
    if max(cpu["samples"], mem["samples"]) > CHART_POINTS:
        last = hub.read_series(home, since, ["cpu.percent", "memory.physical_total", "memory.physical_available"],
                               CHART_POINTS, "last", now)
        lt, lv = clip(last, ["cpu.percent", "memory.physical_total", "memory.physical_available"])
        lc, lm = lv["cpu.percent"], used(lv)
    (cat, cl), (mat, ml) = last_of(lt, lc), last_of(lt, lm)
    if lt is not ct:   # thinned: a point's time is its bucket's last sample, not its value's; read the newest bucket unthinned
        newest = max((x for x in (cat, mat) if x is not None), default=None)
        if newest is not None:
            edge = newest - span / CHART_POINTS - FUTURE_S
            near = hub.read_series(home, edge, ["cpu.percent", "memory.physical_total", "memory.physical_available"],
                                   10 ** 6, "last", now)
            nt, nv = clip(near, ["cpu.percent", "memory.physical_total", "memory.physical_available"])
            got = last_of(nt, nv["cpu.percent"]), last_of(nt, used(nv))
            # a value older than that read: the thinned one, its time at most the read's start (never newer than it is)
            (cat, cl), (mat, ml) = [g if g[0] is not None else ((min(t, edge), v) if t is not None else (t, v))
                                    for g, (t, v) in zip(got, ((cat, cl), (mat, ml)))]
    out.update(offered=True, samples=max(cpu["samples"], mem["samples"]),
               cpu={"t": ct, "v": cv["cpu.percent"], "avg": stat_of(lc, "mean"), "peak": stat_of(cv["cpu.percent"], "peak"),
                    "last": cl, "last_at": cat},
               mem={"t": mt, "v": mu, "avg": stat_of(lm, "mean"), "peak": stat_of(mu, "peak"), "last": ml, "last_at": mat})
    return out


SERIES_FIELDS = ("cpu.percent", "memory.physical_total", "memory.physical_available")   # what the charts read
RAW_POINTS = 10 ** 9    # read_series' points for a read that is not thinned (every sample a point)
ROWS_MARGIN_S = 300     # SeriesRows keeps this much before its window: a build whose clock is a little behind another's reads nothing


def utc_day(t):
    """The UTC date of epoch seconds `t` as YYYY-MM-DD, the day file a sample stamped then is in;
    None out of range."""
    try:
        return datetime.fromtimestamp(t, timezone.utc).strftime("%Y-%m-%d")
    except (OverflowError, OSError, ValueError):
        return None


class SeriesRows:
    """The samples the charts read (SERIES_FIELDS), kept between builds per day file of
    hub/samples: every sample from `since` on, read through lipok_hub.read_series unthinned
    (RAW_POINTS), with each day file's (size, mtime, inode) when it was read. refresh() reads only
    what changed: nothing while no day file from the window's first day on changed; when only the
    newest files grew (today's, as a sampler appends; yesterday's too, for a sample stamped before
    midnight and written after it) or a new one came, from where it was - read_series from the
    newest sample kept less lipok_hub.SERIES_SLACK_S, the samples from there replaced by what it
    gives; anything else (a file shrunk, replaced, gone from the window, an older one grown, the
    window starting before what is kept, a day file that could not be read) the whole window
    again. It keeps ROWS_MARGIN_S before the window, so builds running at once with clocks a
    moment apart do not read the whole window in turn; a tail read starts from the newest sample
    kept or the clock, the earlier (a sample stamped ahead, then the clock set back, loses
    nothing). series() is read_series' result
    for a window inside it, thinned and with its gaps by read_series' own rules (the same values
    as lipok_hub.read_series on the same files: tests/dashboard.sh checks it; its `skipped` is
    0, the damaged lines are not kept, and its notes are the last whole read's and the last tail
    read's), so a week of samples
    is read once, then each sample once. The served page keeps one (Cache.rows); a static page
    reads its window once per build. `full_reads`, `tail_reads` and `read_s` count (for tests and
    measurements)."""

    def __init__(self):
        self.lock = threading.Lock()
        self.home = None
        self.keys = {}       # day file name -> stat_key when it was read
        self.t = []          # the samples' times, ascending
        self.v = []          # their SERIES_FIELDS values (a tuple each)
        self.since = None    # every sample from this time on is kept
        self.notes = []      # the last whole read's notes, then the last tail read's
        self.tail_notes = []
        self.full_reads = self.tail_reads = 0
        self.read_s = 0.0

    @staticmethod
    def day_keys(home, first):
        """{day file name: stat_key} of hub/samples' day files dated `first` or later."""
        folder = pathlib.Path(home) / "hub" / "samples"
        try:
            names = [n for n in os.listdir(folder) if SAMPLES_NAME.fullmatch(n) and n[:10] >= first]
        except OSError:
            return {}
        return {n: stat_key(folder / n) for n in names}

    def read(self, hub, home, since, now):
        t0 = time.perf_counter()
        r = hub.read_series(home, since, list(SERIES_FIELDS), RAW_POINTS, "last", now)
        self.read_s += time.perf_counter() - t0
        return r["t"], list(zip(*(r["values"][f] for f in SERIES_FIELDS))), r["notes"]

    def refresh(self, hub, home, since, now):
        """Keep every sample from `since` (less ROWS_MARGIN_S) on, reading only what changed
        (above)."""
        slack = getattr(hub, "SERIES_SLACK_S", 120)
        low = since - ROWS_MARGIN_S
        first = utc_day(low - slack)
        if first is None:
            raise ValueError(f"since out of range: {since!r}")
        keys = self.day_keys(home, first)
        whole = self.home != str(home) or self.since is None or since < self.since
        changed, bad = [], []
        if not whole:
            for n, k in keys.items():
                old = self.keys.get(n)
                if old == k:
                    continue
                if old is not None and (k is None or k[0] < old[0] or k[2] != old[2]):
                    whole = True   # shrunk, replaced or unreadable: what was read no longer holds
                    break
                changed.append(n)
            if any(n[:10] >= first and n not in keys for n in self.keys):
                whole = True       # a file of the window gone
        if not whole and changed:
            frm = (min(self.t[-1], now) if self.t else low) - slack
            day = utc_day(frm - slack)
            if not self.t or day is None or min(changed) < day:
                whole = True       # an older file changed: its samples lie before what a tail read reads
            else:
                t, v, notes = self.read(hub, home, max(frm, low), now)
                cut = bisect.bisect_left(self.t, max(frm, low))
                self.t, self.v = self.t[:cut] + t, self.v[:cut] + v
                self.tail_notes = notes
                self.tail_reads += 1
                bad = notes
        if whole:
            self.t, self.v, self.notes = self.read(hub, home, low, now)
            self.tail_notes = []
            bad = self.notes
            self.home, self.since = str(home), low
            self.full_reads += 1
        self.keys = keys
        if whole or changed:   # a file that could not be read is read again next time
            for n in bad:
                m = re.match(r"hub/samples/(\S+) cannot be read", n)
                if m:
                    self.keys.pop(m.group(1), None)
        if low > self.since:   # what left the window and its margin: dropped
            cut = bisect.bisect_left(self.t, low)
            self.t, self.v, self.since = self.t[cut:], self.v[cut:], low

    def series(self, hub, since, fields, points, agg, now):
        """lipok_hub.read_series(home, since, fields, points, agg, now) from the samples kept:
        its window, thinning and gaps by its own rules and constants."""
        gap_min = getattr(hub, "SERIES_GAP_MIN_S", 60)
        gap_lone = getattr(hub, "SERIES_GAP_S", 900)
        idx = [SERIES_FIELDS.index(f) for f in fields]
        cut = bisect.bisect_left(self.t, since)
        ts = self.t[cut:]
        rows = [[v[j] for j in idx] for v in self.v[cut:]]
        edges = [since] + ts + ([now] if now > (ts[-1] if ts else since) else [])
        steps = [b - a for a, b in zip(ts, ts[1:])]
        gaps = []
        for i, (a, b) in enumerate(zip(edges, edges[1:])):
            k = i - 1
            near = [steps[j] for j in (k - 1, k + 1) if 0 <= j < len(steps)]
            if not (0 <= k < len(steps)):
                near = steps[:1] if i == 0 else steps[-1:]
            limit = max(gap_min, 3 * max(near)) if near else gap_lone
            if b - a > limit:
                gaps.append([a, b])
        if len(ts) <= points:
            buckets = [[(t, r)] for t, r in zip(ts, rows)]
        else:
            width = (ts[-1] - ts[0]) / points
            buckets = [[] for _ in range(points)]
            for t, r in zip(ts, rows):
                buckets[min(points - 1, int((t - ts[0]) / width)) if width > 0 else 0].append((t, r))
            buckets = [b for b in buckets if b]
        out_t, values = [], {f: [] for f in fields}
        for b in buckets:
            out_t.append(b[-1][0])
            for x, f in enumerate(fields):
                vs = [r[x] for _, r in b if r[x] is not None]
                values[f].append(None if not vs else max(vs) if agg == "max" else
                                 min(vs) if agg == "min" else vs[-1])
        return {"since": since, "until": now, "t": out_t, "values": values, "gaps": gaps,
                "agg": agg, "samples": len(ts), "skipped": 0,
                "notes": list(dict.fromkeys(self.notes + self.tail_notes))}


class SeriesView:
    """lipok_hub as period_model sees it, its read_series answered from a SeriesRows for one
    build: the first call refreshes the rows for the window `since`..`now` (the longest period),
    and a read inside the rows' window, of SERIES_FIELDS, comes from them; any other read goes to
    lipok_hub.read_series itself. Every other name is lipok_hub's."""

    def __init__(self, hub, rows, home, since, now):
        self._hub, self._rows, self._home, self._since, self._now = hub, rows, str(home), since, now
        self._ready = False

    def __getattr__(self, name):
        return getattr(self._hub, name)

    def read_series(self, home, since, fields, points, agg="max", now=None):
        rows = self._rows
        with rows.lock:
            if not self._ready:
                rows.refresh(self._hub, self._home, self._since, self._now)
                self._ready = True
            if (str(home) == rows.home and isinstance(since, (int, float)) and not isinstance(since, bool)
                    and rows.since is not None and since >= rows.since and isinstance(now, (int, float))
                    and isinstance(fields, list) and fields and all(f in SERIES_FIELDS for f in fields)
                    and isinstance(points, int) and not isinstance(points, bool) and points >= 1
                    and agg in ("max", "min", "last")):
                return rows.series(self._hub, float(since), list(dict.fromkeys(fields)), points, agg, now)
        return self._hub.read_series(home, since, fields, points, agg, now)


def series_model(home, now, hub, notes, memo=None, rows=None):
    """The charts' periods (PERIODS, period_model each), the longest read first: its first sample
    is where the history begins for the shorter ones (period_model's start); with fewer than two
    samples in it, read in this build, the shorter ones are not read. {"periods": [...],
    "default": the first of PERIOD_PREFER offered, or None, "why": None or why no series could be
    read}. `memo` (the served page's Cache.series; None for a static page) keeps each period's
    last result and gives it again for as long as one of its buckets lasts (its span /
    CHART_POINTS: 30 s for 1h, 84 min for 7d): read_series reads every line of the window, so a
    week of samples is thinned once per bucket, not on every update; a chart then ends at most a
    bucket before the clock (the page judges "current" against the clock itself). The samples
    themselves come from `rows` (SeriesRows, through a SeriesView: the served page's Cache.rows;
    a new one for a static page), so every period of a build reads its window's files once
    between them, and the served page reads a day file again only when it changed, from where it
    was."""
    read = getattr(hub, "read_series", None)
    if hub is None or not callable(read):
        return {"periods": [], "default": None,
                "why": "lipok_hub.py cannot be loaded" if hub is None else "lipok_hub.py has no read_series"}
    if not (home / "hub" / "samples").is_dir():
        return {"periods": [], "default": None, "why": "no hub sample yet"}
    hub = SeriesView(hub, rows if rows is not None else SeriesRows(), home, now - PERIODS[-1][1], now)
    out, start = {}, None
    for key, span in reversed(PERIODS):
        hit = memo.get((str(home), key)) if memo is not None else None
        fresh = False
        try:
            if hit is not None and 0 <= now - hit[0] < span / CHART_POINTS:
                out[key] = hit[1]
            else:
                out[key] = period_model(hub, home, now, key, span, start)
                fresh = True
                if memo is not None:
                    memo[(str(home), key)] = (now, out[key])
        except Exception as e:   # a reader that fails: this period only
            notes.append(f"the {key} series cannot be read: {type(e).__name__}: {e}")
            out[key] = {"key": key, "span": span, "offered": False, "why": f"cannot be read ({type(e).__name__})", "notes": []}
        for n in out[key]["notes"]:
            if n not in notes:
                notes.append(n)
        if out[key].get("first") is not None:
            start = out[key]["first"] if start is None else min(start, out[key]["first"])
        if key == PERIODS[-1][0] and fresh and out[key].get("few"):
            for k, s in PERIODS[:-1]:   # a shorter window holds no more samples than this one
                out[k] = {"key": k, "span": s, "offered": False, "why": f"fewer than two samples in the last {k}", "notes": []}
            break
    periods = [out[k] for k, _ in PERIODS]
    offered = {p["key"] for p in periods if p["offered"]}
    return {"periods": periods, "default": next((k for k in PERIOD_PREFER if k in offered), None), "why": None}


def categories_model(sample):
    """The newest sample's categories block (lipok_hub's take_sample(categories=True)) as rows:
    [{key, label, count, mem (private working set, else working set), commit, cpu, cpu_rows}],
    "lipok" (watchers + dashboard + hub) apart. cpu is None where the block has none - not
    measured, never 0 - and partial when it covers fewer processes than the category has.
    {"rows", "lipok", "count", "notes"} or {"na": why}."""
    if not isinstance(sample, dict):
        return {"na": "no hub sample"}
    c = sample.get("categories")
    if not isinstance(c, dict):
        return {"na": "the newest sample has no categories (hub sample --categories)"}
    if c.get("available") is False:
        return {"na": f"not available: {text(c.get('reason')) or 'no reason given'}"}

    def row(k):
        g = c.get(k)
        if not isinstance(g, dict):
            return None
        mem = next((g[x] for x in ("private_ws", "ws") if num(g.get(x))), None)
        return {"key": k, "label": CATEGORY_LABEL.get(k, k), "count": g.get("count") if type(g.get("count")) is int else None,
                "mem": mem, "commit": g.get("commit") if num(g.get("commit")) else None,
                "cpu": g.get("cpu") if num(g.get("cpu")) else None,
                "cpu_rows": g.get("cpu_rows") if type(g.get("cpu_rows")) is int else None}
    # the known categories in their order, then any other the block carries (a category the hub
    # gained later is shown, not dropped while Machine total counts its processes)
    more = sorted(k for k, g in c.items() if k not in CATEGORIES and k != "lipok" and isinstance(g, dict)
                  and type(g.get("count")) is int)
    rows = [r for r in (row(k) for k in CATEGORIES + tuple(more)) if r is not None]
    return {"rows": rows, "lipok": row("lipok"), "count": c.get("count") if type(c.get("count")) is int else None,
            "notes": [text(n) for n in c.get("notes", ()) if isinstance(n, str)][:ROWS]
            if isinstance(c.get("notes"), list) else []}


def tail_lines(path, limit, notes, what):
    """The whole lines in the last `limit` bytes of `path` (the first, maybe cut, dropped when the
    read did not start at 0); [] with a note when it cannot be read."""
    try:
        with open(path, "rb") as f:
            f.seek(0, os.SEEK_END)
            size = f.tell()
            f.seek(max(0, size - limit))
            data = f.read()
    except OSError as e:
        notes.append(f"{what}: cannot be read ({type(e).__name__})")
        return []
    lines = data.split(b"\n")
    return lines[1:] if size > limit else lines


def builds_model(home, now, notes, hub_mod=None):
    """The hub's builds by project: each repo's running jobs (the ledger's entries that are not
    reservations, with the peak working set they recorded so far), its waiters in the hub queue,
    and the runs that ended in the last BUILDS_WINDOW_S (the history's two newest month files,
    their last HISTORY_TAIL bytes): runs, failed (a verdict other than PASS), build time
    (duration_s), CPU time (cpu_s; a recovered line's 0, written for a run whose owner died,
    is its fallback, not a reading, and is not counted - nor its duration's 0) and the highest peak_ws, each None where no run recorded
    it. A reservation ("reservation": true, or lipok_hub.is_reservation), in the ledger or the
    queue, is no build. [] without a hub folder."""
    hub = home / "hub"
    if not hub.is_dir():
        return []
    by = {}

    def entry(repo):
        r = repo if isinstance(repo, str) and repo else "(no repo)"
        return by.setdefault(r, {"repo": r, "running": 0, "running_ws": None, "queued": 0, "runs": 0, "failed": 0,
                                 "build_s": None, "cpu_s": None, "peak_ws": None})

    def add(e, k, v, how=lambda a, b: a + b):
        if num(v):
            e[k] = v if e[k] is None else how(e[k], v)
    judge = getattr(hub_mod, "is_reservation", None)

    def reserved(rec):
        return rec.get("reservation") is True or (callable(judge) and judge(rec) is True)
    for p in sorted((hub / "ledger").glob("*.json")):
        rec, _ = read_json(p)
        if not isinstance(rec, dict) or reserved(rec):
            continue
        e = entry(rec.get("repo"))
        e["running"] += 1
        add(e, "running_ws", rec.get("peak_ws"))
    for p in sorted((hub / "queue").glob("*.json")):
        rec, _ = read_json(p)
        if isinstance(rec, dict) and not reserved(rec):
            entry(rec.get("repo"))["queued"] += 1
    names = sorted(n for n in listdir(hub / "history", notes) if re.fullmatch(r"[0-9]{4}-[0-9]{2}\.jsonl", n))
    for n in names[-2:]:
        for line in tail_lines(hub / "history" / n, HISTORY_TAIL, notes, f"hub/history/{n}"):
            try:
                rec = json.loads(line.decode("utf-8"))
            except (ValueError, RecursionError):
                continue
            if not isinstance(rec, dict):
                continue
            at = parse_ts(None, rec.get("ended"))
            if at is None or not now - BUILDS_WINDOW_S <= at <= now + FUTURE_S:
                continue
            e = entry(rec.get("repo"))
            e["runs"] += 1
            e["failed"] += rec.get("verdict") != "PASS"
            for k, f in (("build_s", "duration_s"), ("cpu_s", "cpu_s")):
                if not (rec.get("recovered") and rec.get(f) == 0):   # a recovered line's 0 is its fallback, no reading
                    add(e, k, rec.get(f))
            add(e, "peak_ws", rec.get("peak_ws"), max)
    return [by[k] for k in sorted(by)]


def list_drives(home):
    """The local fixed drives to show free space for, as (name, path): on Windows each drive
    letter GetDriveTypeW calls fixed (no network or removable drive, so no read can hang); on
    Linux the mount points of /proc/mounts whose source is a /dev/ device (loop and optical
    devices aside) and that are folders (a file bind-mounted into a container is not a drive),
    their octal escapes decoded, one per device; elsewhere the disk under `home` alone. Starts
    no process."""
    if sys.platform == "win32":
        import ctypes
        k32 = ctypes.windll.kernel32
        mask = k32.GetLogicalDrives()
        out = []
        for i in range(26):
            if mask >> i & 1:
                root = f"{chr(65 + i)}:\\"
                if k32.GetDriveTypeW(ctypes.c_wchar_p(root)) == 3:   # DRIVE_FIXED
                    out.append((root[:2], root))
        return out
    out, seen = [], set()
    try:
        with open("/proc/mounts", encoding="utf-8", errors="replace") as f:
            for line in f:
                part = line.split()
                if len(part) < 2 or not part[0].startswith("/dev/") or part[0].startswith(("/dev/loop", "/dev/sr")):
                    continue
                mnt = re.sub(r"\\([0-7]{3})", lambda g: chr(int(g.group(1), 8)), part[1])
                try:
                    st = os.stat(mnt)
                except OSError:
                    continue
                if not stat.S_ISDIR(st.st_mode):
                    continue
                dev = st.st_dev
                if dev not in seen:
                    seen.add(dev)
                    out.append((mnt, mnt))
    except OSError:
        pass
    if not out:
        p = home
        while not p.exists() and p.parent != p:
            p = p.parent
        out.append((str(p), str(p)))
    return out


def drives_model(home, notes):
    """Free and total bytes per drive (list_drives), the one under `home` marked: [{name, free,
    total, home}] (free and total None, with why, where the drive cannot be read), or {"na": why}."""
    try:
        drives = list_drives(home)[:DRIVES_MAX]
    except Exception as e:   # an OS call of a shape no check foresaw: the drives only
        return {"na": f"the drives cannot be listed ({type(e).__name__})"}
    p = home
    while not p.exists() and p.parent != p:
        p = p.parent
    try:
        here = os.stat(p).st_dev
    except OSError:
        here = None
    rows = []
    for name, path in drives:
        try:
            mine = here is not None and os.stat(path).st_dev == here
        except OSError:
            mine = False
        try:
            du = shutil.disk_usage(path)
            rows.append({"name": name, "free": du.free, "total": du.total, "home": mine, "why": None})
        except OSError as e:
            rows.append({"name": name, "free": None, "total": None, "home": mine, "why": f"cannot be read ({type(e).__name__})"})
    return {"rows": rows} if rows else {"na": "no drive found"}


def resources_model(home, now, hub, machine, notes, memo=None, rows=None):
    """The Resources view's record: series (series_model, with `memo` and `rows`), categories
    (categories_model of the newest sample), builds (builds_model), drives (drives_model), each
    degrading on its own."""
    out = {}
    s = None if machine.get("empty", True) else machine.get("sample")
    for k, f in (("series", lambda: series_model(home, now, hub, notes, memo, rows)),
                 ("categories", lambda: categories_model(s)),
                 ("builds", lambda: builds_model(home, now, notes, hub)),
                 ("drives", lambda: drives_model(home, notes))):
        try:
            out[k] = f()
        except Exception as e:   # a file of a shape no check foresaw: this part only
            notes.append(f"Resources' {k} cannot be read: {type(e).__name__}: {e}")
            out[k] = {"na": f"cannot be read ({type(e).__name__})"} if k != "series" else \
                {"periods": [], "default": None, "why": f"cannot be read ({type(e).__name__})"}
    return out


# --- subscription usage (lipok_usage.py) ------------------------------------------------------

# How a person turns the guard on, by usage_model's `off` (docs/usage-guard/commands.md): the first `set`
# turns it on, but not after a `disable`, which keeps the limits
USAGE_OFF_HINT = {"never set": "set limits to turn it on, in percent of the provider's allowance:"
                               " `lipok.py usage-guard set --5h 90 --weekly 95`",
                  "disabled": "turn it on with `lipok.py usage-guard enable`"}


def _usage_compat(gate, state, limits):
    """What the page reads of a suspension and of the resume it left, `gate` being read_gate's and
    `state` read_state's or None: `confirmed` {window id: when its reset was confirmed, or None},
    `waits_for`, the exhausted windows neither confirmed nor let go by a limit raised or removed
    since (`limits` the ones in force, None when unknown), `by_limits`, whether each one was let go
    so, and the resume's `ended_at`.
    A gate.json written before `confirmed` and `ended_at` were added is read by read_gate with None
    and its updated_at in their place, so state.json's own, of the same suspension, is taken: for
    `ended_at` first, for `confirmed` where the gate has none."""
    kept = (state or {}).get("suspension") or {}
    same = gate["suspension"] and kept.get("id") == gate["suspension"]["id"]
    rows = {w["id"]: w for w in gate["windows"]}
    confirmed = {i: w["confirmed"] or (kept["windows"].get(i, {}).get("confirmed") if same else None)
                 for i, w in rows.items()}
    raised = {i for i, w in rows.items() if limits is not None and (i not in limits or limits[i] > w["limit"])}
    ended, left = None, (state or {}).get("resume") or {}
    if gate["resume"]:
        ended = (left if left.get("suspension") == gate["resume"]["suspension"] else gate["resume"])["ended_at"]
    return {"confirmed": confirmed, "ended_at": ended,
            "waits_for": [i for i, at in confirmed.items() if not at and i not in raised],
            "by_limits": bool(rows) and raised == set(rows)}


def usage_reason(gate, passed):
    """The gate's reason as it holds now. It was written with the gate, and nothing writes the gate
    when a reset time comes: a reset of `passed` (window ids) that it names as ahead has passed."""
    out = gate["reason"]
    for w in gate["windows"]:
        if w["id"] in passed:
            out = out.replace(f"resets {w['resets_at']}", f"its reset time {w['resets_at']} has passed, waiting for a new reading")
    return out


def usage_marks(limit, config):
    """(warning, no new agents) of a window's limit: the used percent from which it reads WARNING
    and DRAINING - lipok_usage._level's thresholds (limit - margin, never below 1)."""
    return tuple(max(1, round(limit - config[k], 6)) for k in ("warning_margin", "stop_new_agents_margin"))


def usage_window(um, record, row, limits, config, now, turns):
    """One window of window_view's rows for the page: what it says, its limit and thresholds (`limits`
    None: the settings cannot be used, so its limit is unknown), and the two remaining figures (only
    from a fresh reading: never from an old one, never a guess)."""
    declared = row["id"] in record["windows"]
    limit = limits.get(row["id"]) if declared and limits is not None else None
    w = {"id": row["id"], "label": row["label"] or row["id"], "declared": declared, "status": row["status"],
         "limit_unknown": declared and limits is None,
         "guard_off": config is not None and not config["enabled"],
         "used": row["used_percent"] if row["status"] == "fresh" else None, "measured_at": row["measured_at"],
         "limit": limit, "warn_at": None, "stop_at": None, "left": None, "before_suspend": None,
         "resets_at": row["resets_at"], "reset_in": None, "last_used": None, "last_at": None, "age": None}
    if limit is not None and config is not None:
        w["warn_at"], w["stop_at"] = usage_marks(limit, config)
    if row["last"]:   # the age of the figure shown: the fresh one's, else the newest reading's
        w["last_used"], w["last_at"] = row["last"]["used_percent"], row["last"]["measured_at"]
        at = um.parse_time(row["measured_at"] if w["used"] is not None else w["last_at"])
        w["age"] = None if at is None else now - at
    if w["used"] is not None:
        w["left"] = max(0, 100 - w["used"])
        if limit is not None:
            w["before_suspend"] = limit - w["used"]
    reset = um.parse_time(row["resets_at"])
    if reset is not None:
        w["reset_in"] = reset - now
        turns.append(reset + 1)
    return w


def usage_turns(um, record, state, now):
    """When a window of `state` changes its freshness with no file changing: each reading's last
    second (provider's stale_seconds after it), a reading stamped ahead coming within the clock's
    skew, and each reset time - a second past each (more turns than needed only cost a rebuild)."""
    out = []
    for w in (state or {}).get("windows", {}).values():
        for r in w.get("readings", {}).values():
            at = um.parse_time(r.get("measured_at"))
            if at is not None:
                out += [at + int(record["stale_seconds"]) + 1, at - um.CLOCK_SKEW]
            reset = um.parse_time(r.get("resets_at") or w.get("resets_at"))
            if reset is not None:
                out.append(reset + 1)
    return out


USAGE_HISTORY = 10       # history events shown per usage account, newest first
USAGE_AFFECTED = 50      # sessions listed per usage account (all are counted)
USAGE_EVENTS = ("suspension.", "window.", "reset.", "resume.")   # read_history's events of the suspensions and resumes
USAGE_BY = {"reset": "its reset was confirmed", "limits": "a limit was raised or removed",
            "disable": "the guard was turned off", "manual": "resumed by hand"}
USAGE_SKIPPED = {"ended": "the session has ended", "paused": "its lane is paused by hand",
                 "moved": "another account has resumed it",
                 "worked": "it has worked by itself since"}


USAGE_OVER = ("ended", "gone on")   # statuses of a session that was left to resume and is not to be resumed any more


def usage_counts(every):
    """The affected rows by distinct session and project: {sessions, projects [names], unknown (sessions
    with no project)}; apart, those left to resume that nobody has to resume any more: {ended, gone_on}."""
    rows = [x for x in every if x["status"] not in USAGE_OVER]
    return {"sessions": len({x["id"] for x in rows}), "projects": sorted({x["project"] for x in rows if x["project"]}),
            "unknown": len({x["id"] for x in rows if not x["project"]}),
            "ended": sum(x["status"] == "ended" for x in every), "gone_on": sum(x["status"] == "gone on" for x in every)}


def usage_gone_on(um, accounts, states, now):
    """Give each session left to resume that works again without its resume the status "gone on": it
    has reported a model turn, on any account, since the suspension ended, or another account has
    resumed it since it stopped (lipok_usage._skip's "worked" and "moved"). `states` are the
    accounts' state.json as read, {(provider, account): state}; without one its sessions stay to resume."""
    late = um.iso(now + um.CLOCK_SKEW)
    for a in accounts:
        f, mine = a["affected"], (states.get((a["provider"], a["account"])) or {}).get("resume")
        if not f or not mine:
            continue
        for x in f["rows"]:
            if x["status"] != "to resume":
                continue
            sid, stopped = x["id"], mine["sessions"][x["id"]]["stopped"]
            for (provider, account), there in states.items():
                if provider == a["provider"] and there and (
                        max(mine["ended_at"], stopped) < there["worked"].get(sid, "") <= late
                        or account != a["account"] and stopped < there["resumed"].get(sid, "") <= late):
                    x["status"] = "gone on"
        f.update(usage_counts(f["rows"]))


def usage_affected(state, gate):
    """The sessions the suspension stops or has stopped, or that its end left to resume: state.json's,
    with their project, task and lane (as lipok_usage last synced them from the registry); gate.json's
    ids alone when state.json cannot be read. {rows [{id, project, task, lane, status: stopping |
    stopped | to resume (usage_gone_on: gone on; usage_live: ended), live}], and usage_counts}, or None
    when there are none; `live` is "unknown" until usage_live."""
    rows = []
    if state is not None:
        s, r = state.get("suspension"), state.get("resume")
        for sid, e in sorted(((s or {}).get("sessions") or {}).items()):
            rows.append({"id": sid, **{k: text(e.get(k)) for k in ("project", "task", "lane")}, "status": e.get("status")})
        for sid, e in sorted(((r or {}).get("sessions") or {}).items()):
            if e.get("outcome") is None:
                rows.append({"id": sid, **{k: text(e.get(k)) for k in ("project", "task", "lane")}, "status": "to resume"})
    else:
        nobody = {"project": None, "task": None, "lane": None}
        rows += [{"id": sid, **nobody, "status": v} for sid, v in sorted(((gate.get("suspension") or {}).get("sessions") or {}).items())]
        rows += [{"id": sid, **nobody, "status": "to resume"} for sid in sorted((gate.get("resume") or {}).get("pending") or [])]
    if not rows:
        return None
    for x in rows:
        x["live"] = "unknown"
    return {"rows": rows, **usage_counts(rows)}


def lane_file(home, s):
    """The state.md of the lane a session record names, or None when it names none."""
    project, task, lane = (s.get(k) for k in ("project", "task", "lane"))
    if not (isinstance(project, str) and REPO_RE.fullmatch(project) and isinstance(task, str) and TASK_RE.fullmatch(task)
            and isinstance(lane, str) and re.fullmatch(r"[A-Za-z0-9_-]+", lane)):
        return None
    return pathlib.Path(home) / "projects" / project.replace("/", "-") / "tasks" / task / "lanes" / lane / "state.md"


def usage_live(usage, every, skipped, listed, home, now, stale_min):
    """Fill in each affected session from the registry the page read (build's sessions, the filters
    aside, and the files it skipped): its project, task and lane now (the guard's copy may be older),
    and `live`, its state now. One left to resume whose record has ended gets the status "ended": the
    guard does not resume it. One with no record, or one that cannot be read, stays to resume.
    `live` is its view on the page (view_of; for a session the filters left out, its
    lane's paused flag is read here), "unreadable" when its file cannot be used, None when the
    registry has no such session; "unknown" stays when the registry was not read (`listed` false).
    Returns when an active one turns lost with no file changing."""
    known, turns = {s["id"]: s for s in every}, []
    bad = {x["file"][:-5] for x in skipped if x["file"].endswith(".json")}
    for a in usage["accounts"]:
        f = a.get("affected")
        for x in f["rows"] if f and listed else ():
            s = known.get(x["id"])
            if s is None:
                x["live"] = "unreadable" if x["id"] in bad else None
                continue
            if s["project"]:
                x.update({k: s[k] for k in ("project", "task", "lane")})
            path = None if s.get("view") else lane_file(home, s)
            x["live"] = s.get("view") or view_of(s["state"], path is not None
                                                 and key_values(read_head(path)).get("paused") == "yes")
            if x["live"] == "ended" and x["status"] in ("to resume", "gone on"):
                x["status"] = "ended"
            if x["live"] == "active" and s["age"] is not None:
                turns.append(now + stale_min * 60 - s["age"] + 1)
        if f:
            f.update(usage_counts(f["rows"]))
    return turns


def usage_event(e, labels):
    """One history record in plain words; an event this page does not know by its name."""
    ev, win = e["event"], labels.get(text(e.get("window"))) or text(e.get("window")) or "a window"
    session = text(e.get("session")) or "a session"
    if ev == "suspension.started":
        return "suspended: a limit was reached"
    if ev == "window.exhausted":
        used, limit = e.get("used_percent"), e.get("limit")
        return f"{win} reached" + (f": {used:g}% used, limit {limit:g}%" if num(used) and num(limit) else "")
    if ev == "reset.confirmed":
        return f"the reset of {win} confirmed by a reading"
    if ev == "suspension.ready":
        return "ready to resume: only a resume by hand is missing"
    if ev == "suspension.ended":
        n = e.get("to_resume")
        return (f"the suspension ended: {USAGE_BY.get(text(e.get('by')), text(e.get('by')) or 'for a reason not given')}"
                + ("" if type(n) is not int else "; no session to resume" if n == 0 else
                   f"; {n} session{'' if n == 1 else 's'} to resume"))
    if ev == "suspension.restored":
        return "the suspension restored from gate.json (state.json was lost)"
    if ev == "resume.sent":
        return f"session {session} was sent its resume"
    if ev == "resume.skipped":
        why = text(e.get("why"))
        return f"session {session} not resumed: {USAGE_SKIPPED.get(why, why or 'no reason given')}"
    return ev


def usage_history(um, events, labels, now):
    """read_history's schema-1 records of the suspensions and resumes (USAGE_EVENTS): {rows [{at, age, what}]
    newest first - the file's order reversed, so a clock set back reorders nothing -, at most
    USAGE_HISTORY; total, all of them}; None when there is none."""
    mine = [e for e in events if e.get("schema") == 1 and isinstance(e.get("event"), str)
            and e["event"].startswith(USAGE_EVENTS)]   # another schema's line is not read as this one
    if not mine:
        return None
    rows = []
    for e in reversed(mine[-USAGE_HISTORY:]):
        at = e.get("ts") if isinstance(e.get("ts"), str) else None
        t = um.parse_time(at)
        try:
            what = usage_event(e, labels)
        except Exception:   # a value of a shape no check foresaw: this record by its event's name only
            what = e["event"]
        rows.append({"at": at, "age": None if t is None else now - t, "what": what})
    return {"rows": rows, "total": len(mine)}


def usage_account(um, provider, account, config, now, home):
    """One account's record: its gate (read_gate, which ages it), state and reason, windows
    (window_view, with the settings' limits), the last measurement, the suspension and the
    sessions left to resume, auto-resume, the sessions it affects (usage_affected), its history
    (usage_history; `history_error` when it cannot be read), and for usage_model alone `record`
    (its state.json as read) and `turns` (when it changes with no file changing).
    What cannot be read is its `error`, never a number."""
    a = {"provider": provider, "account": account, "anchor": anchor("usage", provider, account),
         "state": "UNKNOWN", "reason": "", "error": None, "windows": [], "last_at": None, "age": None,
         "suspension": None, "resume": None, "auto_resume": None, "auto_why": None, "turns": [],
         "fresh_until": None, "affected": None, "history": None, "history_error": None}
    gate = um.read_gate(provider, now, account=account, home=home)
    resets = {w["id"]: um.parse_time(w["resets_at"]) for w in gate["windows"] if not w["confirmed"]}
    passed = {i for i, at in resets.items() if at is not None and at <= now}
    a["turns"] += [at + 1 for at in resets.values() if at is not None]   # state.json's windows may name others, or be lost
    a.update(state=gate["state"], reason=usage_reason(gate, passed), fresh_until=gate["fresh_until"])
    if gate["fresh_until"] is not None and um.parse_time(gate["fresh_until"]) is not None:
        a["turns"].append(um.parse_time(gate["fresh_until"]) + 1)
    try:
        record = um.get_provider(provider)
    except um.Refused as e:
        a["error"] = f"{provider}: {e}"
        return a
    try:
        state, why = um.read_state(provider, account, home)
    except (OSError, um.Refused) as e:
        state, why = None, f"cannot be read: {e}"
    if why is not None and why != "missing":
        a["error"] = f"its state.json {why}"
    a["record"] = state
    limits = None if config is None else {}   # None: the settings cannot be used (usage_model says why)
    if config is not None and config["enabled"]:
        limits = um.limits_for(config, record)   # usage_model checked it: a ConfigError made config None
    cfg = config
    a["windows"] = [usage_window(um, record, row, limits, cfg, now, a["turns"])
                    for row in um.window_view(record, state, now)]
    a["turns"] += usage_turns(um, record, state, now)
    seen = [(um.parse_time(w["last_at"]), w["last_at"]) for w in a["windows"] if w["last_at"]]
    seen = [x for x in seen if x[0] is not None]
    if seen:
        at, a["last_at"] = max(seen)
        a["age"] = now - at
    compat = _usage_compat(gate, state, limits)
    s = gate["suspension"]
    if s:
        sessions = s.get("sessions") or {}
        labels = {w["id"]: w["label"] for w in gate["windows"]}
        a["suspension"] = {"since": s["since"], "ready": s["ready"],
                           "waits_for": [labels.get(i, i) for i in compat["waits_for"]],
                           "overdue": [labels.get(i, i) for i in compat["waits_for"] if i in passed],
                           "windows": [dict(w, confirmed=compat["confirmed"].get(w["id"]), passed=w["id"] in passed)
                                       for w in gate["windows"]],
                           "stopping": sum(v == "stopping" for v in sessions.values()),
                           "stopped": sum(v == "stopped" for v in sessions.values())}
    if gate["resume"]:
        a["resume"] = {"by": gate["resume"]["by"], "pending": len(gate["resume"]["pending"]),
                       "ended_at": compat["ended_at"]}
    a["affected"] = usage_affected(state, gate)
    try:   # its own error: the rest of the account stands
        labels = {wid: w["label"] for wid, w in record["windows"].items()}
        a["history"] = usage_history(um, um.read_history(provider, account, home), labels, now)
    except Exception as e:   # a file that cannot be read, or a record of a shape no check foresaw
        a["history_error"] = f"its history cannot be read: {type(e).__name__}: {e}"
    if cfg is not None and cfg["enabled"]:
        auto = cfg["auto_resume"] and record["confirm_reset"] == "yes" and record["resume"] == "auto"
        a["auto_resume"] = auto
        a["auto_why"] = (None if auto else "off in the settings" if not cfg["auto_resume"] else
                         f"{provider} cannot confirm a reset" if record["confirm_reset"] != "yes" else
                         f"{provider} resumes by hand only")
    if a["suspension"] and (compat["by_limits"] or a["auto_resume"]):   # with the guard off: by_limits
        a["suspension"]["ready"] = False   # the settings changed by hand since: the next reading ends it
        a["reason"] = a["reason"].replace("ready to resume by hand", "waiting for a new reading")
    return a


def usage_model(home, now, notes):
    """The Resources view's Subscription usage, from lipok_usage.py beside this file (loaded by
    path; its functions only: load_config, all_accounts, read_gate, read_state, window_view,
    get_provider, limits_for, guard_switch, read_history): {error (the module or the settings cannot be used: shown as an
    error, never as off), config_error (it is the settings), settings (load_config's, or
    None), limits [(provider, window label, percent)], off (guard_switch: "never set", or "disabled"
    when usage_guard.enabled is false; None when on), accounts [usage_account], turns}. Reads only: no model, no
    network, no file written."""
    u = {"error": None, "config_error": False, "settings": None, "limits": [],
         "off": None, "accounts": [], "turns": []}
    um, why = load_module("lipok_usage")
    if um is None:
        u["error"] = why
        return u
    home = pathlib.Path(home)
    try:
        u["settings"] = um.load_config(home)
        if not u["settings"]["enabled"]:
            u["off"] = "never set" if um.guard_switch(home) is None else "disabled"
    except um.ConfigError as e:
        u["error"], u["config_error"] = f"the usage guard's settings cannot be used: {e}", True
    if u["settings"] is not None:   # the limits in force, by the windows' labels where known
        for provider, windows in sorted(u["settings"]["limits"].items()):
            try:
                names = um.get_provider(provider)["windows"]
            except um.Refused:
                names = {}
            u["limits"] += [(provider, names[w]["label"] if w in names else w, v) for w, v in sorted(windows.items())]
    if u["settings"] is not None and u["settings"]["enabled"]:   # a limit on a window a provider lacks
        for provider in sorted(u["settings"]["limits"]):
            try:
                um.limits_for(u["settings"], um.get_provider(provider))
            except um.Refused:
                pass   # a provider with no adapter: its accounts say so
            except um.ConfigError as e:
                u["error"], u["config_error"] = f"the usage guard's settings cannot be used: {e}", True
                break
    config, states = None if u["config_error"] else u["settings"], {}
    for provider, account in um.all_accounts(home):
        try:
            a = usage_account(um, provider, account, config, now, home)
        except Exception as e:   # a file of a shape no check foresaw: this account only
            notes.append(f"usage of {provider}/{account} cannot be read: {type(e).__name__}: {e}")
            a = {"provider": provider, "account": account, "anchor": anchor("usage", provider, account),
                 "state": "UNKNOWN", "reason": "", "error": f"cannot be read ({type(e).__name__})",
                 "windows": [], "last_at": None, "age": None, "suspension": None, "resume": None,
                 "auto_resume": None, "auto_why": None, "turns": [], "fresh_until": None,
                 "affected": None, "history": None, "history_error": None}
        u["accounts"].append(a)
        states[provider, account] = a.pop("record", None)
        u["turns"] += a.pop("turns")
    try:
        usage_gone_on(um, u["accounts"], states, now)
    except Exception as e:   # a file of a shape no check foresaw: they stay to resume
        notes.append(f"whether the usage guard's sessions have gone on cannot be told: {type(e).__name__}: {e}")
    return u


def build(home, now, repo=None, task=None, hub=None, cache=None):
    """The page's record: {t, home, filters, notes, sessions, skipped, stale_min, needs,
    needs_groups, activity, wake,
    summary, build_s, machine, watchers_model, usage (usage_model), projects [{folder, tasks}]}, each task with its
    board fields (board_task) and its agents (agents_model). Reads only; with `cache` (the server's Cache) the task logs, plans, replays and
    session files come from it. Deterministic: the same files and `now` give the same record
    (build_s, the time the build took, and the liveness of the processes the lock, watcher and
    hub queue records name aside)."""
    began = time.perf_counter()
    home = pathlib.Path(home)
    notes = []
    st, st_why = load_module("lipok_state")
    if st is None:
        notes.append(f"the state files cannot be read: {st_why}")
    elif cache is not None:
        st = cache
    hub_why = None
    if hub is None:
        hub, hub_why = load_module("lipok_hub")
    stale_min = getattr(hub, "SESSION_STALE_MIN", STALE_MIN)
    if type(stale_min) is not int or stale_min < 1:
        stale_min = STALE_MIN
    noted = len(notes)
    sessions, skipped = sessions_model(st, home, now, stale_min, notes)
    listed = st is not None and len(notes) == noted   # a registry that cannot be listed is noted there
    every = list(sessions)
    alive = prober(hub)
    try:
        locks = locks_model(home, alive, notes)
    except Exception as e:   # a record of a shape no check foresaw: no lock is counted
        notes.append(f"the lock records cannot be read: {type(e).__name__}: {e}")
        locks = []
    try:   # the hub queue's waiters that name a lane: the chips and the agents read them
        queue = hub_queue_model(st, home, hub, alive, now, notes)
    except Exception as e:   # a record of a shape no check foresaw: no waiter is counted
        notes.append(f"the hub queue cannot be read: {type(e).__name__}: {e}")
        queue = []
    watchers, watchers_why = watchers_model(home, notes)
    if repo is not None:
        sessions = [s for s in sessions if s["project"] == repo]
    if task is not None:
        sessions = [s for s in sessions if s["task"] == task]
    projects = []
    want = repo.replace("/", "-") if repo is not None else None
    for folder in listdir(home / "projects", notes):
        if want is not None and folder != want:
            continue
        tdir = home / "projects" / folder / "tasks"
        tids = sorted((n for n in listdir(tdir, notes) if TASK_RE.fullmatch(n)
                       and (task is None or n == task) and (tdir / n).is_dir()),
                      key=lambda n: int(n[1:]))
        if tids or want is not None:
            rule = stall_rule(home, folder, notes, cache) if tids else DEFAULT_RULE
            projects.append({"folder": folder, "anchor": anchor("p", folder), "rule": rule,
                             "tasks": [task_model(st, home, folder, n, sessions, notes, every, now, rule)
                                       for n in tids]})
    for p in projects:
        for t in p["tasks"]:
            try:
                board_task(st, t, every, locks, now, queue)
            except Exception as e:   # a file of a shape no check foresaw: this task's board only
                notes.append(f"{p['folder']} {t['id']}: its state cannot be told: {type(e).__name__}: {e}")
                t.update(chips=[], state="Unknown", state_group=STATE_GROUP["Unknown"],
                         why=f"cannot be told: {type(e).__name__}",
                         now="Unknown", progress=None, tree=[])
    places = {(p["folder"], t["id"]): t for p in projects for t in p["tasks"]}
    needs = []
    for s in sessions:
        t = places.get(((s["project"] or "").replace("/", "-"), s["task"]))
        s["href"] = anchor("s", t["folder"], t["id"], s["id"]) if t else None
        paused = t is not None and any(ln["lane"] == s["lane"] and ln.get("paused") == "yes"
                                       for ln in t["lanes"])
        s["view"] = view_of(s["state"], paused)
        if s["view"] == "lost" and not (t is not None and t["status"] == "closed"):
            needs.append({"kind": "lost session", "href": s["href"], "where": f"{t['folder'] if t else (s['project'] or '-')} {s['task'] or '-'}",
                          "folder": t["folder"] if t else (s["project"] or "-").replace("/", "-"), "task": s["task"] or "-",
                          "what": f"{s['role'] or 'session'} {s['id']}" + (f", lane {s['lane']}" if s["lane"] else "")
                          + f": no sign of life for more than {stale_min} minutes",
                          "at": s["last_seen"], "age": s["age"], "answer": ANSWERS["lost session"]})
    for p in projects:
        for t in p["tasks"]:
            needs += [dict(n, href=t["anchor"], where=f"{p['folder']} {t['id']}", folder=p["folder"], task=t["id"])
                      for n in t["needs"]]
    needs.sort(key=lambda n: (NEEDS.index(n["kind"]), -(n["age"] or 0)))
    # each task with an entry: its last activity (task_model's activity; a task not on the page,
    # the newest last_seen of its sessions)
    quiet = {}
    for n in needs:
        k = (n["folder"], n["task"])
        if k not in quiet:
            quiet[k] = places[k]["activity"] if k in places else newest(st, now, [
                s["last_seen"] for s in every if (s["task"] or "-") == k[1] and (s["project"] or "-").replace("/", "-") == k[0]])
    # when an alert appears or folds with no file changing: a session turning lost, a lane turning
    # stalled, a task with entries turning quiet for longer than NEEDS_STALE_H (a second past it)
    turns = [now + stale_min * 60 - s["age"] for s in sessions if s["view"] == "active" and s["age"] is not None]
    turns += [now + NEEDS_STALE_H * 3600 - age + 1 for _, age in quiet.values() if age is not None]
    turns += [q["until"] + 1 for q in queue if q["until"] is not None]   # a waiter judged again
    for p in projects:
        for t in p["tasks"]:
            for ln in t["lanes"]:
                if t["status"] == "closed" or stall(st, ln, None, now + 10 ** 9, t["rule"]) is None:
                    continue   # a lane that can never stall by time (paused, idle, READY)
                at = since(st, now, ln.get("progress-line"), ln.get("last-line"))[1]
                if at is not None:
                    turns.append(now + t["rule"][0] * 3600 - at)
    active = {(s["project"] or "").replace("/", "-") for s in sessions if s["view"] == "active"}
    projects.sort(key=lambda p: (p["folder"] not in active, p["folder"]))
    groups = needs_groups(projects, needs, quiet)   # in the page's order: after the sort
    activity = activity_model(st, projects, now)   # likewise
    tasks = [t for p in projects for t in p["tasks"]]
    machine = machine_model(home, now, hub, hub_why, notes, watchers, watchers_why)
    try:
        machine["watchers"] = watchers_panel(st, watchers, watchers_why, now, repo, task)
    except Exception as e:   # a record of a shape no check foresaw: this panel only
        notes.append(f"the watcher records cannot be shown: {type(e).__name__}: {e}")
        machine["watchers"] = {"rows": None, "why": f"cannot be read ({type(e).__name__})"}
    machine["resources"] = resources_model(home, now, hub, machine, notes, getattr(cache, "series", None),
                                         getattr(cache, "rows", None))
    # the newest machine sample turning stale (Resources: "awaiting telemetry") with no file changing
    at = parse_ts(None, machine["sample"].get("t")) if not machine["empty"] and isinstance(machine.get("sample"), dict) else None
    if at is not None:
        turns.append(at + SAMPLE_STALE_S + 1)
    try:   # the subscription's usage (Resources), and when a window of it turns with no file changing
        usage = usage_model(home, now, notes)
    except Exception as e:   # a file of a shape no check foresaw: this section only
        notes.append(f"the subscription's usage cannot be read: {type(e).__name__}: {e}")
        usage = {"error": f"cannot be read ({type(e).__name__})", "config_error": False,
                 "settings": None, "limits": [], "off": None, "accounts": [], "turns": []}
    turns += usage.pop("turns")
    try:   # each affected session's state now, from the registry read above
        turns += usage_live(usage, every, skipped, listed, home, now, stale_min)
    except Exception as e:   # a record of a shape no check foresaw: their live state stays "unknown"
        notes.append(f"the usage guard's sessions cannot be matched to the registry: {type(e).__name__}: {e}")
    # who works on each task (agents_model): after the board (its chips)
    for t in tasks:
        try:
            agents_model(st, t, every, locks, queue, watchers, watchers_why, now)
        except Exception as e:   # a file of a shape no check foresaw: this task's agents only
            notes.append(f"{t['folder']} {t['id']}: its agents cannot be told: {type(e).__name__}: {e}")
            t.pop("agent_src", None)
            t["agents"] = {"manager": None, "workers": [], "loose": [], "watchers": None,
                           "watchers_why": f"cannot be told ({type(e).__name__})"}
        try:   # its execution timeline: after the board (its chips) too
            t["timeline"] = timeline_model(st, t, now)
        except Exception as e:   # a file of a shape no check foresaw: this task's timeline only
            notes.append(f"{t['folder']} {t['id']}: its timeline cannot be drawn: {type(e).__name__}: {e}")
            t["timeline"] = {"error": f"cannot be drawn ({type(e).__name__})", "runs": [], "lanes": []}
        t.pop("flow", None)
        t.pop("run_reports", None)
    return {"t": datetime.fromtimestamp(now, timezone.utc).strftime("%Y-%m-%dT%H:%M:%SZ"),
            "now": now, "home": str(home), "repo": repo, "task": task, "notes": notes,
            "sessions": sessions, "skipped": skipped, "stale_min": stale_min, "needs": needs,
            "needs_groups": groups, "activity": activity, "wake": min((x for x in turns if x > now), default=None),
            "summary": summary_model(tasks, sessions, groups), "machine": machine,
            "watchers_model": machine["watchers"], "usage": usage,
            "projects": projects, "build_s": time.perf_counter() - began}


def need_lines(groups):
    """The lines needs_groups shows: each task's listed entries, and its "abandoned" line if any."""
    return sum(len(x["entries"]) + (x["collapsed"] is not None) for g in groups for x in g["tasks"])


def needs_groups(projects, needs, quiet):
    """The "Needs you" entries (build's flat list, sorted) grouped by project and task: [{folder,
    tasks: [{id, title, href, entries, collapsed}]}], the projects and tasks in the order of the
    record's projects; a lost session goes under its task, and one of a task not on the page under
    its own (title and href None), after the project's tasks on the page (projects not on the page
    last, by folder; such tasks by number, then any other id). Folding is per task: `quiet` maps
    (folder, task) to (at, age) of the task's last activity, and a task quiet for longer than
    NEEDS_STALE_H hours (strictly more) moves every entry into its one collapsed line: {kind
    "abandoned", what, answer, count, age and at (of the last activity), kinds (in NEEDS order),
    entries (the folded ones)}, leaving entries empty. A task with activity within the threshold, or
    with no activity that is a time, folds nothing (collapsed None): there an unanswered DECISION or
    BLOCKED shows at any age."""
    places = {(p["folder"], t["id"]): t for p in projects for t in p["tasks"]}
    by = {}
    for n in needs:
        by.setdefault((n["folder"], n["task"]), []).append(n)
    folders = [p["folder"] for p in projects]
    folders += sorted({k[0] for k in by} - set(folders))
    out = []
    for folder in folders:
        keys = [k for k in places if k[0] == folder and k in by]
        keys += sorted((k for k in by if k[0] == folder and k not in places),
                       key=lambda k: (0, int(k[1][1:]), "") if TASK_RE.fullmatch(k[1]) else (1, 0, k[1]))
        if keys:
            out.append({"folder": folder, "tasks": [needs_row(places.get(k), k[1], by[k], quiet.get(k, (None, None)))
                                                    for k in keys]})
    return out


def needs_row(t, tid, entries, activity):
    """One task of needs_groups (t its task on the page, else None; activity the (at, age) of its
    last activity): its entries, or, when the task is quiet past NEEDS_STALE_H, its one collapsed
    "abandoned" line holding them all."""
    at, age = activity
    row = {"id": tid, "title": t["title"] if t else None, "href": t["anchor"] if t else None,
           "entries": entries, "collapsed": None}
    if age is not None and age > NEEDS_STALE_H * 3600:
        row["entries"], row["collapsed"] = [], {
            "kind": "abandoned", "count": len(entries), "age": age, "at": at,
            "what": f"abandoned task? close it or resume it: {len(entries)}"
                    f" {'entry' if len(entries) == 1 else 'entries'}, nothing on the task for {ago(age)}"
                    f" (more than {NEEDS_STALE_H} h)",
            "answer": ANSWERS["abandoned"],
            "kinds": [k for k in NEEDS if any(n["kind"] == k for n in entries)], "entries": entries}
    return row


def open_prs(t):
    """A task's PRs not merged yet, (ready to merge, in progress): those of its lanes holding a
    chunk and of its plan items; none of a closed task."""
    ready, going = set(), set()
    if t["status"] != "closed":
        for c in t.get("chips", []):
            if c["pr"] is not None and c["held"]:
                (ready if c["state"] == "Waiting for review" else going).add(c["pr"])
        for n in t.get("tree", []):
            if n["pr"] is not None and n["status"] == "ready":
                ready.add(n["pr"])
            elif n["pr"] is not None and n["status"] in ("handed_out", "working", "blocked", "decision"):
                going.add(n["pr"])
    return ready, going - ready


def summary_model(tasks, sessions, groups):
    """The counts at the top of the page:
      tasks_running    tasks in Running, Waiting for resources or Waiting for CI (IN_FLIGHT); a
                       task whose PR waits on the merge is not running
      waiting_review   tasks in Waiting for review
      ready_to_close   tasks in Ready to close
      agents_working   Manager and worker sessions on the page whose session file says active
                       (an executor has no session file: not counted)
      prs_in_progress  the PRs of open tasks' lanes holding a chunk, and of plan items handed out,
                       working, blocked or in decision, not ready to merge: each (task, PR) once
      ready_to_merge   the PRs of lanes with pr-status READY and of plan items ready: each once
      need_you         the lines of the grouped "Needs you" (needs_groups, need_lines): each
                       task's listed entries plus one per task folded as abandoned"""
    ready, going = (sum(len(open_prs(t)[i]) for t in tasks) for i in (0, 1))
    return {"tasks_running": sum(t.get("state") in IN_FLIGHT for t in tasks),
            "waiting_review": sum(t.get("state") == "Waiting for review" for t in tasks),
            "ready_to_close": sum(t.get("state") == "Ready to close" for t in tasks),
            "agents_working": sum(s["view"] == "active" for s in sessions),
            "prs_in_progress": going, "ready_to_merge": ready,
            "need_you": need_lines(groups)}


# --- the page --------------------------------------------------------------------------------

def esc(v):
    """HTML-escaped text with no secret and no absolute local path (clean); a lone surrogate (a
    non-UTF-8 name on POSIX) becomes "?". Every value the page shows passes here."""
    return esc_text("" if v is None else str(v))


@functools.lru_cache(maxsize=1 << 15)   # three values in four repeat on one page, nearly all on the next one
def esc_text(s):
    return html.escape(clean(s.encode("utf-8", "replace").decode("utf-8")), quote=True)


def go(inner, target, view=None):
    """An in-page link to the element with id `target`, `inner` its HTML: an <a href="#target">
    when the target is in the view the link is in (`view` None), else a <label for="v-<view>">
    with data-to="target" - the static page's pattern for a link into another view (VIEWS): a
    label checks that view's radio with no script, where an <a> would only change the address
    of a view that stays hidden. The served page's script also opens and scrolls to data-to, and
    lets Enter follow it, as a link (LIVE_JS); the label is in the tab order either way, but with no
    script a key does not follow it (a click does)."""
    if view is None:
        return f'<a href="#{esc(target)}">{inner}</a>'
    return (f'<label class="go" for="v-{esc(view)}" data-to="{esc(target)}" tabindex="0" role="link">'
            f"{inner}</label>")


class Raw(str):
    """HTML the page made itself (escaped already): a table cell that takes it as it is."""


def table(headers, rows):
    """A table; a cell given as (value, css class) gets that class; ("<a>", text, anchor) a link
    within the page, ("<a>", text, anchor, view) one into another view (go), ("<url>", text,
    url) a link to the url; a Raw one its HTML as it is."""
    def cell(c):
        if isinstance(c, Raw):
            return f"<td>{c}</td>"
        if isinstance(c, tuple) and len(c) == 4:
            return f"<td>{go(esc(c[1]), c[2], c[3])}</td>" if c[2] else f"<td>{esc(c[1])}</td>"
        if isinstance(c, tuple) and len(c) == 3:
            href = (f"#{esc(c[2])}" if c[0] == "<a>" else esc(c[2])) if c[2] else None
            rel = ' rel="noreferrer"' if c[0] == "<url>" else ""
            return f'<td><a href="{href}"{rel}>{esc(c[1])}</a></td>' if href else f"<td>{esc(c[1])}</td>"
        if isinstance(c, tuple):
            return f'<td class="{esc(c[1])}">{esc(c[0])}</td>' if c[1] else f"<td>{esc(c[0])}</td>"
        return f"<td>{esc(c)}</td>"
    head = "".join(f"<th>{esc(h)}</th>" for h in headers)
    body = "".join("<tr>" + "".join(cell(c) for c in r) + "</tr>" for r in rows)
    return (f'<div class="scroll"><table><thead><tr>{head}</tr></thead>'
            f"<tbody>{body}</tbody></table></div>")


# A session id on the page: its first 8 characters, the whole one to see and copy behind it. Which
# short form is free is known only when every id of the page is, so the renderers leave marks
# (control characters, which short_sids alone reads) and page() puts the forms in at the end.
SID_RE = re.compile(r"(?<![0-9A-Za-z_-])(?:local_)?[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}(?![0-9A-Za-z_-])")
SID_MARK = re.compile("([\x02\x04])(" + SID_RE.pattern + ")\x03")
SID_WHOLE = re.compile("\x05(" + SID_RE.pattern + ")\x03")


def sid(v, fold=True):
    """A session id as HTML: a mark for short_sids when it is a uuid - its short form that opens to
    the whole id (`fold`), or the short form alone (inside a link, or where the whole one is near) -
    else as it is (such an id is short already)."""
    v = v or ""
    return Raw(f"\x02{v}\x03" if fold else f"\x04{v}\x03") if SID_RE.fullmatch(v) else Raw(esc(v))


def short_forms(ids):
    """{id: its short form}: the uuid's first 8 characters; where two ids of the page share them,
    the first 4, an ellipsis and as many of the last characters (4 or more) as tell all of those
    apart. An id with and without "local_" is the same session."""
    heads, out = {}, {}
    for x in ids:
        u = x[-36:]
        heads.setdefault(u[:8], set()).add(u)
    for head, us in heads.items():
        n = 4
        while len(us) > 1 and n < 36 and len({u[-n:] for u in us}) < len(us):
            n += 1
        for u in us:
            out[u] = head if len(us) == 1 else f"{u[:4]}…{u[-n:]}" if n < 28 else u
    return {x: out[x[-36:]] for x in ids}


def full_id(v, live):
    """The whole id: one click selects it; the served page has a button that copies it."""
    return (f'<span class="fid"><code>{esc(v)}</code>'
            + ('<button type="button" data-do="copy">Copy</button>' if live else "") + "</span>")


def short_sids(parts, live):
    """The parts of the page (key, HTML) with every mark sid() left in place of the short id."""
    parts = [(k, SID_WHOLE.sub(lambda m: full_id(m[1], live), h) if "\x05" in h else h) for k, h in parts]
    forms = short_forms({m[2] for _, h in parts for m in SID_MARK.finditer(h)})

    def one(key):
        ids = Ids()

        def put(m):
            s = esc(forms[m[2]])
            if m[1] == "\x04":
                return f'<span class="sid" title="{m[2]}">{s}</span>'
            return (f'<details class="sid" id="{esc(ids(text_id("sid", key, m[2])))}"><summary title="{m[2]}">{s}</summary>'
                    f"{full_id(m[2], live)}</details>")
        return put
    return [(k, SID_MARK.sub(one(k), h) if "\x03" in h else h) for k, h in parts]


def sids_in(h):
    """HTML of a text from a log (long_text's) with the ids in it short: whole and foldable in a text
    shown as it is, short alone in a folded one's summary (its body has them whole)."""
    if h.startswith("<details"):
        a, b, c = h.partition("</summary>")
        return SID_RE.sub(lambda m: f"\x04{m[0]}\x03", a) + b + c
    return SID_RE.sub(lambda m: f"\x02{m[0]}\x03", h)


def nodata(why):
    return f'<p class="nodata">{esc(why)}</p>'


def more(shown, total, what):
    if total <= shown:
        return ""
    return (f'<p class="muted">{esc(shown)} of {esc(total)} {esc(what)} shown,'
            f" {esc(total - shown)} more not shown</p>")


STATUS_CSS = {"merged": "ok", "ready": "ok", "working": "c1", "handed_out": "c1",
              "blocked": "bad", "decision": "warn", "dropped": "muted", "active": "ok",
              "stale": "warn", "ended": "muted", "lost": "bad", "paused": "warn", "live": "ok",
              "dead": "bad"}


def gb(v):
    return "-" if not isinstance(v, (int, float)) or isinstance(v, bool) else f"{v / 1024 ** 3:.2f}"


def sec(rec, key):
    v = rec.get(key) if isinstance(rec, dict) else None
    return v if isinstance(v, dict) and v.get("available") is not False else {}


def num(v):
    """A number the page can draw: an int or float, not a bool, finite (a hub sample read by
    json may hold NaN or Infinity)."""
    return isinstance(v, (int, float)) and not isinstance(v, bool) and math.isfinite(v)


def mb(v):
    return f"{v / 1024 ** 2:.1f} MB"


WATCHER_CSS = {"live": "ok", "dead": "bad", "broken": "warn"}   # unknown: grey


def watchers_html(w):
    """The Watchers panel (watchers_panel) of the Machine section: a table, one row per record,
    each value Not available where the record does not carry it."""
    out = ['<h3 id="watchers">Watchers</h3>']
    if w["rows"] is None:
        return out + [nodata(f"{NA} ({w['why']})")]
    if not w["rows"]:
        return out + [nodata("no watcher in the registry")]
    rows = []
    for x in w["rows"]:
        tick = NA if x["last_tick"] is None else (
            f"{x['last_tick']} ({ago(x['age'])} ago)" if x["age"] is not None else x["last_tick"])
        rows.append((x["id"] or NA, " ".join(v for v in (x["project"], x["task"]) if v) or NA,
                     x["session"] or NA, (x["state"], WATCHER_CSS.get(x["state"], "muted")),
                     x["started"] or NA, tick,
                     NA if x["rss_bytes"] is None else mb(x["rss_bytes"]),
                     NA if x["cpu_s"] is None else f"{round(x['cpu_s'], 1)} s",
                     NA if x["notified"] is None else x["notified"],
                     NA if x["seq"] is None else x["seq"]))
    return out + [table(["watcher", "task", "session", "state", "started", "last tick", "RSS",
                         "CPU", "notifications (this run)", "next seq"], rows)
                  + more(len(w["rows"]), w["total"], "watchers")]


CPU_WARN = 75   # CPU percent from which its bar is drawn in the warning colour


def mtile(label, hint, value, unit, sub, bar=None, extra="", warn=False):
    """A machine tile (Resources): its label and hint (HTML), the
    value (HTML) and unit, a bar filled `bar` percent when that is a number (bar_pct: as used_pct
    says it; the warning colour when `warn`), the sub line (HTML) and `extra` (HTML: Resources'
    per-period lines)."""
    hot = ' class="hot"' if warn else ""
    b = (f'<div class="bar"><i{hot} style="width:{bar_pct(bar)}%"></i></div>' if num(bar) else "")
    return (f'<div class="mt"><div class="mh"><span>{esc(label)}</span><span>{hint}</span></div>'
            f'<div class="mv">{value}<span class="u">{esc(unit)}</span></div>{b}<div class="ms">{sub}</div>{extra}</div>')


def cpu_tile(s, hint, why, extra=""):
    """The CPU tile of the sample `s` (Resources; the sidebar shows the same figure), hint HTML;
    Not available and `why` when the sample has no CPU percent."""
    cpu = sec(s, "cpu")
    if not num(cpu.get("percent")):
        return mtile("CPU", hint, f'<span class="na">{esc(NA)}</span>', "", f'<span class="muted">{esc(why)}</span>')
    return mtile("CPU", hint, esc(used_pct(cpu["percent"])), "%", "in use, all cores"
                 + (f" ({esc(cpu['count'])})" if type(cpu.get("count")) is int else ""), cpu["percent"],
                 extra, cpu["percent"] >= CPU_WARN)


def mem_tile(s, hint, why, extra=""):
    """The memory tile of the sample `s` (physical memory in use against the total), as cpu_tile."""
    mem = sec(s, "memory")
    tot, av = mem.get("physical_total"), mem.get("physical_available")
    if not (num(tot) and num(av) and tot > 0):
        return mtile("Memory", hint, f'<span class="na">{esc(NA)}</span>', "", f'<span class="muted">{esc(why)}</span>')
    return mtile("Memory", hint, esc(gb(tot - av)), f"/ {gb(tot)} GB",
                 esc(f"{used_pct(100 * (tot - av) / tot)}% in use · {gb(av)} GB available"), 100 * (tot - av) / tot, extra)


def sample_age(m, now):
    """(sample, age in seconds or None, stale, why there is none) of the machine model's newest
    sample: stale past SAMPLE_STALE_S, or when its time cannot be read."""
    s = None if m["empty"] else m["sample"]
    why = "no hub data" if m["empty"] else "no hub sample" if s is None else None
    at = parse_ts(None, s.get("t")) if s else None
    age = now - at if at is not None else None
    return s, age, bool(s) and (age is None or not -FUTURE_S <= age <= SAMPLE_STALE_S), why


def sample_hint(age):
    """A sample's age as the tiles say it: "sample 2m ago", "sample time unknown", or how far
    ahead of the clock it is stamped (more than FUTURE_S: stale, never "0s ago")."""
    if age is None:
        return "sample time unknown"
    return f"sample stamped {ago(-age)} ahead of the clock" if age < -FUTURE_S else f"sample {ago(age)} ago"


def lipok_tile(m, tag=""):
    """Lipok's own overhead as a tile on Resources: the newest sample's
    categories block "lipok" (watchers + dashboard + hub: its private working set, its process
    count and its CPU where measured) when the sample has it, else the live watchers' own RSS
    and CPU (machine_figures); never 0 for what nothing records."""
    cat = (m.get("resources") or {}).get("categories") or {}
    g = cat.get("lipok") if "na" not in cat else None
    if g is not None and g["count"] is not None:
        cpu = ("CPU not measured" if g["cpu"] is None else f"CPU {g['cpu']:.1f}%"
               + (f" (partial: {g['cpu_rows']} of {g['count']} processes)" if g["cpu_rows"] is not None and g["cpu_rows"] < g["count"] else ""))
        if not g["count"]:
            return mtile("Lipok overhead", "watchers + dashboard + hub" + tag, '<span class="na">no process</span>', "",
                         '<span class="muted">no Lipok process in the newest sample</span>')
        if g["mem"] is None:
            return mtile("Lipok overhead", "watchers + dashboard + hub" + tag, f'<span class="na">{esc(NA)}</span>', "",
                         esc(f"{g['count']} processes; their memory not in the sample · {cpu}"))
        return mtile("Lipok overhead", "watchers + dashboard + hub" + tag, esc(f"{g['mem'] / 1024 ** 2:.0f}"), "MB",
                     esc(f"{g['count']} processes · {cpu}"))
    lip = m["figures"]["lipok"]
    if "na" in lip:
        return mtile("Lipok overhead", "watchers", f'<span class="na">{esc(NA)}</span>', "", f'<span class="muted">{esc(lip["na"])}</span>')
    if not lip["watchers"]:
        return mtile("Lipok overhead", "watchers", '<span class="na">no live watcher</span>', "",
                     '<span class="muted">nothing of Lipok\'s measures itself right now</span>')
    if lip["rss_bytes"] is None:
        return mtile("Lipok overhead", "watchers", f'<span class="na">{esc(NA)}</span>', "",
                     esc(f"{lip['watchers']} live watchers; none records its RSS"))
    return mtile("Lipok overhead", "watchers", esc(f"{lip['rss_bytes'] / 1024 ** 2:.0f}"), "MB",
                 esc(f"{lip['watchers']} live watchers" + (f" · CPU {lip['cpu_s']} s" if lip["cpu_s"] is not None else "")))


def disk_tile(m):
    d = m["figures"]["disk"]
    if "na" in d or not d["total"]:
        return mtile("Disk", "Lipok home", f'<span class="na">{esc(NA)}</span>', "",
                     f'<span class="muted">{esc(d.get("na", "no total"))}</span>')
    used = 100 * (d["total"] - d["free"]) / d["total"]   # free > total (a quota, a racing read): 0, never below
    return mtile("Disk", "Lipok home", esc(used_pct(used)), "% used", esc(f"{gb(d['free'])} GB free of {gb(d['total'])} GB"), used)


def used_pct(used):
    """A tile's share (CPU, memory and disk in use) as a whole percent, held to 0-100: a share above
    0 never reads 0 (a nearly idle CPU or empty disk is "<1", not the 0 an absent figure would
    read as), one below 100 never 100 (">99")."""
    if not math.isfinite(used):
        return NA
    used = max(0.0, min(100.0, used))
    if 0 < used < 1:
        return "<1"
    if 99 < used < 100:
        return ">99"
    return str(round(used))


def bar_pct(used):
    """A tile's bar width in percent, agreeing with used_pct: "<1" a 1 % sliver, ">99" 99 %, else
    its whole percent - a bar is empty only at 0 and full only at 100."""
    s = used_pct(used)
    return 0 if s == NA else 1 if s == "<1" else 99 if s == ">99" else int(s)


def gbs(v):
    return f"{v / 1024 ** 3:.1f}"


def pct_s(v):
    """A CPU percent of a chart or a tile's per-period line, by used_pct's rule (never 0 above 0,
    held to 0-100: the whole machine's share, never a per-process figure that may pass 100)."""
    return f"{used_pct(v)}%"


CHART_W, CHART_H = 600, 120


def chart_svg(p, part, top, label):
    """One period's chart (inline SVG, no script) of p[part] ("cpu" or "mem"): its line and the
    area under it, x from the period's start to now, y from 0 to `top`. A stretch with no sample
    (one of p["gaps"], read_series' own) is a shaded band with its times in a <title>, and the
    line breaks across it - as it does at a point with no value: never interpolated, never
    drawn as 0."""
    since, span, s = p["since"], p["span"], p[part]

    def x(t):
        return max(0.0, min(CHART_W, (t - since) / span * CHART_W))

    def y(v):
        return CHART_H - max(0.0, min(1.0, v / top)) * (CHART_H - 4) if top else CHART_H
    segs, cur, prev = [], [], None
    for t, v in zip(s["t"], s["v"]):
        cut = prev is not None and any(a < t and b > prev for a, b in p["gaps"])
        if not num(v) or cut:
            if cur:
                segs.append(cur)
            cur = []
        if num(v):
            cur.append((x(t), y(v)))
        prev = t
    if cur:
        segs.append(cur)
    out = [f'<svg class="chart" viewbox="0 0 {CHART_W} {CHART_H}" preserveaspectratio="none" role="img"'
           f' aria-label="{esc(label)}">']
    for a, b in p["gaps"]:
        x0, x1 = x(a), x(b)
        out.append(f'<rect class="gap" x="{x0:.1f}" y="0" width="{max(x1 - x0, 1):.1f}" height="{CHART_H}">'
                   f'<title>no samples {esc(short_time(a))} - {esc(short_time(b))} ({esc(ago(b - a))})</title></rect>')
    for seg in segs:
        line = "M" + " L".join(f"{a:.1f},{b:.1f}" for a, b in seg)
        if len(seg) == 1:
            line += " h1"
        out.append(f'<path class="area" d="{line} L{seg[-1][0]:.1f},{CHART_H} L{seg[0][0]:.1f},{CHART_H} Z"/>'
                   f'<path class="line" d="{line}"/>')
    return "".join(out) + "</svg>"


def short_time(t):
    return datetime.fromtimestamp(t, timezone.utc).strftime("%m-%d %H:%M UTC")


def chart_panel(series, part, title, fmt, top_of, now):
    """A chart panel: per offered period (its block shown by the period's radio, .pc-<key>) the
    average, current and peak, the chart and its time axis; "no samples" stretches counted. The
    newest value is "current" when its own sample is at most SAMPLE_STALE_S older than `now`
    (the page's clock, not the window's end: a memo may give an older window), else "latest"
    with its age."""
    blocks = []
    for p in series["periods"]:
        if not p["offered"]:
            continue
        s = p[part]
        top = top_of(p)
        late = now - s["last_at"] if s.get("last_at") is not None else None
        cur = "current" if late is not None and late <= SAMPLE_STALE_S else (
            f"latest ({ago(late)} ago)" if late is not None else "latest")
        stats = " · ".join(f'{esc(k)} <b>{esc(fmt(s[v]) if num(s[v]) else NA)}</b>'
                           for k, v in (("average", "avg"), (cur, "last"), ("peak", "peak")))
        gaps = (f' · <span class="gapk"></span> no samples: {len(p["gaps"])} stretch{"" if len(p["gaps"]) == 1 else "es"}'
                if p["gaps"] else "")
        blocks.append(f'<div class="pc pc-{p["key"]}"><div class="cs">{stats}{gaps}</div>'
                      + chart_svg(p, part, top, f"{title} over the last {p['key']}")
                      + f'<div class="ax"><span>-{esc(p["key"])}</span><span>{esc(fmt(top) if num(top) else "")} at the top</span>'
                        f'<span>now</span></div></div>')
    return f'<div class="panel cp" id="chart-{part}"><div class="ph"><b>{esc(title)}</b></div>' + "".join(blocks) + "</div>"


def resources_html(m, now):
    """The Resources view (after the mockup): the sample's state (live, stale with its age, or
    "awaiting telemetry"), the large tiles (CPU, memory, disk, Lipok's overhead; per offered
    period their average and peak), the period switch (radios pe-<key>, only the periods the
    history covers; series_model), the CPU and memory charts, machine total against Lipok's own
    overhead and the processes by category (the sample's categories block), the hub's builds by
    project, memory detail (commit, pagefile, paging), free space per drive, the build queue and
    the limits, then the watchers and the hub's jobs folded. A part with nothing to show is left
    out; a figure nothing records says so - never 0."""
    r = m.get("resources") or {}
    series = r.get("series") or {"periods": [], "default": None, "why": "not read"}
    s, age, stale, why = sample_age(m, now)
    if s is None:
        state = ('<span class="pill p-idle">awaiting telemetry</span>'
                 f'<span class="muted">{esc(why)}: no machine sample has been written yet</span>')
    elif stale:
        state = ('<span class="pill p-warn">stale</span><span class="muted">'
                 + esc(f"the newest sample's time cannot be read ({text(s.get('t'))})" if age is None else
                       f"the newest sample ({text(s.get('t'))}) is stamped {ago(-age)} ahead of the clock" if age < 0 else
                       f"the newest sample is {ago(age)} old ({text(s.get('t'))}); awaiting telemetry - the figures are from then")
                 + "</span>")
    else:
        state = f'<span class="pill p-run">live</span><span class="muted">{esc(sample_hint(age))}</span>'
    out = [f'<div class="rstate" id="machine">{state}</div>']
    hint = esc(sample_hint(age)) if s else esc(why)
    tag = ' <span class="pill p-warn">stale</span>' if stale else ""
    offered = [p for p in series["periods"] if p["offered"]]

    def per(part, fmt):
        return "".join('<div class="ms pc pc-%s">%s</div>' % (p["key"], esc("average %s · peak %s over %s" % (
                       fmt(p[part]["avg"]), fmt(p[part]["peak"]), p["key"])))
                       for p in offered if num(p[part]["avg"]) and num(p[part]["peak"]))
    nowhy = why or "not in the hub sample"
    tiles = [cpu_tile(s, hint + tag, nowhy, per("cpu", pct_s)),
             mem_tile(s, hint + tag, nowhy, per("mem", lambda v: f"{gbs(v)} GB"))]
    tiles.append(disk_tile(m))
    tiles.append(lipok_tile(m, tag))
    out.append('<div class="strip big" id="rtiles">' + "".join(tiles) + "</div>")
    # the period switch and the charts: only periods the history covers
    left = [p for p in series["periods"] if not p["offered"]]
    if offered:
        out.append('<div class="per" id="periods"><span class="fl">Period</span>'
                   + "".join(f'<label for="pe-{p["key"]}">{esc(p["key"])}</label>' for p in offered)
                   + ('<span class="muted">not offered: %s</span>' % esc("; ".join("%s (%s)" % (p["key"], p["why"]) for p in left))
                      if left else "")
                   + "</div>")
        out.append('<div class="charts">'
                   + chart_panel(series, "cpu", "CPU", pct_s, lambda p: 100, now)
                   + chart_panel(series, "mem", "Memory in use", lambda v: f"{gbs(v)} GB",
                                 lambda p: p["total"] if num(p["total"]) and p["total"] > 0 else p["mem"]["peak"], now)
                   + "</div>")
    elif s is not None or series.get("why") not in (None, "no hub sample yet"):
        reason = series.get("why") or "; ".join("%s: %s" % (p["key"], p["why"]) for p in series["periods"])
        out.append(f'<p class="muted small" id="periods">No chart: the history covers no period ({esc(reason)}).</p>')
    out += categories_html(m, s, stale)
    out += builds_html(r.get("builds"))
    out.append('<div class="cols rcols">' + detail_html(s) + drives_html(r.get("drives")) + "</div>")
    out += queue_html(m)
    if "watchers" in m:
        w = watchers_html(m["watchers"])
        out.append('<details class="tech" id="machine-watchers"><summary>Watchers</summary>' + "\n".join(w) + "</details>")
    out += machine_tech_html(m)
    return out


# The usage guard's seven states as the page names them, with their pill: (label, class)
USAGE_STATE = {"NORMAL": ("normal", "p-run"), "WARNING": ("warning", "p-warn"),
               "DRAINING": ("draining: no new agents", "p-stop"),
               "PAUSED_USAGE": ("paused: sessions stopping", "p-stop"),
               "WAITING_RESET": ("suspended: waiting for the reset", "p-wait"),
               "UNKNOWN": ("unknown", "p-nd"), "DISABLED": ("off", "p-idle")}
USAGE_QUIET = ("NORMAL", "DISABLED")   # an account in any other state is on Now's line, one of these only with sessions to resume
USAGE_FRESH = {"fresh": "p-run", "stale": "p-warn", "expired": "p-warn", "none": "p-nd"}


def upct(v):
    return f"{v:g}%"


def usage_ago(age):
    """How long ago a reading was taken; one stamped ahead of the clock says so, never "0s ago"."""
    return f"{ago(age)} ago" if age >= 0 else f"stamped {ago(-age)} ahead of this clock"


def usage_reset(w):
    """A window's reset as text: in how long and when, passed, or unknown."""
    if w["reset_in"] is None:
        return "reset time unknown"
    if w["reset_in"] > 0:
        return f"resets in {ago(w['reset_in'])} ({short_ts(w['resets_at'])} UTC)"
    return f"its reset time passed {ago(-w['reset_in'])} ago ({short_ts(w['resets_at'])} UTC)"


def usage_window_html(w):
    """One window: its label, freshness, reset; a bar filled only by a fresh reading, with the
    limit and its two thresholds marked; the figures. A window that is not fresh shows no figure
    as current: its last reading is named old, with its age, and kept out of "left"."""
    st = w["status"]
    age = f" · last reading {usage_ago(w['age'])}" if w["age"] is not None and st != "fresh" else ""
    fresh = {"fresh": "fresh", "stale": "stale", "expired": "expired", "none": "no reading yet"}[st]
    head = (f'<div class="uwh"><b>{esc(w["label"])}</b><span class="pill {USAGE_FRESH[st]}">{esc(fresh)}</span>'
            f'<span class="muted">{esc(age.lstrip(" ·") if age else "")}</span>'
            f'<span class="muted ur">{esc(usage_reset(w))}</span></div>')
    level = ("" if w["used"] is None or w["limit"] is None else " stop" if w["used"] >= w["limit"]
             else " drain" if w["used"] >= w["stop_at"] else " warn" if w["used"] >= w["warn_at"] else "")
    fill = (f'<i class="uf{level}" style="width:{min(100, max(0, w["used"])):g}%"></i>' if w["used"] is not None else "")
    marks = "".join(f'<b class="mk {cls}" style="left:{min(100, at):g}%" title="{esc(what)} {esc(upct(at))}"></b>'
                    for cls, at, what in (("mk-w", w["warn_at"], "warning at"), ("mk-s", w["stop_at"], "no new agents at"),
                                          ("mk-l", w["limit"], "limit")) if at is not None)
    bar = f'<div class="ubar">{fill}{marks}</div>'
    if w["used"] is not None:
        figs = [f'<b>{esc(upct(w["used"]))} used</b>', esc(f"{upct(w['left'])} of the provider's allowance left")]
        if w["limit"] is not None:
            b = w["before_suspend"]
            figs.append(esc(f"{upct(b)} before the suspend (limit {upct(w['limit'])})") if b > 0 else
                        f'<span class="bad">{esc(f"at or over its limit of {upct(w["limit"])}")}</span>')
        figs.append(esc(f"measured {usage_ago(w['age'])}" if w["age"] is not None else "measured at an unreadable time"))
    else:
        figs = ['<span class="na">' + esc({"stale": "no current figure: the last reading is too old",
                                           "expired": "no current figure: its reset has passed and no newer reading has come",
                                           "none": "no current figure: nothing has been measured"}[st]) + "</span>"]
        if w["last_used"] is not None:
            figs.append(f'<span class="old">{esc(f"old: {upct(w["last_used"])} used at {short_ts(w["last_at"])} UTC")}</span>')
        if w["limit"] is not None:
            figs.append(esc(f"limit {upct(w['limit'])}"))
    if not w["declared"]:
        figs.append(esc("a window the provider does not declare: no limit applies"))
    elif w["limit_unknown"]:
        figs.append(esc("limit unknown: the settings cannot be used"))
    elif w["guard_off"]:
        figs.append(esc("no limit in force: the guard is off"))
    elif w["limit"] is not None:
        figs.append(esc(f"warning at {upct(w['warn_at'])}, no new agents at {upct(w['stop_at'])}"))
    else:
        figs.append(esc("no limit set"))
    return f'<div class="uw">{head}{bar}<div class="ums">{" · ".join(figs)}</div></div>'


def usage_label(a):
    """An account's state in words. A suspension with no reset ahead that it waits for says what it
    does wait for: a resume by hand, or a reading (one that confirms a passed reset, or that shows a
    raised limit or another window)."""
    s = a["suspension"]
    if a["state"] == "WAITING_RESET" and s and len(s["overdue"]) == len(s["waits_for"]):
        return ("suspended: waiting for a resume by hand" if s["ready"] else
                "suspended: reset time passed, waiting for a new reading" if s["overdue"] else
                "suspended: waiting for a new reading")
    return USAGE_STATE.get(a["state"], (a["state"],))[0]


def usage_account_html(a):
    label, cls = usage_label(a), USAGE_STATE.get(a["state"], (a["state"], "p-nd"))[1]
    head = (f'<div class="uah"><b>{esc(a["provider"])}</b><span class="mono">{esc(a["account"])}</span>'
            f'<span class="pill {cls}">{esc(label)}</span><span class="mono">{esc(a["state"])}</span></div>')
    out = [head]
    if a["reason"]:
        out.append(f'<div class="ad">{esc("why: " + a["reason"] + (". Its figures are those of the last reading at the limit" if a["suspension"] else ""))}</div>')
    if a["error"] and not (a["reason"] and (a["error"] in a["reason"] or a["reason"] in a["error"])):   # said once
        out.append(f'<p class="bad small">{esc(a["error"])}</p>')
    facts = [("last measured " + (f"{usage_ago(a['age'])} ({short_ts(a['last_at'])} UTC)" if a["age"] is not None
                                  else short_ts(a["last_at"]))) if a["last_at"] else "never measured"]
    if a["auto_resume"] is not None:
        facts.append("auto-resume on" if a["auto_resume"] else f"auto-resume off: {a['auto_why']}")
    out.append(f'<div class="am">{esc(" · ".join(facts))}</div>')
    s = a["suspension"]
    if s:
        ws = "; ".join(f"{w['label']} {upct(w['used_percent'])} of {upct(w['limit'])}"
                       + (", reset confirmed" if w["confirmed"] else f", its reset time passed ({short_ts(w['resets_at'])} UTC)"
                          if w["passed"] else f", resets {short_ts(w['resets_at'])} UTC"
                          if w["resets_at"] else ", reset time unknown") for w in s["windows"])
        ahead = [x for x in s["waits_for"] if x not in s["overdue"]]
        out.append('<div class="usus"><span class="pill p-stop">suspended</span> '
                   + esc(f"since {short_ts(s['since'])} UTC · at its limit then: {ws} · {s['stopping']} stopping,"
                         f" {s['stopped']} stopped of its sessions"
                         + (f" · waits for the reset of: {', '.join(ahead)}" if ahead else "")
                         + (f" · waiting for a new reading of: {', '.join(s['overdue'])}" if s["overdue"] else "")
                         + (" · ready: only a resume by hand is missing" if s["ready"] else "")) + "</div>")
    r = a["resume"]
    if r:
        f = a["affected"]
        left, gone = (f["sessions"], usage_over(f)) if f and usage_ended(f) else (r["pending"], "")
        out.append(f'<div class="usus"><span class="pill {"p-wait" if left else "p-idle"}">{"resuming" if left else "over"}</span> '
                   + esc(f"the suspension ended ({r['by']}" + (f", {short_ts(r['ended_at'])} UTC" if r["ended_at"] else "")
                         + f"); {left or 'none'} of its sessions still to resume{gone}") + "</div>")
    out += [usage_window_html(w) for w in a["windows"]]
    out += usage_affected_html(a)
    out += usage_history_html(a)
    return f'<div class="panel uacc" id="{esc(a["anchor"])}">' + "".join(out) + "</div>"


def usage_count(f):
    """An affected record's counts as words: sessions in distinct projects, those with none named."""
    n, p = f["sessions"], len(f["projects"])
    out = f"{n} session{'' if n == 1 else 's'}"
    if p:
        out += f" in {p} project{'' if p == 1 else 's'}"
    if f["unknown"]:
        out += f", {f['unknown']} with no project known"
    return out


def usage_over(f):
    """Of the sessions an affected record left to resume, those nobody has to resume any more, as words."""
    return ((f", {f['ended']} ended since" if f["ended"] else "")
            + (f", {f['gone_on']} gone on without it" if f["gone_on"] else ""))


def usage_ended(f):
    """Whether an affected record is what an ended suspension left to resume: nothing holds it now."""
    return all(x["status"] in ("to resume", *USAGE_OVER) for x in f["rows"])


def usage_affects(a):
    """What Now's line says of the sessions of an account: "" when it holds and leaves none."""
    f = a.get("affected")
    if not f or not f["sessions"]:
        return ""
    return f", {usage_count(f)} still to resume" if usage_ended(f) else f", affecting {usage_count(f)}"


USAGE_LIVE = {None: ("not in the registry", "muted"), "active": ("active", "ok"), "paused": ("paused", "warn"),
              "lost": ("lost", "bad"), "ended": ("ended", "muted"), "unreadable": ("its file cannot be read", "warn"),
              "unknown": ("unknown", "warn")}


def usage_affected_html(a):
    """The sessions the suspension holds or left to resume (usage_affected), counted, then folded:
    each with its project, task and lane, what the guard says of it and its state now; those not to be resumed any more last."""
    f = a.get("affected")
    if not f:
        return []
    rows = [(x["id"], x["project"] or "-", x["task"] or "-", x["lane"] or "-", x["status"],
             USAGE_LIVE.get(x["live"], (x["live"], ""))) for x in sorted(f["rows"], key=lambda x: x["status"] in USAGE_OVER)[:USAGE_AFFECTED]]
    return [f'<details class="uaff" id="{esc(a["anchor"])}-affected"><summary>'
            + esc(f"{'Still to resume' if usage_ended(f) else 'Affected'}: {usage_count(f) if f['sessions'] else 'none'}" + (f" ({', '.join(f['projects'][:5])}"
                                                    + (f" and {len(f['projects']) - 5} more" if len(f["projects"]) > 5 else "") + ")"
                                                    if f["projects"] else "")
                  + usage_over(f))
            + "</summary>" + table(("session", "project", "task", "lane", "usage guard", "now"), rows)
            + more(min(len(f["rows"]), USAGE_AFFECTED), len(f["rows"]), "sessions") + "</details>"]


def usage_history_html(a):
    """The suspensions and resumes (usage_history), newest first, folded; how many are not shown."""
    if a.get("history_error"):
        return [f'<p class="bad small">{esc(a["history_error"])}</p>']
    h = a.get("history")
    if not h:
        return []
    rows = [((f"{short_ts(x['at'])} UTC" if x["at"] and TS_RE.fullmatch(x["at"]) else x["at"] or "-"),
             "-" if x["age"] is None else usage_ago(x["age"]), x["what"]) for x in h["rows"]]
    return [f'<details class="uhist" id="{esc(a["anchor"])}-history"><summary>'
            + esc(f"Suspensions and resumes: {h['total']} event{'' if h['total'] == 1 else 's'}, newest first")
            + "</summary>" + table(("when", "ago", "what"), rows)
            + more(len(h["rows"]), h["total"], "events") + "</details>"]


def usage_settings(u):
    """The settings in force as one line."""
    c = u["settings"]
    lim = "; ".join(f"{p} {w} {upct(v)}" for p, w, v in u["limits"])
    return (f"limits: {lim or 'none set'} · warning {c['warning_margin']:g} points below a limit,"
            f" no new agents {c['stop_new_agents_margin']:g} below · auto-resume "
            + (f"on, {c['resume_delay_minutes']:g} min after a reset" if c["auto_resume"] else "off"))


def usage_html(u):
    """Resources' Subscription usage (usage_model): the guard's state (an error when the module or
    the settings cannot be used - never "off" -, off with how to turn it on, or the settings in
    force), then a panel per account. Every time on it is the build's (`now`)."""
    out = ['<h2 id="resources-usage">Subscription usage</h2>']
    if u["error"]:
        out.append(f'<p class="bad small">{esc(u["error"])}</p>')
    elif u["off"]:
        why = "usage_guard.enabled was never set" if u["off"] == "never set" else "usage_guard.enabled is false"
        out.append(f'<p><span class="pill p-idle">off</span> '
                   + esc(f"The usage guard is off ({why}); {USAGE_OFF_HINT[u['off']]}."
                         + (" An account's gate below holds as it was written until its next reading."
                            if any(a["state"] != "DISABLED" for a in u["accounts"]) else "")) + "</p>")
    elif u["settings"] is not None:
        out.append(f'<p class="small muted">{esc(usage_settings(u))}</p>')
    if not u["accounts"]:
        if u["settings"] is not None and not u["off"]:
            out.append(nodata("on, and no account has published a reading yet"))
        return out
    out.append('<div class="uaccs">' + "".join(usage_account_html(a) for a in u["accounts"]) + "</div>")
    return out


def usage_line(u):
    """Now's line when the guard needs a look: the settings cannot be used, or an account is in
    a state other than NORMAL or DISABLED, with the sessions it affects counted, or in one of these
    with sessions still to resume (nothing holds them, and they sleep until resumed); else nothing."""
    hot = [a for a in u["accounts"] if a["state"] not in USAGE_QUIET or usage_affects(a)]
    if not hot and not u["config_error"]:
        return []
    parts = [f"{a['provider']} {a['account']}: {usage_label(a)}{usage_affects(a)}" for a in hot]
    if u["config_error"]:
        parts.insert(0, "the usage guard's settings cannot be used")
    worst = "p-stop" if any(a["state"] in ("DRAINING", "PAUSED_USAGE", "WAITING_RESET") for a in hot) or u["config_error"] else (
        "p-warn" if any(a["state"] not in USAGE_QUIET for a in hot) else "p-wait")
    return [f'<div class="uline" id="usage-line"><span class="pill {worst}">Subscription limits</span> <span>{esc("; ".join(parts))}</span> '
            + go("Open Resources", "resources-usage", "resources") + "</div>"]


def categories_html(m, s, stale):
    """Machine total against Lipok's own overhead, and the processes by category (the sample's
    categories block): processes, memory (private working set), commit and CPU - "not measured"
    where the block has no CPU, "partial" where it covers fewer processes than the category has."""
    cat = (m.get("resources") or {}).get("categories")
    if s is None or not cat:
        return []
    head = ['<h2 id="categories">Machine and Lipok</h2>']
    if stale:
        head.append(f'<p class="small"><span class="pill p-warn">stale</span> <span class="muted">from the sample at {esc(text(s.get("t")))}</span></p>')
    if "na" in cat:
        return head + [nodata(f"Processes by category: {NA} ({cat['na']})")]
    mem, cpu, com = sec(s, "memory"), sec(s, "cpu"), sec(s, "commit")
    tot, av = mem.get("physical_total"), mem.get("physical_available")
    in_use = tot - av if num(tot) and num(av) else None

    def mb_(v):
        return f"{v / 1024 ** 2:.0f} MB" if num(v) else NA

    def cpu_cell(g):
        if g["cpu"] is None:
            return ("not measured", "muted")
        if g["cpu_rows"] is not None and g["count"] is not None and g["cpu_rows"] < g["count"]:
            return (f"{g['cpu']:.1f}% (partial: {g['cpu_rows']} of {g['count']} processes)", "warn")
        return (f"{g['cpu']:.1f}%", "")
    rows = [(g["label"], g["count"] if g["count"] is not None else NA, mb_(g["mem"]), mb_(g["commit"]), cpu_cell(g))
            for g in cat["rows"] if g["count"]]
    empty = [g["label"] for g in cat["rows"] if g["count"] == 0]
    lip = cat.get("lipok")
    if lip is not None:
        rows.append((Raw("<b>Lipok overhead</b>"),
                     lip["count"] if lip["count"] is not None else NA, mb_(lip["mem"]), mb_(lip["commit"]), cpu_cell(lip)))
    rows.append((Raw("<b>Machine total</b>"),
                 cat["count"] if cat["count"] is not None else NA,
                 mb_(in_use), mb_(com.get("total")),
                 (f"{cpu['percent']:.1f}%", "") if num(cpu.get("percent")) else ("not measured", "muted")))
    share = []
    if lip is not None and num(lip["mem"]) and num(in_use) and in_use > 0:
        share.append(f"memory {lip['mem'] / in_use:.1%} of what is in use")
    if lip is not None and lip["cpu"] is not None and num(cpu.get("percent")):
        share.append(f"CPU {lip['cpu']:.1f}% of {cpu['percent']:.1f}%")
    out = head + ['<div class="panel" id="cat-table">'
                  + (f'<p class="small">Lipok\'s share of the machine: {esc(" · ".join(share))}</p>' if share else "")
                  + table(["processes by category", "processes", "memory (private WS)", "commit", "CPU"], rows)
                  + '<p class="muted small">Lipok overhead: its watchers, dashboard and hub. Machine total: memory is the'
                    ' physical memory in use, commit the system\'s commit charge, CPU all cores.'
                  + (f' No process in: {esc(", ".join(empty))}.' if empty else "") + "</p>"
                  + "".join(f'<p class="muted small">{esc(n)}</p>' for n in cat.get("notes", []))
                  + "</div>"]
    return out


def builds_html(builds):
    """The hub's builds by project (builds_model): left out when there is none."""
    if not builds or not isinstance(builds, list):
        return [] if not isinstance(builds, dict) else [nodata(f"Builds by project: {NA} ({builds['na']})")]
    nr = "not recorded"

    def dur(v):
        return ago(v) if num(v) else nr
    rows = [(b["repo"], b["running"], b["queued"], b["runs"], (b["failed"], "bad") if b["failed"] else 0,
             dur(b["build_s"]), f"{b['cpu_s']:.0f} s" if num(b["cpu_s"]) else nr,
             f"{gbs(b['peak_ws'])} GB" if num(b["peak_ws"]) else nr,
             f"{gbs(b['running_ws'])} GB" if num(b["running_ws"]) else (nr if b["running"] else "-"))
            for b in builds]
    return ['<h2 id="builds">Builds by project</h2>', '<div class="panel" id="builds-table">'
            + table(["project", "running", "queued", "runs (24h)", "failed (24h)", "build time (24h)",
                     "CPU time (24h)", "peak WS (24h)", "running WS so far"], rows) + "</div>"]


def detail_html(s):
    """Memory detail from the newest sample: commit against its limit, its peak since boot, the
    pagefile and paging; left out without a sample."""
    if s is None:
        return ""
    com, pf, pg = sec(s, "commit"), sec(s, "pagefile"), sec(s, "paging")
    kv = []
    lim, tot = com.get("limit"), com.get("total")
    if num(tot):
        kv.append(("Commit", f"{gb(tot)} of {gb(lim)} GB" + (f" ({tot / lim:.0%})" if num(lim) and lim > 0 else "")
                   if num(lim) else f"{gb(tot)} GB (limit {NA})"))
    if num(com.get("peak")):
        kv.append(("Commit peak since boot", f"{gb(com['peak'])} GB"))
    if num(pf.get("used")) and num(pf.get("total")):
        kv.append(("Pagefile", f"{gb(pf['used'])} of {gb(pf['total'])} GB"))
    if num(pg.get("pages_per_s")):
        kv.append(("Paging", f"{pg['pages_per_s']} pages/s"))
    if not kv:
        kv.append(("Commit", f"{NA} (not in the sample)"))
    return ('<div class="box" id="memdetail"><b>Memory detail</b><div class="kv">'
            + "".join(f"<span>{esc(k)}</span><b>{esc(v)}</b>" for k, v in kv) + "</div></div>")


def drives_html(d):
    """Free space per drive (drives_model), the one under LIPOK_HOME marked; a drive with less than
    a tenth free marked low."""
    if not isinstance(d, dict):
        return ""
    if "na" in d:
        return '<div class="box" id="disks"><b>Disks · free</b>' + nodata(f"{NA} ({d['na']})") + "</div>"
    rows = []
    for x in d["rows"]:
        if x["free"] is None:
            val, cls, note = NA, "muted", x["why"]
        else:
            low = bool(x["total"]) and x["free"] < x["total"] / 10
            val, cls = f"{gbs(x['free'])} GB free of {gbs(x['total'])} GB", "bad" if low else ""
            note = "almost full" if low else ""
        tag = ' <span class="tag">Lipok home</span>' if x["home"] else ""
        rows.append(f'<div class="dk"><span class="mono">{esc(x["name"])}</span>{tag}<span class="muted">{esc(note)}</span>'
                    f'<span class="{cls}">{esc(val)}</span></div>')
    return '<div class="box" id="disks"><b>Disks · free</b>' + "".join(rows) + "</div>"


def queue_html(m):
    """The build queue and the limits, one line: the hub's running, queued and reserved builds and
    its Docker and WSL jobs with their memory limits (machine_figures); left out without hub data."""
    f = m["figures"]
    b = f["builds"]
    if "na" in b:
        return []
    parts = ([f"{b['running']} running", f"{b['queued']} queued"] + ([f"{b['reserved']} reserved"] if b["reserved"] else [])
             if b["running"] or b["queued"] or b["reserved"] else ["nothing running or queued"])
    lim = []
    for k, name in (("docker", "Docker"), ("wsl", "WSL")):
        x = f[k]
        if "na" not in x and x["jobs"]:
            lim.append(f"{name}: {x['jobs']} hub job{'s' if x['jobs'] != 1 else ''}, limits "
                       + (f"{gb(x['memory_limit_bytes'])} GB" if x["memory_limit_bytes"] is not None else NA)
                       + f", own use {NA}")
    return ['<div class="panel small" id="queue"><b>Build queue</b> '
            + esc(" · ".join(parts)) + (" · " + esc(" · ".join(lim)) if lim else " · no Docker or WSL job") + "</div>"]


def machine_tech_html(m):
    """The hub's running jobs, reservations and queue, folded under "Hub jobs and queue"."""
    if m["empty"]:
        return [nodata(f"no hub data: {m['why']}")]
    v, s = m["view"], m["sample"]
    tech = []
    if s is not None:
        com = sec(s, "commit")
        lim, tot = com.get("limit"), com.get("total")
        pct = (f"{tot / lim:.0%}" if isinstance(tot, (int, float)) and isinstance(lim, (int, float))
               and lim > 0 else "-")
        tech.append('<div class="stats">'
                    f"<span>sample <b>{esc(text(s.get('t')))}</b></span>"
                    f"<span>commit <b>{esc(gb(tot))}</b> of {esc(gb(lim))} GB ({esc(pct)})</span></div>")
    tech.append("<h4>Running jobs and reservations</h4>")
    rows = []
    for e in v["running"]:
        if e.get("unreadable"):
            rows.append((text(e.get("job")), "", "", "", ("unreadable", "bad"), ""))
            continue
        rows.append((text(e.get("job")), text(e.get("repo")), text(e.get("job_name")),
                     text(e.get("class")), "admitted" if e.get("admitted") else "record-only",
                     text(e.get("started"))))
    for e in v["reservations"]:
        rows.append((text(e.get("job")), text(e.get("repo")), text(e.get("holder")),
                     text(e.get("class")), ("reservation, stale", "warn") if e.get("stale")
                     else "reservation", text(e.get("started"))))
    tech.append(table(["job", "repo", "job / holder", "class", "kind", "started"], rows[:ROWS])
                + more(min(len(rows), ROWS), len(rows), "entries") if rows
                else nodata("no running job and no reservation"))
    tech.append("<h4>Queue</h4>")
    q = v["queue"]
    tech.append(table(["#", "job", "repo", "job", "class", "priority", "waited", "reason"],
                      [(i, text(e.get("job")), text(e.get("repo")), text(e.get("job_name")),
                        text(e.get("class")), text(e.get("priority")) or "none",
                        ago(e.get("waited_s")), text(e.get("reason")))
                       for i, e in enumerate(q[:ROWS], 1)]) + more(min(len(q), ROWS), len(q), "waiters")
                if q else nodata("nobody waits"))
    return ['<details class="tech" id="machine-tech"><summary>Hub jobs and queue</summary>'
            + "".join(tech) + "</details>"]


SESSION_GROUPS = (("active", "Active"), ("paused", "Paused (its lane's state says paused: yes)"),
                  ("lost", "Lost (stale past the threshold)"), ("ended", "Ended"))


def session_cell(s, where):
    """A session in the Agents view's list: its short id (a link to its entry in its task's view, when
    the page has one) and the whole one behind "ID"."""
    if not SID_RE.fullmatch(s["id"]) or s["href"] not in where:
        return sid(s["id"]) if s["href"] not in where else Raw(go(esc(s["id"]), s["href"], where[s["href"]]))
    return Raw(f'{go(sid(s["id"], False), s["href"], where[s["href"]])}<details class="sid" id="{esc(text_id("sid", "list", s["id"]))}">'
               f'<summary>ID</summary>\x05{s["id"]}\x03</details>')


def sessions_html(rec, where=None):
    """The Agents view's sessions, by group (SESSION_GROUPS); a session's link goes to its entry
    in its task's view (the technical details), the view `where` (anchor -> view key) gives; a
    session with no entry on the page (none, or past its task's ROWS) is plain text."""
    where = where or {}
    out = ['<h2 id="sessions">Sessions</h2>',
           f'<p class="muted">stale after {esc(rec["stale_min"])} minutes without a sign of life;'
           " a link opens the session in its task</p>"]
    ss = rec["sessions"]
    if not ss:
        out.append(nodata("no session"))
    for view, title in SESSION_GROUPS:
        group = [s for s in ss if s["view"] == view]
        if not group:
            continue
        rows = table(["state", "session", "role", "project", "task", "lane", "last seen"],
                     [((s["state"], STATUS_CSS.get(s["state"], "")), session_cell(s, where),
                       s["role"], s["project"], s["task"] or "-", s["lane"] or "-",
                       f"{ago(s['age'])} ago ({s['last_seen']})" if s["age"] is not None
                       else f"? ({s['last_seen']})")
                      for s in group[:ROWS]]) + more(min(len(group), ROWS), len(group), "sessions")
        head = f'{esc(title)} <b>{esc(len(group))}</b>'
        out.append(f'<details class="group" id="sessions-{view}"{OPEN if view != "ended" else ""}>'
                   f'<summary>{head}</summary><div class="feed ses">{rows}</div></details>')
    if rec["skipped"]:
        out.append('<ul class="notes">' + "".join(
            f"<li>skipped {esc(s['file'])}: {esc(s['why'])}</li>" for s in rec["skipped"][:ROWS])
            + "</ul>")
    return out


# The pill of each "Needs you" kind: its word and colour (the mockup's: stopped red, waiting amber,
# idle grey).
NEED_PILL = {"DECISION": ("decision", "p-warn"), "BLOCKED": ("blocked", "p-stop"),
             "stall": ("stalled", "p-warn"), "lost session": ("lost", "p-stop"),
             "finished": ("finished", "p-idle"), "idle": ("idle", "p-idle"),
             "abandoned": ("abandoned", "p-stop")}


def since_text(x):
    """" · since <how long> ago" of a "Needs you" entry, or its stamp when its age is unknown."""
    return f" · since {ago(x['age'])} ago" if x["age"] is not None else (f" · since {x['at']}" if x["at"] else "")


def need_html(x, where, task_href):
    """One entry of Inbox: what happened and since when, and the answer it waits for; a lost
    session's entry also links to the session (its href, when it is not the task's)."""
    href = x.get("href")
    to = (". " + go("Open the session", href, where[href] if where.get(href) != "inbox" else None)
          if href and href != task_href and href in where else "")
    return (f'<div class="need"><div class="why">{glyph_word(x["kind"])}{esc(x["what"] + since_text(x))}{to}</div>'
            f'<div class="act">{esc(x["answer"])}</div></div>')


def glyph_word(kind):
    word, pill_ = NEED_PILL.get(kind, (kind, "p-idle"))
    return f'<span class="pill {pill_}">{esc(word[:1].upper() + word[1:])}</span> '


def roles_html(t):
    if not t["roles"]:
        return [nodata("no Manager in task.json, no lane and no executor report")]
    return [table(["role", "who", "state", "current action", "since", "PR", "checks"],
                  [(r["role"], r["who"], (r["state"], STATUS_CSS.get(r["state"], "")), r["action"],
                    f"{ago(r['age'])} ago" if r["age"] is not None else (r["at"] or "-"),
                    r["pr"] or "-", r["checks"] or "-") for r in t["roles"][:ROWS]])
            + more(min(len(t["roles"]), ROWS), len(t["roles"]), "rows")]


OPEN = ' open=""'
LONG_TEXT = 160         # a text from a file longer than this is folded (long_text)
LONG_CUT = 120          # the characters of a folded text its summary shows
SAMPLE_STALE_S = 600    # a machine sample older than this is stale (the sidebar, Resources): "awaiting telemetry"
RECENT_ROWS = 8         # events in a task view's "Recent events"
ITEM_ATTEMPT_ROWS = 10  # an item's attempt rows shown in its plan row (the newest; the model keeps ATTEMPT_ROWS)


def text_id(*parts):
    """A <details> id from what it shows (`parts`, the last the text itself): the place and task
    parts through anchor, the text as h<12 hex of its HMAC-SHA256 under ANCHOR_KEY> - the same
    text gives the same id within one process (the served page's updates), and neither the text
    nor a plain hash of it reaches the page."""
    *head, body = parts
    h = hmac.new(ANCHOR_KEY, str(body).encode("utf-8", "replace"), hashlib.sha256).hexdigest()[:12]
    return anchor(*head, "h" + h)


class Ids:
    """The ids long_text gives on one page: a second text with the same id gets -2, -3 ... (two
    equal events in one table), in the order the page shows them."""
    def __init__(self):
        self.seen = {}

    def __call__(self, ident):
        n = self.seen.get(ident, 0) + 1
        self.seen[ident] = n
        return ident if n == 1 else f"{ident}-{n}"


def long_text(s, ident, ids):
    """A text from a file as HTML: escaped as it is when it has at most LONG_TEXT characters, else
    folded - a <details class="lt"> (id `ident()`, made unique on the page by `ids`; built only
    for a folded text) whose summary shows its first LONG_CUT characters and whose body the whole. The text is redacted before it
    is cut, so a cut never leaves part of a secret that the whole would have hidden."""
    s = "" if s is None else clean(str(s).encode("utf-8", "replace").decode("utf-8"))
    if len(s) <= LONG_TEXT:
        return esc(s)
    return (f'<details class="lt" id="{esc(ids(ident()))}"><summary>{esc(s[:LONG_CUT].rstrip())}…</summary>'
            f'<div class="full">{esc(s)}</div></details>')


STATE_CSS = {"Running": "ok", "Waiting for CI": "c1", "Waiting for resources": "c1",
             "Waiting for review": "c1", "Idle": "muted", "Blocked": "bad", "Stale": "warn",
             "Stalled": "bad", "Ready to close": "c1",
             "Completed": "ok", "Unknown": "muted"}
# The pill of a task or lane state, the seven the user tells apart each in its own colour: Running
# green, Waiting (for CI, resources or the merge) blue, Blocked red, Stalled amber, Idle grey,
# Ready to close violet (it waits on the user), Completed grey on the panel; a stale lane red, an
# unknown one grey.
STATE_PILL = {"Running": "p-run", "Waiting for CI": "p-wait", "Waiting for resources": "p-wait",
              "Waiting for review": "p-wait", "Idle": "p-idle", "Blocked": "p-stop", "Stale": "p-stop",
              "Stalled": "p-warn", "Ready to close": "p-close",
              "Completed": "p-done", "Unknown": "p-idle"}
# A plan item's mark in the tree: merged, in hand (handed out, working, ready), waiting on the
# user (decision, blocked), dropped; anything else (pending) not started.
MARK = {"merged": ("x", "✓"), "handed_out": ("w", "●"), "working": ("w", "●"), "ready": ("w", "●"),
        "decision": ("s", "!"), "blocked": ("s", "!"), "dropped": ("o", "–")}


def link(url, label):
    """A link out of the page (a PR on GitHub): no referrer is sent."""
    return f'<a href="{esc(url)}" rel="noreferrer">{esc(label)}</a>'


def project_name(p):
    """A project as the page names it: the repository's name (OWNER/NAME's NAME) a task.json of
    it gives, else its folder."""
    return project_repo(p).split("/", 1)[1] if project_repo(p) else p["folder"]


def project_repo(p):
    """The OWNER/NAME a task.json of the project gives, else None."""
    return next((t["repo"] for t in p["tasks"] if t["repo"] and REPO_RE.fullmatch(t["repo"])), None)


def pill(state, extra=""):
    return f'<span class="pill {STATE_PILL.get(state, "p-idle")}">{esc(state + extra)}</span>'


def stale_note(t):
    """" · n lanes stale" when a lane of the task is Stale and the task's own state, which a
    Blocked or Running lane outranks, says otherwise; else ""."""
    n = sum(c["state"] == "Stale" for c in t["chips"])
    if not n or t["state"] == "Stale":
        return ""
    return f" · {n} lane{'s' if n > 1 else ''} stale"


def pct(done, total):
    return max(0, min(100, round(100 * done / total))) if total else 0


def minibar(done, total, label):
    """A small bar of spans (it goes inside a label or a summary): done of total, `label` beside it."""
    return (f'<span class="mb"><span class="bar"><i style="width:{pct(done, total)}%"></i></span>'
            f'<span class="pt">{esc(label)}</span></span>')


def chip_html(c):
    """A lane chip: lane, chunk, its PR (a link), the stage it is at and the lane's state."""
    bits = [f"<b>Lane {esc(c['lane'])}</b>"]
    if c["chunk"]:
        bits.append(esc(c["chunk"]))
    if c["pr"] is not None:
        bits.append(link(c["pr_url"], f"PR #{c['pr']}") if c["pr_url"] else esc(f"PR #{c['pr']}"))
    bits.append(esc(c["stage"]))
    bits.append(f'<span class="sc {STATE_PILL.get(c["state"], "p-idle")}">{esc(c["state"])}</span>')
    return '<span class="lane0">' + " · ".join(bits) + "</span>"


def span_s(v):
    """Seconds as the page writes a duration (ago's units), or "-" when not a number."""
    return ago(v) if num(v) else "-"


def item_durations_html(d):
    """A plan item's durations (its node's "durations", durations_model's): working, waiting for
    the merge, and its attempt rows - per item, each start or resume of an executor on it, oldest
    first: the last ITEM_ATTEMPT_ROWS shown, of the last ATTEMPT_ROWS the model keeps of
    attempts_total, the cut said."""
    if not d["attempts_total"] and not d["working_s"] and not d["waiting_merge_s"] and not d["waiting_open"]:
        return '<p class="muted small">no executor attempt of this item in the log</p>'
    line = (f'working {span_s(d["working_s"])}' + (" (an attempt runs)" if d["open"] else "")
            + (f' · waiting for the merge {span_s(d["waiting_merge_s"])}' + (" (it waits)" if d["waiting_open"] else "")
               if d["waiting_merge_s"] or d["waiting_open"] else "")
            + f' · attempt rows of this item {d["attempts_total"]}')
    rows = [(a["attempt"] if a["attempt"] is not None else "?", a["started"] or "-",
             "running" if a["open"] else (a["ended"] or "-"), a["end_event"] or ("-" if not a["open"] else "running"),
             span_s(a["working_s"]), "yes" if a["resumed"] else "no") for a in d["attempts"][-ITEM_ATTEMPT_ROWS:]]
    cut = (f'<p class="muted small">the last {esc(len(rows))} of {esc(d["attempts_total"])} rows shown'
           + (f"; the model keeps an item's last ATTEMPT_ROWS = {ATTEMPT_ROWS}" if d["attempts_total"] > ATTEMPT_ROWS else "")
           + "</p>" if d["attempts_total"] > len(rows) else "")
    return (f'<p class="muted small">{esc(line)} <span class="muted">(a row: an executor started on the item,'
            " or resumed after a block or a decision)</span></p>"
            + (table(["attempt", "started", "ended", "ended by", "working", "resumed"], rows) if rows else "") + cut)


ITEM_WORD = {"pending": "To do", "handed_out": "Handed out", "working": "Running", "ready": "Ready", "blocked": "Blocked",
             "decision": "Awaiting decision", "dropped": "Dropped"}


def tree_view_html(t, items, ids):
    """A task view's plan: every item (at most ITEM_ROWS, in tree order) a <details class="item">
    (id anchor("i", folder, task, item id)) nested in its parent's. Its summary: its mark, id and
    title (the first LONG_CUT characters of a title longer than LONG_TEXT; the whole in its body),
    "added during the run", the deps not merged yet, its PR (a link), for an item with sub-items
    how many of them are merged (of the live ones below it, at any depth) with a bar, its working
    time and its status. Its body: the whole title when cut, its deps (those not merged yet named),
    chunk, lane, owner, sha and last checks, its durations (item_durations_html) and its own events
    (ITEM_EVENTS, newest first, long text folded), folded too (a closed <details>, id the item's
    anchor and -ev). An item opens by itself when one of its
    sub-items is not merged or dropped; that default is its data-o ("1" open, "0" closed), so the
    served page's swap keeps the reader's choice only while the default stays (LIVE_JS)."""
    by_id = {text(i.get("id")) or "?": i for i in items}
    out, depths = ['<div class="tree">'], []
    for node in t["tree"][:ITEM_ROWS]:
        while depths and depths[-1] >= node["depth"]:
            depths.pop()
            out.append("</div></details>")
        i, k, st_ = by_id.get(node["id"], {}), node["id"], node["status"] or "?"
        m, ch = MARK.get(node["status"], ("o", "○"))
        title = clean(text(node["title"]) or "")   # before the cut: a cut never leaves part of a secret
        name = re.split(r" (?:—|–|--) ", title)[0] if len(title) > 90 else title
        name = cut_text(name, LONG_CUT)
        cut = name != title
        cls = " cur" if node["status"] in ACTIVE else " drop" if node["status"] == "dropped" else ""
        d = node["durations"]
        right = ([link(node["pr_url"], f"#{node['pr']}") if node["pr_url"] else esc(f"#{node['pr']}")]
                 if node["pr"] is not None else [])
        if not node["leaf"]:
            right.append(minibar(node["merged"], node["live"], f'{node["merged"]} of {node["live"]}'))
        if d is not None and d["working_s"]:
            right.append(f'<span class="muted">{esc(span_s(d["working_s"]))}</span>')
        if st_ != "merged" and (node["leaf"] or st_ in ("blocked", "decision", "dropped")):
            right.append(f'<span class="{esc(STATUS_CSS.get(st_, ""))}">{esc(ITEM_WORD.get(st_, st_))}</span>')
        out.append(f'<details class="item{cls}" id="{esc(anchor("i", t["folder"], t["id"], k))}"'
                   f' data-o="{1 if node["open"] else 0}"{OPEN if node["open"] else ""}><summary><span class="m {m}">{ch}</span>'
                   f'<span class="iid">{esc(k)}</span><span class="it">'
                   + esc(name)
                   + (' <span class="tag">added during the run</span>' if node["added"] else "")
                   + (f' <span class="dep">after {esc(", ".join(node["open_deps"]))}</span>' if node["open_deps"] else "")
                   + f'</span><span class="r">{"".join(right)}</span></summary><div class="ib">')
        if cut:
            out.append(f'<p class="full">{esc(title)}</p>')
        if node["deps"]:
            out.append(f'<p class="muted small">deps {esc(", ".join(node["deps"]))}'
                       + (f'; not merged yet: {esc(", ".join(node["open_deps"]))}' if node["open_deps"] else "; all merged")
                       + "</p>")
        bits = [x for x in (text(i.get("chunk")) and f"chunk {text(i.get('chunk'))}",
                            text(i.get("lane")) and f"lane {text(i.get('lane'))}",
                            text(i.get("owner")) and f"owner {text(i.get('owner'))}",
                            text(i.get("sha")) and f"sha {text(i.get('sha'))}",
                            t["checks"].get(k)) if x]
        if bits:
            out.append(f'<p class="muted small">{esc(" · ".join(bits))}</p>')
        if d is not None:
            out.append(item_durations_html(d))
        total, evs = t["item_events"].get(k, (0, []))
        if evs:   # technical detail: folded, its open state kept by its id (LIVE_JS)
            out.append(f'<details class="tech" id="{esc(anchor("i", t["folder"], t["id"], k))}-ev"><summary>events of this item'
                       f' <span class="muted">{esc(total)}</span></summary>')
            out.append(table(["when", "event", "session", "what"],
                             [(e["ts"], e["event"], e["session"] or "-",
                               Raw(long_text(e["what"], lambda e=e: text_id("ie", t["folder"], t["id"], k, e["ts"], e["event"], e["what"]), ids)))
                              for e in evs]) + more(len(evs), total, "events") + "</details>")
        elif d is None and not bits and not node["deps"] and not cut:
            out.append('<p class="muted small">no event of this item in the log</p>')
        depths.append(node["depth"])
    return out + ["</div></details>"] * len(depths) + ["</div>"]


def plan_counts(nodes):
    """The plan's items by mark: merged, active (handed out, working, ready, blocked, decision),
    pending (anything else), dropped."""
    c = {"merged": 0, "active": 0, "pending": 0, "dropped": 0}
    for n in nodes:
        c["merged" if n["status"] == "merged" else "active" if n["status"] in ACTIVE
          else "dropped" if n["status"] == "dropped" else "pending"] += 1
    return c


def durations_html(t):
    """The task's durations (t["durations"], durations_model's): its first and last record with a
    time, the working time of its executors' attempts and the time its PRs waited for the merge
    (each its items' sums), the status events left out for their time; and the durations of items
    the log names that are not in the plan."""
    d = t.get("durations")
    if d is None:
        return [nodata("no record of the task in the log has a time")]
    def edge(e):
        return f'{e["ts"]} ({e["event"] or "?"})' if e else "-"
    a, b = (parse_ts(None, e["ts"]) if e else None for e in (d["first_event"], d["last_event"]))
    out = ['<div class="kv">'
           f'<span>first event</span><b>{esc(edge(d["first_event"]))}</b>'
           f'<span>last event</span><b>{esc(edge(d["last_event"]))}</b>'
           + (f'<span>span</span><b>{esc(span_s(b - a))}</b>' if a is not None and b is not None and b >= a else "")
           + f'<span>executors working</span><b>{esc(span_s(d["working_s"]))}</b>'
           f'<span>PRs waiting for the merge</span><b>{esc(span_s(d["waiting_merge_s"]))}</b></div>']
    if d["bad_ts"]:
        out.append(f'<p class="muted small">{esc(d["bad_ts"])} status events with no usable time left out</p>')
    known = {n["id"] for n in t["tree"]}
    loose = sorted((k, v) for k, v in (t.get("item_durations") or {}).items() if k not in known)
    if loose:
        out.append('<p class="muted small">items the log names that are not in the plan: '
                   + esc(", ".join(f"{k} working {span_s(v['working_s'])}" for k, v in loose[:ROWS])) + "</p>")
    return out


def attempts_html(t):
    """The task's executor attempts (t["attempts"]): per task, each chunk report's header first,
    then the item.started events, newest first - not the plan items' attempt rows (those are per
    item, in the tree); attempts_total counts the reports and the item.started events, and the
    rows shown are cut at ATTEMPT_ROWS."""
    total, rows = t["attempts_total"], t["attempts"]
    repo = t["repo"] if t["repo"] and REPO_RE.fullmatch(t["repo"]) else None
    head = (f'<h3 id="{esc(t["anchor"])}-attempts">Executor attempts <span class="muted">{esc(total)} on this task:'
            " chunk reports and item.started events (per task; an item's own attempt rows are in its plan row)</span></h3>")
    if not rows:
        return [head, nodata("no chunk report and no item.started event")]
    cut = (f'<p class="muted small">{esc(len(rows))} of {esc(total)} shown: the reports, then the newest'
           f" item.started, cut at ATTEMPT_ROWS = {ATTEMPT_ROWS}</p>" if total > len(rows) else "")
    return [head, table(["source", "chunk", "item", "attempt", "status", "PR", "branch", "head",
                         "when", "session", "checks"],
                        [(a["source"], a["chunk"] or "-", a["item"], a["attempt"] or "?",
                          a["status"] or "?",
                          ("<url>", f"#{a['pr']}", pr_url(repo, a["pr"])) if a["pr"] else "-", a["branch"] or "-",
                          a["head"] or "-", a["when"] or "-", a["session"] or "-",
                          report_checks(a) or "-") for a in rows]) + cut]


def history_html(t, ids, rows, place):
    """Events of the task (event_row's), as a table: when, event, session, role, what (long text
    folded; `place` the ids' prefix)."""
    return table(["when", "event", "session", "role", "what"],
                 [(e["ts"], e["event"], e["session"] or "-", e["role"] or "-",
                   Raw(long_text(e["what"], lambda e=e: text_id(place, t["folder"], t["id"], e["ts"], e["event"], e["what"]), ids)))
                  for e in rows])
def who_html(t, ids):
    """"Who is working" in a task's view: t["agents"] (agents_model), the nodes the Agents view
    shows (agent_html: the same state, wait and words) - the Manager, the workers, their executors
    and the executors on no lane, then the task's Unified Watcher records, apart. `ids` are the
    task view's (its folded texts get ids of their own, never the Agents view's)."""
    a = t.get("agents")
    if a is None or (a.get("watchers_why") or "").startswith("cannot be told"):   # no model, or agents_model failed
        why = nodata(f"{NA} ({a['watchers_why'] if a else 'no agents model'})")
        return (['<div class="who"><h3>Who is working</h3>']
                + [x for h in ("Manager", "Workers", "Executors", "Unified Watcher") for x in (f"<h4>{h}</h4>", why)]
                + ["</div>"])
    workers = a.get("workers") or []
    executors = [e for w in workers for e in w.get("executors") or []] + list(a.get("loose") or [])

    def nodes(xs):
        return ['<div class="ag0">' + agent_html(t, x, ids, "tw") + "</div>" for x in xs[:ROWS]]
    out = ['<div class="who"><h3>Who is working</h3>', "<h4>Manager</h4>"]
    out += nodes([a["manager"]] if a.get("manager") else []) or [nodata("task.json names no Manager")]
    out.append("<h4>Workers</h4>")
    out += nodes(workers) or [nodata("no lane names a worker")]
    out.append("<h4>Executors</h4>")
    out += nodes(executors) or [nodata("no lane holds an item")]
    out.append("<h4>Unified Watcher</h4>")
    w = a.get("watchers")
    if w is None:
        out.append(nodata(f"{NA} ({a.get('watchers_why') or 'not read'})"))
    elif not w:
        out.append(nodata("no watcher in the registry for this task"))
    for x in (w or [])[:ROWS]:
        out.append(f'<div class="agent"><b>Watcher</b> · {esc(x["id"])}'
                   f' <span class="sc {WATCHER_PILL.get(x["state"], "p-idle")}">{esc(x["state"])}</span>'
                   '<div class="r">' + esc(" · ".join(v for v in (
                       x["session"] and f"for {x['session']}",
                       f"RSS {gb(x['rss_bytes'])} GB" if x["rss_bytes"] is not None else "RSS " + NA,
                       f"CPU {x['cpu_s']} s" if x["cpu_s"] is not None else "CPU " + NA,
                       f"last tick {x['last_tick']}" if x["last_tick"] else "") if v)) + "</div></div>")
    return out + ["</div>"]


def tech_html(t):
    """A task's technical details, folded at the end of its view: its status line, state and the
    rule that gave it, progress, the lanes with the rule of each, the plan's counts per status,
    roles, active and merged items, lanes and chunks, the task's sessions and their events; last,
    folded again, where the plan came from, the log's counts and the stall rule. (The plan tree,
    the executor attempts and the history are the view's own.)"""
    out = [f'<p class="muted">status {esc(t["status"] or "-")}, created {esc(t["created"] or "-")}'
           + (f', repo {esc(t["repo"])}' if t["repo"] else "") + "</p>",
           f'<p class="board"><b>state</b> <span class="{esc(STATE_CSS.get(t["state"], ""))}">{esc(t["state"])}</span>'
           f' <span class="muted">({esc(t["why"])})</span></p>']
    pg = t["progress"]
    out.append("<p>progress " + (f'<b>{esc(pg["done"])} of {esc(pg["total"])}</b> <span class="muted">('
                                 f'{esc(pg["source"])}, dropped {esc(pg["dropped"])} left out)</span>'
                                 if pg else f"<b>{NA}</b>") + "</p>")
    if t["chips"]:
        out.append(table(["lane", "chunk", "PR", "stage", "state", "why"],
                         [(c["lane"], c["chunk"] or "-",
                           ("<url>", f"#{c['pr']}", c["pr_url"]) if c["pr"] is not None else "-",
                           c["stage"], (c["state"], STATE_CSS.get(c["state"], "")), c["why"])
                          for c in t["chips"][:ROWS]]))
    p, s = t["plan"], t["stats"]
    tech = [f'<p class="muted">stall rule {esc(t["rule"][0])} h, {esc(t["rule"][1])} attempts'
            f' ({esc(t["rule"][2])})</p>']
    if not t["has_state"]:
        out.append(nodata("no plan.json and no events.jsonl: a task from before the state engine;"
                          " its lanes and chunks are below"))
    else:
        tech.append(f'<p class="muted">plan: {esc(t["source"])}</p>')
        if s is not None:
            tech.append('<p class="muted">log: ' + ", ".join(
                f"{k} {esc(s.get(k))}" for k in ("lines", "records", "torn", "glued", "invalid",
                                                 "other_schema", "blank")) + "</p>")
    if p is not None:
        items = [i for i in p.get("items", []) if isinstance(i, dict)]
        counts = {}
        for i in items:
            counts[text(i.get("status")) or "?"] = counts.get(text(i.get("status")) or "?", 0) + 1
        live = len(items) - counts.get("dropped", 0)
        out.append('<div class="stats">'
                   f'<span>merged <b>{esc(counts.get("merged", 0))}</b> of {esc(live)}'
                   f' (dropped {esc(counts.get("dropped", 0))})</span>'
                   + "".join(f'<span class="{esc(STATUS_CSS.get(k, ""))}">{esc(k)} <b>{esc(n)}</b></span>'
                             for k, n in sorted(counts.items())) + "</div>")
        if isinstance(p.get("applied"), int):
            tech.append(f'<p class="muted">events {esc(p.get("events"))}: applied {esc(p.get("applied"))},'
                        f' ignored {esc(p.get("ignored"))}, unknown {esc(p.get("unknown"))}</p>')
    out.append("<h4>Roles</h4>")
    out += roles_html(t)
    if p is not None:
        active = [i for i in items if text(i.get("status")) in ACTIVE]
        out.append("<h4>Active items</h4>")
        if active:
            def tries(i):
                c = t["started"].get(text(i.get("id")))
                return "-" if c is None else f"{c['count']} started" + (
                    f", last attempt {c['last']}" if c["last"] else "")
            out.append(table(["id", "title", "status", "chunk", "lane", "owner", "item.started", "PR"],
                             [(text(i.get("id")), text(i.get("title")),
                               (text(i.get("status")), STATUS_CSS.get(text(i.get("status")), "")),
                               text(i.get("chunk")) or "-", text(i.get("lane")) or "-",
                               text(i.get("owner")) or "-", tries(i),
                               f"#{i['pr']}" if type(i.get("pr")) is int else "-")
                              for i in active[:ROWS]]) + more(min(len(active), ROWS), len(active), "items"))
        else:
            out.append(nodata("no active item"))
        done = [i for i in items if text(i.get("status")) == "merged"]
        out.append("<h4>Merged items</h4>")
        out.append(table(["id", "title", "PR", "sha", "chunk", "lane"],
                         [(text(i.get("id")), text(i.get("title")),
                           f"#{i['pr']}" if type(i.get("pr")) is int else "?",
                           text(i.get("sha")) or "?", text(i.get("chunk")) or "-",
                           text(i.get("lane")) or "-") for i in done[:ROWS]])
                   + more(min(len(done), ROWS), len(done), "items") if done else nodata("none merged yet"))
    if t["lanes"]:
        out.append("<h4>Lanes</h4>")
        out.append(table(["lane", *LANE_KEYS], [(ln["lane"], *(ln[k] or "-" for k in LANE_KEYS))
                                                for ln in t["lanes"][:ROWS]])
                   + more(min(len(t["lanes"]), ROWS), len(t["lanes"]), "lanes"))
    if t["chunks"]:
        out.append("<h4>Chunks</h4>")
        out.append(table(["chunk", "[ ] not started", "[~] handed out", "[>] ready", "[x] merged",
                          "item status", "item key", "attempt", "PR"],
                         [(c["chunk"], *((c["marks"][m] if c["plan"] else "-") for m in MARKS),
                           c["status"] or "-", c["key"] or "-", c["attempt"] or "-", c["pr"] or "-")
                          for c in t["chunks"][:ROWS]])
                   + more(min(len(t["chunks"]), ROWS), len(t["chunks"]), "chunks"))
    out.append("<h4>Sessions of this task</h4>")
    if t["sessions"]:
        out.append('<ul class="sessions">')
        for s in t["sessions"]:
            st = s["state"]
            out.append(f'<li class="session" id="{esc(s["anchor"])}"><b>{esc(s["id"])}</b>'
                       f' <span class="{esc(STATUS_CSS.get(st, ""))}">{esc(st)}</span>'
                       + (f' <span class="{esc(STATUS_CSS.get(s["view"], ""))}">{esc(s["view"])}</span>'
                          if s["view"] != st else "")
                       + f' {esc(s["role"] or "")}' + (f' lane {esc(s["lane"])}' if s["lane"] else "")
                       + (f' seen {esc(ago(s["age"]))} ago' if s["age"] is not None else "")
                       + f' — {esc(s["events_total"])} events')
            if s["events"]:
                out.append(table(["when", "event", "what"], [(e["ts"], e["event"], e["what"])
                                                            for e in s["events"]])
                           + more(len(s["events"]), s["events_total"], "events"))
            out.append("</li>")
        out.append("</ul>" + more(len(t["sessions"]), t["sessions_total"], "sessions"))
    else:
        out.append(nodata("no session file names this task and the log names none"))
    out.append(f'<details class="tech" id="{esc(t["anchor"])}-src"><summary>plan source, log counts, stall rule</summary>'
               + "".join(tech) + "</details>")
    return out


def task_view_html(t, name, back, fed=False, m=None, now=0, live=False):
    """A task's own view (page puts it in a <section class="view" id="view-<its anchor>"> shown by
    its own radio v-<its anchor> of name "view": VIEWS' pattern, so it works with no script, and a
    link to it is a label, go): a link back to its project on Projects (`back`, that block's id),
    its title and state, repository, id, progress and dates; a chip per lane holding a chunk (its
    PR a link); "Now:" with the rule that gave the state under Details; the plan (its items by mark, the progress
    bar and the whole tree, tree_view_html) beside who is working (who_html), the durations
    (durations_html) and the recent events (the RECENT_ROWS newest, with a link "all events" to
    the history when there are more, and "its events in Activity" when the Activity feed holds a
    row of the task (`fed`): a label for its task filter, v-act-<its anchor>, which shows Activity
    with that task's rows - the feed's newest ones, no script needed (activity_html)); the executor
    attempts (attempts_html); the history, folded
    (every event as the log has it, the recent ones too: newest first, up to HISTORY_ROWS, long text
    folded; a "no event" one when the task has none); its technical details, folded (tech_html). The
    element with the task's anchor as its id is the view's head: every link to the task lands
    there."""
    ids = Ids()
    pg = t["progress"]
    sub = " · ".join(x for x in (t["repo"] or name, t["id"],
                                 pg and f"{pg['done']} of {pg['total']} items merged",
                                 t["created"] and f"created {t['created']}",
                                 t["status"] == "closed" and t["closed"] and f"closed {t['closed']}") if x)
    held = [c for c in t["chips"] if c["held"]]
    title = t["title"] or "(no title)"
    out = [f'<div class="vh tonly" id="{esc(t["anchor"])}">' + go("Back to Projects", back, "projects")
           + f'<div class="th"><h1{" class=" + chr(34) + "long" + chr(34) if len(title) > 40 else ""}>{esc(title)}</h1>{pill(t["state"], stale_note(t))}</div>'
           f'<div class="sub">{esc(sub)}</div></div>',
           f'<div class="now tonly">{esc(t["now"])}' + (f'<details class="tech det" id="{esc(t["anchor"])}-why"><summary>Details</summary>'
              f'<div class="am">State read from: {sids_in(esc(t["why"]))}</div></details>' if t["why"] else "") + "</div>"]
    try:
        out.append(timeline_html(t, m, now, live))
    except Exception as e:   # a log of a shape no check foresaw: the timeline only
        out.append(f'<div class="panel">{nodata(f"The timeline cannot be shown: {type(e).__name__}: {e}")}</div>')
    if held:
        out.append('<div class="lanes tonly">' + "".join(chip_html(c) for c in held[:ROWS]) + "</div>")
    items = [i for i in (t["plan"] or {}).get("items", []) if isinstance(i, dict)]
    c = plan_counts(t["tree"])
    counts = ", ".join(f"{c[k]} {w}" for k, w in (("merged", "done"), ("active", "active"), ("pending", "to do"), ("dropped", "dropped")) if c[k])
    plan = [f'<h2 class="ph">Plan <span class="v">{esc(counts or "empty")}</span></h2>']
    if t["tree"]:
        plan += tree_view_html(t, items, ids)
        plan.append(more(min(len(t["tree"]), ITEM_ROWS), len(t["tree"]), "items"))
    else:
        plan.append(nodata("no plan items" if t["plan"] is not None else
                           "a task from before the state engine: its plan is in its chunks' marks"
                           " (Technical details, Chunks)"))
    rest = t["history"]
    links = " ".join(x for x in (rest and go("All events", t["anchor"] + "-events"),
                                 fed and go("Its events in Activity", "activity-top", "act-" + t["anchor"])) if x)
    act = ['<h2 class="ph">Activity</h2>']
    if t["history"]:
        act.append('<ul class="ev">' + "".join(
            f'<li><span class="mono">{esc(day_hm(parse_ts(None, e["ts"])) if parse_ts(None, e["ts"]) is not None else e["ts"] or "-")}</span>'
            f'<span>{esc(event_text(e["event"]))} <span class="muted">{esc(event_about(t, e))}</span></span></li>'
            for e in t["history"][:RECENT_ROWS]) + "</ul>" + (f'<p class="small lks tonly">{links}</p>' if links else ""))
    else:
        act.append(nodata("no event"))
    out.append('<div class="low"><div class="panel plan' + (" long" if len(t["tree"]) > 24 else "") + '">' + "".join(plan) + '</div><div class="panel">' + "".join(act) + "</div></div>")
    out.append('<div class="more0 tonly"><div class="low">' + "".join(who_html(t, ids)) + '<div class="box"><h3>Durations</h3>' + "".join(durations_html(t)) + "</div></div>")
    out.append('<div class="panel">' + "".join(attempts_html(t)) + "</div>")
    if rest:   # the events after Recent events' (no event twice); "all events" lands in the fold, on
        # its rows: a link to an element inside a closed <details> opens it, with no script
        # (measured in Chromium; the served page's script opens it anyway, reveal)
        out.append(f'<details class="panel hist" id="{esc(t["anchor"])}-history"><summary><b>History</b>'
                   f' <span class="muted">{esc(t["history_total"])} events, newest first</span></summary><div id="{esc(t["anchor"])}-events">'
                   + history_html(t, ids, rest, "h") + more(len(rest), t["history_total"], "events")
                   + "</div></details>")
    elif not t["history"]:
        out.append(f'<div class="panel"><h3 id="{esc(t["anchor"])}-history">History</h3>' + nodata("no event") + "</div>")
    out.append(f'<details class="tech more" id="{esc(t["anchor"])}-tech"><summary>Technical details</summary>'
               + "".join(tech_html(t)) + "</details>")
    return "".join(out) + "</div>"


def row_html(t, name, cls, project=None):
    """A task's row on Tasks (`project` its project's name) and Projects: a label into its view (go)
    holding its state, title, id, "Now:" and plan progress; it takes the task's filter classes."""
    pg = t["progress"]
    inner = (glyph(TASK_GLYPH.get(t["state"], "unknown"))
             + f'<span class="rt0"><span class="title">{esc(t["title"] or "(no title)")}</span>'
             f'<span class="mut">{esc((project + " " if project else "") + t["id"])}. {esc(cut_text(re.sub(r"^(\S+) — - \[[ xX]\] (?:\1 — )?", r"\1 — ", t["now"]), 140))}</span></span>'
             + f'<span class="pt0">{pill(t["state"], stale_note(t))}</span>'
             + (minibar(pg["done"], pg["total"], f'{pg["done"]} of {pg["total"]}') if pg else '<span class="mut">No plan progress</span>'))
    return f'<div class="prow t {cls}">' + go(inner, t["anchor"], t["anchor"]) + "</div>"


def history_rows_html(done, classes):
    """A project's completed tasks, newest number first: a table row each (its filter classes), the
    task a label into its view, items merged and when it closed."""
    rows = []
    for t in done:
        pg, closed = t["progress"], t["closed"]
        when = closed[:10] if TS_RE.fullmatch(closed or "") else (closed or "(date not recorded)")
        items = f"{pg['done']}/{pg['total']}" if pg else "-"
        rows.append(f'<tr class="t {classes[t["anchor"]]}"><td>{go(esc(t["title"] or "(no title)"), t["anchor"], t["anchor"])}</td>'
                    f'<td>{esc(t["id"])}</td><td>{esc(items)}</td>'
                    f"<td>{esc(when)}</td></tr>")
    return ('<div class="scroll"><table><thead><tr><th>task</th><th>id</th><th>items</th><th>closed</th></tr></thead>'
            "<tbody>" + "".join(rows) + "</tbody></table></div>")


def projects_html(rec, names, classes, failed):
    """The Projects view's body: per project (the record's order: one with an active session
    first), a block (id repo-<project_key>, class rp p-<project_key>: the project filter hides it
    whole) with its name, repository and counts, its open tasks (row_html; a task whose view could
    not be built says so in its row) and its completed ones folded under "History" (a <details>,
    id hist-<project_key>), newest first. The block and the fold take their tasks' group_classes,
    so a filter that leaves none of their tasks hides them."""
    out = []
    for p, name in zip(rec["projects"], names):
        key = project_key(p)
        opened = [t for t in p["tasks"] if t["state"] != "Completed"]
        done = [t for t in reversed(p["tasks"]) if t["state"] == "Completed"]
        repo = project_repo(p)
        gc = group_classes([classes[t["anchor"]] for t in p["tasks"]])
        blk = [f'<div class="repo rp p-{esc(key)}{gc}" id="repo-{esc(key)}"><div class="rh"><b>{esc(name)}</b>'
               f' <span class="muted">{esc(repo or p["folder"])} · {len(opened)} open · {len(done)} completed</span></div>']
        if opened:
            blk.append('<div class="rows">' + "".join(
                failed.get(t["anchor"]) or row_html(t, name, classes[t["anchor"]]) for t in opened) + "</div>")
        if done:
            blk.append(f'<details class="hist{group_classes([classes[t["anchor"]] for t in done])}" id="hist-{esc(key)}"><summary><b>History</b>'
                       f' <span class="muted">{len(done)} completed</span></summary>'
                       + history_rows_html([t for t in done if t["anchor"] not in failed], classes)
                       + "".join(failed[t["anchor"]] for t in done if t["anchor"] in failed) + "</details>")
        out.append("".join(blk) + "</div>")
    return out


def state_key(state):
    """A task state as an id part: lower case, each run of other characters one '-' ("Waiting
    for CI" -> waiting-for-ci). STATES are the code's own words, so the key is stable across
    releases however the list grows."""
    return re.sub(r"[^a-z0-9]+", "-", state.lower()).strip("-")


def project_key(p):
    """A project as an id part: its folder through anchor (characters [A-Za-z0-9_.] only, a part
    that looks like a secret keyed), so the same project keeps its id whatever else the page
    shows."""
    return anchor(p["folder"])


def task_classes(p, t):
    """The filter classes of a task's elements (its tile, its row or history row, its "Needs you"
    block): p-<project_key> and s-<state_key>."""
    st_ = t["state"] if t["state"] in STATES else "Unknown"
    return f"p-{project_key(p)} s-{state_key(st_)}"


def group_classes(classes):
    """The filter classes of a block that holds tasks under a heading (a project's Projects block
    and its History fold, a "Needs you" group and the whole panel, the "Open tasks" tiles): `fg`
    and, from each task's filter classes (task_classes), fgp-<project_key>, fgs-<state_key> and
    fgq-<project_key>-<state_key> (a project key has no '-', so the pair reads one way only), so
    a filter that leaves none of its tasks hides the block, heading and all (filters). Empty -
    no filter hides it - when it holds no task or a task without filter classes (a "Needs you"
    task not on the page)."""
    if not classes or not all(classes):
        return ""
    out = set()
    for c in classes:
        p, s = c.split()
        out |= {"fg" + p, "fg" + s, f"fgq-{p[2:]}-{s[2:]}"}
    return " fg " + " ".join(sorted(out))


def sel(x):
    """An id or class made by anchor or state_key, written into a CSS selector: its dots escaped
    (the only character of those that a selector reads as syntax)."""
    return x.replace(".", "\\.")


def filters(rec, names):
    """The filters by project and by task state: radio inputs ahead of the page (no script: the
    page's CSS hides every .t element without the chosen class: only a Tasks row, a Projects
    row, a completed task's history row and a "Needs you" task carry the class t; the project
    filter also hides a whole project block, .rp: its Projects block and its "Needs you" group;
    a block under a heading, .fg (group_classes), hides when the filters chosen - the project, the
    state or the two together - leave none of its tasks, so no heading stays over nothing), their labels in a bar (shown on Tasks and Projects;
    the first bar has the id). Ids and classes come from names, never from places: fp-<project_key>
    and fs-<state_key>, the "All" ones fp and fs, so a filter the served page keeps across an
    update names the same project or state after projects come and go or STATES grows. Only
    anchor's and state_key's characters reach the CSS. A choice that leaves a view (Tasks,
    Projects) no task shows its one "nothing matches this filter" line (nomatch_css). Returns
    (inputs, bars, css): bars the two bars' HTML, each followed by that line."""
    states = {}
    for p in rec["projects"]:
        for t in p["tasks"]:
            states[t["state"]] = states.get(t["state"], 0) + 1
    present = [s for s in STATES if s in states]
    pids = [project_key(p) for p in rec["projects"]]
    ids = ["fp"] + [f"fp-{k}" for k in pids] + ["fs"] + [f"fs-{state_key(s)}" for s in present]
    inputs = [f'<input class="f" type="radio" name="{x[:2]}" id="{esc(x)}"'
              + (' checked=""' if x in ("fp", "fs") else "") + ">" for x in ids]
    bar = ['<div><span class="fl">Project</span><label for="fp">All</label>']
    bar += [f'<label for="fp-{esc(k)}">{esc(n)} <span class="c">{esc(len(p["tasks"]))}</span></label>'
            for k, n, p in zip(pids, names, rec["projects"])]
    bar += ['</div><div><span class="fl">State</span><label for="fs">All</label>']
    bar += [f'<label for="fs-{esc(state_key(s))}">{esc(s)} <span class="c">{esc(states[s])}</span></label>'
            for s in present]
    bars = ('<div class="filters two" id="filters">' + "".join(bar) + "</div></div>" + NOMATCH,
            '<div class="filters two">' + "".join(bar) + "</div></div>" + NOMATCH)
    hides = ([f"#fp-{sel(k)}:checked~.app .t:not(.p-{sel(k)})" for k in pids]
             + [f"#fs-{state_key(s)}:checked~.app .t:not(.s-{state_key(s)})" for s in present])
    css = [h + "{display:none}" for h in hides]
    css += [f"#fp-{sel(k)}:checked~.app .rp:not(.p-{sel(k)}){{display:none}}" for k in pids]
    css += [f"#fp-{sel(k)}:checked~.app .fg:not(.fgp-{sel(k)}){{display:none}}" for k in pids]
    css += [f"#fs-{state_key(s)}:checked~.app .fg:not(.fgs-{state_key(s)}){{display:none}}" for s in present]
    # both chosen (the project radios come before the state ones): a block keeps only the pair
    css += [f"#fp-{sel(k)}:checked~#fs-{state_key(s)}:checked~.app .fg:not(.fgq-{sel(k)}-{state_key(s)}){{display:none}}"
            for k in pids for s in present]
    css += [",".join(f'#{sel(x)}:checked~.app label[for="{x}"]' for x in ids)
            + "{background:var(--tint);color:var(--acc2);font-weight:600}",
            ",".join(f'#{sel(x)}:focus-visible~.app label[for="{x}"]' for x in ids)
            + "{outline:2px solid var(--focus);outline-offset:1px}"]
    chosen = [x for x in ids if x not in ("fp", "fs")]
    css += [nomatch_css(v, "t", hides, chosen) for v in ("tasks", "projects")]
    return "".join(inputs), bars, "\n".join(x for x in css if x)


# The one line a view shows when its filters, as chosen, leave it nothing (nomatch_css).
NOMATCH = '<p class="nm nodata">nothing matches this filter</p>'


def nomatch_css(view, row, hides, chosen):
    """The rule that shows view-<view>'s NOMATCH line: while one of the `chosen` radios (a filter
    other than "All") is checked and the view holds no .<row> element that none of `hides` (the
    selectors whose rules hide a .<row>: the filters' own) matches - every row of the view hidden,
    so nothing matches. One rule for every combination of the filters, through :has() and a :not()
    of the hiding selectors, never one rule per combination. "" when nothing can hide a row."""
    if not hides or not chosen:
        return ""
    return (":is(" + ",".join(f"#{sel(x)}" for x in chosen) + f"):checked~.app #view-{view}:not(:has(.{row}:not("
            + ",".join(hides) + "))) .nm{display:block}")


# --- Linden: the execution timeline and the views built on it ---------------------------------
#
# Drawn here, whole, as HTML: the page needs no script to show it, to change its range (radios) or to
# open a run (a link to its details). Every x is a percent of the task's own span, so a zoom is one
# CSS variable (--z) on the timeline; the served page's script only adds to it (LIVE_JS).

RANGES = (("3h", 3), ("12h", 12), ("24h", 24), ("3d", 72))   # the time ranges offered, in hours, then all of it
TICKS_H = (1 / 12, .25, .5, 1, 2, 3, 4, 6, 12, 24, 48, 96, 168)
TICK_ROWS = 200         # time labels drawn for one range, the newest
RUN_WORD = {"merged": "Merged", "dropped": "Dropped", "running": "Running", "waiting": "Waiting",
            "review": "Awaiting review", "decision": "Awaiting decision", "stalled": "Stalled", "idle": "Idle",
            "unknown": "Unknown", "open": "Ended without a merge"}
GLYPHS = {"merged": '<path d="m3.5 8.500 3 3 6-6.500"/>', "review": '<circle cx="8" cy="8" r="5.500"/><path d="M8 5v3.200l2 1.300"/>',
          "waiting": '<circle cx="8" cy="8" r="5.500"/><path d="M8 5v3.200l2 1.300"/>',
          "decision": '<circle cx="8" cy="8" r="6" class="gf"/><path class="gk" d="M8 4.800v3.700M8 11v.100"/>',
          "stalled": '<path class="gf" d="M8 2.200 14.500 13.500h-13z"/><path class="gk" d="M8 6.200v3.300M8 11.600v.100"/>',
          "idle": '<circle cx="8" cy="8" r="4"/>', "pending": '<circle cx="8" cy="8" r="4"/>', "dropped": '<path d="M4 8h8"/>',
          "unknown": '<circle cx="8" cy="8" r="5" stroke-dasharray="2 2.500"/>', "open": '<circle cx="8" cy="8" r="5" stroke-dasharray="2 2.500"/>'}
TASK_GLYPH = {"Running": "running", "Waiting for CI": "waiting", "Waiting for resources": "waiting",
              "Waiting for review": "review", "Blocked": "decision", "Stalled": "stalled", "Stale": "stalled",
              "Ready to close": "decision", "Completed": "merged", "Idle": "idle", "Unknown": "unknown"}
ASK = {"DECISION": "Decide how to go on", "BLOCKED": "Unblock the work", "stall": "A lane has stopped",
       "lost session": "A session is lost", "finished": "Close the finished task", "idle": "Hand out the rest or close",
       "abandoned": "Close it or resume it"}
FOCUS_ROWS = 6          # tasks Now can show, one at a time


def glyph(state):
    """A state's mark (decoration: its word is always beside it): the leaf for running."""
    if state == "running":
        return '<i class="lf"></i>'
    return f'<svg class="g g-{state}" viewbox="0 0 16 16" aria-hidden="true">{GLYPHS.get(state, GLYPHS["unknown"])}</svg>'


def utc(x):
    """Epoch seconds as a UTC datetime; before 1970 too, where fromtimestamp fails on Windows."""
    return datetime(1970, 1, 1, tzinfo=timezone.utc) + timedelta(seconds=x)


def hhmm(x):
    return utc(x).strftime("%H:%M")


def day_hm(x):
    return utc(x).strftime("%d %b %H:%M")


def p_(v):
    """A percent as CSS takes it, short."""
    return f"{v:.3f}".rstrip("0").rstrip(".") + "%"


def tick_step(hours):
    """The step of the time labels, in hours, for a view of `hours` about 1000 px wide."""
    return next((s for s in TICKS_H if s / hours * 1000 >= 76), TICKS_H[-1])


def ranges_of(v):
    """[(key, zoom)] of the ranges a timeline offers besides all of it: the ones clearly shorter."""
    span = v["end"] - v["start"]
    return [(k, span / 3600 / h) for k, h in RANGES if h * 3600 < span - 1800]


def machine_points(series, part):
    """The CPU or memory series over all the periods read, each stretch from the finest read that
    covers it: ([(seconds, share 0-1)], gaps)."""
    pts, gaps, until = [], [], None
    for p in (q for q in series.get("periods", ()) if q.get("cpu")):   # the shortest first; one not offered (its window begins before the history) too
        top = 100 if part == "cpu" else p.get("total")
        if not num(top) or top <= 0:
            continue
        s = p[part]
        pts += [(t, max(0.0, min(1.0, x / top))) for t, x in zip(s["t"], s["v"]) if num(x) and (until is None or t < until)]
        gaps += [[a, min(b, until) if until is not None else b] for a, b in p["gaps"] if until is None or a < until]
        until = p["since"]
    return sorted(pts), sorted(g for g in gaps if g[1] > g[0])


def track_svg(pts, gaps, a, span):
    """A machine series over [a, a + span] as an SVG stretched over its track; the line breaks over
    a gap, never drawn across it. None when no point falls in it."""
    pts = [q for q in pts if a <= q[0] <= a + span]
    if len(pts) < 2:
        return None
    segs, prev, gi = [[]], None, 0
    for t, y in pts:
        while gi < len(gaps) and gaps[gi][1] <= (prev if prev is not None else t):
            gi += 1
        if prev is not None and gi < len(gaps) and gaps[gi][0] < t and gaps[gi][1] > prev:
            segs.append([])
        segs[-1].append(f"{(t - a) / span * 1000:.1f} {100 - y * 100:.0f}")
        prev = t
    line = "".join("M" + "L".join(s) + ("h1" if len(s) == 1 else "") for s in segs if s)
    area = "".join(f'M{s[0].split()[0]} 100L{"L".join(s)}L{s[-1].split()[0]} 100Z' for s in segs if len(s) > 1)
    return (f'<svg viewbox="0 0 1000 100" preserveaspectratio="none" aria-hidden="true"><path class="ar" d="{area}"/>'
            f'<path class="ml" d="{line}"/></svg>')


def clip_pct(a, b, start, span):
    """[a, b] on [start, start + span] as (left, width) percents, or None when outside it."""
    a, b = max(a, start), min(b, start + span)
    return ((a - start) / span * 100, (b - a) / span * 100) if b > a else None


def tracks_html(t, m, height=""):
    """The machine's CPU and memory over the timeline's span, with the task's full gates and the
    stretches with no sample shaded; "" when no sample falls in the span."""
    v = t["timeline"]
    series = ((m or {}).get("resources") or {}).get("series") or {}
    a, span, out = v["start"], v["end"] - v["start"], []
    s, _, old, _ = sample_age(m, v["end"]) if v["live"] and m and "sample" in m else (None, None, False, None)
    cpu, mem = sec(s, "cpu").get("percent"), sec(s, "memory")
    tot, av = mem.get("physical_total"), mem.get("physical_available")
    now = {"cpu": cpu / 100 if num(cpu) else None, "mem": (tot - av) / tot if num(tot) and num(av) and tot > 0 else None}
    bands = "".join(f'<i class="gband" style="left:{p_(c[0])};width:{p_(c[1])}" title="full gate {hhmm(g[0])} to {hhmm(g[1])} UTC"></i>'
                    for g in v["gates"] if g[0] is not None for c in [clip_pct(g[0], g[1], a, span)] if c)
    for part, name in (("cpu", "CPU"), ("mem", "Memory")):
        pts, gaps = machine_points(series, part)
        pts = [q for q in pts if a <= q[0] <= a + span]   # never what the machine did after the task's end
        svg = track_svg(pts, gaps, a, span)
        if svg is None:
            return ""
        lead = [[a, pts[0][0]]] if pts[0][0] > a + span / 200 else []
        nod = "".join(f'<i class="nod" style="left:{p_(c[0])};width:{p_(c[1])}" title="no samples"></i>'
                      for g in lead + gaps for c in [clip_pct(g[0], g[1], a, span)] if c and c[1] > .15)
        # a live one says the newest sample, as the sidebar does; the line's last point is a mean
        x = now[part] if now[part] is not None else pts[-1][1]
        last = f"{used_pct(x * 100)}%" + (" (old)" if old or v["live"] and v["end"] - pts[-1][0] > SAMPLE_STALE_S else "")
        peak = f"{used_pct(max(y for _, y in pts) * 100)}%"
        out.append((part, name, last, peak, f"{bands}{nod}{svg}"))
    if height:   # Analytics' own, larger ones
        return "".join(f'<div class="ct m-{k}"><div class="cl0"><b>{n}</b><span>{esc(last)}</span><span class="mut">peak {esc(peak)}</span></div>'
                       f'<div class="chart" role="img" aria-label="{n} over the task: {esc(last)} at the end, peak {esc(peak)}">{body}</div></div>'
                       for k, n, last, peak, body in out)
    return "".join(f'<div class="tr mstrip m-{k}"><div class="lh"><span class="tn">{n}</span><span class="mv">{esc(last)}</span></div>'
                   f'<div class="pl"><div class="geo">{body}</div></div></div>' for k, n, last, peak, body in out)


def since_time(x, now):
    """How long since x, in a <time> the served page's script keeps counting."""
    return f'<time data-since="{x:.0f}">{esc(ago(max(0, now - x)))}</time>'


def gates_text(r):
    ok = sum(g[1] for g in r["gates"])
    bad = len(r["gates"]) - ok
    return ", ".join(x for x in (ok and f"{ok} passed", bad and f"{bad} failed") if x) or "none recorded"


def run_id(t, n):
    """The id of the details of the run at place n."""
    return f"rd-{t['anchor']}-{t['timeline']['runs'][n]['key']}"


TIP = ' data-t=""'   # a fact the timeline's hover card shows too


def run_facts(t, r, now):
    """A run's facts, the same in its details, its hover card (LIVE_JS copies the ones marked) and
    the phone's history."""
    runs = t["timeline"]["runs"]
    end = now if r["end"] is None else r["end"]

    def to(ns):
        return "".join(f'<a class="lk" href="#{esc(run_id(t, i))}">{glyph(runs[i]["state"])}<span>{esc(runs[i]["name"])}</span></a>' for i in ns)
    pr = "" if r["pr"] is None else (link(r["pr_url"], f"PR #{r['pr']}") if r["pr_url"] else esc(f"PR #{r['pr']}"))
    state = (f"{pr} merged {day_hm(r['end'])} UTC" if r["state"] == "merged" and pr else
             f"Merged {day_hm(r['end'])} UTC" if r["state"] == "merged" else esc(RUN_WORD.get(r["state"], r["state"])) + (f", {pr}" if pr else ""))
    rows = [("State", state, 1)]
    if r["ids"]:
        rows.append(("Plan item", esc(", ".join(r["ids"])) + (f' <span class="mut">{esc(cut_text(about(r["name"], r["title"]), 90))}</span>' if about(r["name"], r["title"]) else ""), 1))
    rows.append(("Took", (since_time(r["start"], now) if r["end"] is None else "Not recorded" if r["est"] else esc(ago(end - r["start"])))
                 + esc(f", lane {r['lane'] or '?'}, attempt {r['attempts']}"), 1))
    if r["est"]:
        rows.append(("Start", "Not in the log: drawn from when its lane became free", 0))
    if r["waited_s"] >= 60:
        k = r["waits"][-1][2]
        rows.append(("Waited", f'<span class="hot">{esc(ago(r["waited_s"]))}</span> ' + esc(
            {"review": "for the merge", "decision": "for a decision", "blocked": "while blocked"}.get(k, k)), 1))
    rows.append(("Full gates", esc(gates_text(r)), 1))
    if r["needs"]:
        rows.append(("Needs", to(r["needs"]), 0))
    if r["unblocks"]:
        rows.append(("Unblocks", to(r["unblocks"]), 0))
    return '<dl class="kv">' + "".join(f'<dt{TIP if tip else ""}>{k}</dt><dd>{x}</dd>' for k, x, tip in rows) + "</dl>"


def about(name, title):
    """A plan item's title without the run's own name and a list mark repeated ahead of it."""
    s = text(title) or ""
    while True:
        cut = re.sub(r"^(?:- )?\[[ xX]\]\s*", "", s.lstrip(" —–-"))
        if name and cut.startswith(name):
            cut = cut[len(name):].lstrip(" —–-:")
        if cut == s:
            return s
        s = cut


def cut_text(s, n):
    s = clean(text(s) or "")
    if len(s) <= n:
        return s
    i = s.rfind("[redacted]", 0, n + 9)   # a redaction is never cut through
    return s[:i + 10 if i < n - 1 < i + 10 and i >= 0 else n - 1].rstrip() + "…"


def run_html(t, r, nxt, a, span, now):
    """One run on its lane: a link to its details; its name, its waits, its gates, its open end."""
    end = now if r["end"] is None else r["end"]
    w = max(end - r["start"], span / 2000)
    left, wide = (r["start"] - a) / span * 100, w / span * 100
    room = max(wide, ((nxt["start"] if nxt else a + span) - r["start"]) / span * 100)
    word = RUN_WORD.get(r["state"], r["state"])
    waits = "".join(f'<i class="wt" style="left:{p_((x - r["start"]) / w * 100)};width:{p_((y - x) / w * 100)}"></i>'
                    for x, y, _ in r["waits"] if y - x >= span / 2000)
    gates = "".join(f'<i class="gt {"ok" if ok else "no"}" style="left:{p_(min(100, (x - r["start"]) / w * 100))}"></i>' for x, ok in r["gates"])
    edge = r["end"] is None and wide < 9
    say = f"{r['name']}, lane {r['lane'] or '?'}, {word}, {ago(end - r['start'])}"
    return (f'<a class="run s-{r["state"]}{" open" if r["end"] is None else ""}{" edge" if edge else ""}" href="#{esc(run_id(t, r["n"]))}" data-n="{r["key"]}"'
            f' data-a="{r["start"]:.0f}"' + ("" if r["end"] is None else f' data-b="{r["end"]:.0f}"')
            + f' style="left:{p_(left)};width:{p_(wide)}" aria-label="{esc(say)}">'
            f'<span class="nw" style="width:{p_(room / wide * 100)}"><span class="rn">{esc(cut_text(r["name"], 60))}</span></span>'
            f'<span class="bar">{waits}' + ('<i class="flow"></i>' if r["state"] == "running" else "") + f"</span>{gates}"
            + ('<i class="cap"></i>' if r["end"] is None else "") + "</a>")


def nodes_html(merges, up, a, span, hours):
    """The leaves on main: a merge each, near ones as one leaf with their count, for a view of
    `hours` about 1000 px wide; above main the lanes above it, below the rest."""
    out = []
    for side in ("up", "dn"):
        groups = []
        for x, pr, high in merges:
            if (high and "up" or "dn") != side:
                continue
            at = (x - a) / span * 100
            if groups and (at - groups[-1][0]) / 100 * span / 3600 / hours * 1000 < 22:
                groups[-1][1].append(pr)
            else:
                groups.append([at, [pr]])
        out += [f'<span class="node {side}" style="left:{p_(at)}" title="{esc(", ".join(f"PR #{n}" for n in prs[:12]))}">'
                + (f"<b>{len(prs)}</b>" if len(prs) > 1 else "") + "</span>" for at, prs in groups]
    return "".join(out)


def rail_html(lanes, i, rows):
    """The phone's history rail of row i: main at the left, the lanes still going past it, the
    run's own joining it."""
    n = len(lanes)
    step, x = min(16, 72 / max(1, n)), {ln: 10 + (j + 1) * min(16, 72 / max(1, n)) for j, ln in enumerate(lanes)}
    mine = x.get(rows[i]["lane"], 10 + step)
    s = '<i class="hm"></i>'
    if n <= 12:
        s += "".join(f'<i class="hl" style="left:{x[ln]:.0f}px"></i>' for ln in lanes if ln != rows[i]["lane"]
                     and any(r["lane"] == ln for r in rows[:i]) and any(r["lane"] == ln for r in rows[i + 1:]))
    if any(r["lane"] == rows[i]["lane"] for r in rows[i + 1:]):
        s += f'<i class="hl" style="left:{mine:.0f}px;top:28px"></i>'
    return (f'<span class="hg" aria-hidden="true">{s}<svg width="{10 + n * step + 12:.0f}" height="34"><path class="hc" d="M{mine:.0f} 28C{mine:.0f} 12 10 22 10 6"/>'
            f'<circle class="hn" cx="{mine:.0f}" cy="28" r="4"/></svg></span>')


def runs_list_html(t, now, live=False):
    """Every run's details, once: on a wide screen the panel under the timeline shows the chosen one
    (the link's target, or what the script picked; else what runs now); on a phone they are the
    timeline itself - what is open, then the merges, newest first, each opening in place."""
    v = t["timeline"]
    runs = v["runs"]
    opened = [r for r in runs if r["end"] is None]
    done = sorted((r for r in runs if r["end"] is not None), key=lambda r: -r["end"])
    lanes = sorted({r["lane"] for r in runs if r["lane"]}, key=natural)
    first = next((r for r in opened if r["state"] == "running"), (opened or done or [None])[0])

    def one(r, rail):
        when = since_time(r["start"], now) if r["end"] is None else f"<time>{day_hm(r['end'])}</time>"
        line = f"Lane {r['lane'] or '?'}, " + (RUN_WORD.get(r["state"], r["state"]) if r["end"] is None else "start not recorded" if r["est"] else ago(r["end"] - r["start"]))
        cls = " def" if r is first else ""
        return (f'<details class="rd s-{r["state"]}{cls}" id="r-{esc(t["anchor"])}-{r["key"]}" data-o="0"><summary>{rail}<span class="rb"><span class="r1">{glyph(r["state"])}'
                f'<b>{esc(cut_text(r["name"], 80))}</b>{when}</span><span class="r2"><span>{esc(line)}'
                + (f', <em>waited {esc(ago(r["waited_s"]))}</em>' if r["waited_s"] >= 1200 and r["end"] is not None else "") + "</span>"
                + (f"<span>PR #{r['pr']}</span>" if r["pr"] is not None else "") + "</span></span></summary>"
                f'<div class="rdb" id="{esc(run_id(t, r["n"]))}" tabindex="-1"><h3 class="rt">{glyph(r["state"])}<span>{esc(cut_text(r["name"], 80))}</span></h3>'
                + run_facts(t, r, now) + "</div></details>")
    gut = 10 + len(lanes) * min(16, 72 / max(1, len(lanes))) + 14
    rows = [one(r, rail_html(lanes, i, done)) for i, r in enumerate(done)]
    out = [f'<div class="runs panel" id="runs-{esc(t["anchor"])}" style="--gut:{gut:.0f}px"><h3 class="rh1">{"Open runs" if opened else "Last run"}'
           + (f'<button type="button" data-do="full" data-tl="tl-{esc(t["anchor"])}">Full timeline</button>' if live else "") + "</h3>"]
    out += [one(r, "") for r in opened]
    if rows:
        out.append(f'<h3 class="rh2">History <span class="v">{len(done)} runs</span></h3>' + "".join(rows[:5]))
        if len(rows) > 5:
            out.append(f'<details class="older" id="older-{esc(t["anchor"])}" data-o="0"><summary>Earlier runs <span class="v">{len(rows) - 5}</span></summary>'
                       + "".join(rows[5:]) + "</details>")
    if v["dropped_runs"]:
        out.append(f'<p class="mut">{v["dropped_runs"]} older runs left out</p>')
    return "".join(out) + "</div>"


def timeline_html(t, m, now, live=False):
    """The execution timeline of a task (timeline_model) with its runs' details (runs_list_html).
    A task whose log holds no run, or no times, says so in one line."""
    v = t.get("timeline") or {}
    key = esc(t["anchor"])
    head = '<h2 class="ph">Execution</h2>'
    if v.get("error"):
        return f'<section_ class="tl0 panel">{head}{nodata(v["error"])}</section_>'.replace("section_", "div")
    if not v.get("runs"):
        why = ("No run in this task's log: it is from before Lipok recorded them." if not t["has_state"] or v.get("start") is None and t["status"] == "closed"
               else "No executor has started yet." if t["status"] != "closed" else "This task's log records no run.")
        return f'<div class="tl0 panel">{head}{nodata(why)}</div>'
    a, span = v["start"], v["end"] - v["start"]
    if span < 60:   # a plan imported in one go: what was merged is known, when it was worked on is not
        return (f'<div class="tl0 panel">{head}{nodata("The log records what was merged, not when it was worked on.")}</div>'
                + runs_list_html(t, now))
    runs, lanes, split = v["runs"], v["lanes"], v["split"]
    hours, zooms = span / 3600, ranges_of(v)
    many = len(lanes) > MANY_LANES
    place = {ln["lane"]: i for i, ln in enumerate(lanes)}
    rows = []
    for i, ln in enumerate(lanes):
        mine = sorted((r for r in runs if r["lane"] == ln["lane"]), key=lambda r: r["start"])
        high = i < split
        k = split - 1 - i if high else i - split
        curves = "".join(f'<svg class="mg" data-n="{r["key"]}" viewbox="0 0 24 100" preserveaspectratio="none" style="left:{p_((r["end"] - a) / span * 100)}">'
                         '<path d="M0 0C22 0 2 45 0 100"/></svg>' for r in mine if r["state"] == "merged")
        since_ = f" {since_time(ln['since'], now)}" if ln["since"] is not None and v["live"] else ""
        rows.append(f'<div class="tr lane l-{ln["state"]} {"above" if high else "below"}" data-lane="{esc(ln["lane"])}" style="--k:{k}">'
                    f'<div class="lh" title="{esc(cut_text(ln["why"] or ln["stage"], 160))}">{glyph(ln["state"])}<span class="ln"><span class="tn"><i>Lane </i>{esc(ln["lane"])}</span>'
                    f'<span class="ts"><span class="sx">{esc(RUN_WORD.get(ln["state"], ln["state"])).replace("Awaiting ", "<i>Awaiting </i>")}</span>{since_}</span></span></div>'
                    f'<div class="pl"><div class="geo">{curves}'
                    + "".join(run_html(t, r, mine[j + 1] if j + 1 < len(mine) else None, a, span, now) for j, r in enumerate(mine)) + "</div></div></div>")
    merges = [(x, pr, n is not None and place.get(runs[n]["lane"], split) < split) for x, pr, n in v["merges"]]
    views = [("all", hours)] + [(k, hours / z) for k, z in zooms]
    nodes = "".join(f'<div class="ns ns-{k}">{nodes_html(merges, split, a, span, h)}</div>' for k, h in views)
    trunk = (f'<div class="tr trunk"><div class="lh"><span class="tn">main</span><span class="ts">{v["merged"]} PRs merged</span></div>'
             f'<div class="pl"><i class="stem"></i><div class="geo nodes">{nodes}</div></div></div>')
    grids, axis = [], []
    for k, h in views:
        step = tick_step(h) * 3600
        t0 = -(-a // step) * step
        if t0 >= a + span:
            continue
        off = (t0 - a) / span * 100
        grids.append(f'<i class="gr ns ns-{k}" style="left:{p_(off)};background-size:{step / (a + span - t0) * 100:.4f}% 100%"></i>')
        n = int((a + span - t0) // step)
        lab = []
        for j in range(max(0, n - TICK_ROWS + 1), n + 1):
            x = t0 + j * step
            at = (x - a) / span * 100
            if (100 - at) / 100 * span / 3600 / h * 1000 < 40 and v["live"]:   # under "Now"
                continue
            midnight = x % 86400 == 0
            if at / 100 * span / 3600 / h * 1000 < 20:   # cut by the lane's name
                continue
            lab.append(f'<span{" class=" + chr(34) + "dy" + chr(34) if midnight else ""} style="left:{p_(at)}">'
                       + (utc(x).strftime("%d %b").lstrip("0") if midnight else hhmm(x)) + "</span>")
        axis.append(f'<div class="ns ns-{k}">{"".join(lab)}</div>')
    now_ = '<i class="nowline"></i>' if v["live"] else ""
    nowl = '<span class="nwl">Now</span>' if v["live"] else f'<span class="nwl">{day_hm(v["end"])}</span>'
    seg = "".join(f'<label for="tr-{k}">{"All" if k == "all" else k}</label>' for k in [k for k, _ in zooms] + ["all"]) if zooms else ""
    btn = ('<span class="seg sv" role="group" aria-label="View"><button type="button" data-do="follow" aria-pressed="true" title="Keep now in view (L)">Follow live</button>'
           '<button type="button" data-do="fit" aria-pressed="false" title="All lanes and all time on one screen">Fit</button></span>'
           '<span class="seg" role="group" aria-label="Zoom"><button type="button" data-do="out" aria-label="Zoom out">−</button>'
           '<button type="button" data-do="in" aria-label="Zoom in">+</button><button type="button" data-do="full" aria-label="Full screen" aria-pressed="false" title="Full screen (F)">'
           '<svg class="g" viewbox="0 0 16 16" aria-hidden="true"><path d="M6 2.500H2.500V6M10 2.500h3.500V6M6 13.500H2.500V10M10 13.500h3.500V10"/></svg></button></span>' if live else "")
    if live and not v["live"]:
        btn = btn.replace("Follow live", "Latest").replace("Keep now in view (L)", "Go to the end (L)")
    act = '<button type="button" class="tg" data-do="active" aria-pressed="false">Active lanes only</button>' if live and many and v["live"] else ""
    tracks = tracks_html(t, m)
    lgd = "".join(f'<span class="k{i}">{w}</span>' for i, w in ((1, "Running"), (2, "Waiting"), (3, "Gate passed"), (4, "Gate failed"), (5, "PR merged"))) + (
        '<span class="k6">Full gate on this computer</span>' if tracks and any(g[0] is not None for g in v["gates"]) else "")
    short = "".join(f" no-{k}" for k, _ in RANGES if k not in {x for x, _ in zooms})
    zv = "".join(f"--z{k}:{z:.3f};" for k, z in zooms)
    note = (f'<p class="mut tln">{v["loose"]} merges on main belong to no recorded run.</p>' if v["loose"] else "") + (
        f'<p class="mut tln">Drawn from the newest {FLOW_ROWS:,} events of this log; {v["cut"]:,} older ones are left out.</p>' if v["cut"] else "")
    return (f'<div class="tl panel{" many" if many else ""}{"" if v["live"] else " past"}{short}" id="tl-{key}" data-s="{a:.0f}" data-e="{v["end"]:.0f}" data-live="{int(v["live"])}"'
            f' style="--n:{len(lanes)}"><div class="tl-bar">{head}<span class="rng">{day_hm(a)} to {"now" if v["live"] else day_hm(v["end"])}, UTC</span>'
            f'<span class="ctl">{act}' + (f'<span class="seg rs" role="group" aria-label="Time range">{seg}</span>' if seg else "") + btn + f'</span><span class="lgd">{lgd}</span></div>'
            f'<div class="tls" tabindex="-1"><div class="tlc" style="{zv}"><div class="tr gridr"><span></span><div class="pl"><div class="geo">{"".join(grids)}{now_}</div></div></div>'
            + "".join(rows[:split]) + trunk + "".join(rows[split:]) + tracks
            + f'<div class="tr axis"><span class="lh"><span class="ts">UTC</span></span><div class="pl"><div class="geo">{"".join(axis)}{nowl}</div></div></div></div></div>'
            + ('<div class="tr brush"><div class="lh"><span class="ts">Drag to select</span></div><div class="pl" aria-hidden="true"></div></div>' if live else "")
            + note + "</div>" + runs_list_html(t, now, live))


def twig_html(t):
    """The plan's progress as a twig: a leaf per plan item with no sub-item, grouped under its
    top item, or a bar when they are many; then the count. Plan items, never pull requests."""
    pg, nodes = t["progress"], t.get("tree") or []
    if pg is None:
        return '<div class="prog"><span class="pt">No plan progress recorded</span></div>'
    say = f'{pg["done"]} of {pg["total"]} plan items done'
    leaves, groups = [], []
    for n in nodes:
        if n["depth"] == 0:
            groups.append([n["id"], []])
        if n["leaf"] and n["status"] != "dropped" and groups:
            groups[-1][1].append("on" if n["status"] == "merged" else "cu" if n["status"] in ACTIVE and n["status"] != "handed_out" else "no")
            leaves.append(n)
    if leaves and len(leaves) == pg["total"] and len(leaves) <= 40:
        body = f'<span class="twig" role="img" aria-label="{esc(say)}">' + "".join(
            '<span class="tg0">' + "".join(f'<i class="lf {c}"></i>' for c in g) + "</span>" for _, g in groups if g) + "</span>"
    else:
        body = f'<span class="bar"><i style="width:{pct(pg["done"], pg["total"])}%"></i></span>'
    return f'<div class="prog">{body}<span class="pt"><b>{esc(pg["done"])}</b> of {esc(pg["total"])} plan items done</span></div>'


def last_activity(t):
    """The newest time anything of the task is known at (its log's last event), or 0."""
    v = t.get("timeline") or {}
    return (v["end"] - (v["quiet_s"] or 0) if v.get("live") else v["end"]) if v.get("end") else 0


def focus_tasks(rec, bad=()):
    """The tasks Now and Analytics can show, one at a time, the default first: open ones with
    something going on (working first, then waiting for someone), else the newest of all."""
    rank = {"Running": 0, "Waiting for CI": 1, "Waiting for resources": 1, "Waiting for review": 2, "Blocked": 2, "Ready to close": 3,
            "Stalled": 4, "Stale": 4, "Unknown": 5, "Idle": 5, "Completed": 9}
    every = [(p, t) for p in rec["projects"] for t in p["tasks"] if t["anchor"] not in bad]
    opened = [x for x in every if x[1]["state"] != "Completed"]
    hot = [x for x in opened if (x[1].get("timeline") or {}).get("live") or rank.get(x[1]["state"], 5) < 3]
    pick = hot or sorted(opened, key=lambda x: -last_activity(x[1]))[:1] or sorted(every, key=lambda x: -last_activity(x[1]))[:1]
    return sorted(pick, key=lambda x: (rank.get(x[1]["state"], 5), -last_activity(x[1])))[:FOCUS_ROWS]


def reviews_model(rec):
    """The pull requests that wait for the user: the ones summary_model counts as ready to merge,
    each once: [{t, name, pr, url, what, since}]."""
    out, seen = [], set()
    for p in rec["projects"]:
        for t in p["tasks"]:
            if t["status"] == "closed":
                continue
            repo = t["repo"] if t["repo"] and REPO_RE.fullmatch(t["repo"]) else None
            open_ = {r["pr"]: r for r in (t.get("timeline") or {}).get("runs", ()) if r["pr"] is not None and r["end"] is None}
            got = [(c["pr"], c["pr_url"], c["why"]) for c in t.get("chips", ()) if c["pr"] is not None and c["state"] == "Waiting for review" and c["held"]]
            got += [(n["pr"], n["pr_url"] or pr_url(repo, n["pr"]), n["title"]) for n in t.get("tree", ()) if n["pr"] is not None and n["status"] == "ready"]
            for pr, url, what in got:
                if (t["anchor"], pr) in seen:
                    continue
                seen.add((t["anchor"], pr))
                r = open_.get(pr)
                out.append({"t": t, "name": project_name(p), "pr": pr, "url": url, "what": r["name"] if r else what,
                            "since": r["waits"][-1][0] if r and r["waits"] else None})
    return out


def need_id(folder, tid):
    return "in-" + anchor("n", folder, tid)


def open_runs(t):
    return [r for r in (t.get("timeline") or {}).get("runs", ()) if r["end"] is None]


def doing_text(t, now):
    """What a task does now in one line: its open run with its lane; for more than one, how many
    lanes and how many of the runs are in each state (lanes_html lists them); else its "Now:"."""
    going = open_runs(t)
    if t["state"] == "Completed":
        return "Every plan item is done" if t["progress"] and t["progress"]["done"] == t["progress"]["total"] else ""
    if not going:
        return cut_text(t["now"], 110)
    if len(going) == 1:
        r = going[0]
        return f"Lane {r['lane'] or '?'}: {cut_text(r['name'], 60)}, {ago(now - r['start'])}"
    by, lanes = {}, len({r["lane"] for r in going})
    for r in going:
        by[r["state"]] = by.get(r["state"], 0) + 1
    # what waits for the user first, then what runs
    order = ("decision", "stalled", "running", "review", "waiting")
    said = sorted(by, key=lambda s: order.index(s) if s in order else len(order))
    return f"{lanes} active lane{'' if lanes == 1 else 's'}: " + ", ".join(f"{by[s]} {RUN_WORD.get(s, s).lower()}" for s in said)


def lanes_html(t, now):
    """Under the head's one line, closed: every open run, by lane. Nothing for fewer than two."""
    going = open_runs(t)
    if len(going) < 2 or t["state"] == "Completed":
        return ""
    return (f'<details class="tech fl0" id="fl-{esc(t["anchor"])}"><summary>Show lanes</summary><ul>'
            + "".join(f'<li>{glyph(r["state"])}<span><b>Lane {esc(r["lane"] or "?")}</b> {esc(cut_text(r["name"], 60))}</span>'
                      f'<span class="muted">{esc(RUN_WORD.get(r["state"], r["state"]))}, {esc(ago(now - r["start"]))}</span></li>'
                      for r in sorted(going, key=lambda r: natural(r["lane"] or ""))) + "</ul></details>")


def fhead_html(t, name, now, many, k):
    """Now's head for one task: its project and id, title, what it does now, plan progress and
    pull requests merged - two counts, never one."""
    v = t.get("timeline") or {}
    m, going = v.get("merges") or (), len(set().union(*open_prs(t)))
    last = f"last #{m[-1][1]}, {day_hm(m[-1][0])}" if m else "none recorded"
    prs = f'<div class="prm"><span class="big">{v.get("merged", 0)}</span><span class="pt">PRs merged{f", {going} open" if going else ""}<br> {esc(last)}</span></div>' if m or t["has_state"] else ""
    title = t["title"] or "(no title)"
    return (f'<div class="head fh fh-{esc(k)}"><div class="hd"><p class="crumb">{esc(name)} <span>{esc(t["id"])}</span></p>'
            f'<h1{" class=" + chr(34) + "long" + chr(34) if len(title) > 40 else ""}>{go(esc(title), t["anchor"], t["anchor"])}</h1>'
            f'<p class="sub">{glyph(TASK_GLYPH.get(t["state"], "unknown"))}<b>{esc(t["state"] + stale_note(t))}</b> <span>{esc(doing_text(t, now))}</span></p>{lanes_html(t, now)}</div>'
            + twig_html(t) + prs + "</div>")


def analytics_html(rec, name, t, m, now, live):
    """One task's figures: its counts, the machine over its span, time per lane, the longest waits
    and every run in a table (sortable on the served page)."""
    v = t.get("timeline") or {}
    runs = v.get("runs") or []
    k = esc(t["anchor"])
    head = f'<h2 class="ph anh">{esc(name)} <span class="v">{esc(t["id"])} {esc(cut_text(t["title"], 90))}</span></h2>'
    if not runs:
        return f'<div class="fa fa-{k}">{head}<div class="panel">{nodata("No run recorded for this task: nothing to measure.")}</div></div>'
    ends = [r for r in runs if r["state"] == "merged" and not r["est"] and r["end"] > r["start"]]
    took = sorted(r["end"] - r["start"] for r in ends)
    med = (took[len(took) // 2] + took[(len(took) - 1) // 2]) / 2 if took else None
    gt = [g for g in v["gates"] if g[0] is not None]
    bad = sum(not g[2] for g in v["gates"])
    pg = t["progress"]
    nums = [("Plan items done", f"{pg['done']} of {pg['total']}" if pg else NA, ""), ("PRs merged", v["merged"], ""),
            ("Agent work", ago(v["worked_s"]), ""), ("Waiting", ago(v["waited_s"]), "hot" if v["waited_s"] >= 3600 else ""),
            ("Median run", ago(med) if med is not None else NA, ""),
            ("Full gates", ago(sum(g[1] - g[0] for g in gt)) if gt else NA, ""), ("Failed gates", f"{bad} of {len(v['gates'])}", "")]
    out = [f'<div class="fa fa-{k}">{head}<dl class="nums">' + "".join(
        f'<div><dt>{esc(n)}</dt><dd{" class=" + chr(34) + c + chr(34) if c else ""}>{esc(x)}</dd></div>' for n, x, c in nums) + '</dl><div class="an">']
    span = v["end"] - v["start"]
    ch = tracks_html(t, m, "big") if span >= 60 else ""
    if ch:
        ticks = "".join(f'<span style="left:{p_(f * 100)}">{day_hm(v["start"] + span * f)}</span>' for f in (0, .25, .5, .75))
        out.append(f'<div class="panel big"><h3 class="ph">Machine over the task{"<span class=" + chr(34) + "v gk" + chr(34) + ">Full gates shaded</span>" if gt else ""}</h3>{ch}'
                   f'<div class="cx">{ticks}<span class="nwl">{"Now" if v["live"] else day_hm(v["end"])}</span></div></div>')
    waits = sorted(((b - a, r, w) for r in runs for a, b, w in r["waits"] if b - a >= 60), key=lambda x: -x[0])[:6]
    out.append('<div class="panel wt0"><h3 class="ph">Longest waits</h3>' + ('<ul class="wts">' + "".join(
        f'<li><b>{esc(ago(d))}</b><span>{esc(cut_text(r["name"], 60))}<span class="mut">{esc({"review": "for the merge", "decision": "for a decision", "blocked": "blocked"}.get(w, w))}</span></span></li>'
        for d, r, w in waits) + "</ul>" if waits else nodata("No wait of a minute or more.")) + "</div>")
    bars = []
    for ln in sorted(v["lanes"], key=lambda x: natural(x["lane"])):
        mine = [r for r in runs if r["lane"] == ln["lane"]]
        w, wk = sum(r["waited_s"] for r in mine), sum(r["worked_s"] for r in mine)
        est = sum(r["est"] for r in mine)   # their start is not in the log: said, never counted as no work
        if span >= 60:
            bars.append(f'<li><span>Lane {esc(ln["lane"])}</span><span class="sb"><i class="s1" style="flex:{wk:.0f}"></i><i class="s2" style="flex:{w:.0f}"></i>'
                        f'<i class="s3" style="flex:{max(0, span - wk - w):.0f}"></i></span><span class="v">{esc(ago(wk))} work{esc(f", {ago(w)} waiting") if w >= 60 else ""}{f", {est} not timed" if est else ""}</span></li>')
    if bars:
        out.append(f'<div class="panel big"><h3 class="ph">Time per lane</h3><ul class="spl">{"".join(bars)}</ul></div>')
    top, untimed = max((r["worked_s"] + r["waited_s"] for r in runs), default=0) or 1, sum(r["est"] for r in runs)
    cols = (("Run", ""), ("Lane", ""), ("Attempts", "n"), ("Full gates", ""), ("Work and waiting", "tb"), ("Took", "n"), ("PR", "n"), ("Ended", "n"))
    th = "".join(f'<th{" class=" + chr(34) + c + chr(34) if c else ""}>' + (f'<button type="button" data-sort="{i}">{n}</button>' if live and i not in (3, 4) else n) + "</th>" for i, (n, c) in enumerate(cols))
    trs = []
    for r in sorted(runs, key=lambda r: (r["end"] is not None, -(r["end"] or 0))):
        full = r["worked_s"] + r["waited_s"]
        nbad = sum(not g[1] for g in r["gates"])
        lane_ = int(r["lane"]) if (r["lane"] or "").isdecimal() and r["lane"].isascii() else 0
        trs.append(f'<tr><td data-v="{esc(cut_text(r["name"], 60))}"><span class="stt">{glyph(r["state"])}<span class="id">{esc(", ".join(r["ids"]) or "")}</span><span>{esc(cut_text(r["name"], 60))}</span></span></td>'
                   f'<td data-v="{lane_}">{esc(r["lane"] or "?")}</td><td class="n" data-v="{r["attempts"]}">{r["attempts"]}</td><td{" class=" + chr(34) + "bad" + chr(34) if nbad else ""}>{esc(gates_text(r))}</td>'
                   f'<td class="tb"><span class="sb" style="width:{full / top * 100:.1f}%"><i class="s1" style="flex:{r["worked_s"]:.0f}"></i><i class="s2" style="flex:{r["waited_s"]:.0f}"></i></span></td>'
                   f'<td class="n" data-v="{full:.0f}">{esc(ago(full)) if not r["est"] else "not recorded"}</td><td class="n" data-v="{r["pr"] or 0}">{link(r["pr_url"], "#%d" % r["pr"]) if r["pr_url"] else "-"}</td>'
                   f'<td class="n" data-v="{r["end"] or now + 1:.0f}">{day_hm(r["end"]) if r["end"] is not None else esc(RUN_WORD.get(r["state"], r["state"]))}</td></tr>')
    out.append(f'<div class="panel wide"><h3 class="ph">Runs <span class="v">{len(runs)}{f", {untimed} without a recorded start" if untimed else ""}</span></h3><div class="scroll"><table class="rtab" id="rt-{k}"><thead><tr>{th}</tr></thead><tbody>'
               + "".join(trs) + "</tbody></table></div></div></div></div>")
    return "".join(out)


def every_task_html(rec, names, where):
    """Analytics' table of every task: state, plan items, pull requests, runs, work, waiting, gates."""
    rows = []
    for p, name in zip(rec["projects"], names):
        for t in p["tasks"]:
            v, pg = t.get("timeline") or {}, t["progress"]
            timed = bool(v.get("runs")) and v["end"] - v["start"] >= 60
            g = v.get("gates") or []
            rows.append((t["state"] == "Completed", -last_activity(t), (
                name, ("<a>", f'{t["id"]} {cut_text(t["title"], 60)}', t["anchor"], where[t["anchor"]]) if t["anchor"] in where else t["id"],
                t["state"], f"{pg['done']}/{pg['total']}" if pg else "-", v.get("merged") or "-", len(v.get("runs") or ()) or "-",
                ago(v["worked_s"]) if timed else "-", ago(v["waited_s"]) if timed and v["waited_s"] >= 60 else "-",
                f"{sum(not x[2] for x in g)} of {len(g)}" if g else "-")))
    rows.sort(key=lambda x: x[:2])
    return ('<div class="panel evt"><h3 class="ph" id="every-task">Every task</h3>' + table(
        ["Project", "Task", "State", "Items", "PRs", "Runs", "Work", "Waiting", "Failed"], [r[2] for r in rows]) + "</div>" if rows else "")

def asks_of(rec, names, where):
    """What waits for the user, a line per task or pull request: ([live], [inactive]), each {id (its
    row in Inbox), q (the question), y, name, age, since, t, g (its needs_groups task) or pr}. A
    task whose only entries are lost sessions, or quiet past NEEDS_STALE_H, is inactive only when
    needs_groups folded it."""
    live, quiet = [], []
    byid = {t["anchor"]: t for p in rec["projects"] for t in p["tasks"]}
    for x in reviews_model(rec):
        live.append({"id": "in-" + anchor("pr", x["t"]["anchor"], str(x["pr"])), "q": f"Review PR #{x['pr']}", "y": x["t"]["title"] or x["what"] or "",
                     "name": x["name"], "age": rec["now"] - x["since"] if x["since"] else None, "since": x["since"], "t": x["t"], "g": None, "pr": x})
    for g in rec["needs_groups"]:
        for x in g["tasks"]:
            c = x["collapsed"]
            e = x["entries"][0] if x["entries"] else None
            kind = "abandoned" if c is not None else e["kind"]
            n = len(x["entries"])
            y = x["title"] or x["id"]
            (quiet if c is not None else live).append({
                "id": need_id(g["folder"], x["id"]), "q": ASK.get(kind, kind) + (f" and {n - 1} more" if n > 1 else ""), "y": y,
                "name": names.get(g["folder"], g["folder"]), "age": c["age"] if c is not None else e["age"], "since": None,
                "t": byid.get(x["href"]), "g": x, "pr": None})
    return live, quiet


def asks_html(rec, names, where):
    """Now's row of what waits for the user: the first three, a label to each one's row in Inbox,
    and how many there are. One line when nothing does."""
    live, quiet = asks_of(rec, names, where)
    head = '<h2 class="ph">Awaiting decision' + go(f"All {len(live)}" if live else "Inbox", "needs", "inbox") + "</h2>"
    if not live:
        n = len(quiet)
        return (f'<div class="asks">{head}<p class="calm">Nothing waits for you'
                + (f'. {n} inactive task{"s are" if n != 1 else " is"} in Inbox' if n else "") + ".</p></div>")
    return f'<div class="asks">{head}<div class="al">' + "".join(
        go(f'<span class="q">{esc(x["q"])}</span><span class="y">{esc(cut_text(x["y"], 110))}</span><span class="o"><span>{esc(x["name"])}</span>'
           f'<b>{esc(ago(x["age"])) if x["age"] is not None else ""}</b></span>', x["id"], "inbox") for x in live[:3]) + "</div></div>"


def inbox_html(rec, names, where):
    """Inbox: on the left what waits for the user, then the inactive tasks; on the right the chosen
    one (a radio of name ib; the first when none is chosen; on a phone the list first, then the
    one chosen with a way back). Returns (HTML, radios, CSS)."""
    live, quiet = asks_of(rec, names, where)
    every = live + quiet
    n = len(live)
    lead = f"{n} await{'s' if n == 1 else ''} a decision" if n else "Nothing waits for you"
    left = [f'<h1>Inbox</h1><p class="sub">{esc(lead)}</p>']
    right, radios, css = [], ['<input class="f" type="radio" name="ib" id="ib" checked="">'], []
    for title, ident, xs in (("Awaiting decision", "needs", live), ("Inactive", "inactive", quiet)):
        if not xs and title == "Inactive":
            continue
        left.append(f'<h2 id="{ident}">{title}</h2>' + ("" if xs else '<p class="calm">Nothing here.</p>'))
        for x in xs:
            k = x["id"]
            st_ = "review" if x["pr"] else "unknown" if title == "Inactive" else TASK_GLYPH.get(x["t"]["state"], "decision") if x["t"] else "unknown"
            left.append(f'<label class="ir" for="ib-{esc(k)}" id="{esc(k)}">{glyph(st_)}<span><b>{esc(x["q"] if title != "Inactive" else x["y"])}</b>'
                        f'<span class="s">{esc(cut_text(x["y"], 90)) if title != "Inactive" else esc("Quiet for " + ago(x["age"]))}</span><span class="p">{esc(x["name"])}</span></span>'
                        f'<span class="w">{esc(ago(x["age"])) if x["age"] is not None else ""}</span></label>')
            radios.append(f'<input class="f" type="radio" name="ib" id="ib-{esc(k)}">')
            t = x["t"]
            head = (f'<label class="bk" for="ib">Back to Inbox</label><p class="crumb">{esc(x["name"])} <span>{esc(t["id"] if t else x["g"]["id"])}</span></p><h2 class="h1">'
                    + (go(esc(t["title"] or t["id"]), t["anchor"], where[t["anchor"]]) if t and t["anchor"] in where else esc(x["y"])) + "</h2>")
            body = [twig_html(t) if t and t["progress"] else ""]
            if x["pr"]:
                p = x["pr"]
                body.append(f'<div class="dec"><h2>Review PR #{p["pr"]}</h2>' + (f'<p>{link(p["url"], "Open it on GitHub")}</p>' if p["url"] else "")
                            + "</div><p>Then tell its Manager to merge it, or what to change.</p>")
            else:
                c = x["g"]["collapsed"]
                first = c if c is not None else x["g"]["entries"][0]
                body.append(f'<div class="dec"><h2>{esc(ASK.get("abandoned" if c is not None else first["kind"], first["kind"]))}</h2><p>{esc(first["answer"])}</p></div>')
                es = c["entries"] if c is not None else x["g"]["entries"]
                body.append(f'<h2 class="ph">What it waits for <span class="v">{len(es)}</span></h2>' + "".join(need_html(e, where, x["g"]["href"]) for e in es[:ROWS])
                            + more(min(len(es), ROWS), len(es), "entries"))
            if t and t.get("chips"):
                body.append('<h2 class="ph">Lanes</h2><div class="lanes">' + "".join(chip_html(c) for c in t["chips"][:ROWS]) + "</div>")
            right.append(f'<div class="idt{" def" if x is every[0] else ""}" id="ibd-{esc(k)}">{head}' + "".join(body) + "</div>")
            css.append(k)
    tech = ('<details class="tech" id="needs-tech"><summary>What counts</summary>'
            f'<p class="mut small">A decision or a block (plan items, lanes, chunks, current reports); a stopped lane (no progress for the'
            f" project's window, else {esc(STALL_H)} h, or an item past its attempts, else {esc(MAX_ATTEMPTS)}); a session with no sign of life for"
            f" {esc(rec['stale_min'])} minutes; a finished task still open; a task no lane works on. A failed gate or CI is the worker's to fix."
            f" A task quiet for more than {esc(NEEDS_STALE_H)} h is inactive.</p></details>")
    if not every:
        right.append(f'<div class="idt def">{nodata("Nothing to decide.")}</div>')
    c_ = ""
    if css:
        c_ = (",".join(f"#ib-{sel(k)}:checked~.app #ibd-{sel(k)}" for k in css) + "{display:block}\n"
              + ",".join(f'#ib-{sel(k)}:checked~.app .ir[for="ib-{k}"]' for k in css) + "{background:var(--tint)}\n"
              + ",".join(f'#ib-{sel(k)}:focus-visible~.app .ir[for="ib-{k}"]' for k in css) + "{outline:2px solid var(--focus)}\n"
              "@media (min-width:901px){#ib:checked~.app .idt.def{display:block}}\n"
              "@media (max-width:900px){#ib:not(:checked)~.app .il{display:none}}")
    return (f'<div class="inbox"><div class="il">{"".join(left)}{tech}</div><div class="ids">{"".join(right)}</div></div>', "".join(radios), c_, n)


def switch_html(focus):
    """The choice of the task Now and Analytics show (radios nt-<anchor>), when there is one."""
    if len(focus) < 2:
        return ""
    return '<div class="sw" role="group" aria-label="Task">' + "".join(
        f'<label for="nt-{esc(t["anchor"])}">{glyph(TASK_GLYPH.get(t["state"], "unknown"))}{esc(project_name(p))} {esc(t["id"])}</label>' for p, t in focus) + "</div>"


def usage_short(u):
    """The sidebar's limits: [(label, value, hot)], a line per window of the first account with a
    fresh reading; else one line saying why there is none. Never a figure nobody measured."""
    if u["error"]:
        return [("Limits", "error", True)]
    if u["off"]:
        return [("Limits", "Off", False)]
    if not u["accounts"]:
        return [("Limits", "No reading", False)]
    a = next((a for a in u["accounts"] if any(w["used"] is not None for w in a["windows"])), u["accounts"][0])
    out = []
    for w in a["windows"][:3]:
        v = "Stale" if w["used"] is None else upct(w["used"]) + (f" of {upct(w['limit'])}" if w["limit"] is not None else "")
        out.append((w["label"], v, w["used"] is None or (w["warn_at"] is not None and w["used"] >= w["warn_at"])))
    return out or [("Limits", "No reading", False)]


def foot_html(rec):
    """The sidebar's machine figures and limits, each a label to Resources; Not available as it is."""
    m, now = rec["machine"], rec["now"]
    s, _, stale, _ = sample_age(m, now)
    cpu, mem = sec(s, "cpu"), sec(s, "memory")
    tot, av = mem.get("physical_total"), mem.get("physical_available")
    d = m["figures"]["disk"]
    old = " (old)" if stale else ""
    rows = [("CPU", used_pct(cpu["percent"]) + "%" + old if num(cpu.get("percent")) else NA, stale),
            ("Memory", f"{(tot - av) / 1024 ** 3:.0f} of {tot / 1024 ** 3:.0f} GB{old}" if num(tot) and num(av) and tot > 0 else NA, stale)]
    if "na" in d or not d["total"]:
        rows.append(("Disk", NA, False))
    else:
        used = 100 * (d["total"] - d["free"]) / d["total"]
        rows.append(("Disk", used_pct(used) + "% used", used >= 90))
    def out(rs, to):
        return go("".join(f'<span class="fr"><span>{esc(k)}</span><b{" class=" + chr(34) + "hot" + chr(34) if hot else ""}>{esc(v)}</b></span>' for k, v, hot in rs), to, "resources")
    return out(rows, "machine") + out(usage_short(rec["usage"]), "resources-usage")


def tasks_html(rec, names, classes, failed):
    """Tasks: every open task, the working ones first, then the completed ones folded."""
    rank = {"Running": 0, "Waiting for CI": 1, "Waiting for resources": 1, "Waiting for review": 2, "Blocked": 2, "Ready to close": 3}
    every = [(t, n) for p, n in zip(rec["projects"], names) for t in p["tasks"]]
    opened = sorted((x for x in every if x[0]["state"] != "Completed"), key=lambda x: (rank.get(x[0]["state"], 5), -last_activity(x[0])))
    done = sorted((x for x in every if x[0]["state"] == "Completed"), key=lambda x: -last_activity(x[0]))
    out = []
    if opened:
        out.append(f'<div class="repo{group_classes([classes[t["anchor"]] for t, _ in opened])}"><div class="rh"><b id="open">Open</b> <span class="v">{len(opened)}</span></div>'
                   + "".join(row_html(t, n, classes[t["anchor"]], n) for t, n in opened) + "</div>")
    elif every:
        out.append(f'<p class="calm">Every task is completed.</p>')
    if done:
        out.append(f'<details class="repo hist0{group_classes([classes[t["anchor"]] for t, _ in done])}" id="tasks-done"{"" if opened else OPEN}><summary class="rh"><b>Completed</b> <span class="v">{len(done)}</span></summary>'
                   + "".join(row_html(t, n, classes[t["anchor"]], n) for t, n in done) + "</details>")
    return out or [nodata("No task yet. Start one with /lipok-task in a project's session.")]


# The two palettes, one dict each: every colour the page's CSS names as a var(--x). page_css writes
# them as the default (dark), the system's light scheme and the two theme radios. acc: the brand's
# green (work, merges); ask and wt: what waits; bad: what failed; deep, key: the brand's surfaces.
PALETTES = {
    "dark": {"bg": "#101211", "surface": "#181a19", "sunk": "#121413", "hov": "#242726", "ink": "#eceeec", "sec": "#b6bbb8",
             "mut": "#929895", "line": "#2a2d2b", "acc": "#6aa97c", "acc2": "#93c9a0", "deep": "#0b0c0c", "deep2": "#232725",
             "ond": "#eceeec", "ondm": "#a3a9a5", "pop": "#c9dc8c", "ask": "#e6b75c", "wt": "#d6a344", "bad": "#e98b78",
             "focus": "#c9dc8c", "tint": "#212523", "cpu": "#c3c9c5", "memc": "#7fa9cf", "key": "#262b28", "trunk": "#6d7470",
             "shine": "#f0f6eca6"},
    "light": {"bg": "#f1f4ee", "surface": "#fdfefc", "sunk": "#e6ece1", "hov": "#e4ebde", "ink": "#14251a", "sec": "#43544a",
             "mut": "#5c6b61", "line": "#d6dfd0", "acc": "#2f7a45", "acc2": "#1f6234", "deep": "#173a26", "deep2": "#214b33",
             "ond": "#eef6ea", "ondm": "#b3cdb8", "pop": "#cfe58a", "ask": "#8a5a00", "wt": "#e0a526", "bad": "#b0402c",
             "focus": "#1f6234", "tint": "#dcebd5", "cpu": "#4c5a52", "memc": "#3f719c", "key": "#173a26", "trunk": "#214b33",
             "shine": "#ffffffbf"},
}


def palette(name):
    """A theme's custom properties as one CSS declaration block's body."""
    return "".join(f"--{k}:{v};" for k, v in PALETTES[name].items()) + f"color-scheme:{name}"


def page_css():
    """The page's CSS: the palettes (dark by default, light under the system's light scheme, each
    theme radio its own), the rules that show the checked view and mark the checked theme and view
    in the sidebar (from VIEWS and THEMES), then the rest (CSS_REST)."""
    views = [k for k, _, _ in VIEWS] + ["more"]
    themes = [k for k, _ in THEMES]
    on = "{background:var(--deep2);color:var(--ond);font-weight:600}"
    pick = "{background:var(--tint);color:var(--acc2);font-weight:600}"
    focus = "{outline:2px solid var(--focus);outline-offset:1px}"
    return ("\n" + "".join(f"@property --z{k}{{syntax:\"<number>\";inherits:false;initial-value:1}}" for k in ["", *(k for k, _ in RANGES)]) + "\n.app{" + palette("dark") + "}\n"
            "@media (prefers-color-scheme: light){.app{" + palette("light") + "}}\n"
            + "".join(f"#th-{k}:checked~.app{{{palette(k)}}}\n" for k in themes if k in PALETTES)
            + "body{margin:0;background:" + PALETTES["dark"]["bg"] + ";font:14.5px/21px var(--ui);"
            '--ui:"Segoe UI Variable Text","Segoe UI",system-ui,-apple-system,Roboto,sans-serif;'
            '--dis:Candara,Optima,"Segoe UI Variable Display","Gill Sans",system-ui,sans-serif}\n'
            "@media (prefers-color-scheme: light){body{background:" + PALETTES["light"]["bg"] + "}}\n"
            + "\n.view{display:none}\n"
            + ",".join(f"#v-{k}:checked~.app #view-{k}" for k in views) + "{display:block}\n"
            + ",".join([f"#v-{k}:checked~.app .nav[for=v-{k}]" for k in views] + [f"#v-{k}:checked~.app .nav[for=v-more]" for k in MORE]) + ",\n"
            + ",".join(f"#th-{k}:checked~.app label[for=th-{k}]" for k in themes) + on + "\n"
            + ",".join(f"#v-{k}:focus-visible~.app .nav[for=v-{k}]" for k in views) + ",\n"
            + ",".join(f"#th-{k}:focus-visible~.app label[for=th-{k}]" for k in themes) + focus + "\n"
            # Resources' period: the checked radio shows its blocks (.pc-<key>) and marks its label
            + ",".join(f"#pe-{k}:checked~.app .pc-{k}" for k, _ in PERIODS) + "{display:block}\n"
            + ",".join(f"#pe-{k}:checked~.app .per label[for=pe-{k}]" for k, _ in PERIODS) + pick + "\n"
            + ",".join(f"#pe-{k}:focus-visible~.app .per label[for=pe-{k}]" for k, _ in PERIODS) + focus + "\n"
            # the timeline's range: its zoom (a task too short for one shows all of it) and its labels
            + "".join(f"#tr-{k}:checked~.app .tlc{{--z:var(--z{k},1)}}#tr-{k}:checked~.app .ns-{k},#tr-{k}:checked~.app .no-{k} .ns-all"
                      "{display:block}" for k, _ in RANGES) + "#tr-all:checked~.app .ns-all{display:block}\n"
            + ",".join(f"#tr-{k}:checked~.app .rs label[for=tr-{k}]" for k in [k for k, _ in RANGES] + ["all"]) + pick + "\n"
            + ",".join(f"#tr-{k}:focus-visible~.app .rs label[for=tr-{k}]" for k in [k for k, _ in RANGES] + ["all"]) + focus
            + CSS_REST)


CSS_REST = """
*{box-sizing:border-box;font-variant-numeric:tabular-nums lining-nums!important}
.app{display:grid;grid-template-columns:232px minmax(0,1fr);min-height:100vh;background:var(--bg);color:var(--ink);
font-variant-numeric:tabular-nums lining-nums}
h1,h2,h3,h4{font:inherit;margin:0}p,ul,dl,dd{margin:0}ul{list-style:none;padding:0}
button{font:inherit;color:inherit;background:none;border:0;padding:0;cursor:pointer}
a,label.go{color:var(--acc2);text-decoration:none;cursor:pointer}a:hover,label.go:hover{text-decoration:underline}
:focus-visible{outline:2px solid var(--focus);outline-offset:2px}
input.f{position:fixed;top:0;left:0;opacity:0;pointer-events:none}
.g{width:16px;height:16px;flex:none;display:block;fill:none;stroke:currentColor;stroke-width:1.6;stroke-linecap:round;
stroke-linejoin:round;color:var(--mut)}
.g .gf{fill:currentColor;stroke:none}.g .gk{stroke:var(--surface);stroke-width:1.8}
.g-merged{color:var(--acc)}.g-review,.g-waiting,.g-stalled,.g-decision{color:var(--ask)}
.lf{display:block;flex:none;width:16px;height:16px;background:linear-gradient(var(--lv,var(--surface)),var(--lv,var(--surface))) 50% 74%/1.5px 46% no-repeat,var(--acc);
clip-path:polygon(50% 0%,58% 8%,67% 16%,76% 24%,85% 33%,93% 44%,98% 55%,100% 69%,99% 78%,96% 86%,91% 92%,85% 97%,78% 99%,71% 100%,63% 98%,56% 94%,50% 87%,44% 94%,37% 98%,29% 100%,22% 99%,15% 97%,9% 92%,4% 86%,1% 78%,0% 69%,2% 55%,7% 44%,15% 33%,24% 24%,33% 16%,42% 8%)}
.muted,.nodata,.mut,.v{color:var(--mut)}.v{font:400 14px/20px var(--ui)}.small{font-size:13px;line-height:20px;margin:4px 0}
.nodata{padding:4px 0}.hot,.warn{color:var(--ask)}.bad{color:var(--bad)}.ok,.c1{color:var(--acc2)}.mono,.iid{font-family:var(--ui);color:var(--mut)}
/* the sidebar */
.side{position:sticky;top:0;height:100vh;overflow-y:auto;display:flex;flex-direction:column;background:var(--deep);color:var(--ond);padding:24px 16px 20px}
.brand{display:flex;align-items:center;gap:12px;font:700 26px/36px var(--dis);padding:0 4px 24px}
.bm{width:40px;height:40px;flex:none;display:grid;place-items:center;background:var(--pop);border-radius:12px 4px 12px 12px}
.bm .lf{width:26px;height:26px;background:linear-gradient(var(--pop),var(--pop)) 50% 74%/2px 46% no-repeat,#173a26}
.nav{position:relative;display:flex;align-items:center;gap:10px;height:40px;padding:0 12px;border-radius:12px 4px 12px 12px;color:var(--ondm);font-size:15px;cursor:pointer;white-space:nowrap}
.nav:hover{background:var(--deep2);color:var(--ond)}.nav svg{width:16px;height:16px;flex:none;fill:none;stroke:currentColor;stroke-width:1.8;stroke-linecap:round;stroke-linejoin:round}
.badge{margin-left:auto}.nav[for=v-inbox] .badge{color:var(--pop);font-weight:600}
.mlist{padding:4px 8px}.mrow{height:auto;min-height:60px;padding:8px 12px;color:var(--ink);white-space:normal}.mrow b,.mrow .s{display:block}.mrow .s{color:var(--mut);font-size:14px;line-height:20px}.mrow:hover{background:var(--tint);color:var(--ink)}.mth{max-width:360px;margin:0 40px}.mth label{display:grid;place-items:center;min-height:44px}
.pj{padding-top:20px}.pj h2{color:var(--ondm);font-size:14px;line-height:20px;padding:0 12px 4px}
.pj label.go{display:flex;align-items:center;gap:10px;min-height:32px;padding:0 12px;color:var(--ondm);font-size:14px;border-radius:8px}
.pj label.go:hover{color:var(--ond);background:var(--deep2);text-decoration:none}.pj .el{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}
.side .g{color:var(--ondm)}.side .g-review,.side .g-waiting,.side .g-stalled,.side .g-decision{color:#f0c260}.side .g .gk{stroke:var(--deep)}.side .pj .lf{--lv:var(--deep);background-color:var(--pop)}
.foot{margin-top:auto;padding:20px 12px 0;font-size:14px;line-height:24px;color:var(--ondm)}
.foot .fr{display:flex;justify-content:space-between;gap:8px}.foot .fr b{font-weight:400;color:var(--ond)}.foot .fr .hot{color:#f0c260}
.foot label.go{color:inherit;display:block}.foot label.go:hover{text-decoration:none;color:var(--ond)}
.theme{display:flex;margin:12px -4px 0}.theme label{flex:1;text-align:center;border-radius:8px 4px 8px 8px;cursor:pointer}.theme label:hover{color:var(--ond)}
.conn{display:flex;align-items:center;gap:8px;margin-top:8px}.conn i{width:8px;height:8px;border-radius:50%;background:var(--ondm)}.conn.on i{background:var(--pop)}
.conn.wait i{background:#f0c260}.conn.off i{background:#e98b78}
/* page parts */
.main{min-width:0;padding-bottom:64px}.view{min-width:0}
.view>*,.asks,.more0>*{margin-left:40px;margin-right:40px}
.head,.vh{background:var(--surface);border-bottom:1px solid var(--line);margin:0 0 24px!important;padding:24px 40px}
.head{display:flex;flex-wrap:wrap;align-items:center;gap:16px 48px}.hd{flex:1 1 320px;min-width:0}
h1{font:700 34px/40px var(--dis);letter-spacing:-.01em;text-wrap:balance;overflow-wrap:anywhere}h1.long{font-size:28px;line-height:34px}h1 label.go{color:inherit}
.crumb{color:var(--acc2);font-weight:600;font-size:14px;line-height:20px}.crumb span{color:var(--mut);font-weight:400;margin-left:4px}
.sub{color:var(--sec);font-size:15px;line-height:22px;margin-top:4px;overflow-wrap:anywhere}.head .sub{display:flex;gap:8px;align-items:flex-start}.sub .g,.sub .lf{margin-top:3px}.sub b{font-weight:600;color:var(--ink);white-space:nowrap}
.head h1{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden}.head .sub>span:last-child{display:-webkit-box;-webkit-box-orient:vertical;-webkit-line-clamp:2;overflow:hidden}
.fl0{margin-top:4px}.fl0 ul{list-style:none;margin:4px 0 0;padding:0;max-height:240px;overflow:auto}.fl0 li{display:grid;grid-template-columns:16px minmax(0,1fr) auto;gap:0 8px;align-items:center;min-height:28px;font-size:14px;line-height:20px}.fl0 li b{font-weight:600}
.vh .th{display:flex;flex-wrap:wrap;gap:8px 16px;align-items:baseline;margin-top:4px}
.view>h2,.ph,.sh h2,.nsec>h2,.more0>h2{font:700 19px/28px var(--dis)}.view>h2,.more0>h2{margin-top:28px;margin-bottom:8px}.ph{display:flex;align-items:baseline;gap:12px;flex-wrap:wrap}.ph .v,.ph label.go{margin-left:auto}.ph label.go{font:400 14px/20px var(--ui)}
.sh{display:flex;justify-content:space-between;align-items:baseline;gap:12px;margin-top:28px;margin-bottom:8px}
h3{font-weight:600;margin:0 0 8px}h4{font-weight:600;color:var(--sec);margin:12px 0 4px}
.panel,.box,.who,.repo{background:var(--surface);border:1px solid var(--line);border-radius:18px 4px 18px 18px;padding:16px 20px;min-width:0}
.view>.panel{margin-top:16px;margin-bottom:16px}
.twig{display:flex;flex-wrap:wrap;gap:4px 12px;border-bottom:2px solid var(--trunk);padding-bottom:1px}.tg0{display:inline-flex;gap:3px}
.twig .lf{width:20px;height:19px}.twig .no{position:relative;background:var(--mut)}.twig .no:before{content:"";position:absolute;inset:1.5px;background:var(--surface);clip-path:inherit}.twig .cu{position:relative;background:var(--acc2)}.twig .cu:before{content:"";position:absolute;inset:2px;background:var(--pop);clip-path:inherit}
.prog{display:inline-block;max-width:min(100%,480px)}.pt{display:block;margin-top:8px;color:var(--sec)}.pt b{color:var(--ink)}
.bar{display:block;height:8px;border-radius:4px;background:var(--sunk);overflow:hidden;min-width:60px}.prog>.bar{width:260px;max-width:100%}.bar i{display:block;height:100%;background:var(--acc)}.bar i.hot{background:var(--wt)}
.prm{display:flex;align-items:center;gap:12px;padding-left:32px;border-left:1px solid var(--line)}.prm .big{font:700 32px/40px var(--dis)}.prm .pt{margin:0;font-size:14px;line-height:20px}
.fh,.fa,.idt{display:none}
.pill{display:inline-block}.pill::first-letter{text-transform:uppercase}details.group{margin-top:16px}.sw{display:flex;flex-wrap:wrap;gap:4px;margin-bottom:16px}.sw label,.filters label,.per label,.seg label,.seg button,.tg{display:inline-flex;align-items:center;gap:6px;min-height:32px;padding:0 10px;border-radius:10px 4px 10px 10px;color:var(--sec);cursor:pointer;white-space:nowrap}
.sw label:hover,.filters label:hover,.per label:hover,.seg label:hover,.seg button:hover,.tg:hover{background:var(--hov);color:var(--ink)}.sw .lf,.sw .g{width:14px;height:14px}
.asks{margin-bottom:24px}.al{display:grid;grid-template-columns:repeat(3,minmax(0,1fr));gap:16px;margin-top:8px}.calm{color:var(--sec)}
.al label.go{display:flex;flex-direction:column;padding:16px 20px;border-radius:18px 4px 18px 18px;background:var(--surface);border:1px solid var(--line);color:var(--ink)}
.al label.go:hover{text-decoration:none;border-color:var(--acc)}.al .q{font:700 17px/24px var(--dis)}.al .y{color:var(--sec);margin:4px 0 12px;overflow-wrap:anywhere}.al .o{display:flex;justify-content:space-between;gap:12px;margin-top:auto;color:var(--mut)}.al .o b{font-weight:600;color:var(--ask)}
.al label.go:first-child{background:var(--key);border-color:var(--key);color:var(--ond)}.al label.go:first-child :is(.y,.o){color:var(--ondm)}.al label.go:first-child .o b{color:var(--pop)}.al label.go:first-child:hover{background:var(--deep2)}
/* the timeline */
.tl{--lab:164px;--lh:68px;--bh:10px;--nh:20px;--th:52px;--pad:44px;--by:calc((var(--lh) - var(--nh) - var(--bh))/2 + var(--nh) + 1px);--nt:calc((var(--lh) - var(--nh) - var(--bh))/2 - 1px);position:relative;padding:16px 24px 20px}
.tl .below{--by:calc((var(--lh) - var(--nh) - var(--bh))/2 - 1px);--nt:calc((var(--lh) - var(--nh) - var(--bh))/2 + var(--bh) + 1px)}
.tl.many{--lh:40px;--bh:8px;--nh:18px;--lab:220px}
.tl-bar{display:flex;flex-wrap:wrap;align-items:center;gap:4px 14px;padding-bottom:12px}.rng{color:var(--mut)}.ctl{display:flex;flex-wrap:wrap;gap:4px 12px;margin-left:auto}.seg{display:inline-flex;gap:2px}.seg .g{color:inherit}
.lgd{display:flex;flex-wrap:wrap;gap:4px 16px;width:100%;color:var(--sec);font-size:14px}.lgd span:before{content:"";display:inline-block;width:16px;height:8px;margin-right:6px;background:var(--acc);clip-path:polygon(0 40%,100% 0,100% 100%,0 60%)}
.lgd .k2:before{background:var(--wt)}.lgd .k3:before,.lgd .k4:before{width:10px;height:10px;clip-path:circle(50%);background:var(--acc2)}.lgd .k4:before{background:var(--bad)}.lgd .k5:before{width:8px;clip-path:polygon(50% 0,100% 60%,75% 100%,25% 100%,0 60%)}.lgd .k6:before{width:12px;height:12px;clip-path:none;background:var(--wt);opacity:.35;vertical-align:-1px}
.tls{overflow:auto hidden;direction:rtl;scrollbar-width:thin;scrollbar-color:var(--line) transparent}.tlc{direction:ltr;position:relative;isolation:isolate;width:calc(var(--lab) + (100% - var(--lab))*var(--z,1))}
.tr{display:grid;grid-template-columns:var(--lab) minmax(0,1fr);position:relative}.tr>.pl{position:relative;min-width:0}.geo{position:absolute;inset:0 var(--pad) 0 0}
.gridr{position:absolute;inset:0 0 28px;z-index:-3}.gr{position:absolute;top:0;bottom:0;right:0;background-image:linear-gradient(90deg,var(--line) 1px,transparent 1px);background-repeat:repeat-x}
.lane{height:var(--lh)}.lh{position:sticky;left:0;z-index:4;display:flex;align-items:center;gap:10px;min-width:0;background:var(--surface);padding-right:8px}
.ln{min-width:0}.tn{display:block;font-weight:600;white-space:nowrap}.tn i{font-style:normal}.ts{display:block;color:var(--mut);font-size:14px;line-height:18px;white-space:nowrap}
.l-idle .tn{font-weight:400;color:var(--sec)}.l-running .ts{color:var(--acc2);font-weight:600}:is(.l-review,.l-waiting,.l-stalled,.l-decision) .ts{color:var(--ask);font-weight:600}
.l-running:before{content:"";position:absolute;inset:2px 0;z-index:-2;background:var(--tint);border-radius:12px 4px 12px 12px}.l-running .lh{margin:2px 0;background:var(--tint);border-radius:12px 0 0 12px;box-shadow:inset 3px 0 var(--acc);padding-left:10px}.l-running .lh .lf{width:20px;height:20px;--lv:var(--tint)}
.many .ln{display:grid;grid-template-columns:52px minmax(0,1fr);gap:8px;align-items:baseline;flex:1}.sx i{font-style:normal}.many .sx{display:inline-block}.many .sx i{display:none}.many .sx::first-letter{text-transform:uppercase}.many .ts{overflow:hidden;text-overflow:ellipsis}.many .l-running .lh .lf{width:16px;height:16px}
.run{position:absolute;top:0;height:100%;min-width:6px;color:var(--ink)!important;text-decoration:none!important}.run .bar{position:absolute;left:0;right:0;top:var(--by);height:var(--bh);min-width:0;border-radius:0;background:var(--acc);clip-path:polygon(0 38%,100% 0,100% 100%,0 62%)}
.run .bar i{position:absolute;top:0;bottom:0;height:auto;background:var(--wt)}.l-idle .run .bar{opacity:.75}
.run .nw{position:absolute;left:0;top:var(--nt);container-type:inline-size;height:var(--nh)}.run .rn{display:block;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;line-height:var(--nh);font-size:14px;padding-right:8px}@container (max-width:36px){.run .rn{display:none}}
.edge .nw{left:auto;right:-36px;width:max-content!important;max-width:180px;container-type:normal}.edge .rn{padding:0}
.run:is(:hover,:focus-visible,.sel) .bar{background:var(--acc2)}.run:is(:hover,.sel) .rn,.s-running .rn{font-weight:700}
.gt{position:absolute;top:calc(var(--by) + var(--bh)/2);width:10px;height:10px;margin:-5px 0 0 -5px;border-radius:50%;background:var(--acc2);box-shadow:0 0 0 2px var(--surface)}.gt.no{background:var(--bad)}
.cap{position:absolute;right:-9px;top:calc(var(--by) + var(--bh)/2 - 9px);width:18px;height:18px;background:var(--pop);box-shadow:inset 0 0 0 2px var(--acc2);border-radius:12px 2px 12px 12px;transform:rotate(45deg)}:is(.s-review,.s-waiting,.s-stalled,.s-decision,.s-idle,.s-unknown) .cap{background:var(--wt);box-shadow:none}
.run .bar .flow{inset:0;overflow:hidden;background:none}.flow:before{content:"";position:absolute;inset:0 0 0 -32px;background:radial-gradient(circle at 16px 50%,var(--shine) 0 3px,transparent 3.6px) 0 0/32px 100%;animation:flow 1.6s steps(32) infinite}html[data-g] .flow:not(.on):before{animation:none}@keyframes flow{to{transform:translateX(32px)}}
.mg{position:absolute;width:24px;overflow:visible;pointer-events:none;z-index:-1;fill:none;stroke:var(--acc);opacity:.7;top:calc(var(--by) + var(--bh)/2);height:calc(var(--lh)*(var(--k) + 1) - var(--by) - var(--bh)/2 + var(--th)/2)}.mg path{stroke-width:2;vector-effect:non-scaling-stroke;stroke-linecap:round}
.below .mg{top:auto;bottom:calc(var(--lh) - var(--by) - var(--bh)/2);height:calc(var(--lh)*var(--k) + var(--by) + var(--bh)/2 + var(--th)/2);transform:scaleY(-1)}.many .mg{stroke:var(--mut);opacity:.35}.many .mg path{stroke-width:1}
.trunk{height:var(--th)}.trunk .lh{display:block;padding-top:8px}.stem{position:absolute;left:0;right:var(--pad);top:50%;height:8px;margin-top:-4px;border-radius:4px;background:var(--trunk)}
.ns{display:none}.node{position:absolute;top:calc(50% - 26px);width:22px;height:21px;margin-left:-11px}.node:before{content:"";position:absolute;inset:0;background:var(--acc);clip-path:polygon(50% 0%,67% 16%,85% 33%,98% 55%,100% 69%,96% 86%,85% 97%,71% 100%,56% 94%,50% 87%,44% 94%,29% 100%,15% 97%,4% 86%,0% 69%,2% 55%,15% 33%,33% 16%)}
.node.dn{top:calc(50% + 5px)}.node.dn:before{transform:rotate(180deg)}.node b{position:absolute;inset:0;display:grid;place-items:center;font-size:12px;line-height:14px;padding-top:3px;color:var(--surface)}.node.rel:before{background:var(--wt)}
.nowline{position:absolute;top:0;bottom:0;right:0;border-left:2px solid var(--acc);opacity:.4}
.mstrip{height:46px;border-top:1px solid var(--line);margin-top:0}.trunk+.mstrip,.lane+.mstrip{margin-top:8px}.mstrip .lh{justify-content:space-between;padding-right:14px}.mstrip .tn{font-weight:400;color:var(--sec)}.mv{font-weight:600}
.mstrip svg,.chart svg{position:absolute;inset:4px 0 0;width:100%;height:calc(100% - 4px)}.ml{fill:none;stroke-width:1.6;vector-effect:non-scaling-stroke;stroke-linejoin:round}.ar{stroke:none}
.m-cpu .ml{stroke:var(--cpu)}.m-cpu .ar{fill:var(--cpu);opacity:.16}.m-mem .ml{stroke:var(--memc)}.m-mem .ar{fill:var(--memc);opacity:.22}.m-mem .mv,.m-mem .cl0 b{color:var(--memc)}
.gband,.nod{position:absolute;top:0;bottom:0}.gband{background:var(--wt);opacity:.14}.nod{background:repeating-linear-gradient(135deg,transparent 0 5px,var(--line) 5px 6px)}
.axis{height:28px}.axis span:not(.lh,.ts){position:absolute;top:6px;transform:translateX(-50%);white-space:nowrap;color:var(--mut);font-size:14px;line-height:20px}.axis .dy{color:var(--ink)!important;font-weight:600}.axis .nwl{left:100%;color:var(--acc2)!important;font-weight:700}.past .axis .nwl{transform:translateX(-60%)}
.tln{padding-top:8px}
/* a run's details: under the timeline on a wide screen, the timeline itself on a phone */
.runs{margin-top:16px}.kv,.kv0{display:grid;grid-template-columns:104px minmax(0,1fr);gap:8px 16px}.kv dt,.kv>span{color:var(--mut)}.kv dd,.kv b{font-weight:400;overflow-wrap:anywhere}.lk{display:inline-flex;gap:6px;align-items:center;margin-right:16px}.lk .g,.lk .lf{width:14px;height:14px}.rt{display:flex;gap:10px;font:700 20px/28px var(--dis)}.rt .g,.rt .lf{margin-top:6px}
.rb{min-width:0}.r1,.r2{display:flex;gap:8px;align-items:center}.r1 b{overflow:hidden;text-overflow:ellipsis;white-space:nowrap}.r1 time,.r2>span+span{margin-left:auto;white-space:nowrap}.r2{color:var(--sec);font-size:14px;line-height:20px}.r2 em{font-style:normal;color:var(--ask)}
@media (min-width:701px){.runs{background:var(--tint);border-color:transparent}.runs>h3,.rd,.rd>summary,.older>summary{display:none}.older{display:block}.rd.def,.rd:has(:target),.rd.sel{display:block}.rd::details-content,.older::details-content{content-visibility:visible;display:block}
.runs:has(:target) .rd.def:not(:has(:target)),.runs:has(.sel) .rd:not(.sel){display:none}.rdb{display:grid;grid-template-columns:260px minmax(0,1fr);gap:0 32px;scroll-margin:40vh;outline:0}.rdb .kv{grid-template-columns:96px minmax(0,1fr) 96px minmax(0,1fr)}.runs .kv dt{color:var(--sec)}}
.low{display:grid;grid-template-columns:repeat(2,minmax(0,1fr));gap:16px;margin-top:16px;align-items:start}
/* the plan */
.tree{margin-top:8px}.long>.tree{max-height:640px;overflow:auto;scrollbar-width:thin;scrollbar-color:var(--line) transparent}.item>summary{display:flex;align-items:baseline;gap:8px;padding:6px 0;cursor:pointer;list-style:none}.item>summary::-webkit-details-marker,.rd>summary::-webkit-details-marker{display:none}.item .item{margin-left:7px;padding-left:16px;border-left:2px solid var(--line)}.item .item.cur{border-color:var(--acc)}
.it{flex:1;min-width:0;overflow-wrap:anywhere}.item.cur>summary .it{font-weight:600}.item.drop>summary .it{text-decoration:line-through;color:var(--mut)}.item>summary .r{display:inline-flex;gap:12px;flex:none;color:var(--mut);white-space:nowrap;font-size:14px}.item>summary .mb .bar{display:none}.item:target>summary{background:var(--tint)}
.m{width:16px;flex:none;text-align:center}.m.x{color:var(--acc)}.m.w{color:var(--acc2)}.m.s{color:var(--ask);font-weight:700}.m.o{color:var(--mut)}.tag,.dep{color:var(--mut);font-weight:400}.ib{padding:0 0 8px 24px}.ib .full{overflow-wrap:anywhere}
ul.ev li{display:grid;grid-template-columns:92px minmax(0,1fr);gap:12px;padding:6px 0;overflow-wrap:anywhere}
/* lists, tables, states */
p,li,dd,td{overflow-wrap:anywhere}.pill,.sc{color:var(--mut);white-space:nowrap}:is(.pill,.sc):is(.p-idle,.p-done,.p-nd){color:var(--mut)}:is(.pill,.sc):is(.p-run,.p-close,.p-task){color:var(--acc2);font-weight:600}:is(.pill,.sc):is(.p-wait,.p-warn,.w-ci,.w-res,.w-rev,.w-mgr,.w-dec,.w-stl){color:var(--ask)}:is(.pill,.sc):is(.p-stop,.w-blk){color:var(--bad);font-weight:600}
.filters{display:flex;flex-wrap:wrap;align-items:center;gap:0 4px;margin-bottom:8px}.two>div{display:flex;flex-wrap:wrap;align-items:center;gap:0 4px;width:100%}.fl{color:var(--mut);margin:0 4px 0 12px}.fl:first-child{margin-left:0}.filters .c{color:var(--mut)}.nm{display:none}.nm.on{display:block}
.repo{padding:0;margin-bottom:16px;overflow:hidden}.rh{padding:12px 20px;border-bottom:1px solid var(--line)}.rh:has(+.hist){border-bottom:0}.prow+.prow{border-top:1px solid var(--line)}.prow>label.go{display:grid;grid-template-columns:16px minmax(0,1fr) 140px 200px;gap:4px 16px;align-items:center;padding:12px 20px;color:var(--ink)}.prow>label.go:hover{background:var(--hov);text-decoration:none}.prow>div{padding:12px 20px}
.prow .rt0{min-width:0;display:flex;flex-direction:column;overflow-wrap:anywhere}.title{font-weight:600}.mb{display:flex;align-items:center;gap:12px}.mb .bar{flex:1}.mb .pt{margin:0;white-space:nowrap}
details>summary{cursor:pointer}details.hist,details.more,details.tech{color:var(--ink)}.repo .hist{border-top:1px solid var(--line);padding:10px 20px}.repo .hist .scroll{margin-top:8px}
.scroll{overflow-x:auto}table{width:100%;border-collapse:collapse}th:first-letter{text-transform:uppercase}th{text-align:left;font-weight:600;color:var(--sec);white-space:nowrap;padding:6px 16px 8px 0;border-bottom:2px solid var(--trunk)}td{padding:8px 16px 8px 0;border-bottom:1px solid var(--line);vertical-align:top}th:last-child,td:last-child{padding-right:0}.n{text-align:right}
.stats{display:flex;flex-wrap:wrap;gap:4px 24px}.notes{padding:4px 0 8px;color:var(--sec)}.note{margin:40px 40px 0;color:var(--mut);font-size:14px;overflow-wrap:anywhere}.full{white-space:pre-wrap;overflow-wrap:anywhere}
.lanes{display:flex;flex-wrap:wrap;gap:4px 24px;margin-bottom:8px;color:var(--sec)}.lane0 b{color:var(--ink)}.now{margin-bottom:16px;overflow-wrap:anywhere}.more0{margin-top:16px}.more0>*{margin-top:16px!important}.view>.more0{margin-left:0;margin-right:0}
/* inbox */
#view-inbox>*{margin-left:0;margin-right:0}.inbox{display:grid;grid-template-columns:minmax(320px,440px) minmax(0,1fr);min-height:100vh}.il{padding:24px 20px;border-right:1px solid var(--line)}.il>:not(label){padding-left:14px;padding-right:14px}.il h2{font:700 17px/24px var(--dis);padding-top:24px;padding-bottom:4px}
.il .ir{display:grid;grid-template-columns:16px minmax(0,1fr) auto;gap:12px;padding:12px 14px;border-radius:14px 4px 14px 14px;cursor:pointer}.ir:hover{background:var(--hov)}.ir .g{margin-top:3px}.ir b,.ir span span{display:block}.ir b{font-weight:600}.ir .s{color:var(--sec);overflow-wrap:anywhere}.ir .p,.ir .w{color:var(--mut);font-size:14px}
.idt{background:var(--surface);padding:32px 48px;min-height:100vh}.idt .ph{margin:24px 0 8px}.idt .prog{margin-top:16px}.idt>*{max-width:760px}.idt .h1{font:700 28px/34px var(--dis);letter-spacing:-.01em;margin:0}.bk{display:none}
.need{display:grid;grid-template-columns:minmax(0,1fr) auto;gap:4px 24px;padding:12px 0;border-top:1px solid var(--line)}.need .act{color:var(--sec)}.need .why{overflow-wrap:anywhere}.dec{margin:24px 0 8px;padding:20px 24px;border-radius:4px 20px 20px 20px;background:var(--key);color:var(--ond)}.dec h2{font:700 22px/30px var(--dis)}.dec p{color:var(--ondm);overflow-wrap:anywhere}.dec a{color:var(--pop)}
/* analytics: denser */
.nums{display:grid;grid-template-columns:repeat(auto-fit,minmax(128px,1fr));gap:1px;background:var(--surface);border:1px solid var(--line);border-radius:18px 4px 18px 18px;overflow:hidden;margin:8px 0 12px}.nums div{box-shadow:0 0 0 1px var(--line);padding:10px 16px}.nums dt{color:var(--sec);font-size:14px}.nums dd{font:700 20px/26px var(--dis)}
.an{display:grid;grid-template-columns:minmax(0,1fr) 340px;gap:12px}.an .panel{padding:12px 16px}.an .ph{font-size:16px;line-height:24px;margin-bottom:4px}.wide{grid-column:1/-1}.an>.wt0{grid-row:span 2}.evt{margin-top:12px!important}.evt td{white-space:nowrap}
.ct{display:grid;grid-template-columns:84px minmax(0,1fr);gap:12px}.ct+.ct{margin-top:8px}.cl0{display:flex;flex-direction:column}.chart{position:relative;height:84px;background:var(--sunk);overflow:hidden}.cx{position:relative;height:24px;margin-left:96px;color:var(--mut)}.cx span{position:absolute;top:4px;white-space:nowrap}.cx .nwl{right:0;color:var(--acc2)}.gk:before{content:"";display:inline-block;width:12px;height:12px;margin-right:6px;background:var(--wt);opacity:.35;vertical-align:-1px}
.wts li{display:grid;grid-template-columns:60px minmax(0,1fr);gap:12px;padding:6px 0}.wts li+li{border-top:1px solid var(--line)}.wts b{color:var(--ask);font-weight:600}.wts .mut{display:block}.spl li{display:grid;grid-template-columns:52px minmax(0,1fr) 200px;gap:12px;align-items:center;padding:4px 0}.spl .v{text-align:right}
.sb{display:flex;height:10px;gap:2px;overflow:hidden;border-radius:2px 6px 6px 6px}.s1{background:var(--acc)}.s2{background:var(--wt)}.s3{background:var(--sunk)}.tb{width:24%}td.tb{vertical-align:middle}.stt{display:flex;gap:8px;align-items:center}.stt .id{color:var(--mut);min-width:24px}.rtab td{padding-top:6px;padding-bottom:6px;white-space:nowrap}
th button{font-weight:600}th button:hover{color:var(--ink)}th[aria-sort=ascending] button:after{content:" \\2191"}th[aria-sort=descending] button:after{content:" \\2193"}
/* resources, usage, agents */
.strip{display:grid;grid-template-columns:repeat(auto-fit,minmax(200px,1fr));gap:1px;background:var(--line);border:1px solid var(--line);border-radius:18px 4px 18px 18px;overflow:hidden}.mt{background:var(--surface);padding:14px 20px;display:flex;flex-direction:column;gap:6px;min-width:0}.mh{display:flex;justify-content:space-between;gap:8px;color:var(--sec);font-size:14px}.strip .mv{font:700 26px/32px var(--dis)}.mv .u{font:400 14px/20px var(--ui);color:var(--mut);margin-left:4px}.mv .na{font-size:17px;color:var(--mut)}.ms{color:var(--mut);font-size:14px;line-height:20px;overflow-wrap:anywhere}
.rstate,.per{display:flex;flex-wrap:wrap;align-items:center;gap:4px 8px;margin-top:20px;margin-bottom:8px}.pc{display:none}.charts{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(440px,100%),1fr));gap:16px}.cs{color:var(--mut)}.cs b{color:var(--ink)}svg.chart{display:block;width:100%;height:140px;margin-top:8px}svg.chart .line{fill:none;stroke:var(--acc);stroke-width:1.8;vector-effect:non-scaling-stroke}svg.chart .area{fill:var(--acc);opacity:.14}svg.chart .gap{fill:var(--line)}.gapk{display:inline-block;width:10px;height:10px;background:var(--line)}.ax{display:flex;justify-content:space-between;color:var(--mut)}
.rcols,.uaccs{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(360px,100%),1fr));gap:16px;margin-top:16px;margin-bottom:16px}.dk{display:flex;gap:12px;padding:6px 0}.dk .muted{flex:1}
.uah,.uwh{display:flex;flex-wrap:wrap;align-items:baseline;gap:4px 12px}.uw{margin-top:16px}.uwh .ur{margin-left:auto;color:var(--mut)}.ubar{position:relative;height:10px;background:var(--sunk);border-radius:4px;margin:8px 0}.ubar .uf{position:absolute;inset:0 auto 0 0;background:var(--acc);border-radius:4px}.ubar .uf.warn{background:var(--wt)}.ubar .uf:is(.drain,.stop){background:var(--bad)}.ubar .mk{position:absolute;top:-3px;bottom:-3px;width:2px;margin-left:-1px;background:var(--ink)}.ubar .mk-w{background:var(--ask)}.ubar .mk-s{background:var(--bad)}.ums{color:var(--mut)}.ums b{color:var(--ink)}.usus,.uaff,.uhist{margin-top:8px}.uline{margin-bottom:20px}
.ngh{font-weight:600;color:var(--sec);margin-top:20px;margin-bottom:8px}.agg{columns:480px 2;column-gap:16px}.agt{break-inside:avoid;margin:0 0 16px}.agh{display:flex;flex-wrap:wrap;align-items:baseline;gap:4px 12px;font-weight:600}.agh .muted{font-weight:400}.agh .pill{margin-left:auto}.ag0{padding:10px 0;border-top:1px solid var(--line)}.ag0.ex{margin-left:20px}.ah{display:flex;flex-wrap:wrap;gap:0 12px;align-items:baseline}.ah .mono{overflow-wrap:anywhere}.ad,.am{overflow-wrap:anywhere}.am{color:var(--mut);font-size:14px;line-height:20px}.agent{padding:8px 0;border-top:1px solid var(--line)}.det>summary{font-size:14px;line-height:20px}
.sid{white-space:nowrap}details.sid{display:inline-block;vertical-align:top;max-width:100%}details.sid>summary{color:inherit;list-style:none;text-decoration:underline dotted;text-underline-offset:3px}details.sid>summary::-webkit-details-marker{display:none}label.go+.sid{margin-left:8px;color:var(--mut)}.fid{display:inline-flex;flex-wrap:wrap;align-items:center;gap:0 8px;white-space:normal}.fid code{font:inherit;color:var(--ink);overflow-wrap:anywhere;user-select:all;-webkit-user-select:all}.fid button{min-height:28px;padding:0 8px;border-radius:8px 4px 8px 8px;color:var(--acc2);font-weight:600}
.feed td:last-child{overflow-wrap:anywhere;min-width:200px}.feed td.mono,.feed td:nth-child(-n+4){white-space:nowrap}li.session:target{background:var(--tint)}
/* the served page's script: zoom, choice, full screen, connection */
.tl[data-k] .ns{display:none!important}.tl[data-k="all"] .ns-all,.tl[data-k="3h"] .ns-3h,.tl[data-k="12h"] .ns-12h,.tl[data-k="24h"] .ns-24h,.tl[data-k="3d"] .ns-3d{display:block!important}.tl.nar[data-k=all] .axis .ns-all span:not(:nth-child(3n+1)){visibility:hidden}.tl[data-k]:not(.nar) .rs label{background:none!important;color:var(--sec)!important;font-weight:400!important}
.seg button[aria-pressed=true],.tg[aria-pressed=true]{background:var(--tint);color:var(--acc2);font-weight:600}.seg button{min-width:32px;justify-content:center}
.links{position:absolute;inset:0;width:100%;height:100%;pointer-events:none;overflow:visible;z-index:2;fill:none}.dp{stroke-width:2.5;stroke-linecap:round;stroke:var(--acc2)}.dp.u{stroke:var(--ask)}
.tl.dim .run:not(.rel){opacity:.3}.tl.dim .mg:not(.rel){opacity:.12}.run.sel .bar{box-shadow:none;background:var(--acc2)}.tl.act .l-idle{display:none}
.brush{margin-top:8px;height:36px}.brush .lh{align-items:center}.brush .pl{background:var(--sunk);border-radius:8px 4px 8px 8px;overflow:hidden;cursor:crosshair;touch-action:none}.brush .b{position:absolute;height:2px;min-width:2px;background:var(--acc)}.brush .b:is(.s-review,.s-waiting,.s-stalled,.s-decision){background:var(--wt)}
.win{position:absolute;top:0;bottom:0;box-shadow:0 0 0 9999px color-mix(in srgb,var(--bg) 60%,transparent);border-radius:6px;cursor:grab}.win b{position:absolute;top:0;bottom:0;width:12px;cursor:ew-resize}.win .l{left:0;border-left:3px solid var(--acc2)}.win .r{right:0;border-right:3px solid var(--acc2)}
#tip{position:fixed;z-index:60;width:320px;padding:12px 16px;background:var(--surface);color:var(--ink);border:1px solid var(--line);border-radius:14px 4px 14px 14px;box-shadow:0 8px 24px rgba(0,0,0,.18);pointer-events:none}#tip .rt{display:flex;font-size:17px;line-height:24px;margin-bottom:4px}#tip .rt .g,#tip .rt .lf{margin-top:4px}#tip .kv{display:grid;grid-template-columns:88px minmax(0,1fr);gap:4px 12px}
html.lock{overflow:hidden}.tl.fs{display:block!important;position:fixed;inset:0;z-index:40;overflow:auto;margin:0!important;border:0;border-radius:0}.cmp .ln{display:flex;gap:8px;align-items:baseline}.tl.cmp{--nh:14px;--bh:6px}.cmp .run .rn{font-size:12px}
.runs.fsd{position:fixed;z-index:41;left:0;right:0;bottom:0;margin:0!important;border-radius:0;max-height:40vh;overflow:auto;display:block}.runs.fsd>:not(:has(.sel),.sel),.runs.fsd .rd:not(.sel){display:none}
#ban{position:sticky;top:0;z-index:20;display:flex;flex-wrap:wrap;gap:4px 16px;padding:12px 40px;background:var(--wt);color:#231a04}#ban[hidden],#tip[hidden]{display:none}#ban button{font-weight:600;text-decoration:underline}
.brand button{margin-left:auto;width:32px;height:32px;display:grid;place-items:center;border-radius:8px;color:var(--ondm)}.brand button:hover{background:var(--deep2)}.brand button .g{color:inherit}.rh1 button{display:none}
@media (min-width:1101px){#v-more,.mb0{display:none}.slim{grid-template-columns:72px minmax(0,1fr)}.slim .brand{flex-direction:column;padding:0 0 16px}.slim .brand b,.slim .nav span:not(.badge),.slim .pj,.slim .foot>:not(.conn),.slim .conn span{display:none}.slim .brand button{margin:0}.slim .nav{justify-content:center;padding:0}.slim .badge{position:absolute;top:2px;right:4px;font-size:12px;line-height:16px}.slim .conn{justify-content:center}}
@media (max-width:1300px){.ctl{margin-left:0}.rdb .kv{grid-template-columns:96px minmax(0,1fr)!important}}
@media (max-width:1100px){.app{grid-template-columns:minmax(0,1fr)}.side{position:fixed;inset:auto 0 0;height:auto;z-index:30;display:grid;grid-template-columns:repeat(5,minmax(0,1fr));gap:4px;overflow:hidden;padding:4px 8px calc(4px + env(safe-area-inset-bottom,0px))}.side .brand,.pj,.foot,.side .mo{display:none}.side .nav{flex-direction:column;justify-content:center;height:52px;padding:0;gap:2px;font-size:13px;line-height:18px}.side .nav svg{width:20px;height:20px}.side .badge{position:absolute;top:2px;left:calc(50% + 12px);margin:0;font-size:12px;line-height:16px}.main{padding-bottom:calc(88px + env(safe-area-inset-bottom,0px))}
.view>*,.asks,.more0>*,.note{margin-left:24px;margin-right:24px}.head,.vh{padding:20px 24px}.an{grid-template-columns:minmax(0,1fr)}.tl.many{--lab:128px}.many .ts .sx{display:none}.many .tn i{display:none}.many .ln{grid-template-columns:18px minmax(0,1fr)}}
@media (max-width:900px){.low{grid-template-columns:minmax(0,1fr)}.inbox{display:block}.il{border:0;padding:20px 8px}.idt{padding:16px 20px;min-height:100vh}.bk{display:flex;align-items:center;min-height:44px;color:var(--acc2);cursor:pointer}.prow>label.go{grid-template-columns:16px minmax(0,1fr)}.prow .mb,.prow .pt0{grid-column:2}}
@media (max-width:700px){.uwh .ur{margin-left:0;flex-basis:100%}.uaff table,.uaff tbody{display:block}.uaff thead{display:none}
.uaff tr{display:flex;flex-wrap:wrap;gap:4px 12px;padding:8px 0;border-bottom:1px solid var(--line)}.uaff td{border:0;padding:0;overflow-wrap:anywhere;min-width:0}.uaff td:first-child{flex-basis:100%;font-weight:600}
.uaff td:nth-child(3)::before{content:"task "}.uaff td:nth-child(4)::before{content:"lane "}.uaff td:nth-child(5)::before{content:"usage guard: "}.uaff td:nth-child(6)::before{content:"now: "}
.uaff td:nth-child(n+3)::before{color:var(--mut)}.item>summary{flex-wrap:wrap}.it{flex-basis:60%}.item>summary .r{flex-basis:100%;padding-left:24px}.item .item{margin-left:4px;padding-left:8px}.rh1{display:flex!important;justify-content:space-between}.rh1 button{display:block;min-height:44px;margin:-8px 0;font:600 14px/20px var(--ui);color:var(--acc2)}.tl.fs{--lab:104px;--pad:36px;padding:12px}.tl.fs .brush .ts,.tl.fs .lgd{display:none}.tl.fs .seg button,.tl.fs .seg label{min-height:44px;min-width:44px;justify-content:center}.runs.fsd{padding:12px 16px}#ban{padding:12px 16px}.view>*,.asks,.more0>*,.note{margin-left:16px;margin-right:16px}.head,.vh{padding:16px;gap:16px}h1{font-size:28px;line-height:34px}h1.long{font-size:24px;line-height:30px}.prm{padding:0;border:0}.fh{gap:12px}.fh .twig{gap:2px 8px}.fh .tg0{gap:2px}.fh .twig .lf{width:12px;height:12px}.fh .pt{margin-top:4px}.fh .big{font-size:24px;line-height:32px}.panel,.box,.who{padding:16px}
.al{grid-template-columns:minmax(0,1fr);gap:8px}.al label.go{padding:14px 16px}.tl{display:none}.runs>h3{font:700 19px/28px var(--dis);margin:0 0 4px}.runs>.rh2{display:flex;justify-content:space-between;align-items:baseline;margin-top:20px}.rd>summary{display:grid;grid-template-columns:minmax(0,1fr);min-height:44px;padding:8px 0;list-style:none;position:relative}.rd>summary:has(.hg){grid-template-columns:var(--gut) minmax(0,1fr);padding:0}.rd>summary:has(.hg) .rb{padding:8px 0}
.hg{position:relative}.hg i{position:absolute;top:0;bottom:0;width:2px;margin-left:-1px;background:var(--acc);opacity:.4}.hg .hm{left:10px;width:5px;margin-left:-2px;background:var(--trunk);opacity:1}.hg svg{position:absolute;left:0;top:0}.hc{fill:none;stroke:var(--acc);stroke-width:2.4}.hn{fill:var(--acc);stroke:var(--surface);stroke-width:2}.rdb{padding:4px 0 16px}.rt{display:none}.older>summary{display:flex;align-items:center;justify-content:center;gap:8px;min-height:44px;margin-top:8px;font-weight:600;background:var(--sunk);border-radius:14px 4px 14px 14px}
.sw label,.filters label,.per label,.fid button{min-height:44px}.mth{margin:0 16px}details.sid>summary,.det>summary{padding:12px 0;margin:-12px 0}.det>summary{margin:0}label.go+.sid[open]{display:block;margin:8px 0 0}.filters:not(.two),.two>div{flex-wrap:nowrap;overflow-x:auto;scrollbar-width:none}.filters label,.fl{flex:none}.afl{margin-bottom:0}.spl li{grid-template-columns:52px minmax(0,1fr)}.spl .v{grid-column:2;text-align:left}.ct{grid-template-columns:72px minmax(0,1fr)}.cx{margin-left:84px}.cx span:nth-child(-n+4):nth-child(n+2){display:none}.need{grid-template-columns:minmax(0,1fr)}
.feed table,.feed tbody{display:block}.feed thead{display:none}.feed tr{display:flex;flex-wrap:wrap;gap:0 10px;padding:8px 0;border-bottom:1px solid var(--line)}.feed td{border:0;padding:0}.feed td:last-child{flex-basis:100%;min-width:0}.ses td:nth-child(6)::before{content:"lane ";color:var(--mut)}.kv{grid-template-columns:88px minmax(0,1fr)}}
@media (prefers-reduced-motion:reduce){*,*:before,*:after{animation:none!important;transition:none!important}}
"""


# The served page's one script. It never reloads the page (a reload blinks). When the
# server says a watched file changed, it fetches the page's own address again (the same URL with
# its token: connect-src 'self'), parses it (DOMParser, which runs nothing) and mends the page's
# #page element (the radios and the whole app) into the new one, node by node, with the filters'
# <style id="fcss">, in one task: what is equal stays the same element, so the browser works on what
# changed only (on 50 lanes: 17 ms of style and layout for an event, where new views took 380). Then
# it puts back what the reader had: the open state of every <details> with
# an id, every checked radio of class f (view, theme, filters; by id, which names a view, a
# theme, a project or a state, never a place) and the scroll position. A change that comes while
# a fetch runs makes one more fetch after it; a failed fetch leaves the page as it is. The theme
# chosen is kept in localStorage (lipok-theme) for later visits to the same server (a --serve
# run without --port listens on a new port, a new origin, which starts again at System); without one the page
# follows the system's. The same state goes to sessionStorage on pagehide and comes back when
# the page loads (a reload by hand, or going back to it); with nothing kept, it opens the view
# and the <details> around the address's #target, as it does on every hashchange and on every
# click on an in-page link (the same link twice changes no hash). Also kept across a swap: the
# focused element when it has an id (the radios) and the sidebar's scroll. Every <details> on the page has an id from its content (plan rows included), so each one
# stays as the reader left it - unless the page sets its default from the data (data-o: a plan
# row opens while a sub-item is open) and the new page's default differs from the one the reader
# saw: then the new default is applied (a state kept before data-o existed has no default, so
# those rows take the page's default once). A click on a label of class go (a link into another view) also
# sets the address to its data-to, which opens the <details> around it and scrolls to it (the
# same label again reveals it without a hash change), and Enter on one clicks it, as on a link.
# A checked view radio that names its view in data-view (Activity's task filter) and is gone
# after an update (its task has left the feed) falls back to that view's own radio, never to the
# page's default view. Revealing a target leaves the view radio alone when the one checked already shows the target's
# view (its own, or another that names it in data-view: Activity's task filter), so a label for
# a filtered Activity keeps its filter. Not
# kept: the focus on an element without an id, a table's sideways scroll. It opens the
# event stream at the page's own address (the token taken from it, so the script's text, and its
# hash in the policy, never change) with the watcher's generation the page was built at (the
# <html> element's data-g); the stream is never reopened, so a reconnect sends that first
# generation and the server answers with one `changed`: one more swap, nothing lost.
LIVE_JS = r"""(function(){
var d=document,K="lipok-dashboard",TK="lipok-theme",SK="lipok-side",s=null,busy=0,again=0,V={},SORT={},FS=null,at=Date.now(),lost=0,timer=0,bad="",es=null,drag=null,hov=null,moved=false;
function all(q,r){return Array.prototype.slice.call((r||d).querySelectorAll(q))}
function one(q,r){return (r||d).querySelector(q)}
function get(k){try{return localStorage.getItem(k)}catch(e){return null}}
function set(k,v){try{localStorage.setItem(k,v)}catch(e){}}
try{s=JSON.parse(sessionStorage.getItem(K))}catch(e){}
if("scrollRestoration" in history)history.scrollRestoration="manual";
function theme(){var v=get(TK),e=v?d.getElementById(v):null;if(e&&e.name=="theme")e.checked=true}
function show(e){var v=e&&e.closest?e.closest(".view"):null,k=v?v.id.slice(5):"",c=null,r;
all("input.f:checked").forEach(function(x){if(x.name=="view")c=x});
if(!v||c&&(c.dataset.view||c.id.slice(2))==k)return;
if(c&&c.id=="v-now"&&e.closest(".tl,.runs"))return;
r=d.getElementById("v-"+k);if(r&&r.type=="radio")r.checked=true}
function reveal(){var e=null,t,r;try{e=location.hash?d.getElementById(decodeURIComponent(location.hash.slice(1))):null}catch(x){}
t=e;show(t);if(t&&t.id&&(r=d.getElementById("ib-"+t.id))&&r.type=="radio")r.checked=true;
for(;e;e=e.parentElement)if(e.tagName=="DETAILS")e.open=true;if(t)t.scrollIntoView();lay()}
/* a box that scrolls, or what holds the focus, found again after an update: by the nearest id above it and what it is */
function spot(e){var p=e.parentElement&&e.parentElement.closest("[id]"),q=e.tagName,s=function(x){return[x.dataset.do,x.htmlFor,x.dataset.to,x.getAttribute("href"),x.getAttribute("aria-label")].join("|")};
return p?[p.id,q,s(e),all(q,p).filter(function(x){return s(x)==s(e)}).indexOf(e)]:null}
function find(k){var p=k&&d.getElementById(k[0]);return p?all(k[1],p).filter(function(x){return[x.dataset.do,x.htmlFor,x.dataset.to,x.getAttribute("href"),x.getAttribute("aria-label")].join("|")==k[2]})[k[3]]:null}
/* a box in a closed <details> is not asked for its scroll: the browser would lay it out to answer,
   hundreds of them for one update */
function keep(){var o=[],c=[],w=null,a=d.activeElement,b=one(".side"),n=a&&a.closest?a.closest(".run"):null,t=n?n.closest(".tl"):null;
all("details[id]").forEach(function(e){o.push([e.id,e.open,e.dataset.o||""])});
all("input.f:checked").forEach(function(e){c.push(e.id);if(e.dataset.view)w=[e.id,"v-"+e.dataset.view]});
return{o:o,c:c,w:w,y:scrollY,f:a&&a.id||"",a:a&&!a.id&&a!=d.body?spot(a):null,r:t?[t.id,n.dataset.n]:null,x:b?[b.scrollLeft,b.scrollTop]:null,
l:all(".tree,.scroll,.filters,.filters>div").filter(function(e){return!e.closest("details:not([open])")&&(e.scrollTop||e.scrollLeft)}).map(function(e){return[spot(e),e.scrollTop,e.scrollLeft]}),v:V,s:SORT}}
function put(s){(s.o||[]).forEach(function(x){var e=d.getElementById(x[0]);if(e&&e.tagName=="DETAILS"&&(x[2]||"")==(e.dataset.o||"")&&e.open!=!!x[1])e.open=!!x[1]});
(s.c||[]).forEach(function(x){var e=d.getElementById(x);if(e&&e.type=="radio"&&!e.checked)e.checked=true});
if(s.w&&!d.getElementById(s.w[0])){var v=d.getElementById(s.w[1]);if(v&&v.type=="radio")v.checked=true}
V=s.v||V;SORT=s.s||SORT;theme();lay();scrollTo(0,+s.y||0);
var b=one(".side"),e=s.r?run(d.getElementById(s.r[0]),s.r[1]):s.f?d.getElementById(s.f):find(s.a);
(s.l||[]).forEach(function(x){var q=find(x[0]);if(q){q.scrollTop=x[1];q.scrollLeft=x[2]}});
if(b&&s.x){b.scrollLeft=+s.x[0]||0;b.scrollTop=+s.x[1]||0}if(e&&e.focus&&e!=d.activeElement)e.focus({preventScroll:true})}

/* a running bar moves only while it is on the screen */
var eye=window.IntersectionObserver?new IntersectionObserver(function(l){l.forEach(function(x){x.target.classList.toggle("on",x.isIntersecting)})}):null;

/* time and connection */
function two(n){return(n<10?"0":"")+n}
function ago(x){x=Math.max(0,Math.floor(x));return x<60?x+"s":x<3600?Math.floor(x/60)+"m":x<86400?Math.floor(x/3600)+"h"+two(Math.floor(x%3600/60))+"m":Math.floor(x/86400)+"d"+two(Math.floor(x%86400/3600))+"h"}
function clock(){if(lost)return;var n=Date.now()/1e3;all("time[data-since]").forEach(function(e){var x=ago(n-e.dataset.since);if(e.textContent!=x)e.textContent=x})}
function say(){var c=one(".conn"),b=d.getElementById("ban"),off=lost&&Date.now()-lost>9e3,t=new Date(at),h=two(t.getUTCHours())+":"+two(t.getUTCMinutes())+" UTC";
if(c){var y="conn "+(off?"off":lost?"wait":bad?"off":busy?"wait":"on"),x;if(c.className!=y)c.className=y;x=c.lastElementChild,w=off?"Disconnected":lost?"Reconnecting":bad?"Error":busy?"Updating":"Live";if(x&&x.textContent!=w)x.textContent=w}
if(!b)return;if(b.hidden!=!(off||bad))b.hidden=!(off||bad);
if(!b.hidden){var m=off?"Disconnected. What you see is from "+h+" and no longer changes. If the dashboard was stopped, start it again.":"The page could not be updated ("+bad+"). What you see is from "+h+".";if(b.firstElementChild.textContent!=m)b.firstElementChild.textContent=m}}
function down(){if(!lost){lost=Date.now();clearTimeout(timer);timer=setTimeout(say,9500)}say()}
function up(){if(lost){lost=0;clearTimeout(timer);swap()}say()}
function connect(){if(es&&es.close)es.close();
es=new EventSource("events"+location.search+"&g="+d.documentElement.dataset.g);
es.addEventListener("changed",swap);es.addEventListener("open",up);
es.addEventListener("error",function(){if(es.readyState==2&&!lost)lost=Date.now()-1e4;down()})}

/* the timeline: V[id] is what the reader chose: q the seconds in view (0: the range's radio), t the
   time at the right edge (null: follow), fit, act (active lanes only), n the chosen run */
function st(t){return V[t.id]||(V[t.id]={q:0,t:null,fit:false,act:false,n:null})}
function run(t,n){return t?one('.run[data-n="'+n+'"]',t):null}
function geo(t){var b=one(".tls",t),c=getComputedStyle(t),l=parseFloat(c.getPropertyValue("--lab"))||0,p=parseFloat(c.getPropertyValue("--pad"))||0,
S=+t.dataset.s,E=+t.dataset.e,z=parseFloat(getComputedStyle(one(".tlc",t)).getPropertyValue("--z"))||1,B=b.clientWidth-l;return{b:b,l:l,p:p,S:S,E:E,z:z,B:B,G:B*z-p,sl:-b.scrollLeft}}
function seen(g){var r=1-(g.sl-g.p)/g.G;return[Math.max(0,r-g.B/g.G),Math.min(1,r)]}
function look(t,a,b){var v=st(t),g=geo(t),q,m=600/(g.E-g.S);if(b-a<m){var c=(a+b)/2;a=c-m/2;b=c+m/2}
if(a<0){b-=a;a=0}if(b>1){a-=b-1;b=1}a=Math.max(0,a);q=(b-a)*(g.E-g.S);
v.q=b-a>.995?-1:q;v.t=b>.9985?null:g.S+b*(g.E-g.S);if(v.fit&&v.q!=-1&&FS!=t.id)v.fit=false;lay1(t)}
function zoom(t,k,f){var g=geo(t),r=seen(g);if(f==null)f=r[1]>.999?1:(r[0]+r[1])/2;look(t,f-(f-r[0])*k,f+(r[1]-f)*k)}
function follow(t){var v=st(t),g=geo(t),r=seen(g);if(v.t==null&&g.sl<2){v.t=g.S+(r[1]-1e-3)*(g.E-g.S);g.b.scrollLeft=-2}else{v.t=null;g.b.scrollLeft=0}marks(t)}
function lay(){if(!d.querySelector)return;all(".tl").forEach(function(t){if(t.getClientRects().length)lay1(t)});
all("table[id]").forEach(function(t){if(SORT[t.id])order(t,SORT[t.id])});var a=one(".app"),m=get(SK)=="1",b=one('[data-do="side"]');
if(a&&a.classList){a.classList.toggle("slim",m);if(b)b.setAttribute("aria-expanded",!m)}}
function lay1(t){var v=st(t),span=t.dataset.e-t.dataset.s,g,ls,h,n,k="",up=[],dn=[],tr=one(".trunk",t),c=one(".tlc",t),fs=FS==t.id;
t.classList.toggle("fs",fs);t.classList.toggle("act",v.act);
g=geo(t);var nar=g.B<560,rz=v.q?0:g.z;t.classList.toggle("nar",nar);
if(v.q||nar){if(v.q)c.style.setProperty("--z",v.q<0?1:Math.max(1,span/v.q));else c.style.removeProperty("--z");h=(v.q?v.q<0?span:v.q:span/rz)/3600*Math.max(1,900/g.B);k="all";
all(".rs label",t).forEach(function(l){var x=l.htmlFor.slice(3),u=x.slice(-1)=="d"?24*parseFloat(x):parseFloat(x);if(u&&h<=u*1.4&&(k=="all"||u<k[1]))k=[x,u]});t.dataset.k=k=="all"?k:k[0]}
else{c.style.removeProperty("--z");delete t.dataset.k}
ls=all(".lane",t).filter(function(l){return!(v.act&&l.classList.contains("l-idle"))});
ls.forEach(function(l){(tr&&tr.compareDocumentPosition(l)&4?dn:up).push(l)});
up.forEach(function(l,i){l.style.setProperty("--k",up.length-1-i)});dn.forEach(function(l,i){l.style.setProperty("--k",i)});
t.style.removeProperty("--lh");t.classList.remove("cmp");
if(v.fit||fs){var rest=c.offsetHeight-ls.reduce(function(a,l){return a+l.offsetHeight},0),H=innerHeight-one(".tl-bar",t).offsetHeight-one(".brush",t).offsetHeight-44-rest-(fs?foot(t):0);
n=Math.floor(H/Math.max(1,ls.length));n=Math.max(24,Math.min(fs?112:t.classList.contains("many")?56:84,n));t.style.setProperty("--lh",n+"px");t.classList.toggle("cmp",n<38)}
if(eye)all(".flow",t).forEach(function(e){eye.observe(e)});
g=geo(t);g.b.scrollLeft=v.t==null?0:-Math.max(0,g.p+(1-(v.t-g.S)/(g.E-g.S))*g.G);
brush(t);marks(t);pickd(t);
var f=run(t,v.n)||one(".run.open",t)||one(".run",t);all(".run",t).forEach(function(r){r.tabIndex=r==f?0:-1})}
function foot(t){var r=t.nextElementSibling;return st(t).n!=null&&r&&r.classList.contains("runs")?r.offsetHeight+8:16}
function marks(t){var v=st(t),g=geo(t),r=seen(g),w=one(".brush .win",t),x=one(".rng",t),f=function(p){var n=new Date((g.S+p*(g.E-g.S))*1e3);return n.getUTCDate()+" "+["Jan","Feb","Mar","Apr","May","Jun","Jul","Aug","Sep","Oct","Nov","Dec"][n.getUTCMonth()]+" "+two(n.getUTCHours())+":"+two(n.getUTCMinutes())};
if(w){w.style.left=r[0]*100+"%";w.style.width=(r[1]-r[0])*100+"%"}
if(x)x.textContent=f(r[0])+" to "+(r[1]>.998&&t.dataset.live=="1"?"now":f(r[1]))+", UTC";
[["follow",v.t==null],["fit",v.fit],["active",v.act],["full",FS==t.id]].forEach(function(p){var b=one('[data-do="'+p[0]+'"]',t);if(b)b.setAttribute("aria-pressed",p[1])})}
function el(n,c){var e=d.createElement(n);if(c)e.className=c;return e}
function brush(t){var p=one(".brush .pl",t);if(!p||p.firstChild)return;var ls=all(".lane",t),h=100/Math.max(1,ls.length);
ls.forEach(function(l,i){all(".run",l).forEach(function(r){var b=el("i",r.className.replace("run ","b "));b.style.left=r.style.left;b.style.width=r.style.width;b.style.top=(i+.35)*h+"%";p.appendChild(b)})});
var w=el("span","win");w.appendChild(el("b","l"));w.appendChild(el("b","r"));p.appendChild(w)}
function rel(t,n){var r=d.getElementById("r-"+t.id.slice(3)+"-"+n),o={up:[],dn:[]};if(!r)return o;
all("dt",r).forEach(function(x){var k=x.textContent=="Needs"?"up":x.textContent=="Unblocks"?"dn":"";if(k)all("a",x.nextElementSibling).forEach(function(a){o[k].push(a.getAttribute("href").split("-").pop())})});return o}
function path(g,c,p){var e=d.createElementNS("http://www.w3.org/2000/svg","path");e.setAttribute("d",p);e.setAttribute("class",c);g.appendChild(e)}
function link(t){var v=st(t),n=hov!=null&&hov[0]==t.id?hov[1]:v.n,c=one(".tlc",t),g=one("svg.links",t),m=one(".stem",t),B,y,o,set={},me;
if(!g){g=d.createElementNS("http://www.w3.org/2000/svg","svg");g.setAttribute("class","links");c.appendChild(g)}
while(g.firstChild)g.removeChild(g.firstChild);
me=n==null?null:run(t,n);t.classList.toggle("dim",!!me);if(!me){all(".rel",t).forEach(function(e){e.classList.remove("rel")});return}
o=rel(t,n);[n].concat(o.up,o.dn).forEach(function(i){set[i]=1});
all(".run,.mg",t).forEach(function(e){e.classList.toggle("rel",!!set[e.dataset.n])});
B=c.getBoundingClientRect();y=m.getBoundingClientRect();y=y.top-B.top+y.height/2;
function pt(r,e){var b=one(".bar",r).getBoundingClientRect();return[(e?b.right:b.left)-B.left,b.top-B.top+b.height/2]}
function wire(p,q,k){if(!p||!q||!p.getClientRects().length||!q.getClientRects().length)return;var a=pt(p,1),b=pt(q,0),x=a[0]+9;path(g,"dp "+k,"M"+a[0]+" "+a[1]+"C"+(a[0]+14)+" "+a[1]+" "+x+" "+(a[1]+y)/2+" "+x+" "+y+"L"+Math.max(x,b[0]-9)+" "+y+"C"+(b[0]-9)+" "+(b[1]+y)/2+" "+(b[0]-14)+" "+b[1]+" "+b[0]+" "+b[1])}
o.up.forEach(function(i){wire(run(t,i),me,"u")});o.dn.forEach(function(i){wire(me,run(t,i),"n")})}
function pickd(t){var v=st(t),b=t.nextElementSibling;all(".run",t).forEach(function(r){r.classList.toggle("sel",r.dataset.n==v.n);if(r.dataset.n==v.n)r.setAttribute("aria-current","true");else r.removeAttribute("aria-current")});
if(b&&b.classList.contains("runs")){all(".rd",b).forEach(function(r){r.classList.toggle("sel",v.n!=null&&r.id=="r-"+t.id.slice(3)+"-"+v.n)});b.classList.toggle("fsd",FS==t.id&&v.n!=null)}link(t)}
function pick(t,n){var v=st(t);v.n=v.n==n?null:n;tip();if(FS==t.id)lay1(t);else pickd(t)}
function tip(r){var o=d.getElementById("tip"),t,b,k,x,g;if(!r){if(o)o.hidden=true;return}t=r.closest(".tl");b=d.getElementById("r-"+t.id.slice(3)+"-"+r.dataset.n);if(!b)return;
if(!o){o=el("div");o.id="tip";o.setAttribute("role","tooltip");(one(".app")||d.body).appendChild(o)}while(o.firstChild)o.removeChild(o.firstChild);
o.appendChild(one(".rt",b).cloneNode(true));k=el("dl","kv");all("dt[data-t]",b).forEach(function(x){k.appendChild(x.cloneNode(true));k.appendChild(x.nextElementSibling.cloneNode(true))});o.appendChild(k);
o.hidden=false;x=r.getBoundingClientRect();g=t.getBoundingClientRect();o.style.left=Math.max(8,Math.min(innerWidth-o.offsetWidth-8,Math.max(x.left,g.left+190)))+"px";o.style.top=(x.bottom+o.offsetHeight+8>innerHeight?Math.max(8,x.top-o.offsetHeight-4):x.bottom+4)+"px"}
function full(t,on){if(!t)return;var r=d.documentElement,v=st(t),q=one('[data-do="full"]',t),o=FS;FS=on?t.id:null;v.fit=false;r.classList.toggle("lock",on);tip();
if(on){v.q0=[v.q,v.t];if(innerWidth<=700&&!v.q&&t.dataset.e-t.dataset.s>43200)v.q=43200;if(r.requestFullscreen)r.requestFullscreen().catch(function(){})}else{if(v.q0){v.q=v.q0[0];v.t=v.q0[1];delete v.q0}if(d.fullscreenElement)d.exitFullscreen()}
all(".side").forEach(function(e){e.inert=on});if(o||on)lay1(t);if(q&&q.getClientRects().length)q.focus({preventScroll:true})}
function order(t,o){var b=t.tBodies[0],r=Array.prototype.slice.call(b.rows);r.sort(function(p,q){p=p.cells[o[0]].dataset.v||"";q=q.cells[o[0]].dataset.v||"";var x=p!==""&&q!==""&&!isNaN(p)&&!isNaN(q)?p-q:p.localeCompare(q,"en",{numeric:true});return x*o[1]});
r.forEach(function(e){b.appendChild(e)});all("th",t).forEach(function(h,i){if(i==o[0])h.setAttribute("aria-sort",o[1]>0?"ascending":"descending");else h.removeAttribute("aria-sort")})}
function copy(b){var c=b.previousElementSibling,g=getSelection(),r=d.createRange(),ok=function(x){b.textContent=x?"Copied":"Selected";setTimeout(function(){b.textContent="Copy"},2e3)};r.selectNodeContents(c);g.removeAllRanges();g.addRange(r);
if(navigator.clipboard)navigator.clipboard.writeText(c.textContent).then(function(){ok(1)},function(){ok(0)});else{r=0;try{r=d.execCommand("copy")}catch(e){}ok(r)}}
function act(b){var t=b.closest(".tl")||d.getElementById(b.dataset.tl||""),k=b.dataset.do,v=t?st(t):null;
if(k=="follow")follow(t);else if(k=="fit"){v.fit=!v.fit;if(v.fit){v.q=-1;v.t=null}lay1(t);if(v.fit&&!FS)t.scrollIntoView()}
else if(k=="in")zoom(t,.6);else if(k=="out")zoom(t,1.67);else if(k=="full")full(t,FS!=t.id);else if(k=="active"){v.act=!v.act;lay1(t)}
else if(k=="side"){set(SK,get(SK)=="1"?"0":"1");lay()}else if(k=="copy")copy(b);else if(k=="retry"){bad="";connect();swap()}}

if(s)put(s);else{theme();reveal()}
addEventListener("hashchange",reveal);
d.addEventListener("click",function(e){var t=e.target&&e.target.closest?e.target:null,a=t?t.closest("a"):null,g=t?t.closest("label.go"):null,b=t?t.closest("[data-do],[data-sort]"):null,r=t?t.closest(".run"):null,l;
if(moved){moved=false;if(r)e.preventDefault();return}
if(b){if(b.dataset.do)act(b);else{l=b.closest("table");SORT[l.id]=[+b.dataset.sort,SORT[l.id]&&SORT[l.id][0]==b.dataset.sort?-SORT[l.id][1]:1];order(l,SORT[l.id])}return}
if(r){e.preventDefault();pick(r.closest(".tl"),r.dataset.n);return}
if(a&&a.closest(".runs")&&(a.getAttribute("href")||"").charAt(0)=="#"){l=a.closest(".runs").previousElementSibling;if(l&&l.classList.contains("tl")&&l.getClientRects().length){e.preventDefault();pick(l,a.getAttribute("href").split("-").pop());return}}
if(g&&g.dataset.to){if(location.hash!="#"+g.dataset.to)location.hash=g.dataset.to;else setTimeout(reveal,0)}
else if(a&&(a.getAttribute("href")||"").charAt(0)=="#")setTimeout(reveal,0)});
function near(t,r,k){var l=r.closest(".lane"),ls=all(".lane",t).filter(function(x){return x.getClientRects().length&&one(".run",x)}),i=ls.indexOf(l),rs=all(".run",l),j=rs.indexOf(r),x,b;
if(k=="ArrowLeft"||k=="ArrowRight")return rs[j+(k=="ArrowRight"?1:-1)];l=ls[i+(k=="ArrowDown"?1:-1)];if(!l)return;x=r.getBoundingClientRect();x=(x.left+x.right)/2;
all(".run",l).forEach(function(q){var p=q.getBoundingClientRect(),m=x<p.left?p.left-x:x>p.right?x-p.right:0;if(!b||m<b[0])b=[m,q]});return b&&b[1]}
d.addEventListener("keydown",function(e){var g=e.target,t,r,n,k=e.key;
if(g&&g.matches&&g.matches("label.go")&&k=="Enter"&&!e.repeat){e.preventDefault();g.click();return}
if(e.ctrlKey||e.metaKey||e.altKey||!g||!g.closest)return;t=g.closest(".tl")||FS&&d.getElementById(FS);
if(k=="Escape"){if(t&&st(t).n!=null){hov=null;pick(t,st(t).n)}else if(FS)full(d.getElementById(FS),false);return}
if(!t)return;r=g.closest(".run");
if(r&&k.slice(0,5)=="Arrow"){e.preventDefault();n=near(t,r,k);if(n){r.tabIndex=-1;n.tabIndex=0;n.focus({preventScroll:true});into(t,n)}}
else if(k=="+"||k=="=")zoom(t,.6);else if(k=="-")zoom(t,1.67);else if(k=="0")look(t,0,1);else if(k=="f"||k=="F")full(t,FS!=t.id);else if(k=="l"||k=="L")follow(t)});
function into(t,r){var g=geo(t),a=(r.dataset.a-g.S)/(g.E-g.S),b=((r.dataset.b||g.E)-g.S)/(g.E-g.S),q=seen(g),w=q[1]-q[0];if(b<q[0]||a>q[1])look(t,Math.max(0,b-w*.6),Math.max(0,b-w*.6)+w);var y=r.getBoundingClientRect();if(y.top<0||y.bottom>innerHeight)r.scrollIntoView({block:"center",inline:"nearest"})}
d.addEventListener("change",function(e){var x=e.target;if(!x)return;none();if(x.name=="theme")set(TK,x.id);
if(x.name=="tr"){all(".tl").forEach(function(t){var v=st(t);v.q=0;v.t=null;v.fit=false})}
if(x.name=="view"&&FS)full(d.getElementById(FS),false);if(x.name=="view")scrollTo(0,0);if(x.name=="tr"||x.name=="nt"||x.name=="view")lay()});
/* a click on the range that is already chosen puts it back after a zoom */
d.addEventListener("click",function(e){var l=e.target&&e.target.closest?e.target.closest(".rs label"):null,t;if(l&&(t=l.closest(".tl"))){var v=st(t);v.q=0;v.t=null;v.fit=false;setTimeout(lay,0)}});
d.addEventListener("scroll",function(e){var b=e.target,t,g,v;if(!b||!b.classList||!b.classList.contains("tls"))return;t=b.closest(".tl");v=st(t);g=geo(t);v.t=g.sl<2?null:g.S+seen(g)[1]*(g.E-g.S);marks(t)},true);
function over(e){var r=e.target&&e.target.closest?e.target.closest(".run"):null,o=hov;if(e.pointerType=="touch"||drag)return;if(r&&(e.type!="focusin"||r.matches(":focus-visible")))hov=[r.closest(".tl").id,r.dataset.n];else hov=null;
if(String(o)==String(hov))return;if(o&&d.getElementById(o[0]))link(d.getElementById(o[0]));if(hov){link(r.closest(".tl"));tip(r)}else tip()}
d.addEventListener("pointerover",over);d.addEventListener("focusin",over);
d.addEventListener("pointerdown",function(e){var x=e.target&&e.target.closest?e.target:null,t,p,g,q,R,f;moved=false;if(!x||e.button)return;t=x.closest(".tl");if(!t)return;p=x.closest(".brush .pl");g=geo(t);q=seen(g);
if(p){e.preventDefault();R=p.getBoundingClientRect();f=(e.clientX-R.left)/R.width;drag={t:t,k:x.className=="l"?"l":x.className=="r"?"r":x.className=="win"&&q[1]-q[0]<.98?"m":"n",f:f,q:q,w:R.width}}
else if(x.closest(".tls")&&e.pointerType!="touch"&&g.z>1.001)drag={t:t,k:"p",x:e.clientX,l:g.b.scrollLeft}});
addEventListener("pointermove",function(e){var o=drag,f,R;if(!o)return;
if(o.k=="p"){f=e.clientX-o.x;if(Math.abs(f)<5&&!moved)return;moved=true;hov=null;tip();one(".tls",o.t).scrollLeft=o.l-f;return}
R=one(".brush .pl",o.t).getBoundingClientRect();f=Math.max(0,Math.min(1,(e.clientX-R.left)/R.width));
if(o.k=="m")look(o.t,o.q[0]+f-o.f,o.q[1]+f-o.f);else if(o.k=="l")look(o.t,Math.min(f,o.q[1]-.01),o.q[1]);else if(o.k=="r")look(o.t,o.q[0],Math.max(f,o.q[0]+.01));else if(Math.abs(f-o.f)>.01)look(o.t,Math.min(f,o.f),Math.max(f,o.f))});
addEventListener("pointerup",function(){drag=null;setTimeout(function(){moved=false},0)});addEventListener("pointercancel",function(){drag=null;moved=false});
d.addEventListener("wheel",function(e){var t=e.target&&e.target.closest&&(e.ctrlKey||e.metaKey)?e.target.closest(".tls"):null,g,q;if(!t)return;e.preventDefault();t=t.closest(".tl");g=geo(t);q=seen(g);
zoom(t,e.deltaY>0?1.2:.83,q[0]+(e.clientX-g.b.getBoundingClientRect().left-g.l)/g.B*(q[1]-q[0]))},{passive:false});
d.addEventListener("fullscreenchange",function(){if(!d.fullscreenElement&&FS)full(d.getElementById(FS),false);else lay()});
var rz=0;addEventListener("resize",function(){cancelAnimationFrame(rz);rz=requestAnimationFrame(lay)});
addEventListener("pagehide",function(){try{sessionStorage.setItem(K,JSON.stringify(keep()))}catch(e){}});

/* an update: the page is mended in place, node by node; what is equal is left alone (a part with the
   same data-h unread), so the browser lays out only what changed */
function mend(o,n){var x=o.dataset||{},y=n.dataset||{},k;if(x.h&&x.h==y.h||o.className=="flow"||o.className=="flow on")return o;
if(o.nodeType==3&&n.nodeType==3){if(o.data!=n.data)o.data=n.data;return o}
if(o.nodeType!=1||o.nodeName!=n.nodeName||(o.id||"")!=(n.id||"")){n=d.adoptNode(n);o.replaceWith(n);return n}
if(!o.classList.contains("app")){k=o.nodeName=="DETAILS"&&x.o==y.o;
o.getAttributeNames().forEach(function(a){if(!n.hasAttribute(a)&&!(k&&a=="open"))o.removeAttribute(a)});
n.getAttributeNames().forEach(function(a){if(o.getAttribute(a)!==n.getAttribute(a)&&!(k&&a=="open"))o.setAttribute(a,n.getAttribute(a))})}
kids(o,n);return o}
function kids(o,n){var a=Array.prototype.slice.call(o.childNodes),b=Array.prototype.slice.call(n.childNodes),at,by={},free=[];
function same(p,q){return p.dataset&&p.dataset.h&&p.id==q.id?p.dataset.h==q.dataset.h:p.isEqualNode(q)}
while(a.length&&b.length&&same(a[0],b[0])){a.shift();b.shift()}
while(a.length&&b.length&&same(a[a.length-1],b[b.length-1])){at=a.pop();b.pop()}
a.forEach(function(e){if(e.id)by["#"+e.id]=e;else free.push(e)});at=a[0]||at||null;
b.forEach(function(e){var q=e.id?by["#"+e.id]:free[0]&&free[0].nodeName==e.nodeName?free.shift():null;
if(!q){o.insertBefore(d.adoptNode(e),at);return}
delete by["#"+e.id];if(q==at)at=at.nextSibling;else o.insertBefore(q,at);mend(q,e)});
free.forEach(function(e){e.remove()});for(var k in by)by[k].remove()}
/* the filters' :has() rules (a view's "nothing matches" line) are taken out of the style sheet and
   asked here, on a choice and after an update: with them WebKit needs about 5 ms for every change
   of the page, 7.5 s for one update of 12 lanes */
var NM=[];
function rules(){var c=d.getElementById("fcss"),s=c&&c.sheet,i,r;NM=[];if(!s)return;for(i=s.cssRules.length-1;i>=0;i--){r=s.cssRules[i].selectorText;if(r&&r.indexOf(":has(")>0){NM.push(r);s.deleteRule(i)}}}
function none(){if(NM.length)all(".nm").forEach(function(e){var x=NM.some(function(s){return e.matches(s)});if(x!=e.classList.contains("on"))e.classList.toggle("on",x)})}
/* what the reader chose in a timeline is put on the new page's before it is mended: taken off and
   put back, it would lay every run out twice */
function dress(o,n){all(".tl",o).forEach(function(t){var u=n.querySelector('.tl[id="'+t.id+'"]'),v=V[t.id],c,z,a,b;if(!u||!v)return;
["fs","act","nar","cmp","dim"].forEach(function(k){if(t.classList.contains(k))u.classList.add(k)});if(t.dataset.k)u.dataset.k=t.dataset.k;
z=t.style.getPropertyValue("--lh");if(z)u.style.setProperty("--lh",z);c=one(".tlc",u);if(c&&v.q)c.style.setProperty("--z",v.q<0?1:Math.max(1,(u.dataset.e-u.dataset.s)/v.q));
a=all(".lane",t);b=all(".lane",u);if(a.length==b.length)b.forEach(function(l,i){z=a[i].style.getPropertyValue("--k");if(z)l.style.setProperty("--k",z)});
all(".run.sel,.run.rel,.mg.rel",t).forEach(function(e){var q=one((e.classList.contains("mg")?".mg":".run")+'[data-n="'+e.dataset.n+'"]',u);if(q)["sel","rel"].forEach(function(k){if(e.classList.contains(k))q.classList.add(k)})})})}
/* a group of radios whose chosen one is gone takes the page's own choice */
function patch(o,n){dress(o,n);mend(o,n);var on={};all("input.f:checked",o).forEach(function(e){on[e.name]=1});all("input.f[checked]",o).forEach(function(e){if(!on[e.name])e.checked=true})}
function done(){busy=0;say();if(again){again=0;swap()}}
function swap(){var got=0;if(busy){again=1;return}busy=1;setTimeout(function(){if(busy)say()},400);
fetch(location.href,{cache:"no-store",credentials:"same-origin"})
.then(function(r){if(!r.ok)throw r.status;return r.text()})
.then(function(h){got=1;if(drag){again=1;drag=null}var n=new DOMParser().parseFromString(h,"text/html"),p=n.getElementById("page"),f=n.getElementById("fcss"),o=d.getElementById("page"),c=d.getElementById("fcss"),s;
if(!p||!o)return;s=keep();hov=null;patch(o,p);if(f&&c&&c.textContent!=f.textContent){c.textContent=f.textContent;rules()}at=Date.now();bad="";put(s);none();tip();
if(FS){if(d.getElementById(FS))all(".side").forEach(function(e){e.inert=true});else{FS=null;d.documentElement.classList.remove("lock")}}clock()})
.then(done,function(e){if(typeof e=="number")bad="error "+e;else if(got)bad="its content could not be shown";done()})}
rules();none();connect();say();setInterval(function(){clock();say()},1e3)})();"""
LIVE_HASH = base64.b64encode(hashlib.sha256(LIVE_JS.encode("ascii")).digest()).decode("ascii")


def csp(live=False):
    """The page's Content-Security-Policy: inline style only; the served page adds its one
    script, by hash, and connections to its own origin (the event stream). No quote in it: it
    goes into an attribute as it is."""
    if not live:
        return "default-src 'none'; style-src 'unsafe-inline'"
    return (f"default-src 'none'; style-src 'unsafe-inline'; script-src 'sha256-{LIVE_HASH}';"
            " connect-src 'self'; base-uri 'none'; form-action 'none'")


# The sidebar's views, in its order: (key, label, icon). An icon is inline SVG markup (no file, no
# font): strokes in the text's colour, drawn by the page's CSS (.nav svg). Attribute names in lower
# case only: the HTML parser gives an <svg>'s viewbox its SVG name itself.
VIEWS = (
    ("now", "Now", '<path d="M3 8h9M12 8v8M12 16h9"/><circle cx="12" cy="8" r="1.5"/>'),
    ("inbox", "Inbox", '<path d="M4 5h16v14H4zM4 14h5l1.5 2h3L15 14h5"/>'),
    ("analytics", "Analytics", '<path d="M5 20v-7M12 20V4M19 20v-10"/>'),
    ("tasks", "Tasks", '<path d="m3 7 2 2 3-4M3 17l2 2 3-4M12 7h9M12 17h9"/>'),
    ("agents", "Agents", '<circle cx="12" cy="8" r="4"/><path d="M4 21c0-4.500 3.500-7 8-7s8 2.500 8 7"/>'),
    ("activity", "Activity", '<path d="M3 12h4l3-8 4 16 3-8h4"/>'),
    ("projects", "Projects", '<path d="M3 6h7l2 3h9v11H3z"/>'),
    ("resources", "Resources", '<path d="M6 6h12v12H6zM9 2v4M15 2v4M9 18v4M15 18v4M2 9h4M2 15h4M18 9h4M18 15h4"/>'),
)
# The bar of a narrow window: these four and More, a view of its own (a radio as the others: it works
# with no script, and closes when a view is chosen) with the rest of them and the theme.
BAR = ("now", "inbox", "tasks", "agents")
MORE = {"analytics": "Run times, waits and the machine", "activity": "The newest events of every task",
        "projects": "Every project with its tasks", "resources": "This computer, the hub and the subscription"}
# The themes, in the switch's order: system (the default: the system's colour scheme), dark, light.
THEMES = (("system", "System"), ("dark", "Dark"), ("light", "Light"))
CSS = page_css()


def icon(paths):
    return f'<svg viewbox="0 0 24 24" aria-hidden="true">{paths}</svg>'


def more_html():
    """The More view: a row per view that is not in the bar (a label, as the sidebar's), then the theme."""
    rows = "".join(f'<label class="nav mrow" for="v-{k}">{icon(p)}<span><b>{esc(label)}</b><span class="s">{esc(MORE[k])}</span></span></label>'
                   for k, label, p in VIEWS if k in MORE)
    return ('<div class="vh"><h1>More</h1></div><div class="panel mlist">' + rows + '</div><h2>Theme</h2><div class="theme mth">'
            + "".join(f'<label for="th-{k}">{esc(label)}</label>' for k, label in THEMES) + "</div>")


def short_ts(v):
    """A stamp as a list shows it: MM-DD HH:MM when it is lipok_state's stamp, else as it is ("-"
    for none)."""
    return v[5:16].replace("T", " ") if v and TS_RE.fullmatch(v) else v or "-"


# The Activity view's type filter, in its bar's order: activity_model's families, then other.
ACT_TYPES = ("task", "plan", "item", "chunk", "pr", "gate", "session", "lane", "watch", "other")
# An event's pill on Activity, by what it says: an error red, a block red and a decision amber, a
# plan change violet, a merge, a pass or a chunk done green, a PR on its way blue, a task's start
# or close in the ink's colour; anything else grey.
EVENT_PILL = {"gate.failed": "p-stop", "item.blocked": "p-stop", "item.decision": "p-warn",
              "item.added": "p-close", "item.moved": "p-close", "item.edited": "p-close",
              "item.dropped": "p-close", "item.merged": "p-run", "pr.merged": "p-run",
              "gate.passed": "p-run", "chunk.done": "p-run", "pr.opened": "p-wait",
              "pr.verified": "p-wait", "item.ready": "p-wait", "task.created": "p-task",
              "task.closed": "p-task"}


def event_pill(ev):
    cls = "p-close" if ev.startswith("plan.") else EVENT_PILL.get(ev, "p-idle")
    return f'<span class="pill {cls}">{esc(event_text(ev))}</span>'


def act_agent(r):
    """An activity row's agent as the Agent filter groups it: its role and lane (the model's agent
    without the executor's attempt key, which is one per attempt; "executor" when that key is all
    it has), else "no agent"."""
    a = r["agent"] or ""
    return re.sub(r"(?:^| )\S+#[0-9]+$", "", a) or ("executor" if a else "no agent")


EVENT_TEXT = {"item.handed_out": "Handed out", "session.seen": "Session seen", "watch.notified": "Watcher woke the Manager", "watch.acked": "Wake acknowledged",
              "chunk.assigned": "Chunk assigned", "plan.imported": "Plan imported", "gate.started": "Gate started",
              "item.started": "Started", "item.ready": "Ready", "item.merged": "Merged", "item.blocked": "Blocked", "item.decision": "Asked for a decision",
              "item.added": "Added to the plan", "item.moved": "Moved in the plan", "item.edited": "Plan item edited", "item.dropped": "Dropped",
              "pr.opened": "PR opened", "pr.verified": "PR verified", "pr.merged": "PR merged", "gate.passed": "Gate passed", "gate.failed": "Gate failed",
              "lane.paused": "Lane paused", "lane.resumed": "Lane resumed", "lane.deployed": "Lane started",
              "item.answered": "Decision answered", "item.archived": "Archived", "plan.set": "Plan set", "chunk.handed_out": "Chunk handed out", "chunk.done": "Chunk done", "task.created": "Task created", "task.closed": "Task closed"}


def event_text(ev):
    """An event in words; one without words as the log names it."""
    return EVENT_TEXT.get(ev, ev or "?")


def event_about(t, e):
    """What an event is about in a few words: its item by id and short title, its PR, its chunk and
    lane; the whole of what the log says is in the task's History."""
    f = {k: cut_text(v, 60) for k, v in e["f"].items()}
    if not re.fullmatch(r"[0-9a-f]{7,64}", f.get("sha", "")):   # shown cut: only what is a commit
        f.pop("sha", None)
    n = next((n for n in t["tree"] if n["id"] == f.get("id")), None)
    title = re.split(r" [—–-] |: ", text(n["title"]) or "")[0] if n else ""
    bits = [" ".join(x for x in (f.get("id"), cut_text(title, 60)) if x) if f.get("id") else "", "PR #" + f["pr"] if f.get("pr") else "", "commit " + f["sha"][:7] if f.get("sha") and not f.get("pr") and not f.get("id") else "",
            "" if f.get("id") or f.get("pr") or f.get("sha") else f.get("chunk") or cut_text(e["what"], 90), "lane " + f["lane"] if f.get("lane") else ""]
    return ", ".join(x for x in bits if x)


def activity_html(rec, names, where=None):
    """The Activity view: rec["activity"] (activity_model) as it is, newest first - when, project,
    task (a link to its own view, in the view `where` gives: go), event (a pill by what it says:
    EVENT_PILL), agent and what (long text folded) - under four filter bars, no script needed:
    project, agent and type are radio groups of their own (ap, aa, ay: ids ap-<project_key>,
    aa-<anchor of the agent group>, ay-<type>, "All" ap, aa, ay), each hiding the rows without
    its class, so the three combine; the task filter is a radio of the view group (v-act-<the
    task's anchor>, data-view="activity") that shows this view with only that task's rows, so one
    label - the task view's "all events in Activity" - picks both the view and the task ("All"
    is the view's own radio, v-activity). Only what the feed holds is offered, with its count. A
    combination that leaves no row shows one "nothing matches this filter" line (nomatch_css).
    Returns (HTML parts, the radios, their CSS); the radios go ahead of .app with the others."""
    where, rows = where or {}, rec["activity"]
    out = ['<h2 id="activity">Events</h2>']
    if not rows:
        return out + [nodata("no event in the tasks on the page")], "", ""
    pk = {p["folder"]: (project_key(p), n) for p, n in zip(rec["projects"], names)}
    order = {}   # a task's anchor -> (its place on the page, its label in the Task bar)
    for p, n in zip(rec["projects"], names):
        for t in p["tasks"]:
            order[t["anchor"]] = (len(order), f'{n} {t["id"]}')
    projects, tasks, agents, types = {}, {}, {}, {}
    body, ids = [], Ids()
    for r in rows:
        k, n = pk.get(r["project"], (anchor(r["project"]), r["project"]))
        projects.setdefault(k, [n, 0])[1] += 1
        tasks.setdefault(r["href"], [order.get(r["href"], (len(order), f'{n} {r["task"]}'))[1], 0])[1] += 1
        ag = act_agent(r)
        agents.setdefault(anchor(ag), [ag, 0])[1] += 1
        ty = state_key(r["type"] or "other") or "other"
        types[ty] = types.get(ty, 0) + 1
        task = (go(esc(r["task"]), r["href"], where[r["href"]]) if r["href"] in where else esc(r["task"]))
        what = long_text(r["what"], lambda r=r: text_id("ac", r["project"], r["task"], r["ts"], r["event"], r["what"]), ids)
        what = sids_in(what)
        body.append(f'<tr class="ar ap-{esc(k)} at-{esc(r["href"])} aa-{esc(anchor(ag))} ay-{esc(ty)}">'
                    f'<td class="mono">{esc(day_hm(parse_ts(None, r["ts"])) if parse_ts(None, r["ts"]) is not None else r["ts"] or "-")}</td><td>{esc(n)}</td><td>{task}</td>'
                    f'<td>{event_pill(r["event"] or "")}</td><td>{esc(r["agent"] or "-")}</td><td>{what}</td></tr>')
    tasks = sorted(tasks.items(), key=lambda kv: order.get(kv[0], (len(order),))[0])
    agents = sorted(agents.items(), key=lambda kv: (kv[1][0] == "no agent", kv[1][0]))
    types = [(y, types[y]) for y in ACT_TYPES if y in types] + sorted(
        (y, c) for y, c in types.items() if y not in ACT_TYPES)
    radios = (["ap"] + [f"ap-{k}" for k in projects] + ["aa"] + [f"aa-{k}" for k, _ in agents]
              + ["ay"] + [f"ay-{y}" for y, _ in types])
    inputs = "".join(f'<input class="f" type="radio" name="{x[:2]}" id="{esc(x)}"'
                     + (' checked=""' if x in ("ap", "aa", "ay") else "") + ">" for x in radios)
    inputs += "".join(f'<input class="f" type="radio" name="view" id="v-act-{esc(a)}" data-view="activity">'
                      for a, _ in tasks)

    def bar(label, all_id, opts):
        return (f'<div class="filters afl"><span class="fl">{esc(label)}</span><label for="{esc(all_id)}">All</label>'
                + "".join(f'<label for="{esc(i)}">{esc(n)} <span class="c">{esc(c)}</span></label>' for i, n, c in opts)
                + "</div>")
    bars = [bar("Project", "ap", [(f"ap-{k}", n, c) for k, (n, c) in projects.items()]),
            bar("Task", "v-activity", [(f"v-act-{a}", n, c) for a, (n, c) in tasks]),
            bar("Agent", "aa", [(f"aa-{k}", n, c) for k, (n, c) in agents]),
            bar("Type", "ay", [(f"ay-{y}", y, c) for y, c in types])]
    hides = ([f"#ap-{sel(k)}:checked~.app .ar:not(.ap-{sel(k)})" for k in projects]
             + [f"#aa-{sel(k)}:checked~.app .ar:not(.aa-{sel(k)})" for k, _ in agents]
             + [f"#ay-{y}:checked~.app .ar:not(.ay-{y})" for y, _ in types]
             + [f"#v-act-{sel(a)}:checked~.app .ar:not(.at-{sel(a)})" for a, _ in tasks])
    css = [h + "{display:none}" for h in hides]
    css.append(nomatch_css("activity", "ar", hides, [x for x in radios if x not in ("ap", "aa", "ay")]
                           + [f"v-act-{a}" for a, _ in tasks]) or "")
    css = [x for x in css if x]
    marked = radios + ["v-activity"] + [f"v-act-{a}" for a, _ in tasks]
    if tasks:
        css += [",".join(f"#v-act-{sel(a)}:checked~.app #view-activity" for a, _ in tasks) + "{display:block}",
                ",".join(f"#v-act-{sel(a)}:checked~.app .nav:is([for=v-activity],[for=v-more])" for a, _ in tasks)
                + "{background:var(--deep2);color:var(--ond);font-weight:600}"]
    # ids from anchor and state_key ([A-Za-z0-9_.-]): written into the quoted attribute as they are
    css += [",".join(f'#{sel(x)}:checked~.app .afl label[for="{x}"]' for x in marked)
            + "{background:var(--tint);color:var(--acc2);font-weight:600}",
            ",".join(f'#{sel(x)}:focus-visible~.app .afl label[for="{x}"]' for x in marked)
            + "{outline:2px solid var(--focus);outline-offset:1px}"]
    return (bars + [NOMATCH] + out + ['<div class="panel feed"><div class="scroll"><table><thead><tr>'
                          + "".join(f"<th>{h}</th>" for h in ("When", "Project", "Task", "Event", "Agent", "What"))
                          + "</tr></thead><tbody>" + "".join(body) + "</tbody></table></div></div>"],
            inputs, "\n".join(css))


# The pill of an agent's state (AGENT_STATES), each its own: working green, waiting blue, idle
# grey, paused amber, lost red, ended grey on the panel, and "no data" dashed - silence is never
# drawn as ended.
AGENT_PILL = {"working": "p-run", "waiting": "p-wait", "idle": "p-idle", "paused": "p-warn",
              "lost": "p-stop", "ended": "p-done", "no data": "p-nd"}
# What an agent waits for (WAIT_KINDS but none): each kind its own words and pill.
WAIT_PILL = {"ci": ("waits for CI", "w-ci"), "resources": ("waits for resources", "w-res"),
             "review": ("waits for review", "w-rev"), "manager": ("waits for the Manager", "w-mgr"),
             "blocked": ("blocked", "w-blk"), "decision": ("waits for a decision", "w-dec"),
             "stalled": ("stalled", "w-stl")}
ROLE_NAME = {"manager": "Manager", "worker": "Worker", "executor": "Executor"}


def agent_html(t, n, ids, place="ag"):
    """One node of t["agents"] (agents_model): role (and lane), who (a session's id short: sid), its
    state's pill and, when it waits, the kind's pill (alone when the state is waiting); what it does,
    how long (duration_s, else since), its last activity; under Details, closed, the whole session id
    and where the state was read from (its why) - each "no data" where the model has none, never a guess. `place` starts the ids of
    its folded texts (the Agents view "ag", a task view's "Who is working" "tw")."""
    role = ROLE_NAME.get(n["role"], n["role"] or "?")
    if n["role"] != "manager":
        role += f" · lane {n['lane']}" if n["lane"] not in (None, "") else " · no lane"
    wait = WAIT_PILL.get(n["waiting"])
    # a waiting agent shows the kind it waits for (its state says no more); any other state keeps
    # its own pill beside the kind (a lost worker whose lane still waits on CI)
    head = (f'<div class="ah"><b>{esc(role)}</b><span class="mono">{sid(n["who"], False) if n["who"] else "no one named"}</span>'
            + (f'<span class="pill {AGENT_PILL.get(n["state"], "p-nd")}">{esc(n["state"] or "no data")}</span>'
               if n["state"] != "waiting" or not wait else "")
            + (f'<span class="pill {wait[1]}">{esc(wait[0])}</span>' if wait else "") + "</div>")
    for_ = (f"for {ago(n['duration_s'])}" if n["duration_s"] is not None else "duration no data")
    since_ = f"since {short_ts(n['since'])}" if n["since"] else "since no data"
    seen = (f"last activity {ago(n['last_activity_age'])} ago" if n["last_activity_age"] is not None
            else f"last activity {n['last_activity']}" if n["last_activity"] else "last activity no data")
    def lt(s, part):
        return long_text(s, lambda: text_id(place, t["folder"], t["id"], n["role"], n["who"], part, s), ids)
    whole = SID_RE.fullmatch(n["who"] or "")
    known = [x for x in (for_, since_, seen) if not x.endswith("no data")]
    return (head + f'<div class="ad">{lt(re.sub(r"^[a-z]+\.[a-z_]+(?= |$)", lambda e: event_text(e[0]), n["doing"] or "no data"), "d")}</div>'
            f'<div class="am">{esc(", ".join(known) if known else "No data on its times")}</div>'
            + (f'<details class="tech det" id="{esc(ids(text_id(place, t["folder"], t["id"], n["role"], n["lane"], "det", n["who"])))}"><summary>Details</summary>'
               + (f'<div class="am">Session \x05{n["who"]}\x03</div>' if whole else "")
               + (f'<div class="am">State read from: {lt(n["why"], "w")}</div>' if n["why"] else "") + "</details>" if whole or n["why"] else ""))


def agents_html(rec, names, where=None):
    """The Agents view's tree (agents_model): per open task of the page, by project, the Manager,
    each worker with its executors under it, and executors on no lane (agent_html each); a task
    with none of them left out, a completed task too (counted). A worker record without its
    executors list is shown with none, never a reason to drop the tree. Returns (HTML parts, the
    counts of the nodes by state: a state outside AGENT_STATES counted as "other")."""
    where, ids, out, counts, left = where or {}, Ids(), [], {}, 0
    for p, name in zip(rec["projects"], names):
        block = []
        for t in p["tasks"]:
            if t["state"] == "Completed":
                left += 1
                continue
            a = t.get("agents") or {}
            if not (a.get("manager") or a.get("workers") or a.get("loose")):
                continue
            title = esc(t["title"] or "(no title)")
            link = go(title, t["anchor"], where[t["anchor"]]) if t["anchor"] in where else title
            tree = []
            if a.get("manager"):
                tree.append('<div class="ag0">' + agent_html(t, a["manager"], ids) + "</div>")
            for w in a.get("workers") or []:
                tree.append('<div class="ag0">' + agent_html(t, w, ids)
                            + "".join('<div class="ag0 ex">' + agent_html(t, e, ids) + "</div>" for e in w.get("executors") or [])
                            + "</div>")
            tree += ['<div class="ag0 ex">' + agent_html(t, e, ids) + "</div>" for e in a.get("loose") or []]
            for x in [a.get("manager")] + (a.get("workers") or []) + [e for w in a.get("workers") or [] for e in w.get("executors") or []] \
                    + (a.get("loose") or []):
                if x:
                    k = x.get("state") if x.get("state") in AGENT_STATES else "other"
                    counts[k] = counts.get(k, 0) + 1
            block.append(f'<div class="panel agt" id="ag-{esc(t["anchor"])}"><div class="agh">{link}'
                         f' <span class="muted">{esc(name)} · {esc(t["id"])}</span>{pill(t["state"], stale_note(t))}</div>'
                         + "".join(tree) + "</div>")
        if block:
            out += block
    if out:
        out = ['<div class="agg">' + "".join(out) + "</div>"]
    if not out:
        out.append(nodata("no open task names a Manager, a worker or an executor"))
    if left:
        out.append(f'<p class="muted small">{esc(left)} completed task{"s" if left > 1 else ""} left out</p>')
    return ['<h2 id="agents-tree">Who works on what</h2>'] + out, counts


WATCHER_PILL = {"live": "p-run", "dead": "p-stop", "broken": "p-warn"}   # unknown: grey


def watcher_box_html(w):
    """The Unified Watcher on the Agents view, apart from the tree: rec["watchers_model"]
    (watchers_panel) - each watcher's task, session, state, last tick, RSS, CPU and
    notifications, Not available where its record does not carry it."""
    out = ['<h2 id="agents-watchers">Unified Watcher</h2>']
    if w["rows"] is None:
        return out + [nodata(f"{NA} ({w['why']})")]
    if not w["rows"]:
        return out + [nodata("no watcher in the registry")]
    rows = []
    for x in w["rows"]:
        tick = NA if x["last_tick"] is None else (
            f"{ago(x['age'])} ago" if x["age"] is not None else x["last_tick"])
        rows.append((x["id"] or NA, " ".join(v for v in (x["project"], x["task"]) if v) or NA, sid(x["session"]) if x["session"] else NA,
                     Raw(f'<span class="pill {WATCHER_PILL.get(x["state"], "p-idle")}">{esc(x["state"])}</span>'),
                     tick, NA if x["rss_bytes"] is None else mb(x["rss_bytes"]),
                     NA if x["cpu_s"] is None else f"{round(x['cpu_s'], 1)} s",
                     NA if x["notified"] is None else x["notified"]))
    return out + ['<div class="panel">' + table(["watcher", "task", "for session", "state", "last tick", "RSS", "CPU",
                                                 "notifications (this run)"], rows)
                  + more(len(w["rows"]), w["total"], "watchers") + "</div>"]


def page(rec, live=False, gen=0):
    """The HTML page of a build() record: a sidebar (the views, the open projects, the machine and the
    limits, the theme, the connection) beside the views, one shown at a time (VIEWS; radio inputs
    and CSS, no script). Now: one task (focus_tasks: the radios nt-<anchor> choose it, the first by
    default) - its head, what waits for the user, then that task's own view without its technical
    parts (class tonly). Inbox (inbox_html), Analytics (every task, then the same chosen task),
    Tasks and Projects (under the filters), Agents, Activity, Resources, and one view per task
    (task_view_html: its radio v-<its anchor>, reached by a label). A part that cannot be drawn
    says so in its own place and the rest stands. Everything but the head is inside #page, and the
    CSS made from the page's data is in <style id="fcss">: what the served page's script swaps on an
    update. `live` (the served page) adds that script (LIVE_JS), its policy, and `gen` (the
    watcher's generation it was built at) as the <html> element's data-g."""
    now, m = rec["now"], rec["machine"]
    filt = ", ".join(x for x in (rec["repo"] and f"repo {rec['repo']}", rec["task"] and f"task {rec['task']}") if x)
    names = [project_name(p) for p in rec["projects"]]
    folders = {p["folder"]: n for p, n in zip(rec["projects"], names)}
    every = [(p, n, t) for p, n in zip(rec["projects"], names) for t in p["tasks"]]
    nopen = sum(t["state"] != "Completed" for _, _, t in every)

    def safe(what, fn, *args):
        """fn(*args), or one line saying the part cannot be shown (a file of a shape no check foresaw)."""
        try:
            return fn(*args)
        except Exception as e:
            return nodata(f"{what} cannot be shown: {type(e).__name__}: {e}")
    where, classes, failed, tviews = {}, {}, {}, []
    try:   # before the task views: their "Its events in Activity" needs that view's task filter
        act = activity_html(rec, names, {t["anchor"]: t["anchor"] for _, _, t in every})
        fed = {r["href"] for r in rec["activity"]}
    except Exception as e:
        act, fed = e, set()
    for p, n, t in every:
        cls = classes[t["anchor"]] = task_classes(p, t)
        where[t["anchor"]] = t["anchor"]
        try:
            tview = task_view_html(t, n, f"repo-{project_key(p)}", t["anchor"] in fed, m, now, live)
            row_html(t, n, cls)
        except Exception as e:   # this task only
            failed[t["anchor"]] = (f'<div class="prow t {cls}" id="{esc(t["anchor"])}"><b>{esc(n)} {esc(t["id"])}</b>'
                                   + nodata(f"cannot be shown: {type(e).__name__}: {e}") + "</div>")
            where[t["anchor"]] = "projects"
            continue
        tviews.append((t["anchor"], tview))
        for x in t["sessions"]:   # a lost session's entry links to it, in its task's technical details
            where.setdefault(x["anchor"], t["anchor"])
    if failed and not isinstance(act, Exception):
        try:
            act = activity_html(rec, names, where)
        except Exception as e:
            act = e
    inputs, bars, fcss = filters(rec, names)
    focus = focus_tasks(rec, failed)

    def head(title, sub, ident=None):
        return f'<div class="vh"' + (f' id="{esc(ident)}"' if ident else "") + f'><h1>{esc(title)}</h1><p class="sub">{esc(sub)}</p></div>'
    count = f'{len(rec["projects"])} projects, {len(every)} tasks' + (f", {filt}" if filt else "")
    notes = ('<ul class="notes" id="notes">' + "".join(f"<li>{esc(n)}</li>" for n in rec["notes"][:ROWS]) + "</ul>"
             + more(min(len(rec["notes"]), ROWS), len(rec["notes"]), "notes") if rec["notes"] else "")
    nw = [safe("The task", fhead_html, t, project_name(p), now, len(focus) > 1, t["anchor"]) for p, t in focus]
    if not focus:
        nw.append(head("No tasks yet", "Start one with /lipok-task in a project's session. It appears here by itself." if not failed
                       else "The tasks on this page cannot be shown; Projects says why."))
    nw += [switch_html(focus), notes, safe("What waits for you", asks_html, rec, folders, where)]
    nw += [safe("The subscription's usage", lambda: "".join(usage_line(rec["usage"])))]
    try:
        ib, ib_inputs, ib_css, waits = inbox_html(rec, folders, where)
    except Exception as e:
        ib, ib_inputs, ib_css, waits = '<h2 id="needs">Awaiting decision</h2>' + nodata(f"cannot be shown: {type(e).__name__}: {e}"), "", "", rec["summary"]["need_you"]
    an = [head("Analytics", "Run times, waits and the machine"), switch_html(focus)]
    an += [safe("Its figures", analytics_html, rec, project_name(p), t, m, now, live) for p, t in focus]
    an.append(safe("Every task", every_task_html, rec, names, where) or nodata("No task to measure yet."))
    ts = [head("Tasks", f"{nopen} open, {len(every) - nopen} completed"), bars[0] if every else ""]
    good = dict(rec, projects=[dict(p, tasks=[t for t in p["tasks"] if t["anchor"] not in failed]) for p in rec["projects"]])
    ts += tasks_html(good, names, classes, failed) if every else tasks_html(rec, names, classes, failed)
    if failed:
        ts.append(f'<p class="bad">{len(failed)} cannot be shown: ' + go("see Projects", "projects-top", "projects") + "</p>")
    pr = [head("Projects", count, "projects-top")]
    pr += [bars[1], *projects_html(rec, names, classes, failed)] if rec["projects"] else [nodata("no project with a task")]
    try:
        tree, counts = agents_html(rec, names, where)
    except Exception as e:
        tree, counts = ['<h2 id="agents-tree">Who works on what</h2>' + nodata(f"cannot be shown: {type(e).__name__}: {e}")], {}
    wm = rec["watchers_model"]
    live_w = sum(x["state"] == "live" for x in wm["rows"] or [])
    ag = [head("Agents", ", ".join([f"{counts[k]} {k}" for k in AGENT_STATES + ("other",) if counts.get(k)]
                                   + [f'{live_w} live watcher{"" if live_w == 1 else "s"}', f'{len(rec["sessions"])} sessions'])), *tree]
    ag += [safe("The watchers", lambda: "\n".join(watcher_box_html(wm))), safe("The sessions", lambda: "\n".join(sessions_html(rec, where)))]
    ac = [head("Activity", f"The {ACTIVITY_ROWS} newest events of the tasks here, newest first", "activity-top")]
    act_inputs = act_css = ""
    if isinstance(act, Exception):
        ac.append('<h2 id="activity">Events</h2>' + nodata(f"cannot be shown: {type(act).__name__}: {act}"))
    else:
        parts, act_inputs, act_css = act
        ac += parts
    rs = [head("Resources", "This computer, the hub and the subscription"), safe("The subscription's usage", lambda: "\n".join(usage_html(rec["usage"]))),
          safe("The machine", lambda: "\n".join(resources_html(m, now)))]
    body = {"now": nw, "inbox": [ib], "analytics": an, "tasks": ts, "agents": ag, "activity": ac, "projects": pr, "resources": rs}

    def radio(name, ident, on=False):
        return f'<input class="f" type="radio" name="{name}" id="{esc(ident)}"' + (' checked=""' if on else "") + ">"
    radios = "".join(radio("theme", f"th-{k}", k == "system") for k, _ in THEMES)
    radios += "".join(radio("view", f"v-{k}", k == "now") for k, _, _ in VIEWS) + radio("view", "v-more") + "".join(radio("view", f"v-{k}") for k, _ in tviews)
    series = ((m.get("resources") or {}).get("series") or {})
    radios += "".join(radio("period", f'pe-{p["key"]}', p["key"] == series.get("default")) for p in series.get("periods", ()) if p.get("offered"))
    radios += act_inputs + ib_inputs + "".join(radio("nt", f'nt-{t["anchor"]}', i == 0) for i, (_, t) in enumerate(focus))
    radios += "".join(radio("tr", f"tr-{k}", k == "all") for k in [k for k, _ in RANGES] + ["all"])
    css = [act_css, ib_css] + [f"#v-{sel(k)}:checked~.app #view-{sel(k)}{{display:block}}" for k, _ in tviews]
    if tviews:
        css.append(",".join(f"#v-{sel(k)}:checked~.app .nav[for=v-tasks]" for k, _ in tviews) + "{background:var(--deep2);color:var(--ond);font-weight:600}")
    for _, t in focus:
        k = t["anchor"]
        css.append(f"#v-now:checked~#nt-{sel(k)}:checked~.app #view-{sel(k)},#nt-{sel(k)}:checked~.app .fa-{sel(k)}{{display:block}}#nt-{sel(k)}:checked~.app .fh-{sel(k)}{{display:flex}}"
                   f'#nt-{sel(k)}:checked~.app .sw label[for="nt-{k}"]{{background:var(--surface);color:var(--ink);font-weight:600;box-shadow:inset 0 0 0 1px var(--line)}}'
                   f'#nt-{sel(k)}:focus-visible~.app .sw label[for="nt-{k}"]{{outline:2px solid var(--focus)}}')
    css.append("#v-now:checked~.app :is(.tonly,.ib>p,.ib>.tech){display:none}")
    fcss += "\n" + "\n".join(x for x in css if x)
    nav = ['<nav class="side" aria-label="Views"><div class="brand"><span class="bm"><i class="lf"></i></span><b>Lipok</b>'
           + ('<button type="button" data-do="side" aria-label="Sidebar" aria-expanded="true">' + '<svg class="g" viewbox="0 0 16 16" aria-hidden="true"><path d="M2.500 3h11v10h-11zM6 3v10"/></svg></button>' if live else "") + "</div>"]
    badges = {"inbox": waits, "tasks": nopen}
    for k, label, paths in VIEWS:
        nav.append(f'<label class="nav{"" if k in BAR else " mo"}" for="v-{k}">{icon(paths)}<span>{esc(label)}</span>'
                   + (f'<span class="badge">{esc(badges[k])}</span>' if badges.get(k) else "") + "</label>")
    nav.append('<label class="nav mb0" for="v-more">' + icon('<path d="M5 12h.010M12 12h.010M19 12h.010" stroke-width="3"/>') + "<span>More</span></label>")
    pj = []
    for p, n in zip(rec["projects"], names):
        opened = [t for t in p["tasks"] if t["state"] != "Completed" and t["anchor"] not in failed]
        if opened:
            t = max(opened, key=last_activity)
            pj.append(go(f'{glyph(TASK_GLYPH.get(t["state"], "unknown"))}<span class="el">{esc(n)}</span>', t["anchor"], t["anchor"]))
    if pj:
        nav.append('<div class="pj"><h2>Open projects</h2>' + "".join(pj[:12]) + "</div>")
    nav.append('<div class="foot">' + safe("The machine", foot_html, rec) + '<div class="theme">'
               + "".join(f'<label for="th-{k}">{esc(label)}</label>' for k, label in THEMES)
               + f'</div><div class="conn{" on" if live else ""}" role="status"><i></i><span>' + ("Live" if live else f'Saved {esc(day_hm(now))} UTC') + "</span></div></div></nav>")
    def section(k, v):   # data-h: the served page's script leaves a part that has not changed alone
        return f'<section class="view" id="view-{esc(k)}"' + (f' data-h="{zlib.crc32(v.encode("utf-8")):x}"' if live else "") + f">{v}</section>"
    parts = [(k, "\n".join(x for x in body[k] if x)) for k, _, _ in VIEWS] + [("more", more_html())] + tviews
    views = "".join(section(k, v) for k, v in short_sids(parts, live))
    note = (f'<div class="note"{" data-h=" + chr(34) + esc(rec["t"]) + chr(34) if live else ""}>Built {esc(rec["t"])}. Read-only: nothing here changes a task.'
            + ("" if live else " A saved page: it does not refresh.") + "</div>")
    return ("<!doctype html>\n<html lang=\"en\""
            + (f' data-g="{int(gen)}"' if live else "") + "><head><meta charset=\"utf-8\">"
            f"<meta http-equiv=\"Content-Security-Policy\" content=\"{csp(live)}\">"
            "<meta name=\"viewport\" content=\"width=device-width, initial-scale=1\">"
            f"<title>Lipok dashboard</title><style>{CSS}</style><style id=\"fcss\">{fcss}</style></head>"
            f"<body><div id=\"page\">{radios}{inputs}<div class=\"app\">" + "".join(nav)
            + '<main class="main">' + ('<div id="ban" role="alert" hidden=""><span></span><button type="button" data-do="retry">Try again</button></div>' if live else "") + views + note + "</main></div></div>"
            + (f"<script>{LIVE_JS}</script>" if live else "") + "</body></html>\n")


def render(home, now, repo=None, task=None, hub=None, live=False, cache=None, gen=0, rec=None):
    """The page for `home` at `now` (seconds since the epoch), as a string; `live` and `gen` are
    the served page's (page), `cache` the server's Cache (build); `rec`, when given a dict, gets
    the build record's "wake" (the time an alert turns up with no file changing, or None)."""
    r = build(home, now, repo, task, hub, cache)
    if rec is not None:
        rec["wake"] = r["wake"]
    return page(r, live, gen)


# --- serving ---------------------------------------------------------------------------------

POLL_SEC = 1.0          # how often the watcher looks at the watched files, while a page is open
KEEPALIVE_SEC = 15.0    # a comment line on a quiet event stream, so proxies and the browser keep it
WAKE_SEC = 0.25         # how often the main thread looks at the idle clock
IDLE_MIN = 30           # --idle-min's default
MAX_HOURS = 12          # --max-hours's default: the server's lifetime, whatever it serves
CLOSED_SEC = 2.0        # how often the main thread looks whether every task on the page is closed
REQUEST_TIMEOUT = 30    # seconds a connection may take to send its request, or to take a write
HOT_SEC = 3600          # a task with a file changed this recently is looked at on every poll
COLD_EVERY = 60         # every other task on every COLD_EVERY-th poll (about once a minute)
SAMPLE_EVERY_S = 15.0   # the machine sample (lipok_hub.sample_once) while a tab is open, this often
SAMPLE_FLOOR = 14 / 15  # sample_once's min_interval_s, as a share of the period (14 s of 15)
SAMPLE_ENV = "LIPOK_DASHBOARD_SAMPLE"        # "0": no machine samples
SAMPLE_EVERY_ENV = "LIPOK_DASHBOARD_SAMPLE_S"   # test-only: the period in seconds
TAB_PERIODS = 3         # a tab is open while its event stream is, or for this many periods after its last page request
SAMPLE_OUTCOMES = ("written", "rate", "locked", "error")   # sample_once's results, counted
TAKEN_SEC = 0.5        # how long --port N waits for something already on N to answer
PROBE_SEC = 3.0         # how long a second --serve waits for the live server's answer

# --- the server's cache: files read again only when they change -------------------------------

LOG_WINDOW = 64      # lipok_state.LOG_WINDOW: the bytes before a read offset it reads again


def stat_key(path):
    """(size, mtime_ns, inode) of a file, or None when it is missing or unreadable."""
    try:
        s = os.stat(path)
    except OSError:
        return None
    return (s.st_size, s.st_mtime_ns, s.st_ino)


class Cache:
    """What the served page reads through lipok_state, kept between requests (the page's other
    small files - task.json, lane states, chunk plans, report heads, the hub's ledger - are read
    on each page load, which happens only on a change or a reload): a task log's
    records and counts with where it was read up to, each plan.json, session file and
    project.json (memo) parsed, and each replay. It stands in for lipok_state in build():
    read_events, load_plan, replay and list_sessions keep lipok_state's signatures and results;
    every other name is lipok_state's own (__getattr__). A file is read again only when its
    (size, mtime, inode) changes. A task log is every file log_segments lists (its sealed
    segments, then events.jsonl), read as one through read_events_from: while none of them
    changed it is not read at all; then it goes on from the end the last read returned, so a
    sealed segment is read once and an append costs its own bytes (and the LOG_WINDOW bytes
    before them, which read_events_from checks); when read_events_from says the log no longer
    holds what was read (shorter, rewritten, replaced, a late record in a sealed segment) it is
    read whole again. The counts add up across reads, a torn last line counted from the latest
    read only, as read_events counts it. `bytes_read` counts the log bytes read (for tests). One
    lock: requests read it one at a time. A log read whole gets a new generation ("gen"); one that
    only grew keeps it, and a new one drops the older one's entries at once (so the generation
    checks in aggregate and replay are only defensive). For the latest records of a log,
    aggregate keeps task_model's LogAgg and replay lipok_state's _State per log and task and give
    them only the new records while the generation holds (an append walks and replays its own
    records; the plan handed out is still built and copied whole, which grows with the plan),
    from the first record when it changed; a list a later read overtook is walked whole, under
    the lock. `records_walked` and `records_replayed` count the records they took (for tests). replay
    relies on lipok_state's internal _State (add, to_plan): without it, the whole replay, as
    before."""

    def __init__(self, st):
        self.st = st
        self.lock = threading.RLock()
        self.logs = {}       # path -> {key, end, tail, starts, records, stats, torn, gen}
        self.parsed = {}     # (kind, path) -> (key, value)
        self.replays = {}    # (task, id of a records list) -> (records list, plan): st.replay's
        self.states = {}     # (path, task) -> {gen, state (lipok_state._State), plan}
        self.aggs = {}       # (path, task) -> (gen, LogAgg)
        self.gens = 0        # the last log generation given out (a log read whole gets a new one)
        self.bytes_read = 0
        self.records_walked = 0     # records LogAgg walked for the pages (for tests)
        self.records_replayed = 0   # records replayed into a plan (for tests)
        self.series = {}     # (home, period) -> (now, period_model's result): series_model's memo
        self.rows = SeriesRows()   # the samples the charts read, per day file: series_model's

    def __getattr__(self, name):
        return getattr(self.st, name)

    def read_events(self, path):
        with self.lock:
            path = str(path)
            key = tuple((str(f), stat_key(f)) for _, f in self.st.log_segments(path))
            c = self.logs.get(path)
            if all(k is None for _, k in key):
                self.logs.pop(path, None)
                for kept in (self.aggs, self.states):
                    for k in [k for k in kept if k[0] == path]:
                        del kept[k]
                return self.st.read_events(path)   # missing: no records; unreadable: its OSError
            if c is not None and c["key"] == key:
                return c["records"], self.counted(c)
            size = sum(k[0] for _, k in key if k is not None)
            r = None
            if c is not None:
                r = self.st.read_events_from(path, c["end"], c["tail"], c["starts"])
                self.bytes_read += max(0, size - max(0, c["end"] - LOG_WINDOW))
                if r[2] is None:   # the log no longer holds what was read: whole again
                    c, r = None, None
            if r is None:
                r = self.st.read_events_from(path)
                self.bytes_read += size
                self.gens += 1
                for kept in (self.aggs, self.states):   # an older generation's: never gone on from
                    for k in [k for k in kept if k[0] == path]:
                        del kept[k]
            gen = c["gen"] if c is not None else self.gens
            got, stats, end, starts, tail = r
            records = (list(c["records"]) if c is not None else []) + got
            torn = stats["torn"]
            total = dict(c["stats"]) if c is not None else {k: 0 for k in stats}
            for k, v in stats.items():
                total[k] = total.get(k, 0) + v
            total["lines"] -= torn   # a torn line counts in the latest read only (counted)
            total["torn"] -= torn
            total["records"] = len(records)
            c = {"key": key, "end": end, "tail": tail, "starts": starts, "records": records,
                 "stats": total, "torn": torn, "gen": gen}
            self.logs[path] = c
            return records, self.counted(c)

    @staticmethod
    def counted(c):
        """A log's counts, with the latest read's torn last line counted."""
        out = dict(c["stats"])
        out["lines"] += c["torn"]
        out["torn"] += c["torn"]
        return out

    def memo(self, kind, path, read):
        with self.lock:
            key = stat_key(path)
            hit = self.parsed.get((kind, str(path)))
            if key is not None and hit is not None and hit[0] == key:
                return hit[1]
            value = read(path)
            self.parsed[(kind, str(path))] = (key, value)
            return value

    def load_plan(self, path):
        return self.memo("plan", path, self.st.load_plan)

    def log_of(self, records):
        """(path, generation) of the log whose records list `records` is (read_events' latest for
        it), or (None, None): a list the cache did not give out, or one a later read replaced."""
        for path, c in self.logs.items():
            if c["records"] is records:
                return path, c["gen"]
        return None, None

    def aggregate(self, path, task, records):
        """The LogAgg of task `task` over `records`, the records read_events gave for `path`:
        the kept one extended with the records it has not walked, when it was built from this
        log's same generation (the log only grew since); a new one walked from the first record
        when the log was read whole again; one walked whole and not kept when `records` is not
        the cache's latest list for `path` (a build that a concurrent read overtook)."""
        with self.lock:
            path = str(path)
            c = self.logs.get(path)
            if c is None or c["records"] is not records:
                agg = LogAgg(task)
                agg.add(self.st, records)
                self.records_walked += agg.walked
                return agg
            hit = self.aggs.get((path, task))
            if hit is None or hit[0] != c["gen"] or hit[1].count > len(records):   # (the last: defensive)
                hit = (c["gen"], LogAgg(task))
                self.aggs[(path, task)] = hit
            before = hit[1].walked
            hit[1].add(self.st, records)
            self.records_walked += hit[1].walked - before
            return hit[1]

    def replay(self, records, task):
        """lipok_state.replay(records, task). For the latest records of a log the cache read, the
        replay goes on: lipok_state's _State (the step replay itself takes, record by record) is
        kept per log and task and given only the records it has not seen, while the log only grew
        (the same generation), and the plan handed out is a deep copy of its to_plan(), which
        shares the live state's items. So an unchanged log is never replayed and an append
        replays its own records (and copies the plan once). Without _State (a lipok_state without it), or for a list the
        cache did not give out, the whole replay, kept per list as before."""
        with self.lock:
            State = getattr(self.st, "_State", None)
            path, gen = self.log_of(records)
            if (path is not None and isinstance(State, type) and isinstance(task, str) and TASK_RE.fullmatch(task)
                    and callable(getattr(State, "add", None)) and callable(getattr(State, "to_plan", None))):
                hit = self.states.get((path, task))
                if hit is None or hit["gen"] != gen or hit["count"] > len(records):   # (the last: defensive)
                    hit = {"gen": gen, "state": State(task), "count": 0, "plan": None}
                    self.states[(path, task)] = hit
                if hit["plan"] is None or hit["count"] < len(records):
                    try:
                        for rec in records[hit["count"]:]:
                            hit["state"].add(rec)
                            hit["count"] += 1
                            self.records_replayed += 1
                        hit["plan"] = copy.deepcopy(hit["state"].to_plan())
                    except Exception:   # a state that failed half way is not gone on from
                        self.states.pop((path, task), None)
                        raise
                return hit["plan"]
            hit = self.replays.get((task, id(records)))
            if hit is not None and hit[0] is records:
                return hit[1]
            plan = self.st.replay(records, task)
            self.records_replayed += len(records)
            if len(self.replays) >= 256:   # lists no log holds any more
                live = {id(c["records"]) for c in self.logs.values()}
                self.replays = {k: v for k, v in self.replays.items() if k[1] in live}
            self.replays[(task, id(records))] = (records, plan)
            return plan

    def list_sessions(self, home=None):
        """lipok_state.list_sessions, each file through read_session only when it changed."""
        folder = pathlib.Path(home) / "sessions"
        try:
            names = sorted(p.name for p in folder.iterdir() if p.name.endswith(".json"))
        except FileNotFoundError:
            return [], []
        records, skipped = [], []
        for name in names:
            rec, why = self.memo("session", folder / name, self.st.read_session)
            if rec is None:
                skipped.append((name, why))
            else:
                records.append(rec)
        records.sort(key=lambda r: r["id"])
        return records, skipped

class Watcher:
    """The watched files, one stat pass per poll: every entry of every file in sessions/ (ended
    ones included), hub/ledger, hub/queue and hub/machine.json, config.json and each usage
    account's state.json, gate.json and history.jsonl (usage/<provider>/<account>/), the newest two day files of
    hub/samples (the ones the page reads), the names of the watcher registry's records
    (watchers/*.json: a record is rewritten every minute or so, which alone reloads nothing),
    projects/ and each project's project.json and tasks/
    (--repo's only) on every poll; and of each task folder (t<n>, --task's only) with its lanes/<N>/, chunks/<K>/ and
    chunks/<K>/reports/ - on every poll for a hot task (a file of it changed within HOT_SEC, or
    an open session file names it), on every COLD_EVERY-th poll for the others. A folder counts
    by its name only: a write inside one the page does not read (a chunk's work/ or notes/)
    changes nothing. With --repo or --task and a usage account, also the lane state.md of every open
    session (an affected session may be outside the filter). A file counts by (size, mtime_ns), stat'ed by path (a directory listing's
    cached size can lag behind a write on Windows). Reads no file but the session files that
    changed (through the cache, to know the open sessions). `stats` counts the stat calls (for
    tests)."""

    def __init__(self, home, repo=None, task=None, cache=None):
        self.home, self.repo, self.task, self.cache = pathlib.Path(home), repo, task, cache
        self.parts = None      # the last look: {"": top entries, <task folder>: its entries}
        self.newest = {}       # task folder -> newest mtime of its files (seconds)
        self.open_tasks = set()
        self.lane_files = []   # with a filter: the open sessions' lanes' state.md (usage_live reads them)
        self.tick = 0
        self.stats = 0
        self.samples_only = False

    def entries(self, folder, out):
        """Add the entries of `folder` to `out`; the names of its sub-folders."""
        try:
            names = sorted(os.listdir(folder))
        except OSError:
            return []
        found = []
        for n in names:
            p = os.path.join(folder, n)
            self.stats += 1
            try:
                s = os.stat(p)
            except OSError:   # gone in between
                continue
            if stat.S_ISDIR(s.st_mode):
                out.append((p, -1, 0))
                found.append(n)
            else:
                out.append((p, s.st_size, s.st_mtime_ns))
        return found

    def task_entries(self, d):
        out = []
        self.entries(d, out)
        for n in self.entries(d / "lanes", []):
            self.entries(d / "lanes" / n, out)
        for k in self.entries(d / "chunks", []):
            self.entries(d / "chunks" / k, out)
            self.entries(d / "chunks" / k / "reports", out)
        self.newest[str(d)] = max((e[2] for e in out if e[1] >= 0), default=0) / 1e9
        return tuple(sorted(out))

    def find_open(self):
        if self.cache is None:
            return set()
        try:
            records, _ = self.cache.list_sessions(self.home)
        except Exception:   # an unreadable folder: no task is hot by its sessions
            return set()
        if self.repo is not None or self.task is not None:
            files = {lane_file(self.home, r) for r in records if r.get("ended") is None}
            self.lane_files = sorted(str(p) for p in files if p is not None)
        return {str(self.home / "projects" / r["project"].replace("/", "-") / "tasks" / r["task"])
                for r in records if r.get("ended") is None and isinstance(r.get("task"), str)}

    def poll(self, now=None):
        """True when a watched entry changed since the last poll (the first poll only looks);
        `samples_only` then says whether the machine samples' day files were all that changed."""
        now = time.time() if now is None else now
        self.tick += 1
        old = self.parts or {}
        top, parts = [], {}
        self.entries(self.home / "sessions", top)
        for sub in ("ledger", "queue"):
            self.entries(self.home / "hub" / sub, top)
        try:   # the watcher registry by name only: a record's periodic rewrite changes nothing
            regs = sorted(n for n in os.listdir(self.home / "watchers") if n.endswith(".json"))
        except OSError:
            regs = []
        top += [(os.path.join(self.home / "watchers", n), -1, 0) for n in regs]
        mj = self.home / "hub" / "machine.json"   # the queue's priorities
        self.stats += 1
        try:
            s = os.stat(mj)
            top.append((str(mj), s.st_size, s.st_mtime_ns))
        except OSError:
            pass
        # the usage guard's settings and each account's state, gate and history (Subscription usage)
        usage = [self.home / "config.json"]
        for prov in self.entries(self.home / "usage", []):
            for acct in self.entries(self.home / "usage" / prov, []):
                usage += [self.home / "usage" / prov / acct / n for n in ("state.json", "gate.json", "history.jsonl")]
        for p in usage:
            self.stats += 1
            try:
                s = os.stat(p)
                top.append((str(p), s.st_size, s.st_mtime_ns))
            except OSError:
                pass
        try:   # samples: only the newest two day files, the ones the page reads
            days = sorted(n for n in os.listdir(self.home / "hub" / "samples") if SAMPLES_NAME.fullmatch(n))
        except OSError:
            days = []
        samples = []
        for n in days[-2:]:
            p = os.path.join(self.home / "hub" / "samples", n)
            self.stats += 1
            try:
                s = os.stat(p)
            except OSError:
                continue
            samples.append((p, s.st_size, s.st_mtime_ns))
        want = self.repo.replace("/", "-") if self.repo is not None else None
        for folder in self.entries(self.home / "projects", top):
            if want is not None and folder != want:
                continue
            pj = os.path.join(self.home / "projects" / folder, "project.json")   # the stall rule
            self.stats += 1
            try:
                s = os.stat(pj)
                top.append((pj, s.st_size, s.st_mtime_ns))
            except OSError:
                pass
            tdir = self.home / "projects" / folder / "tasks"
            for tid in self.entries(tdir, top):
                if not TASK_RE.fullmatch(tid) or (self.task is not None and tid != self.task):
                    continue
                k = str(tdir / tid)
                hot = (k not in old or k in self.open_tasks or self.tick % COLD_EVERY == 0
                       or now - self.newest.get(k, 0) < HOT_SEC)
                parts[k] = self.task_entries(tdir / tid) if hot else old[k]
        parts[""] = tuple(sorted(top))
        parts["samples"] = tuple(samples)
        if old.get("") != parts[""]:
            self.open_tasks = self.find_open()
        lanes = []   # after find_open: its list changes only with a session file, itself a change
        for p in self.lane_files if len(usage) > 1 else ():
            self.stats += 1
            try:
                s = os.stat(p)
                lanes.append((p, s.st_size, s.st_mtime_ns))
            except OSError:
                pass
        parts["lanes"] = tuple(lanes)
        changed = self.parts is not None and parts != self.parts
        self.samples_only = changed and {k for k in set(parts) | set(old) if parts.get(k) != old.get(k)} == {"samples"}
        self.parts = parts
        return changed


def sample_period(env=None):
    """The served page's machine sample period in seconds (SAMPLE_EVERY_S, or the test-only
    LIPOK_DASHBOARD_SAMPLE_S), or None when LIPOK_DASHBOARD_SAMPLE=0 turns sampling off. A value
    of either that is not one of those is a Usage error."""
    env = os.environ if env is None else env
    raw = env.get(SAMPLE_ENV)
    if raw not in (None, "", "0", "1"):
        raise Usage(f"{SAMPLE_ENV} must be 0 (off) or 1 (on), not {raw!r}")
    if raw == "0":
        return None
    raw = env.get(SAMPLE_EVERY_ENV)
    if raw is None:
        return SAMPLE_EVERY_S
    try:
        v = float(raw)
    except ValueError:
        v = None
    if v is None or not 0.1 <= v < 86400:
        raise Usage(f"{SAMPLE_EVERY_ENV} must be a number of seconds from 0.1 (below a day), not {raw!r}")
    return v


class Sampler:
    """The served page's machine sample: one thread at a time that calls
    lipok_hub.sample_once(home, min_interval_s=every x SAMPLE_FLOOR) - 14 s of the default 15 -
    at once, then a period after the start of each call, while a tab is open (srv.tab_open), and
    ends when none is: looked at before each call and at least every second between them. want(),
    on every sign of a tab, starts it again when it has ended. sample_once starts no process and
    never waits (another sampler at it: "locked"; a sample written within the floor, by the
    watcher or `hub sample` too: "rate"); every outcome is counted in `stats` (SAMPLE_OUTCOMES,
    "error" for a failure of any kind, with its text in last_error), never raised. A written
    sample changes the newest day file, which the watch thread sees (Server.look: at most one
    page wake per period). stop() joins the thread."""

    def __init__(self, srv, hub, home, every):
        self.srv, self.hub, self.home, self.every = srv, hub, home, every
        self.lock = threading.Lock()
        self.thread = None
        self.stats = {**{k: 0 for k in SAMPLE_OUTCOMES}, "threads": 0, "last": None, "last_error": None}
        take = getattr(hub, "sample_once", None)
        self.take_fn = take if every is not None and callable(take) else None

    def want(self):
        """A tab's sign: start the thread when it is not running (and sampling is on)."""
        if self.take_fn is None:
            return
        with self.lock:
            if self.thread is None and not self.srv.stopping.is_set():
                self.thread = threading.Thread(target=self.run, name="lipok-dashboard-sampler", daemon=True)
                self.stats["threads"] += 1
                self.thread.start()

    def running(self):
        with self.lock:
            return self.thread is not None

    def run(self):
        due = time.monotonic()
        while True:
            with self.lock:   # under want()'s lock: a tab seen after this look starts a new thread
                if self.srv.stopping.is_set() or not self.srv.tab_open():
                    self.thread = None
                    return
            now = time.monotonic()
            if now >= due:
                due = now + self.every
                self.take()
            else:
                self.srv.stopping.wait(min(due - now, 1.0))

    def take(self):
        """One sample_once; its outcome counted."""
        error = None
        try:
            got = self.take_fn(self.home, min_interval_s=self.every * SAMPLE_FLOOR)
            status = "written" if isinstance(got, dict) and got.get("written") is True else \
                got.get("skip") if isinstance(got, dict) else None
            if status == "error":
                error = str(got.get("error"))
            elif status not in SAMPLE_OUTCOMES:
                status, error = "error", f"unexpected result {got!r}"
        except Exception as e:   # the hub failing: counted, the server goes on
            status, error = "error", f"{type(e).__name__}: {e}"
        with self.lock:
            self.stats[status] += 1
            self.stats["last"] = status
            if error is not None:
                self.stats["last_error"] = error[:300]
        return status

    def stop(self, timeout=30):
        """Wait for the thread to end (the server's `stopping` set first); True when it did."""
        with self.lock:
            th = self.thread
        if th is not None:
            th.join(timeout)
            return not th.is_alive()
        return True


class Server(http.server.ThreadingHTTPServer):
    """127.0.0.1 only, one thread per connection (daemon threads: an open event stream never
    keeps the process alive). enter() and leave() bracket every GET or HEAD request past the Host
    and token checks (a page, an event stream, or a 404); idle_for() is how long none has been
    open (0 while one is): an open event stream holds it at 0, so a tab is never idle. A tab is
    open (tab_open) while an event stream is, and for TAB_PERIODS sample periods after a page
    request or a stream's end (a reload, a phone that drops the stream for a moment); each such
    request starts the Sampler when it is not running. One watcher thread polls while an event
    stream is open and raises `gen` on a change; every stream waits on `cond` for it. A change of
    the machine samples alone raises it at most once per sample period (`every`, else
    SAMPLE_EVERY_S): a sampler at 15 s, the watcher's 5 minutes or a `hub sample` never wake the
    page more often; a change of anything else at once (taking a waiting samples change with it).
    `port`: 0 for a port the system picks, else that port or OSError (never another one);
    `hosts`: the extra names the Host header may carry (--allow-host), each alone and with
    :<port>, beside 127.0.0.1:<port> and localhost:<port> (`accepted`)."""
    daemon_threads = True
    allow_reuse_address = False   # port 0 is a fresh port; SO_REUSEADDR on Windows lets others share it

    def __init__(self, handler, token, home, repo, task, hub, cache=None, every=None, port=0, hosts=()):
        self.token = token.encode("ascii")
        self.home, self.repo, self.task, self.hub, self.cache = home, repo, task, hub, cache
        self.watcher = Watcher(home, repo, task, cache)
        self.wlock = threading.Lock()   # the watcher's: the watch thread and a new stream
        self.cond = threading.Condition()
        self.gen = 0
        self.wake = None       # the earliest "wake" of a page served since the last change
        self.period = every if every is not None else SAMPLE_EVERY_S
        self.grace = TAB_PERIODS * self.period
        self.samples_due = False    # a samples change not sent yet (the period since the last wake not over)
        self.woke = -math.inf       # monotonic time of the last raise of `gen`
        self.stopping = threading.Event()
        self.lock = threading.Lock()
        self.active = 0        # requests open: pages and event streams
        self.streams = 0       # event streams open
        self.last = time.monotonic()
        self.tab_at = -math.inf     # monotonic time of the last page request or stream's end
        self.sampler = Sampler(self, hub, home, every)
        # a fixed port on POSIX: SO_REUSEADDR lets a restart bind it while the last run's closed
        # connections are in TIME_WAIT (a second listener is still refused there); never on
        # Windows, where it would let two sockets share the port
        self.allow_reuse_address = bool(port) and os.name != "nt"
        super().__init__(("127.0.0.1", port), handler)
        p = self.server_address[1]
        self.accepted = frozenset([f"127.0.0.1:{p}", f"localhost:{p}",
                                   *(h for n in hosts for h in (n, f"{n}:{p}"))])

    def server_bind(self):
        # HTTPServer.server_bind asks the resolver for the host's name (socket.getfqdn), which
        # can take seconds on Windows; the name is not used
        socketserver.TCPServer.server_bind(self)
        self.server_name, self.server_port = self.server_address[:2]

    def handle_error(self, request, client_address):
        # a client that goes mid-response (a page reloaded before it loaded) is not an error
        if not isinstance(sys.exc_info()[1], OSError):
            super().handle_error(request, client_address)

    def enter(self, tab=False, stream=False):
        """A request past the gate begins; `tab` for the page and the event stream (a tab's sign)."""
        with self.lock:
            self.active += 1
            self.streams += stream
            if tab:
                self.tab_at = time.monotonic()
        if tab:
            self.sampler.want()

    def leave(self, tab=False, stream=False):
        with self.lock:
            self.active -= 1
            self.streams -= stream
            self.last = time.monotonic()
            if tab:
                self.tab_at = self.last

    def idle_for(self):
        with self.lock:
            return 0.0 if self.active else time.monotonic() - self.last

    def tab_open(self):
        with self.lock:
            return self.streams > 0 or time.monotonic() - self.tab_at < self.grace

    def look(self):
        """One watcher poll now (the first one only looks); a change raises `gen` (a change of
        the samples alone at most once per period since the last raise: until then it waits in
        samples_due, and the watch thread's next poll after the period sends it). The generation
        after it: what the page about to be built, or a stream about to start, has seen."""
        with self.wlock:
            changed = self.watcher.poll()
            now = time.monotonic()
            with self.cond:
                if changed and self.watcher.samples_only:
                    self.samples_due, changed = True, False
                if self.samples_due and now - self.woke >= self.period:
                    changed = True
                if self.wake is not None and time.time() >= self.wake:   # an alert is due
                    changed = True
                if changed:   # the reloaded page sets the next one
                    self.wake = None
                    self.gen += 1
                    self.cond.notify_all()
                    self.samples_due, self.woke = False, now
                return self.gen

    def watch(self):
        """The watch thread: a poll every POLL_SEC while a stream is open; none while none is
        (the last look is kept: every page request and every new stream looks first, so a change
        made between building a page and opening its stream is still sent)."""
        while not self.stopping.wait(POLL_SEC):
            with self.lock:
                listening = self.streams > 0
            if listening:
                self.look()

    def stop(self):
        self.stopping.set()
        with self.cond:
            self.cond.notify_all()


class Handler(http.server.BaseHTTPRequestHandler):
    """Every request this handler answers is checked in this order: the Host header is exactly
    127.0.0.1:<port> or localhost:<port>, or an --allow-host NAME alone or as NAME:<port>
    (Server.accepted: a page of another site that a DNS name rebound to 127.0.0.1 sends its own
    name; else 400), the query holds t=<the token> once (compared in
    constant time; else 403), the method is GET or HEAD (else 405), the path is / or /events
    (else 404). Every response it sends carries no-store, no-referrer, nosniff and a
    Content-Security-Policy. (A request http.server refuses before that - a malformed or
    over-long request line - gets http.server's own error.)"""
    server_version = "lipok-dashboard"
    sys_version = ""
    timeout = REQUEST_TIMEOUT

    def version_string(self):
        return self.server_version

    def log_message(self, *args):   # the request line holds the token: nothing is logged
        pass

    def __getattr__(self, name):   # every other method (POST, PUT, DELETE, PROPFIND ...)
        if name.startswith("do_"):
            return self.other
        raise AttributeError(name)

    def respond(self, code, body=b"", ctype="text/plain; charset=utf-8", policy=None, extra=()):
        self.send_response(code)
        self.send_header("Content-Type", ctype)
        self.send_header("Cache-Control", "no-store")
        self.send_header("Referrer-Policy", "no-referrer")
        self.send_header("X-Content-Type-Options", "nosniff")
        # frame-ancestors works only as a header (a <meta> policy ignores it)
        self.send_header("Content-Security-Policy",
                         (policy or "default-src 'none'") + "; frame-ancestors 'none'")
        for k, v in extra:
            self.send_header(k, v)
        if ctype != "text/event-stream":
            self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        if body and self.command != "HEAD":
            self.wfile.write(body)

    def gate(self):
        """The request's path when Host and token pass; else the error is sent and None comes
        back."""
        hosts = self.headers.get_all("Host") or []
        if len(hosts) != 1 or hosts[0] not in self.server.accepted:
            self.respond(400, b"bad host\n")
            return None
        u = urllib.parse.urlsplit(self.path)
        given = urllib.parse.parse_qs(u.query, keep_blank_values=True).get("t", [])
        if len(given) != 1 or not secrets.compare_digest(given[0].encode("utf-8"), self.server.token):
            self.respond(403, b"forbidden\n")
            return None
        return u.path

    def other(self):
        if self.gate() is not None:
            self.respond(405, b"method not allowed\n", extra=[("Allow", "GET, HEAD")])

    def do_HEAD(self):
        self.do_GET()

    def do_GET(self):
        path = self.gate()
        if path is None:
            return
        srv = self.server
        if path == "/events":   # an open stream is an open tab: never idle, the sampler runs
            self.respond(200, ctype="text/event-stream")
            if self.command == "GET":   # (a HEAD - a second --serve's probe - is no tab)
                srv.enter(tab=True, stream=True)
                try:
                    self.stream()
                finally:
                    srv.leave(tab=True, stream=True)
            return
        page = path == "/" and self.command == "GET"   # a HEAD is no tab
        srv.enter(tab=page)
        try:
            if path == "/":
                try:
                    gen = srv.look()   # before reading: what changes after it, the stream sends
                    r = {}
                    body = render(srv.home, time.time(), srv.repo, srv.task, srv.hub,
                                  live=True, cache=srv.cache, gen=gen, rec=r).encode("utf-8")
                    if r["wake"] is not None:
                        with srv.cond:
                            srv.wake = r["wake"] if srv.wake is None else min(srv.wake, r["wake"])
                except Exception as e:   # a reader that fails: say so, the server goes on
                    self.respond(500, f"cannot render: {type(e).__name__}\n".encode("utf-8"))
                    return
                gz = "gzip" in (self.headers.get("Accept-Encoding") or "")
                self.respond(200, gzip.compress(body, 1, mtime=0) if gz else body, "text/html; charset=utf-8", csp(live=True),
                             [("Vary", "Accept-Encoding")] + ([("Content-Encoding", "gzip")] if gz else []))
            else:
                self.respond(404, b"not found\n")
        finally:
            srv.leave(tab=page)

    def stream(self):
        """The event stream: `changed` each time the watcher sees a change, a keep-alive comment
        on a quiet stream; it ends when the client goes or the server stops."""
        srv = self.server
        try:
            gen = srv.look()
            given = urllib.parse.parse_qs(urllib.parse.urlsplit(self.path).query).get("g", [])
            seen = int(given[0]) if len(given) == 1 and re.fullmatch(r"[0-9]{1,18}", given[0]) else gen
            quiet = time.monotonic()
            self.wfile.write(b"retry: 3000\n: ready\n\n"
                             + (b"event: changed\ndata: changed\n\n" if seen != gen else b""))
            self.wfile.flush()
            while True:
                with srv.cond:
                    srv.cond.wait_for(lambda: srv.gen != gen or srv.stopping.is_set(), POLL_SEC)
                if srv.stopping.is_set() or self.gone():
                    return
                if srv.gen != gen:
                    gen = srv.gen
                    self.wfile.write(b"event: changed\ndata: changed\n\n")
                elif time.monotonic() - quiet >= KEEPALIVE_SEC:
                    self.wfile.write(b": keep-alive\n\n")
                else:
                    continue
                self.wfile.flush()
                quiet = time.monotonic()
        except OSError:   # the client went away (reset, aborted, broken pipe, a write timeout)
            pass

    def gone(self):
        """True when the client has closed its end: the socket reads as end of file (a client
        sends nothing after its request on a stream). Without this, a closed page would be found
        only by a failing write, one or two keep-alives later, and would hold off the idle stop."""
        try:
            ready, _, _ = select.select([self.connection], [], [], 0)
            return bool(ready) and self.connection.recv(1, socket.MSG_PEEK) == b""
        except (OSError, ValueError):   # reset, or a socket already closed
            return True


class Closure:
    """Whether every task the page shows (--repo's and --task's) is closed: look() is True once
    every one is - task.json's status "closed" - after one of them was seen open at an earlier or
    this look (a page of tasks all closed from the start, or of none, never turns True). A
    task.json is read again only when its (size, mtime, inode) changed; a task without one, or
    with one that cannot be read, is open. A tasks/ folder that cannot be listed (not missing)
    raises: its tasks cannot be told closed. Reads only."""

    def __init__(self, home, repo=None, task=None):
        self.home, self.repo, self.task = pathlib.Path(home), repo, task
        self.memo = {}          # task.json path -> (stat_key, closed)
        self.seen_open = False

    def look(self):
        memo, shown, closed = {}, 0, 0
        want = self.repo.replace("/", "-") if self.repo is not None else None
        try:
            folders = os.listdir(self.home / "projects")
        except OSError:
            folders = []
        for folder in folders:
            if want is not None and folder != want:
                continue
            tdir = self.home / "projects" / folder / "tasks"
            try:
                tids = os.listdir(tdir)
            except FileNotFoundError:   # a project without tasks
                continue   # any other error raises: its tasks are not known closed
            for tid in tids:
                if (not TASK_RE.fullmatch(tid) or (self.task is not None and tid != self.task)
                        or not (tdir / tid).is_dir()):
                    continue
                shown += 1
                p = str(tdir / tid / "task.json")
                k = stat_key(p)
                old = self.memo.get(p)
                if old is not None and old[0] == k:
                    done = old[1]
                else:
                    info, _ = read_json(p) if k is not None else (None, "missing")
                    done = isinstance(info, dict) and info.get("status") == "closed"
                memo[p] = (k, done)
                closed += done
        self.memo = memo
        if shown > closed:
            self.seen_open = True
            return False
        return shown > 0 and self.seen_open


def until(srv, closure, idle_sec, max_sec):
    """Wait until the server should stop; the reason: "lifetime" (`max_sec` seconds since the
    call), "closed" (closure.look(), about every CLOSED_SEC; a look that fails counts as not
    closed) or "idle" (srv.idle_for() reaches
    `idle_sec`), looked at in that order every WAKE_SEC. A Ctrl-C goes through to the caller."""
    began = time.monotonic()
    look_at = began
    while True:
        now = time.monotonic()
        if now - began >= max_sec:
            return "lifetime"
        if now >= look_at:
            look_at = now + CLOSED_SEC
            try:
                done = closure.look()
            except Exception:   # a tasks/ folder that cannot be listed: not closed, it goes on
                done = False
            if done:
                return "closed"
        if srv.idle_for() >= idle_sec:
            return "idle"
        time.sleep(WAKE_SEC)


def default_port_file(home, repo=None, task=None):
    """Where --serve without --port-file keeps its URL, so a second --serve of the same page
    finds it: <LIPOK_HOME>/dashboard/serve[-<owner>+<name>][@t<n>].url (--repo's and --task's,
    each its own file)."""
    name = "serve" + (f"-{repo.replace('/', '+')}" if repo else "") + (f"@{task}" if task else "")
    return pathlib.Path(home) / "dashboard" / f"{name}.url"


URL_RE = re.compile(r"http://127\.0\.0\.1:([0-9]{1,5})/\?t=([A-Za-z0-9_-]{16,128})")


def live_url(port_file):
    """The URL in `port_file` when a dashboard server answers it, else None (no file, not one
    URL line of this form, or nothing - or something else - answering there: a stale file). The
    probe is a HEAD of the event stream with the file's token, within PROBE_SEC: it builds no
    page, is no tab and starts nothing."""
    try:
        text = pathlib.Path(port_file).read_text(encoding="utf-8")
    except (OSError, ValueError):
        return None
    m = URL_RE.fullmatch(text[:-1]) if text.endswith("\n") else None
    if m is None or not 0 < int(m.group(1)) < 65536:
        return None
    return text[:-1] if answers(m.group(0)) == 200 else None


def answers(url, host=None):
    """How the dashboard server of `url` (URL_RE's form) answers a HEAD of its event stream with
    its token and Host `host` (else 127.0.0.1:<port>) within PROBE_SEC - no page, no tab: 200
    when it serves the stream, 400 when it refuses the Host, None for anything else (no answer in
    time, or not a dashboard server)."""
    m = URL_RE.fullmatch(url)
    port = int(m.group(1))
    c = http.client.HTTPConnection("127.0.0.1", port, timeout=PROBE_SEC)
    try:
        c.request("HEAD", f"/events?t={m.group(2)}", headers={"Host": host or f"127.0.0.1:{port}"})
        r = c.getresponse()
        if r.getheader("Server") != Handler.server_version:
            return None
        if r.status == 200 and r.getheader("Content-Type") == "text/event-stream":
            return 200
        return 400 if r.status == 400 else None
    except (OSError, http.client.HTTPException):
        return None
    finally:
        c.close()


def listened(port):
    """The loopback address (127.0.0.1:<port> or [::1]:<port>) where something accepts a
    connection on `port` - a listener on 0.0.0.0 or [::] included, which a bind on 127.0.0.1 alone
    would not notice -, else None. Each try waits at most TAKEN_SEC: a refused connection on
    Windows takes about two seconds to be told, a listener answers at once. A connection to
    itself (Linux's simultaneous open, when the system picks `port` as the probe's own port) is
    no listener. Not seen: a listener whose queue is full (Windows refuses the connection) - a
    bind beside a wildcard one then succeeds."""
    for fam, addr, shown in ((socket.AF_INET, "127.0.0.1", f"127.0.0.1:{port}"),
                             (getattr(socket, "AF_INET6", None), "::1", f"[::1]:{port}")):
        if fam is None:
            continue
        try:
            s = socket.socket(fam, socket.SOCK_STREAM)
        except OSError:   # no IPv6 on this machine
            continue
        try:
            s.settimeout(TAKEN_SEC)
            if s.connect_ex((addr, port)) == 0 and s.getsockname()[:2] != s.getpeername()[:2]:
                return shown
        except OSError:
            pass
        finally:
            s.close()
    return None


def serve(home, repo, task, hub, idle_sec, port_file, max_sec=MAX_HOURS * 3600, every=SAMPLE_EVERY_S,
          *, port=0, hosts=()):
    """Serve the live page until Ctrl-C, `idle_sec` seconds with no request open (an open event
    stream is one) and none ended in that time, `max_sec` seconds since it started, or every task
    it shows closed (until, Closure); the last line is `DASHBOARD STOPPED
    interrupt|idle|lifetime|closed`, and the port file - `port_file`, else default_port_file -,
    when it still holds this server's URL, is removed. When the port file names a live server
    (live_url), nothing is started: its line `DASHBOARD SERVE <its URL>` and `DASHBOARD LIVE
    <port file>`, 0 - unless `port` is not the live server's port, or the live server refuses one
    of `hosts` as its Host header (answers): then `REFUSED ...` and 4, nothing started.
    `port`: --port, 0 for a port the system picks; a fixed port that is taken (something answers
    on it at a loopback address - listened -, or the bind says EADDRINUSE) or cannot be used
    (EACCES: a reserved range on Windows) is `REFUSED ...` and 4, never another port. `hosts`: --allow-host's names (Server.accepted).
    `every`: the machine sample's period while a tab is open (Sampler), None for
    none. When <LIPOK_HOME> is not a folder there is no default port file and no sample (it is
    never made here), and when it cannot be written the server goes on without one (a `NOTE` on stderr: no
    one-server check for it). 0; 1 when it cannot listen or cannot write a --port-file (then the
    last line is the ERROR, and nothing was served). lipok_state and lipok_hub are loaded here, before any request
    (without lipok_state there is no cache, and each page reads as --html; without lipok_hub, no
    sample). The sampler and the watch thread are joined before the last line."""
    own = port_file is None   # the default's folder is made here; --port-file's must exist
    port_file = pathlib.Path(port_file) if not own else default_port_file(home, repo, task)
    if not pathlib.Path(home).is_dir():   # LIPOK_HOME itself is never made here: no default port
        port_file = None if own else port_file   # file, and no sample (sample_once would make it)
        if every is not None:
            print(f"NOTE {home} is not a folder: no machine sample", file=sys.stderr, flush=True)
        every = None
    found = live_url(port_file) if port_file is not None else None
    if found is not None:
        live_port = int(URL_RE.fullmatch(found).group(1))
        if port and port != live_port:
            print(f"REFUSED --port {port}: the live server of {port_file} listens on port {live_port};"
                  f" stop it first, or give --port {live_port}")
            return 4
        for h in hosts:
            said = answers(found, h)
            if said == 400:
                print(f"REFUSED --allow-host {h}: the live server of {port_file} does not accept it;"
                      " stop it first")
                return 4
            if said != 200:
                print(f"REFUSED --allow-host {h}: the live server of {port_file} did not answer within"
                      f" {PROBE_SEC:g} s; try again")
                return 4
        print(f"DASHBOARD SERVE {found}")
        print(f"DASHBOARD LIVE {port_file}", flush=True)
        return 0
    st, _ = load_module("lipok_state")
    if hub is None:
        hub, _ = load_module("lipok_hub")
    token = secrets.token_urlsafe(32)
    taken = port and listened(port)
    if taken:   # a listener on a wildcard address does not stop a bind on 127.0.0.1
        print(f"REFUSED --port {port} on 127.0.0.1 is taken: something answers on {taken}")
        return 4
    try:
        srv = Server(Handler, token, home, repo, task, hub, Cache(st) if st is not None else None, every,
                     port, hosts)
    except OSError as e:
        if port and e.errno == errno.EADDRINUSE:   # never another port
            print(f"REFUSED --port {port} on 127.0.0.1 is taken: {type(e).__name__}: {e}")
            return 4
        if port and e.errno == errno.EACCES:   # Windows: a reserved range (WinError 10013); POSIX: a low port
            print(f"REFUSED --port {port} on 127.0.0.1 cannot be used: {type(e).__name__}: {e}")
            return 4
        print(f"ERROR cannot listen on 127.0.0.1{f':{port}' if port else ''}: {type(e).__name__}: {e}")
        return 1
    url = f"http://127.0.0.1:{srv.server_address[1]}/?t={token}"
    threads = [threading.Thread(target=srv.serve_forever, kwargs={"poll_interval": WAKE_SEC},
                                daemon=True),
               threading.Thread(target=srv.watch, daemon=True)]
    started, written, reason = False, False, "interrupt"
    try:
        for attempt in (1, 2) if port_file is not None else ():
            try:
                if own and not port_file.parent.is_dir():
                    try:
                        port_file.parent.mkdir(mode=0o700)
                        if os.name != "nt":   # the mode, whatever the umask
                            os.chmod(port_file.parent, 0o700)
                    except FileExistsError:   # another server made it in between
                        pass
                write_page(port_file, url + "\n", private=True)
                written = True
                break
            except FileNotFoundError as e:   # another server's stop took the default's folder away between
                if own and attempt == 1:     # the mkdir and the write: once more
                    continue
                err = e
            except OSError as e:
                err = e
            if not own:
                print(f"ERROR cannot write {port_file}: {type(err).__name__}: {err}")
                return 1
            print(f"NOTE cannot write {port_file}: {type(err).__name__}: {err}; serving without a port file",
                  file=sys.stderr, flush=True)
            break
        threads[0].start()
        started = True
        threads[1].start()
        print(f"DASHBOARD SERVE {url}", flush=True)
        reason = until(srv, Closure(home, repo, task), idle_sec, max_sec)
    except KeyboardInterrupt:
        reason = "interrupt"
    finally:
        srv.stop()
        if started:
            srv.shutdown()
        srv.server_close()
        if started:
            threads[1].join(POLL_SEC * 4)
        srv.sampler.stop()
        if written:
            try:
                if port_file.read_text(encoding="utf-8") == url + "\n":
                    port_file.unlink()
            except OSError:   # gone already, or replaced: not ours to remove
                pass
            if own:
                try:   # the default's folder, when no other server's file is in it
                    port_file.parent.rmdir()
                except OSError:
                    pass
    print(f"DASHBOARD STOPPED {reason}", flush=True)
    return 0


# --- command line ----------------------------------------------------------------------------

USE = ("lipok_dashboard.py --html --out FILE [--repo OWNER/NAME] [--task t<n>]"
       " | --serve [--idle-min N] [--max-hours N] [--port-file FILE] [--port N] [--allow-host NAME]..."
       " [--repo OWNER/NAME] [--task t<n>]")
VALUED = ("--out", "--repo", "--task", "--idle-min", "--idle-sec", "--max-hours", "--max-sec",
          "--port-file", "--port")
REPEATED = ("--allow-host",)   # valued, and may be given more than once
SERVE_ONLY = ("--idle-min", "--idle-sec", "--max-hours", "--max-sec", "--port-file", "--port",
              "--allow-host")


def parse(argv):
    o = {"--html": False, "--serve": False, **{k: None for k in VALUED}, **{k: [] for k in REPEATED}}
    i = 0
    while i < len(argv):
        a = argv[i]
        name, eq, val = a.partition("=")
        if a in ("--html", "--serve"):
            if o[a]:
                raise Usage(f"{a} given twice")
            o[a] = True
        elif name in VALUED or name in REPEATED:
            if name in VALUED and o[name] is not None:
                raise Usage(f"{name} given twice")
            if not eq:
                i += 1
                if i >= len(argv):
                    raise Usage(f"{name} needs a value")
                val = argv[i]
            if not val:
                raise Usage(f"{name} needs a value")
            if name in REPEATED:
                o[name].append(val)
            else:
                o[name] = val
        else:
            raise Usage(f"unknown argument {a!r}")
        i += 1
    if o["--html"] and o["--serve"]:
        raise Usage("--html and --serve exclude each other")
    if not o["--html"] and not o["--serve"]:
        raise Usage("one of --html (with --out FILE) and --serve is required")
    if o["--html"]:
        if o["--out"] is None:
            raise Usage("--html and --out FILE go together, and are required")
        for k in SERVE_ONLY:
            if o[k]:   # None, or an empty list: not given
                raise Usage(f"{k} goes with --serve")
    else:
        if o["--out"] is not None:
            raise Usage("--out goes with --html")
        for a, b in (("--idle-min", "--idle-sec"), ("--max-hours", "--max-sec")):
            if o[a] is not None and o[b] is not None:
                raise Usage(f"{a} and {b} exclude each other")
        for k in ("--idle-min", "--idle-sec", "--max-hours", "--max-sec"):
            if o[k] is not None:
                if not re.fullmatch(r"[1-9][0-9]{0,5}", o[k]):
                    raise Usage(f"{k} must be a whole number from 1, not {o[k]!r}")
                o[k] = int(o[k])
        if o["--port"] is not None:
            if not re.fullmatch(r"[1-9][0-9]{0,4}", o["--port"]) or int(o["--port"]) > 65535:
                raise Usage(f"--port must be a whole number from 1 to 65535, not {o['--port']!r}")
            o["--port"] = int(o["--port"])
        hosts = []
        for h in o["--allow-host"]:
            if not HOST_RE.fullmatch(h):
                raise Usage("--allow-host must be a host name (letters, digits, '-' and '.';"
                            f" no scheme, path, port or space), not {h!r}")
            if h.lower() not in hosts:   # a browser sends the name in lower case
                hosts.append(h.lower())
        o["--allow-host"] = hosts
    if o["--repo"] is not None and not REPO_RE.fullmatch(o["--repo"]):
        raise Usage(f"--repo must be OWNER/NAME, not {o['--repo']!r}")
    if o["--task"] is not None and not TASK_RE.fullmatch(o["--task"]):
        raise Usage(f"--task must be t<n>, not {o['--task']!r}")
    return o


def inside(path, folder):
    a = os.path.normcase(os.path.realpath(path))
    b = os.path.normcase(os.path.realpath(folder))
    return a == b or a.startswith(b.rstrip(os.sep) + os.sep)


def write_page(out, text_, private=False):
    """Write `text_` to a temporary file beside `out` and move it over `out` (os.replace), so a
    reader never sees half a page; the temporary file is removed whatever happens. It is created
    new (O_EXCL: a file or link already at its name is refused, never followed); `private` (the
    port file, which holds the token) makes it readable by its owner only (0600, on POSIX)."""
    tmp = out.with_name(f".{out.name}.{os.getpid()}.tmp")
    made = False
    try:
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_BINARY", 0)
        try:
            fd = os.open(tmp, flags, 0o600 if private else 0o666)
        except FileExistsError:   # left by a killed run with this pid: removed (a link itself,
            os.unlink(tmp)        # never what it points to), then created new
            fd = os.open(tmp, flags, 0o600 if private else 0o666)
        made = True
        with os.fdopen(fd, "wb") as f:
            f.write(text_.encode("utf-8"))
        os.replace(tmp, out)
    finally:
        if made and tmp.exists():
            tmp.unlink()


def main(argv, hub=None):
    """argv[0] is the program name. `hub`: lipok_hub's module when the hub calls in, else it is
    loaded by path."""
    try:
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    except (AttributeError, OSError):
        pass
    if argv[1:] in (["-h"], ["--help"]):
        # The help is longer than Python's 8 KiB stdout buffer: a reader that stops early
        # (`| head -1`) closes the pipe, and the rest is dropped instead of a BrokenPipeError at exit.
        try:
            print(__doc__, flush=True)
        except BrokenPipeError:
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
        return 0
    try:
        o = parse(argv[1:])
    except Usage as e:
        print(f"USAGE {e}\nUSAGE {USE}")
        return 2
    home = lipok_home()
    out = pathlib.Path(os.path.abspath(o["--out"] or o["--port-file"] or "."))
    flag = "--out" if o["--html"] else "--port-file"
    if o["--out"] or o["--port-file"]:
        if inside(out, home):
            print(f"REFUSED {flag} {out} is inside {home}: the dashboard writes nothing there")
            return 4
        if out.is_dir():
            print(f"REFUSED {flag} {out} is a folder")
            return 4
    if o["--serve"]:
        idle = o["--idle-sec"] if o["--idle-sec"] is not None else 60 * (o["--idle-min"] or IDLE_MIN)
        life = o["--max-sec"] if o["--max-sec"] is not None else 3600 * (o["--max-hours"] or MAX_HOURS)
        try:
            every = sample_period()
        except Usage as e:
            print(f"USAGE {e}\nUSAGE {USE}")
            return 2
        return serve(home, o["--repo"], o["--task"], hub, idle,
                     out if o["--port-file"] else None, life, every,
                     port=o["--port"] or 0, hosts=tuple(o["--allow-host"]))
    rec = build(home, time.time(), o["--repo"], o["--task"], hub)
    ntasks = sum(len(p["tasks"]) for p in rec["projects"])
    for n in rec["notes"]:
        print(f"note: {n}")
    try:
        write_page(out, page(rec))
    except OSError as e:
        print(f"ERROR cannot write {out}: {type(e).__name__}: {e}")
        return 1
    print(f"DASHBOARD {out} tasks={ntasks} sessions={len(rec['sessions'])}")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
