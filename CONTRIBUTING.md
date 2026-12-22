# Contributing

## Run the tests

```bash
bash tests/run.sh    "$PWD/skills/lipok/scripts/lipok.py"        /tmp/lipok-tests
bash tests/runner.sh "$PWD/skills/lipok/scripts/lipok_runner.py" /tmp/lipok-runner-tests
bash tests/hub.sh    "$PWD/skills/lipok/scripts/lipok_hub.py"    /tmp/lipok-hub-tests
bash tests/hub_report.sh "$PWD/skills/lipok/scripts/lipok_hub_report.py" /tmp/lipok-hub-report-tests
bash tests/state.sh  "$PWD/skills/lipok/scripts/lipok_state.py"  /tmp/lipok-state-tests
bash tests/dashboard.sh "$PWD/skills/lipok/scripts/lipok_dashboard.py" /tmp/lipok-dashboard-tests
node tests/dashboard_browser.cjs skills/lipok/scripts/lipok_dashboard.py /tmp/lipok-dashboard-browser
bash tests/watch.sh  "$PWD/skills/lipok/scripts/lipok_watch.py"  /tmp/lipok-watch-tests
bash tests/usage.sh  "$PWD/skills/lipok/scripts/lipok_usage.py"  /tmp/lipok-usage-tests
bash tests/guard.sh  "$PWD/skills/lipok-guard/hooks/register.js" /tmp/lipok-guard-tests
bash tests/acceptance/run.sh /tmp/lipok-acceptance-tests
bash tests/bench/run.sh --self-test
bash tests/bench/run.sh --smoke
```

`run.sh` covers `lipok.py`, `wait-pr.sh` and `watch-session.sh`, `runner.sh` the job runner,
`hub.sh` the resource hub, `hub_report.sh` its report page, `state.sh` the task log and its
snapshot (`lipok_state.py`), `dashboard.sh` the dashboard, `watch.sh` the Manager's watcher,
`usage.sh` the usage guard's core (`lipok_usage.py`) and its commands, `guard.sh` the mod
`skills/lipok-guard` in a stand-in of Claude Code (Node), and `tests/acceptance/run.sh` whole flows
of the roles through the public commands, one case per `tests/acceptance/cases/*.sh` (the usage
guard's whole flow is `usage-guard.sh`). Each one works under a temporary `LIPOK_HOME` inside its
test folder and never touches `~/.lipok`. `tests/bench/run.sh` measures the watcher against the 1.1.0 watches on a synthetic
machine with a fake `gh`, in a temporary folder: `--self-test` tests the bench itself (seconds),
`--smoke` runs the watcher's scripted timeline alone (about a minute), and with no flag it runs
the full comparison (about 20 minutes).

`dashboard_browser.cjs` checks the dashboard's views in Chromium (`--browser firefox` or `webkit` for the
others; CI runs all three) and needs Playwright, which Lipok itself never uses (`npm i playwright &&
npx playwright install chromium`, or `PLAYWRIGHT_DIR` at an installed one). With `--baseline DIR --update` it keeps pictures of every view, and a later run
with `--baseline DIR` on the same machine compares them; fonts differ between systems, so none are
committed. `tests/bench/dashboard.cjs OLD NEW DIR` measures two versions of the dashboard, and
`tests/bench/timeline.cjs DASHBOARD DIR` the timeline on 1 to 50 lanes: frames, zoom, updates, memory.

On Windows (Git Bash) pass Windows-form paths, as CI does:

```bash
bash tests/run.sh "$(cygpath -w "$PWD/skills/lipok/scripts/lipok.py")" "$(cygpath -m "$TEMP/lipok-tests")"
```

(and the same for every other `tests/<name>.sh`). When Python or PowerShell starts
the tests, call Git Bash by its full path (`"C:/Program Files/Git/bin/bash.exe"`): a bare `bash` there may start
WSL's instead.

`run.sh` marks its test folder with a `.lipok-tests` file and, on a rerun, clears only the paths
it creates itself. It refuses a non-empty folder without that marker, so pass an empty or new
folder; a folder left by a run from before the marker existed needs clearing once by hand.

The last line of each must read `FAIL=0`. CI runs all ten, then the bench's `--self-test` and
`--smoke`, on Ubuntu and Windows ([.github/workflows/test.yml](.github/workflows/test.yml)); the
full bench is run by hand. The tests need GNU `touch -d`,
`sed -i` and `timeout`; on macOS install coreutils and gnu-sed first.

Install your working copy into Claude Code with `bash install.sh` (or
`node bin/lipok.js install`) after the tests pass.

## Rules for changes

- **A fix comes with a test that fails on the code before it.** Run the new tests against the
  previous commit (`git archive HEAD | tar -x -C <dir>`) to see them fail.
- **The skills are instructions for language models.** Each rule lives in one place, in the file
  every role that needs it reads (`skills/lipok/SKILL.md` for rules shared by all roles). Prefer a
  script check over a sentence: a check cannot be misread.
- **Instructions and scripts agree.** A command, flag, field or output line named in a `.md` file
  must exist in the scripts, spelled the same.
- **Generic.** No project names, personal paths or machine-specific assumptions; everything in
  English.
- **Scripts run concurrently** in several sessions. Write state only through `lipok.py` (atomic,
  locked); never assume a file is not being replaced while you read it.
- Commits follow `type(scope): summary` (`fix`, `feat`, `docs`, `test`, `chore`). Record
  user-visible changes in [CHANGELOG.md](CHANGELOG.md).
