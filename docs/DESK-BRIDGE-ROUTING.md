# Desk-bridge routing (watcher v12.2)

The desk-bridge is a set of drop folders on the queue host. A small PowerShell watcher (`desk-bridge-watch.ps1`, run as a Scheduled Task) turns a file dropped in a folder into the right action: copy it to a worker's queue, wake an agent, or both. Peers and the human can drop jobs in any direction; the watcher is plumbing, not a boss.

Folders (under one bridge root): `to-muse`, `to-gemini`, `to-grok`, `to-router`, `from-muse`, `from-gemini`, `from-grok`. Every drop follows the same convention: write `<id>.md.tmp` (or `.json.tmp`), then rename it to its final name. The watcher ignores `*.tmp`. A drop is never an approval for a send, spend, filing, trade or delete.

## What changed in v12.2 (13 Dec 2026)

1. A `to-muse/*.json` that is a Job Schema v1 job goes straight to the Fast Lane inbox (see below).
2. A 5-minute **unclaimed alert** for jobs the watcher copied to a worker queue.
3. Everything else (wake policy, encrypted lane, test-name handling) is unchanged from v12.1.

## to-muse: where a drop goes

A drop in `to-muse` is copied to one of two queues:

| Queue | Used for |
|---|---|
| `muse-jobs/inbox` (the **Fast Lane**) | Code, test, QA, build, debug and eval jobs, and any Job Schema v1 JSON |
| `task-exchange/tasks` | Everything else (personal, admin, opinion and research jobs) |

The copy is a `.tmp` write, a SHA-256 check, then a rename, so a worker never sees a half-written job. Encrypted `*.age` jobs are never copied; they stay in the bridge folder for their owner to pull.

### QA / build / code detection

A drop goes to the Fast Lane when **any** of these is true (first match wins):

1. **Filename:** it ends in `-qa`, or contains `-qa-` or `-qa.` (for example `20261213-0958-ag-muse-qa-pr184.md`).
2. **Body mentions a PR plus QA:** within the first 60 lines it contains `PR #<number>` together with one of `QA`, `test suite`, `tests PASS`, or `run … tests`.
3. **Job Schema v1 JSON (new in v12.2):** the file is `.json`, parses, and has `schema: 1`, `id`, `repo` and `commands` or `instructions`. This is the shape the Fast Lane already consumes, so no `needs` or `type` hint is required.
4. **A `needs:` header** (Markdown header line, or `"needs"` in JSON) that includes `code`, `qa`, `test`, `test-suite`, `build`, `debug` or `eval`.
5. **A `type:` header** of `qa` or `build`.

Header lines are read from the top of the file only (Markdown front matter or leading `key: value` lines, or the first 40 lines of a JSON file). If none of the rules match, the job goes to `task-exchange/tasks`.

Names that start with `test` or `_test` are test pings: they are copied only to a verification folder, never to a live queue, and they still exercise the same detection and the same logging.

## Fast Lane hold behavior

The Fast Lane is a claim-by-rename queue (`inbox/` -> `claimed/`). A job sitting in `inbox/` is not necessarily stuck: the worker may be holding it on purpose. Holds that are intentional are:

- a gate written in the job itself (for example "wait for the author's yes"),
- an unfinished dependency (a branch, SHA or earlier result that has not landed),
- a stop rule from the job schema, or
- a live claim by another peer on the same target.

A held job stays in `inbox/` and the worker writes a `HOLD` line in `logs/<id>.log`, ideally saying what releases it. The watcher treats that line as the signal for "intentional, do not alert". The log is the only source: the watcher never moves, edits, claims or deletes a job in the Fast Lane or in `task-exchange`.

## 5-minute unclaimed alert

For every job the watcher itself copies from `to-muse` into `muse-jobs/inbox` or `task-exchange/tasks`, it records a small tracking file (in its own state folder). On every rescan (60 s):

| State of the copy | What the watcher does |
|---|---|
| File gone from the queue folder (claimed, moved, finished) | Stops tracking it. No alert. |
| Still there, younger than 5 minutes | Nothing. |
| Still there, 5 minutes or older, and `logs/<id>.log` has a `HOLD` line | Logs "on HOLD, no alert" once. No notice. |
| Still there, 5 minutes or older, no `HOLD` | Logs `UNCLAIMED <n> min: <job> still at <path>` once and drops one notice file `to-grok/<id>.unclaimed.md`. |

The notice is a short Markdown file (job name, copy time, queue path, a pointer to check the worker) and goes through the normal `to-grok` wake. It is written once per job: the tracking file is marked `notified` before the notice is written, so a failed write or a restart can never produce a second one. Only jobs copied after the watcher started tracking are considered, so old backlog in a queue never generates alerts.

## Wake policy (unchanged)

`from-muse` and `from-gemini` results wake Grok Bot only per the job's `wake: grok|none|auto` header (default `auto`): blockers, "needs the human" statuses and user-facing results wake; plain routed results are logged. `to-grok` drops always wake. Each decision is logged.

## Operating notes

- Restart the watcher by ending its Scheduled Task, killing any leftover watcher PowerShell process, then starting the task and checking that exactly one watcher process runs. An orphaned process with no console makes every web request fail, so keep `$ProgressPreference = 'SilentlyContinue'` at the top of the script.
- Verify a restart with a `_test-*` drop in `to-grok`: the log should show `posted … test=True status=200`.
- Not part of v12.2: mirroring the bridge to a relay service. It is deferred.
