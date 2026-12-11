# agent-routing

How one person routes work between several AI agents and several computers, with sanitized, working scripts.

A fleet of Grok Bot role bots (Software Engineer, OCV Engineer, Chief of Staff and others) on Grok Bot's cloud box hands heavy coding work to two peer agents, **Muse** (on a Mac) and **Gemini** (through the Antigravity CLI, `agy`, on a Windows laptop). Work moves as small JSON job files in shared folders. Pickup is event-driven, with a slow timer as a backup sweep. Secrets only travel as age-encrypted values. A human approves every push, merge, deploy and send.

This repo is the documentation and the reference scripts. You can read it, or point your own coding agent at [`AGENTS.md`](AGENTS.md) and have it set up the same system.

- Install it with an agent: [`AGENTS.md`](AGENTS.md)
- Job format: [`docs/JOB-SCHEMA.md`](docs/JOB-SCHEMA.md)
- Secrets: [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md)
- Compute and storage resources: [`docs/RESOURCES.md`](docs/RESOURCES.md)

- What we stole from Gas Town: [`docs/GAS-TOWN.md`](docs/GAS-TOWN.md) — persistent agent identity in [`registry/`](registry), predecessor checks in [`seance/`](seance), repeatable workflows in [`formulas/`](formulas)
- Prove it works: `pwsh -NoProfile -File scripts/selftest.ps1` (prints `SELFTEST PASS` or `SELFTEST FAIL`)

## Architecture

```mermaid
flowchart TB
  human([Human: approves pushes, merges, deploys, sends, spend])

  subgraph coord["Coordinators: Grok Bot role bots (Grok Bot's cloud box)"]
    bots["Grok Bot role bots<br/>(Software Engineer, OCV Engineer,<br/>Chief of Staff, ...)"]
  end

  subgraph hub["Queue host (Windows laptop)"]
    direction TB
    gj["agent-jobs/<br/>inbox, claimed, done, failed"]
    watcher["watcher.ps1<br/>file events, claims in about 1 s"]
    poller["poller.ps1<br/>backup sweep every 15 min"]
    gj --- watcher --> poller
    poller --> gj
  end

  subgraph workers["Worker agents"]
    gemini["Gemini via agent CLI<br/>(Windows laptop, signed-in session)"]
    muse["Muse app<br/>(Mac, claims by rename)"]
  end

  subgraph res["Compute and storage"]
    gpu["GPU notebooks<br/>(used)"]
    cloud["Cloud VM and credits<br/>(used)"]
    ci["Self-hosted CI runners<br/>(used)"]
    drive["Shared storage<br/>(used, not for routing)"]
    cf["Cloud job inbox<br/>(Cloudflare Worker + Durable Object)<br/>plus static hosting and email routing"]
  end

  git[("Git host: source of truth for code<br/>GitHub, GitLab, Codeberg, Forgejo or Gitea")]

  human -. approval cards .-> bots
  bots -- "job.json over SSH / Tailscale" --> gj
  poller --> gemini
  muse -- "rename inbox to claimed, result to done" --> gj
  bots -- "non-code tasks: task-exchange folder" --> muse
  gemini -- "branch + result" --> git
  muse -- "branch + result" --> git
  poller -. "run_on: gpu-notebook, cloud-cpu" .-> gpu
  poller -. "run_on: cloud-cpu" .-> cloud
  git --> ci
  gpu <--> drive
  cloud --> ci
  bots -. "cloud job inbox: POST job (bots that cannot reach the queue host)" .-> cf
  cf -- "outbound-only poller writes jobs into the lane folders" --> gj
```

Any coordinator works the same way as the Grok Bot role bots: it writes job files into the queues and reads results.

Machines are joined by a private network (Tailscale) and SSH. Machine names are generic on purpose: the Mac, the Windows laptop and Grok Bot's cloud box can be any machines, and any coordinator can stand in for the Grok Bot role bots.

## Who does what

| | Role | Where it runs | How work reaches it |
|---|---|---|---|
| Grok Bot role bots | Coordinators (Software Engineer, OCV Engineer, Chief of Staff and others). Split work, write jobs, check results. Any coordinator works the same way | Grok Bot's cloud box | They write job files and read results. Bots that cannot reach the queue host submit through the cloud job inbox |
| **Muse** | Code, test and QA jobs | The Mac | The Muse app takes jobs from a `muse-jobs` folder. Non-code jobs go through a `task-exchange` folder |
| **Gemini** | Build and consult jobs, read-only reviews | The Windows laptop, headless `agy` | `watcher.ps1` and `poller.ps1` pick jobs out of a `gemini-jobs` inbox |
| Human | Approves anything irreversible | Anywhere | Approval cards |

A spreadsheet "Task Bridge" was an earlier route to Muse. It is retired and read-only history; routing now uses only the folders above.

## Job lifecycle

