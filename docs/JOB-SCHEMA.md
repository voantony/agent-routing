# Job schema (v1)

One format for every queue (the Muse-style code queue, the Gemini-style agent queue, and anything you add). A job is one JSON file. The names below are placeholders; use your own project and repo names.

Working examples: [`examples/job.example.json`](../examples/job.example.json) and [`examples/consult-job.example.json`](../examples/consult-job.example.json).

## Folders

```
<jobs_root>/
  inbox/      new jobs, <id>.json
  claimed/    a job a worker has taken
  done/       <id>.json + <id>.result.json   (completed or passed)
  failed/     <id>.json + <id>.result.json   (failed, timeout, rejected, error, deferred too often)
  withdrawn/  jobs their submitter cancelled
  logs/       <id>.log, poller.log, watcher.log
  work/       <id>/ scratch for the worker
  artifacts/  <id>/ reports, patches, screenshots
```

## Lifecycle

1. **Submit.** Write `inbox/<id>.json.tmp`, then rename it to `inbox/<id>.json`. `*.tmp` files are ignored, so a reader never sees a half-written job.
2. **Claim.** The oldest filename goes first, so ids start with a sortable timestamp (`YYYYMMDD-HHMM-...`). A worker claims a job by renaming it from `inbox/` into `claimed/`. A rename is atomic on one volume: exactly one claimer wins and the other gets an error and skips the job. Never copy-then-delete.
3. **Run.** At low priority, below the CPU cap, with a hard stop at `max_runtime_min`. Log to `logs/<id>.log`.
4. **Finish.** Write `<id>.result.json` (as `.tmp`, then rename) and move the job file next to it in `done/` or `failed/`.
5. **Cancel.** Only the submitter cancels its own job, by moving it to `withdrawn/`. Nobody edits, reorders or deletes another agent's job.

## Job file

Required:

| field | meaning |
|---|---|
| `id` | Matches the file name. Characters `A-Z a-z 0-9 . _ -`. |
| `schema` | `1` |
| `requested_by` | Who submitted it. |
| `project` | Any project name. |
| `repo` | Clone URL on your git host. |
| `branch` | Branch to work on, or the branch to read. |
| `type` | `test`, `qa`, `code`, or `ping` (a harmless round trip). |
| `instructions` or `commands` | What to do. |
| `max_runtime_min` | At most 120 unless `long_runtime_ok` is true (then at most 240). |
| `cpu_cap_pct` | Do not start above this CPU percentage (default 85). |
| `created_at` | ISO 8601 with offset. |

Optional:

| field | meaning |
|---|---|
| `kind` | `"consult"` marks a read-only job. Consult jobs (with no `commands`) run in parallel, gated by load (see README). |
| `run_on` | Resource lane: `local` (default) or a lane from `lanes` in `config.json`, such as `gpu-notebook` or `cloud-cpu`. See [RESOURCES.md](RESOURCES.md). Jobs for an `external` lane are left for that lane's driver. |
| `data_class` | `public`, `synthetic`, or `private-local`. A lane can list `data_class_allowed`; a job outside it is rejected. |
| `max_units` | Budget for lanes that meter usage (for example notebook compute units). Required by such lanes. |
| `depends_on` | Path of a result file that must exist (in `done/` or `failed/`) before this job runs. |
| `hold` | `true` keeps a job in `inbox/` untouched. |
| `long_runtime_ok` | `true` raises the runtime cap. |
| `target` | The issue or pull request this job is for, or `null` with `target_null_reason`. Lets a coordinator avoid double-assigning work. |
| `constraints` | Extra limits. Default: no pushes to the default branch, no deploys, no secrets. |
| `inputs` | Free-form inputs. Secrets here must be `ENC:age:v1:` values. See [ENCRYPTION.md](ENCRYPTION.md). |
| `workstream`, `agent`, `reply_note` | Grouping, intended queue, and an optional path for a short status note. |

## Result file `<id>.result.json`

| field | meaning |
|---|---|
| `id`, `schema` | As in the job. |
| `status` | `passed`, `completed`, `failed`, `timeout`, `rejected`, `error`, `deferred_cpu`, or `deferred`. |
| `summary` | One or two sentences. |
| `started_at`, `picked_up_at`, `finished_at` | ISO 8601 with offset. |
| `handled_by` | Which agent ran it. |
| `cpu_at_start_pct`, `exit_code` | As measured. |
| `commit`, `branch_created` | Exact commit and branch, if any. |
| `log`, `artifacts` | Paths. |
| `notes` | What was verified, what was not, and any pushback on the job itself. |

Use `failed` or `partial` rather than `completed` when a step could not be done. Say plainly what was not verified.

## Rules every worker follows

- **No secrets or personal data in plaintext** in a job, command, log or result. Secrets arrive only as `ENC:age:v1:` values; anything else is rejected.
- **Defer, don't fail, when a dependency isn't ready.** If a branch, commit or earlier result has not landed, write a `deferred` note and rename the job back into `inbox/`. Fail with the deferral history after 6 deferrals.
- **Verify before done.** Run the job's acceptance commands at the exact commit you report, check the change does what was asked using real output, compare against the base for regressions, and report the exact commit and branch.
- **No pushes to the default branch, no merges, no force-pushes, no deploys** from a worker. The human approves those.
- **Push back with evidence.** If the approach or acceptance criteria look wrong, say so in `notes`, with the evidence, and still finish or cleanly fail the job as written unless it is unsafe.
