# Decision record: moving one repository to `cloud-first`

A template. Copy it for **one** repository, fill in every field, and keep the filled copy with
that repository's own records (not in this repository). A field with nothing to report says
"none", never stays blank.

**The hub never switches a mode by itself.** `hub ci plan` shows the routes, `hub run
--preflight` runs the local part, and a deferral offer only says that a job could run in the
cloud. A repository moves to `cloud-first` only through this record and its owner's own edit of
its `hub.json` (`ci.mode`). Background: [architecture.md](architecture.md), §5 "CI Policy";
[plan.md](plan.md), Phase 5, item 5.

## 1. The repository

- Repository: `owner/name`
- Current `ci.mode`: `local-only` | `hybrid` (with `"ci"` absent the hub routes nothing: say so)
- The gate today: the profile's `gate` command, and the cloud workflow's required checks
- `hub ci plan --repo owner/name` before the change (paste its output):

  ```text
  <job> <local|cloud|preflight> (<ci_role>)
  CI PLAN mode=<mode> local=<n> cloud=<n> preflight=<n>
  ```

## 2. What was measured

- The period: `<YYYY-MM-DD>` to `<YYYY-MM-DD>`
- The jobs compared, and where each ran:

  | Job | `ci_role` | Local run (hub.json job) | Cloud check (required check name) |
  |---|---|---|---|
  | `<job>` | `<role>` | `hub run --repo owner/name --job <job>` | `<check name>` |

- Local durations and queue waits per class, from `hub report --html --out <file> --days <n>`
  (section "Waits and durations per class": p50 and p90):

  | Class | Runs | Wait p50 / p90 | Duration p50 / p90 |
  |---|---|---|---|
  | `<class>` | `<n>` | `<s>` / `<s>` | `<s>` / `<s>` |

- Cloud durations for the same checks (from the PRs' check runs): `<p50 / p90>`
- Deferral offers in the period (`HUB RUN OFFER` lines, or `offer` in the history): `<n, or none>`
- Infrastructure re-runs in the period (history `retry` with `attempt: 2`): `<n, or none>`

## 3. A month of local/cloud agreement

Phase 5's exit asks for a month in which no PR merged green locally and red in the cloud, or the
other way round, without a known cause. Every PR merged in the month is listed.

- The month: `<YYYY-MM-DD>` to `<YYYY-MM-DD>`

  | PR | Head SHA | Local verdict (record or history line) | Cloud result | Agree? |
  |---|---|---|---|---|
  | `#<n>` | `<sha12>` | `PASS` / `FAIL` / … | `success` / `failure` / … | yes / no |

- Every disagreement, with its cause (or "none"):

  | PR | Local | Cloud | Cause | Fixed in |
  |---|---|---|---|---|
  | `#<n>` | `<verdict>` | `<result>` | `<what made them differ: a platform difference, a flaky test, an infra failure, a stale cache…>` | `<PR or "not fixed">` |

  A disagreement without a known cause restarts the month.

## 4. What stays local and what goes to the cloud

- Jobs that stay local:
  - `preflight` jobs (before the push, `hub run --repo owner/name --preflight`): `<jobs>`
  - other local runs, if any (none under `cloud-first`: every other job routes to cloud):
    `<jobs, or none>`
- Jobs that leave to the cloud: `<jobs>`
- `required_checks` in the Lipok profile:
  - before: `<list>`
  - after: `<list>` (a `local/<job>` context stays only if its job still publishes a status
    under `cloud-first`; remove one whose job no longer runs locally)
- The profile's `gate` after the change: `<the command, or "unchanged">`

## 5. The decision

- Decided by: `<the repository's owner>`
- Date: `<YYYY-MM-DD>`
- The change made by the owner:
  - hub.json: `"ci": { "mode": "cloud-first", … }` (was `<old mode>`)
  - the Lipok profile: `required_checks`, `gate` (as in §4)
- `hub config-check --repo owner/name` after the edit: `CONFIG OK`
- `hub ci plan --repo owner/name` after the edit (paste its output).

## 6. How to revert

1. The owner edits hub.json's `ci.mode` back to `<old mode>` (or removes the `ci` object when §1
   had none: `ci` alone also turns on retries and `publish-status`) and restores `required_checks` and
   `gate` in the Lipok profile to the "before" values above.
2. `hub config-check --repo owner/name` ends `CONFIG OK`.
3. `hub ci plan --repo owner/name` matches the output in §1 again.
4. The next PR runs the full local gate again (`gate-run`) and its `verify-pr` passes with the
   old `required_checks`.
5. Note the date and the reason for the revert here:
   - Reverted on: `<YYYY-MM-DD, or "not reverted">`
   - Why: `<reason>`