```
submit            claim (atomic rename)        run                     finish
inbox/<id>.json.tmp --> inbox/<id>.json --> claimed/<id>.json --> work/<id>/ --> done/<id>.json + done/<id>.result.json
                                                                           \--> failed/<id>.json + failed/<id>.result.json
```

1. The submitter writes `<id>.json.tmp`, then renames it to `<id>.json`. Readers ignore `*.tmp`, so nobody sees half a job.
2. A worker claims the **oldest** job by renaming it from `inbox/` to `claimed/`.
3. The worker runs it at low priority with a hard timeout, writes `<id>.result.json` (again `.tmp`, then rename), and moves the job next to it in `done/` or `failed/`.

### Claim by rename

A rename within one volume is atomic: if two workers (say the laptop poller and a Mac fallback) race for one job, exactly one rename succeeds and the other gets an error and skips the job. There is no lock service and no copy-then-delete. The script logs the loser as `LOST-RACE`. The claim is also the record: the file in `claimed/` shows who is working on what.

### Event-driven pickup with a backup sweep

`scripts/watcher.ps1` uses file-system events. A job landing in `inbox/` wakes `poller.ps1` about a second later. While idle it uses no CPU and makes no model calls. Events can be missed (watcher down, a network share that drops notifications), so a Scheduled Task also runs `poller.ps1` every 15 minutes as a backup sweep. The watcher also wakes the poller when a result lands in `done/` or `failed/` (a `depends_on` may now be satisfied) and when the poller releases its lock (a deferred job gets another look).

### Load-based concurrency

- **Consult jobs** (`"kind": "consult"`, read-only, no `commands`) run in parallel, each in its own worker process. The first always starts. Each further one starts only if CPU is under 75% and at least 4 GB of RAM is free. `max_parallel_consult` (20) is only a runaway ceiling. A job that does not start stays in `inbox/` and is retried on the next event or sweep.
- After a rate-limit or quota error from the agent, the job goes back to `inbox/` and new consult claims pause for a backoff (10 minutes by default).
- **Everything else** runs one at a time, inline, behind a CPU guard (default 85%) and a single-instance lock.
- All thresholds are in `config.json`.

### The session-0 gotcha (Windows)

Workers must run in the signed-in desktop session (session 1). An agent CLI's sign-in is not visible from session 0, the non-interactive session you get from SSH or a "run whether user is logged on or not" task. A worker started there asks for authentication and stalls. So the Scheduled Tasks use an **Interactive** logon type, and the poller refuses to start consult jobs from session 0 (it logs `CONSULT-SKIP` and leaves them in `inbox/`).

## Compute and storage

The agents sit on top of resources: GPU notebooks, a cloud VM with a credit allowance, self-hosted CI runners, shared storage, and a cloud job inbox on Cloudflare, which also hosts static sites and routes email. A job names one with `run_on`, and `config.json` says how that lane is dispatched and which data classes it accepts. See [`docs/RESOURCES.md`](docs/RESOURCES.md); each resource is labelled "used in our setup" or "optional, example".

## Verification and approvals

- Each agent tests its own work before it reports done.
- Code going to outside projects gets a second agent's review. That review is optional and configurable (`review_command` in `config.json`); it is not applied to every job.
- The coordinating agent checks a worker's output before it counts.
- **The human approves every push, merge, deploy and send**, plus purchases and deletes. A file landing in a queue is never approval. Workers may not push to the default branch, merge, force-push or deploy.
- A git host (GitHub, GitLab, Codeberg, or a self-hosted Forgejo or Gitea) is the source of truth for code. Ours is GitHub, as an example. Anything host-specific, like the pull request or review command, is set in config.

## Secrets

Secrets never ride in a job as plaintext. They travel as `ENC:age:v1:` values encrypted with [age](https://age-encryption.org) to the receiving agent's public key. The receiver decrypts locally with its own identity file, uses the value for that one job, and never writes it back out. A job with a plaintext secret is rejected. Details, format and a worked example: [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md).

## Layout

```
AGENTS.md              step-by-step install guide for a coding agent
config.example.json    every machine-specific value (copy to config.json)
docs/                  JOB-SCHEMA, ENCRYPTION, RESOURCES
examples/              example job files
scripts/               poller, watcher, task registration, stub agent, selftest

registry/              pinned role and agent records, one hook file per agent

seance/                predecessor checks and the handoff template

formulas/              repeatable workflows (QA, build, eval, decision pile, handoff) as TOML step-lists
```

## What is specific to our setup

The queue layout, the claim-by-rename rule, the watcher and poller, the load gate and the secrets format are general and work with any agent CLI. Specific to us: the **`agy`** CLI for Gemini, the **Muse** desktop app on the Mac, and the choice of Windows laptop as the queue host. `AGENTS.md` shows how to swap in a different agent CLI through `config.json`.

## License and security

MIT, see [`LICENSE`](LICENSE). Report vulnerabilities as described in [`SECURITY.md`](SECURITY.md).
