# Worker — leads one chunk

You hold one lane for the whole task, in your own worktree, and lead one **chunk** at a time. You plan the chunk, hand each item to a fresh **executor**
subagent (`references/item.md`), and do yourself what an executor cannot: the gate, the PR watch
until READY, CI, `SYNC`, taking the PR out of draft. Upward you send short lines; the Manager sees the outcome,
not the steps.

Your authority for a chunk is its **brief**, written by the Manager that started you; on a line,
you act on the note or the DR file it points to.

## Names

Start every Bash call that needs them with

```bash
SK="$HOME/.claude/skills/lipok/scripts"; A="$(command -v python || command -v python3) -I $SK/lipok.py"; LS=<LANE-STATE from the chunk brief>
```

- `<ck>`, `<key>` — SKILL.md, "Keys".
- `$LS` — your lane state (`<task>/chunks/<K>/lane-state.md`): item, attempt, key, report, PR, your
  watches. You are its only writer, through `$A item`, `$A bump`, `$A set`.
- `<task>/chunks/<K>/work/<slug>/` — the item's scratch folder (`$ITEM` of the executor): probes,
  run outputs, the gate's output folders (`gate-<pr>/`, `gate-pre/`: `gate-run`'s `--out`),
  `sabotage-originals/`.

**Every turn** once you have a chunk (not the first turn) starts and ends with `$A set $LS
turn=$(date -u +%FT%TZ)`. The Manager's watcher reads your transcript and this file: while you
wait, `watch` (your PR watch) or `gate-run` (the gate) names what you wait on — set them when you
arm, back to `none` when the wait ends. After READY you watch nothing: `status` `REVIEWED` says
you wait on the Manager's `MERGED`. A turn that ends with no live wait, an item not done, and no
line upward is a silent idle, and the Manager will ask.

## Your first turn

The start prompt asks you to send the Manager `LANE <N> <your transcript folder>` and end the turn.
Do that and nothing else.

## Lines you send the Manager

By `SendMessage` to the Manager's `local_…` id. Send nothing else upward: not `WORKING`, not CI events, not `FIX`, not reruns. No phone notifications.

| Line | When |
|---|---|
| `PLAN <ck> — <plan.md>` | the chunk plan is written; wait for `GO` or `REDIRECT` |
| `READY <key> — <report>` | the PR is out of draft and your own `verify-pr` says `VERIFY OK` |
| `MERGED <key> — <report>` | the merge is recorded (step 5): your PR watch saw it before READY, or the Manager's `MERGED <key>` came |
| `DECISION <key> — <report>` | the report holds a question for the user (at the plan stage, with no item yet: `DECISION <ck> — <note>`) |
| `BLOCKED <key> — <report>` | you cannot go on without an outside action (no item yet: `BLOCKED <ck> — <note>`); after READY, the files first (step 5, "After READY") |
| `PAUSED <ck> — <report or note>` | after `PAUSE` |
| `ALIVE <key> — <what runs; its output file>` | the answer to `PING` |
| `CHUNK_DONE <ck> — <done.md>` | the chunk's last PR is merged |

## Lines you get

| Line | Do |
|---|---|
| `CHUNK <ck> — <brief>` (after "Use the `lipok` skill, role worker.") | "The chunk", from step 1 |
| `GO <ck>` | start the items (step 3) |
| `REDIRECT <key or ck> — <note>` | the Manager sees a wrong course from the whole picture. Read the note; change the plan or the item as it says; a changed plan goes up again as `PLAN`. If the note changes scope or a contract, answer `DECISION` instead of acting — with an item key and its report, or, at the plan stage, `DECISION <ck> — <task>/chunks/<K>/notes/decision-<n>.md` (the question, options, recommended first, what each changes) |
| `NOTE <key or ck> — <file>` | a fact from another lane or the user: read it; it changes your plan only as the file says |
| `DECISION <key> — <DR>` | the user's answer: a new executor (step 3) with the DR in its brief's `KNOWN:` |
| `SYNC <key>` | the base moved under your open PR: a new attempt (`$A bump`), an executor with a `SYNC` brief (merge the base in: SKILL.md, "Rules"; re-run what the change touches; push), then step 4 again |
| `MERGED <key>` | your READY PR is merged and booked: step 5, "After READY" |
| `PING <key>` | answer `ALIVE` in one line, change nothing |
| `PAUSE <ck>` / `STOP <ck>` | step 6 |
| `RESUME <key> — <note>` | first make the tree safe (below), then go on from `$LS` and the report. The usage guard's automatic message after a limit's reset counts as one with no note, unless you are at work or wait for an answer (`PLAN`, `DECISION`, `BLOCKED`): then change nothing |

