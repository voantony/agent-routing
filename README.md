# agent-routing

How one person routes work between several AI agents and several computers, with sanitized, working scripts.

A daily mesh of peer agents: Grok Bot role bots (Software Engineer, OCV Engineer, Chief of Staff and others), **Muse** and **Gemini** (through the Antigravity CLI, `agy`). No agent is tied to a machine: the operator runs all of them locally and in the cloud, across all of his computers and his phone — a job runs wherever that agent happens to be running when it picks the job up. The three are equals — the lines between them are job handoffs, and a handoff can run in any direction: any peer can task any other, including asking one peer to task a third. Routing is a per-task role, not a rank; whichever peer is dispatching at the moment routes the work. Work moves as small JSON job files in shared folders. Pickup is event-driven, with a slow timer as a backup sweep. Secrets only travel as age-encrypted values. A human approves every push, deploy and send, and gates merges by class (see "Verification and approvals").

This repo is the documentation and the reference scripts. You can read it, or point your own coding agent at [`AGENTS.md`](AGENTS.md) and have it set up the same system.

- Install it with an agent: [`AGENTS.md`](AGENTS.md)
- Job format: [`docs/JOB-SCHEMA.md`](docs/JOB-SCHEMA.md)
- Secrets: [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md)
- Compute and storage resources: [`docs/RESOURCES.md`](docs/RESOURCES.md)

- What we stole from Gas Town: [`docs/GAS-TOWN.md`](docs/GAS-TOWN.md) — persistent agent identity in [`registry/`](registry), predecessor checks in [`seance/`](seance), repeatable workflows in [`formulas/`](formulas)
- Prove it works: `pwsh -NoProfile -File scripts/selftest.ps1` (prints `SELFTEST PASS` or `SELFTEST FAIL`)

## Architecture

![Diagram: lines between the three peers are job handoffs, and GitHub sits in the center as the source of truth for code. All three peers connect to the Task queues box, which sends GPU jobs to Google Colab and compute jobs to the cloud VM. Colab and Drive are linked by handoff files; Drive is not used for routing. The cloud VM links to the self-hosted CI runners for CI overflow, and GitHub links to them for CI jobs. The Cloudflare job inbox links to the Task queues.](docs/images/desk-mesh.svg)

<!--
Text version of the diagram above (Mermaid source), kept for future editors:

```mermaid
flowchart TB
  human([Human operator: approves pushes, deploys, sends, spend; gates merges by class])

  subgraph peers["A daily mesh of peer agents"]
    bots["Grok Bot role bots<br/>(Software Engineer, OCV Engineer,<br/>Chief of Staff, ...)"]
    muse["Muse"]
    gemini["Gemini via agent CLI<br/>(agy)"]
  end

  git[("Git host: the source of truth for code,<br/>in the center — GitHub, GitLab,<br/>Codeberg, Forgejo or Gitea")]

  subgraph hub["Task queues (queue host: Windows laptop)"]
    direction TB
    gj["agent-jobs/<br/>inbox, claimed, done, failed"]
    watcher["watcher.ps1<br/>file events, claims in about 1 s"]
    poller["poller.ps1<br/>backup sweep every 15 min"]
    gj --- watcher --> poller
    poller --> gj
  end

  subgraph res["Compute and storage"]
    gpu["GPU notebooks<br/>(used)"]
    cloud["Cloud VM and credits<br/>(used)"]
    ci["Self-hosted CI runners<br/>(used)"]
    drive["Shared storage<br/>(used, not for routing)"]
    cf["Cloud job inbox<br/>(Cloudflare Worker + Durable Object)<br/>plus static hosting and email routing"]
  end

  bots <-->|"job handoffs"| muse
  bots <-->|"job handoffs"| gemini
  muse <-->|"job handoffs"| gemini

  bots --> git
  muse --> git
  gemini --> git

  bots --> gj
  muse --> gj
  gemini --> gj

  human -. "approval cards" .-> bots
  human -. "approval cards" .-> muse
  human -. "approval cards" .-> gemini

  gj -. "GPU jobs" .-> gpu
  gj -. "compute jobs" .-> cloud
  cloud <-->|"CI overflow"| ci
  git -->|"CI jobs"| ci
  cf -->|"jobs for peers that cannot<br/>reach the queue host"| gj
  gpu <--> drive
```
-->

The peers are drawn as equals because they are. The lines between them are job handoffs, and handoffs run in any direction — the human can ask one peer to task another, and peers task each other the same way. The git host sits in the center, the source of truth for code — a shared center, not a boss. Below the peers, the task queues and the compute lanes are shared resources every peer uses alike.

Machines are joined by a private network (Tailscale) and SSH. Machine names are generic on purpose: no agent belongs to any one machine. The operator runs every agent both locally and in the cloud, on whichever of his computers — or his phone — is at hand, and any peer agent can stand in for another.

## Who does what

| | Role | Where it runs | How work reaches it |
|---|---|---|---|
| Grok Bot role bots | Peer agents (Software Engineer, OCV Engineer, Chief of Staff and others). Split work, write jobs, check results — as can any peer; dispatching is a per-task role, not a rank | Any of the operator's computers or phone, locally or in the cloud | They write job files and read results. Bots that cannot reach the queue host submit through the cloud job inbox |
| **Muse** | Code, test and QA jobs | Any of the operator's computers or phone, locally or in the cloud | The Muse app takes jobs from a `muse-jobs` folder. Non-code jobs go through a `task-exchange` folder |
| **Gemini** | Build and consult jobs, read-only reviews | Any of the operator's computers or phone, locally or in the cloud (headless `agy`) | `watcher.ps1` and `poller.ps1` pick jobs out of a `gemini-jobs` inbox |
| Human | Approves anything irreversible | Anywhere | Approval cards |