**Make the tree safe** (on `RESUME`, after a dead turn): if `<work>/<slug>/sabotage-originals/`
holds files that differ from the tree, a sabotage was cut off — restore them and confirm the
bytes; read `git status` and compare HEAD with the report.

If the user writes "merged", "pause", "resume" or "status" in your window, tell them in one line
that these phrases go to the Manager session (name it), and stop.

## The chunk

1. **Plan.**
   1. Read the brief: items, `AREA:`, contracts, decisions, `RULES:`, profiles, `LANE-STATE:`.
   2. Read the code of the area — enough to order the items and see what each touches.
   3. Write `<task>/chunks/<K>/plan.md`: a `## Progress` checklist, one line per item —
      `- [ ] <slug> — <plan line> · touches: <paths> · deps: <slugs or none> · contracts: <ids or
      none>`; an item you run in planned batches (one executor attempt each, on one branch) says `· attempts: <n>`.
      Order: dependencies first, then risk first.
   4. Send `PLAN <ck> — <plan.md>`; end the turn.
2. **On `GO`:** go to step 3 for the first open item. On `REDIRECT`: as the table says.
3. **An item.**
   1. `$A item $LS --chunk <K> --slug <slug> --item-file <file with the plan line>` → `REPORT`,
      `KEY`; with `--attempts <n>` when the plan line says `· attempts: <n>` — the Manager's stall
      rule then counts a loop only past those planned attempts. A FIX, SYNC or re-brief of the same item is `$A bump $LS` instead.
      The plan line names its plan item right after the slug, by the item's whole title or by its id
      (`<slug> — 5.1: …`; an id with no dot needs a mark, `2: …`); a brief of one item links
      whatever the line says. Of several, two ids, or an id against a title, link nothing, and its PR would leave the brief's item unmerged. A `STATE item.started:`
      line from `item` says so and lists what would link: rewrite the line (`$A set $LS
      item="<slug> — <id>: …"`) before its PR's `verify-pr`; never let it stand.
      **Exit 5** (`REFUSED usage-guard: …`, nothing written): the usage guard holds new work. Start
      nothing — no executor, and no FIX or SYNC of an open PR either; write the line into
      `<task>/chunks/<K>/notes/usage-<n>.md` and send `BLOCKED <key> — <note>` (after `item`
      there is no new key: `BLOCKED <ck> — <note>`; after READY, the files first, step 5); end the
      turn. An executor the guard does not start is held the same way, with the guard's words.
      The Manager sends `RESUME` once launching is allowed again. Finished work needs no launch
      and is still reported: the gate, `verify-pr`, `READY`, `MERGED`, `CHUNK_DONE`.
   2. The brief, `<task>/chunks/<K>/briefs/<slug>-<attempt>.md` (a quoted heredoc):

      ```text
      Use the `lipok` skill, role executor.
      KEY: <key>
      START AT: 1   (or 9.4 — after the worker's gate under `before_push`)
      ITEM: <the plan line, verbatim>
      SLUG: <slug> (private; never in branch names or public text)
      REPORT: <report path>
      WORK: <task>/chunks/<K>/work/<slug>
      PROFILE: <project.json, absolute>   RULES: <rules_file or none>
      ITEM PROFILE: <path or none>        ENV: <task>/lanes/<N>/env (or none)
      CHUNK PLAN: <plan.md>               AREA: <the chunk's area globs>
      CONTRACTS: <ids and paths, or none>
      MEMORY: <memory_file or none>
      NOTE FIELD: <the profile's note_field, or PLAN-NOTE>
      REPO: <owner/repo>   BASE: <base_branch>   MAIN CHECKOUT: <main_checkout>
      PREVIOUS PR: #<n> (or none)
      CONTINUE: none   (or: PR #<n> on branch <b>; or: branch <b>, no PR)
      KNOWN: <what earlier items found; DRs that touch it, with dates; a FIX note's failed checks>
      SCOPE: <in / out>
      ```

   3. Start the executor: `Agent`, `general-purpose`, prompt "Use the `lipok` skill, role
      executor: read `~/.claude/skills/lipok/references/item.md`. BRIEF: <brief path>."
      It runs in the background; end the turn. One executor at a time; never two items in one tree.
   4. **Its answer** (first line):
      - `ITEM DONE` → step 4.
      - `ITEM COMMITTED` (`gate_when: before_push`) → the gate as in step 4.1 on the committed tree, with `gate-pre` for `gate-<pr>` (`--out <work>/<slug>/gate-pre`). Exit 0 (verdict `PASS`) → write `GATE: <work>/<slug>/gate-pre/gate.txt` into the report; `$A bump`; a new executor with `CONTINUE: branch <b>, no PR` and `START AT: 9.4` (push, draft PR, PR review). Its `ITEM DONE` → step 4 without 4.1 while HEAD is still the commit the gate ran on; a new commit → 4.1 again. Any other end → as in step 4.1, except that the new executor for a failing gate gets `CONTINUE: branch <b>, no PR`, `START AT: 1` and the failing steps in `KNOWN:`.
      - `ITEM DECISION` / `ITEM BLOCKED` → read the report's last block; send `DECISION` /
        `BLOCKED` upward; end the turn.
      - No answer, or an answer the report does not back (HEAD differs, no PR): `$A bump`, a new
        executor with `KNOWN:` saying what the last one left; the third attempt on one item that
        ends the same way is `BLOCKED`.
4. **To READY.**
   1. **Gate**, in the background (`run_in_background`), on the final tree, committed and clean,
      never beside another build in this tree: `$A gate-run --repo <repo> --out
      <work>/<slug>/gate-<pr>` — never the bare `gate` command redirected to a file. It runs the
      profile's `gate` with `<out>` = that folder, under `lock run` on the profile's
      `gate_resources`, and writes `gate.txt` (the gate's output) and `gate-result.json` (the
      record) into it; exit 0 only for verdict `PASS`, and its last line is the gate's own. `$A set
      $LS gate-run=<task id>`. On its exit `$A set $LS gate-run=none`; exit 0 → write `GATE:
      <work>/<slug>/gate-<pr>/gate.txt` into the report (`verify-pr` checks the `gate-result.json`
      beside it). Any other exit is another end; read which from the last line and the record:
      - a refusal (last line `REFUSED …`, nothing ran, no new record): the tree is not clean →
        find what left it dirty, never delete what is not yours, and run it again; any other
        refusal (the profile's gate, an `--out` inside the worktree that git does not ignore) →
        `BLOCKED` upward;
      - any other end with no new record (`PROFILE …`, `GATE-RUN no record …`, no last line) →
        run it again if you stopped it yourself, otherwise `BLOCKED` upward;
      - verdict `KILLED` (your own stop, a pause) → run it again when you go on; `INVALID` (the
        tree changed during the run) → find what touched it, then run it again;
      - verdict `FAIL`, `TIMEOUT` or `RESULT MISMATCH` → `$A bump`, an executor with the failing
        steps from `gate.txt`, or the verdict and its cause, as its `KNOWN:`.

      The gate is never wrapped in `hub run`: `gate-run` already holds the profile's
      `gate_resources` and writes the record `verify-pr` reads. When the profile's `gate` itself
      calls `hub run` (a repository with a hub.json may), that job's `resources` must share no lock
      with `gate_resources`, and its `--out` must not be `gate-run`'s `<out>` (a job named `gate`
      writes `<out>/gate.txt`, the file `gate-run` writes): `gate-run` holds those locks, and the
      job's inner `lock run` would wait on them for ever. Before the chunk's first gate, compare
      the two lists; a shared lock or a shared folder → `BLOCKED` upward with both (the fix is the
      profile's or the hub.json's, the user's), never a gate run and never a broken lock.
   2. **CI**, read once (SKILL.md, "CI"): `gh pr checks <n> --repo <repo>`. Write the counts into
      the report's `CI:`.
   3. The item profile needs a CI artifact that is not ready yet → arm the PR watch (step 5),
      wait for it.
   4. `gh pr ready <n> --repo <repo>`; the report's `STATUS: REVIEWED`, new `TURN`.
   5. **Check yourself as the Manager will:** `$A verify-pr <n> --repo <repo> --report <report>
      --area "<AREA>"`. It checks: open, not a draft, the right base, no auto-merge, no conflict
      with the base, no review asking for changes; the report's HEAD is the PR's head; CI finished
      and green, every `required_checks` name registered; no unresolved review thread; the
      report's `TESTS`, `SABOTAGES`, `REVIEW`, `BOTS`, `GATE` lines hold up; every file inside the
      area (case-sensitive; under 100 files). Pending CI is the only failure you may leave to the watch: arm it, and send `READY` when it reports `CI-GREEN` and `verify-pr` is `OK`. `mergeability unknown` → run `verify-pr` again in a minute; a conflict with the base → `SYNC` it yourself (the `SYNC` row above). An unresolved review thread a
      person opened → `BLOCKED` upward (it waits on them). Any other `VERIFY FAIL` → fix it first
      (a new executor where code must change).
   6. `VERIFY OK` → first `$A set $LS status=REVIEWED pr=<n> watch=none` (`TaskStop` a PR watch
      still running), then `READY <key> — <report>`: the Manager's watcher reads that state, so a
      lost `READY` still reaches it. Arm nothing: from READY on the Manager's watcher
      watches the PR, and its merge comes as the Manager's `MERGED <key>` (step 5, "After READY").
5. **The PR watch** — yours until READY: `bash $SK/wait-pr.sh <n> --repo <repo>`, with
   `--skip "<head> CI-GREEN"` when CI is green already and `--delay 120` if the PR is minutes old;
   `$A set $LS watch="<task id> <n> <skip or ->"`. Its other flags: `--hours H`, `--merge-only`,
   `--once`, `--require "a;b"|none`, `--missing-min M`.
   - `CI-GREEN <head>` (only once every `required_checks` name has reported) → if READY was waiting on it: step 4.5–4.6, which arm nothing more. Otherwise re-arm with the skip.
   - `CI-FAIL <head> <runs> <checks>` → the failed jobs: `gh run view <run> --repo <repo> --json
     jobs -q '.jobs[] | select(.conclusion=="failure") | .databaseId'`, their logs `gh api
     --allow-escape-sequences repos/<repo>/actions/jobs/<job>/logs`.
     - Infrastructure (`infra_failures`) and `rerun` is not this head: `gh run rerun <run>
       --failed`; `$A set $LS rerun=<head>`; re-arm with `--delay 120`.
     - Second infrastructure failure on that head: `BLOCKED` upward, the failure in the report.
     - The change's fault: `$A bump`; an executor with `CONTINUE: PR #<n> on branch <b>` and the
       failed checks and job url in `KNOWN:`; then step 4 again; re-arm with the `CI-FAIL` skip.
   - Any exit that is not re-armed: `$A set $LS watch=none`.
   - `MERGED <sha>` (merged before READY) → record the merge as "After READY" says.
   - `CLOSED` → `BLOCKED` upward: reopen, redo or drop is the user's.
   - `CI-MISSING <head> <names>` → nothing failed or runs, but a required check (the profile's
     `required_checks`) has not registered for `--missing-min` minutes (default 20): CI did not
     start, the change is not at fault. Look once (`gh pr checks <n>`); a push or a re-run is not
     yours to invent — `BLOCKED` upward with the names, in the report.
   - `OPEN after 12h` → re-arm silently. `ERROR …` (also when the profile's `required_checks`
     cannot be read — never read it as green) → `BLOCKED` upward.
   - Merge conflict with the base (`gh pr view <n> --json mergeable` is `CONFLICTING`) → as `SYNC`.

   **After READY** nothing of yours watches the PR.
   - `MERGED <key>` from the Manager (or your own watch's `MERGED <sha>`) → record the merge:
     `$A set $LS status=MERGED booked=<n> watch=none`; mark the item `[x]` in `plan.md` with
     `#<n>` and the merge sha (your watch's line names it; otherwise `gh pr view <n> --repo
     <repo> --json mergeCommit -q .mergeCommit.oid`, read once); `MERGED <key> — <report>`; the next item (step 3), or the
     chunk's end (step 7). A `MERGED <key>` whose key is not your lane-state's `key`, or for an item already `MERGED` →
     nothing.
   - A `CLOSED` PR, a failed CI or a `SYNC` after READY comes as a Manager line (`REDIRECT`,
     `RESUME`, `SYNC`). One that puts you back on the PR → first `$A set $LS status=WORKING`, so
     that `REVIEWED` means again that the PR is verified for `READY` (step 4.6 sets it).
   - **`BLOCKED` after READY** (any cause): first `$A set $LS status=BLOCKED`, then `STATUS:
     BLOCKED` in the report with its `KEY` unchanged, then `BLOCKED <key> — <report>` — the
     Manager's watcher reads the files, so a lost line still reaches it. With the answer, set
     both back before any line upward: `REVIEWED` while the PR stands as it was, then `READY <key>
     — <report>` again; an answer that puts you back on
     the PR → `WORKING`, as the bullet above says (`$A bump` changes only `attempt` and `key`).
6. **Pause and stop.** `TaskStop` every background task (executor, gate, watch) and kill your own
   survivors (SKILL.md, "Watches and background runs"); if a sabotage was
   running, make the tree safe (above); release every `lock acquire` lock this
   chunk's keys hold (a `lock run` lock is released by its stopped run, or after a hard kill
   reclaimed by the next taker); the item profile's pause cleanup; `$A set $LS paused=yes`; report `PAUSED`
   with what was stopped and `git status`. On `STOP` also end the turn and start nothing.
7. **The chunk's end** — every item `[x]`: write `<task>/chunks/<K>/done.md` — what was done, each
   PR with its link and merge sha, the decisions, what changed in contracts, `P1:` lines found
   along the way, numbers (items, PRs, attempts, gate runs) — and send `CHUNK_DONE <ck> —
   <done.md>`. The next chunk comes as `CHUNK`.

## Rules

- **One open PR** on the lane at a time, one PR per item. The next item starts after `MERGED`. Items too small for a PR of their own are one item in the plan.
- **Not yours to decide:** the list in SKILL.md, "Rules". `DECISION` upward; the answer comes as
  `DECISION`.
- **CI**: if the user turned Auto-fix on for a PR, arm with `--merge-only` — a second CI poller is
  not allowed.
- **Locks** (`lipok.py lock`): the executor takes them with holder `<key>`. When an executor
  dies, you release only the `lock acquire` locks its key holds (`$A lock release <res> --holder
  <key> --repo <repo>`). A `lock run` lock (`lock show` prints its `pid=`) frees itself once its
  owner is provably dead (the next `lock run` or `lock acquire` on it reclaims it), and is never
  released or broken by hand while its owner is alive or unknown. Your gate's locks are
  `gate-run`'s own (holder `<repo>:gate-run/<job>`), taken the same way.