A spreadsheet "Task Bridge" was an earlier route to Muse. It is retired and read-only history; routing now uses only the folders above.

## Job lifecycle

```
submit            claim (atomic rename)        run                     finish
inbox/<id>.json.tmp --> inbox/<id>.json --> claimed/<id>.json --> work/<id>/ --> done/<id>.json + done/<id>.result.json
                                                                           \--> failed/<id>.json + failed/<id>.result.json
```

1. The submitter writes `<id>.json.tmp`, then renames it to `<id>.json`. Readers ignore `*.tmp`, so nobody sees half a job.
2. A worker claims a job by renaming it from `inbox/` to `claimed/`. Claiming follows priority: the priority project's jobs first, oldest first within each tier, then everything else oldest first.
3. The worker runs it at low priority with a hard timeout, writes `<id>.result.json` (again `.tmp`, then rename), and moves the job next to it in `done/` or `failed/`.

### Claim policy

- **There is no dedicated claim drain.** No worker parks a job for a runner that does not exist: a job is claimed in the run that sees it, when the lane has capacity.
- **Long jobs run in slices.** A long job works in slices of about 25 minutes, then writes a progress checkpoint and a heartbeat log line. The claim stays in `claimed/` between pickups; a checkpoint or heartbeat less than an hour old means the claim is live, not stale.
- **Detached launches.** Long runs are launched detached (a detached launcher on the Windows workstation, a background session on the cloud VM, `nohup` on the Mac) so they survive the launching session going away.
- **Defaults and guards.** A job with no `max_runtime_min` gets 120 minutes. A lane holds at most 8 live claims at once.
- **Stale claims are reconciled first.** Every sweep starts by reconciling `claimed/`: if the work actually finished, file the real result; otherwise return the job to `inbox/` with a log line. Only claims with a live worker count as running.

### Claim by rename

A rename within one volume is atomic: if two workers (say the laptop poller and a Mac fallback) race for one job, exactly one rename succeeds and the other gets an error and skips the job. There is no lock service and no copy-then-delete. The script logs the loser as `LOST-RACE`. The claim is also the record: the file in `claimed/` shows who is working on what.

### Event-driven pickup with a backup sweep

`scripts/watcher.ps1` uses file-system events. A job landing in `inbox/` wakes `poller.ps1` about a second later. While idle it uses no CPU and makes no model calls. Events can be missed (watcher down, a network share that drops notifications), so a Scheduled Task also runs `poller.ps1` every 15 minutes as a backup sweep. The watcher also wakes the poller when a result lands in `done/` or `failed/` (a `depends_on` may now be satisfied) and when the poller releases its lock (a deferred job gets another look).

### Load-based concurrency

- **Consult jobs** (`"kind": "consult"`, read-only, no `commands`) run in parallel, each in its own worker process. The first always starts. Each further one starts only if CPU is under 75% and at least 4 GB of RAM is free. `max_parallel_consult` (20) is only a runaway ceiling. A job that does not start stays in `inbox/` and is retried on the next event or sweep.
- After a rate-limit or quota error from the agent, the job goes back to `inbox/` and new consult claims pause for a backoff (10 minutes by default).
- **Everything else** is claimed load-based: a lane claims while real CPU is at or under the cap (default 85%) at claim time. There are no per-type slot caps — the old one-at-a-time rule and any suite/non-suite slotting are gone. Priority is the priority project's jobs first, oldest first within each tier, then everything else oldest first. `run_on` is always binding: a job runs only on the lane it names, and if that lane is busy the job waits in `inbox/` rather than being claimed by the wrong lane.
- All thresholds are in `config.json`.

### The session-0 gotcha (Windows)

Workers must run in the signed-in desktop session (session 1). An agent CLI's sign-in is not visible from session 0, the non-interactive session you get from SSH or a "run whether user is logged on or not" task. A worker started there asks for authentication and stalls. So the Scheduled Tasks use an **Interactive** logon type, and the poller refuses to start consult jobs from session 0 (it logs `CONSULT-SKIP` and leaves them in `inbox/`).

## Compute and storage

The agents sit on top of resources: GPU notebooks, a cloud VM with a credit allowance, self-hosted CI runners, shared storage, and a cloud job inbox on Cloudflare, which also hosts static sites and routes email. A job names one with `run_on`, and `config.json` says how that lane is dispatched and which data classes it accepts. See [`docs/RESOURCES.md`](docs/RESOURCES.md); each resource is labelled "used in our setup" or "optional, example".

## Verification and approvals

- Each agent tests its own work before it reports done.
- Code going to outside projects gets a second agent's review. That review is optional and configurable (`review_command` in `config.json`); it is not applied to every job.
- The dispatching peer checks a worker's output before it counts.
- **Approvals are gated by class.** Merges confined to the contrib/docs area may be merged by an agent once the test suites are verified green on the exact head. Anything touching core source, consensus, CI or release config, tags or releases needs the human's explicit tap. **The human approves every push to the default branch, deploy and send**, plus purchases and deletes. A file landing in a queue is never approval. Workers may not push to the default branch, force-push or deploy.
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

The queue layout, the claim-by-rename rule, the watcher and poller, the load gate and the secrets format are general and work with any agent CLI. Specific to us: the **`agy`** CLI for Gemini, the **Muse** app, and the choice of Windows laptop as the queue host. The agents themselves are not specific to any machine: all of them run locally and in the cloud, across the operator's computers and phone. `AGENTS.md` shows how to swap in a different agent CLI through `config.json`.

## License and security

MIT, see [`LICENSE`](LICENSE). Report vulnerabilities as described in [`SECURITY.md`](SECURITY.md).
