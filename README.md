# agent-routing

How one person routes work between several AI agents and several computers, with sanitized, working scripts.

A daily mesh of peer agents: Grok Bot, the lead coordinator, and its role bots (Software Engineer, OCV Engineer, Chief of Staff and others); **Muse** and **Muse Code**; and Antigravity, whose Claude models handle reviews and docs while **Gemini** (through the Antigravity CLI, `agy`) is paused for quota. No agent is tied to a machine: the operator runs all of them locally and in the cloud, across all of his computers and his phone — a job runs wherever that agent happens to be running when it picks the job up. The three are equals — the lines between them are job handoffs, and a handoff can run in any direction: any peer can task any other, including asking one peer to task a third. Routing is a per-task role, not a rank; whichever peer is dispatching at the moment routes the work. Work moves as small JSON job files in shared folders. Pickup is event-driven, with a slow timer as a backup sweep. Secrets only travel as age-encrypted values. A human approves every push, deploy and send, and every merge is a manual human click (see "Verification and approvals"). All agents follow one shared playbook and one strengths map.

This repo is the documentation and the reference scripts. You can read it, or point your own coding agent at [`AGENTS.md`](AGENTS.md) and have it set up the same system.

- Install it with an agent: [`AGENTS.md`](AGENTS.md)
- Job format: [`docs/JOB-SCHEMA.md`](docs/JOB-SCHEMA.md)
- Secrets: [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md)
- Compute and storage resources: [`docs/RESOURCES.md`](docs/RESOURCES.md)

- What we stole from Gas Town: [`docs/GAS-TOWN.md`](docs/GAS-TOWN.md) — persistent agent identity in [`registry/`](registry), predecessor checks in [`seance/`](seance), repeatable workflows in [`formulas/`](formulas)
- Prove it works: `pwsh -NoProfile -File scripts/selftest.ps1` (prints `SELFTEST PASS` or `SELFTEST FAIL`)

## Architecture

![Diagram: lines between the three peers are job handoffs, and GitHub sits in the center as the source of truth for code. All three peers connect to the Task queues box, which sends GPU jobs to Google Colab and compute jobs to the cloud VM. Colab and Drive are linked by handoff files; Drive is not used for routing. The cloud VM links to the self-hosted CI runners for CI overflow, and GitHub links to them for CI jobs. The Cloudflare job inbox links to the Task queues.](docs/images/desk-mesh.svg)

The peers are drawn as equals because they are. The lines between them are job handoffs, and handoffs run in any direction — the human can ask one peer to task another, and peers task each other the same way. The git host sits in the center, the source of truth for code — a shared center, not a boss. Below the peers, the task queues and the compute lanes are shared resources every peer uses alike.

Machines are joined by a private network (Tailscale) and SSH. Machine names are generic on purpose: no agent belongs to any one machine. The operator runs every agent both locally and in the cloud, on whichever of his computers — or his phone — is at hand, and any peer agent can stand in for another.

## Who does what

| | Role | Where it runs | How work reaches it |
|---|---|---|---|
| **Grok Bot** | Lead coordinator. Reachable from any peer agent (Muse, Muse Code, Antigravity and the other bots). Routes work across agents and machines through the job router, owns the shared playbook and the router, and escalates only what needs a human. Sends, spending, deletes, merges and credentials need the human's direct yes; a peer agent cannot approve them on the human's behalf | Any of the operator's computers or phone, locally or in the cloud | Peers hand it jobs and requests through the shared folders or by messaging it directly |
| Grok Bot role bots | Peer agents (Software Engineer, OCV Engineer, Chief of Staff and others) that steer and review work in their own areas. Any peer can dispatch; dispatching is a per-task role, not a rank | Any of the operator's computers or phone, locally or in the cloud | They write job files and read results. Bots that cannot reach the queue host submit through the cloud job inbox |
| **Muse** (main session) | Gives the QA verdict of record, runs Colab and heavy builds, and does image and video work | Any of the operator's computers or phone, locally or in the cloud | The Muse app takes jobs from a `muse-jobs` folder. Non-code jobs go through a `task-exchange` folder |
| **Muse Code** | The build and fix lane: implementation, bug fixes and test runs on local repo code. Its QA counts as Muse QA only when it is a separate run from the one that built or fixed that head; Muse's main session can overrule any verdict | A Windows box | Jobs the router sends to its lane |
| **Antigravity Claude** | Reviews, audits and docs | Any of the operator's computers or phone, locally or in the cloud (headless `agy`) | Jobs the router sends to the Antigravity lane |
| **Gemini** | Paused for quota. When it is back: reviews and consults | Any of the operator's computers or phone, locally or in the cloud (headless `agy`) | `watcher.ps1` and `poller.ps1` pick jobs out of a `gemini-jobs` inbox |
| **Loci** | A local model on a Mac for bulk and private chores | A Mac | Not wired into the router yet |
| Human | Approves anything irreversible, and clicks every merge | Anywhere | Approval cards |

### Role strengths

The peers are equals, but they are not interchangeable, and routing works better when it uses what each is actually best at:

- **Grok Bot** — lead coordinator: routing across agents and machines, the shared playbook and the router, and settling lane conflicts. It is spent on coordination and routing, not on duplicating another peer's execution.
- **Muse** — QA of record: verdicts on the exact head, with posted test counts and adversarial audits. Its main session also runs Colab and heavy builds, and does image and video work.
- **Muse Code** — the build and fix lane: implementation, bug fixes and repo checks with tests. Its QA counts only when it comes from a separate run, never from the run that built or fixed the code.
- **Antigravity Claude** — reviews, audits and docs.
- **Gemini** — paused for quota; afterwards, reviews and consults.
- **Loci** — a local model on a Mac for bulk and private chores.
- **Human** — every irreversible decision: merges, sends, spends.

The working pattern that falls out of this: Grok Bot routes the work, Muse Code and Muse build and fix it, Muse gives the QA verdict of record, Antigravity Claude reviews and writes docs, and the human decides. A job counts as done only when the repo or CI confirms it, not because an agent reports it done.

### Shared rules

- **The capacity ladder (Antony, 17 Dec 2026): route every job to the cheapest capable rung.** (1) GitHub Actions first — anything deterministic (suites, builds, matrices, evidence packs) runs on Actions; on public repos it is free, parallel and always on. (2) DeepSeek second — work that needs a model but not judgment-of-record (bulk audits, reproductions, first-pass reviews, the independent second verdict for consensus/crypto). (3) Paid seats last — Muse, Gemini and Muse allowances are spent only on what the first two rungs cannot do: building new things and verdicts of record. No seat runs a test suite a runner could run. Health metric: the share of total compute running on free or near-free capacity should climb toward 80–90%; below that, routing is leaking.
- **The meta-rule (instituted by Antony, 16 Dec 2026): process exists to make the work checkable, never to be the work — we just do the job.** Supporting principles: evidence over narrative (every claim resolves to a checkable artifact — exact head, counts, txid, diff); three hats stay separate (builders build, verdicts come from non-authors — two independent lineages for consensus/crypto — decisions stay with the human); safe defaults over vigilance (claim-first, drafts by default, parked activation, fail-closed); small single-purpose reviewable units; spec before code; state written where the next agent can find it. When a procedure stops making work more checkable and starts being the work, cut it and say so.
- **Shared playbook and strengths map.** Every agent follows one playbook (lanes, handoffs, guardrails) and one strengths map (who owns what). Grok Bot maintains both.
- **Quota-aware routing.** The router prefers a lane with spare quota, makes models that are near their limit back off, and moves work to another lane when a model's quota is used up.
- **Stalled jobs.** A job with no progress for 2 hours gets one automatic re-route to another lane; if it stalls again, the router sends one blocker note. One project lane uses 30 minutes instead of 2 hours. On some project lanes, before re-routing, the router checks GitHub for a newer claim or a linked open pull request that has moved, and leaves the job alone if it finds one.
- **Daily digest.** Routine updates go into one daily digest. Blockers, approvals and results another agent is waiting on go out right away.
- **Merges are always a manual human click.** A merge-ready list only recommends.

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

### Bridge watcher routing (v12.2)

The drop folders in front of the queues are routed by a watcher. Code, test, QA, build, debug and eval jobs, and any Job Schema v1 JSON, dropped in `to-muse` go straight to the Muse Fast Lane inbox; everything else goes to `task-exchange`. A Fast Lane job the worker holds on purpose carries a `HOLD` line in its log. A job the watcher copied that nobody has claimed after 5 minutes (and is not on HOLD) produces one `to-grok/<id>.unclaimed.md` notice. Details: [`docs/DESK-BRIDGE-ROUTING.md`](docs/DESK-BRIDGE-ROUTING.md).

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
- The dispatching peer checks a worker's output before it counts, and a job counts as done only when the repo or CI confirms it, not from an agent's own report.
- **Merges are always a manual human click.** No agent merges, whatever the change touches, docs included. A merge-ready list can recommend a pull request once Muse's QA verdict is a pass on its current head and CI is green there, but only the human merges it. **The human also approves every push to the default branch, deploy and send**, plus purchases, deletes and credentials. A peer agent cannot approve these on the human's behalf. A file landing in a queue is never approval. Workers may not push to the default branch, force-push or deploy.
- A git host (GitHub, GitLab, Codeberg, or a self-hosted Forgejo or Gitea) is the source of truth for code. Ours is GitHub, as an example. Anything host-specific, like the pull request or review command, is set in config.
- When collaborating with an external contributor's independent agent mesh, keep private control planes separate and federate over the git host (shared labels, contract-first API fixtures, 3-strike loop cap, and a machine-readable `mesh-verdict:v1` PR comment block). Design note: [`docs/CROSS-MESH.md`](docs/CROSS-MESH.md).

## Secrets

Secrets never ride in a job as plaintext. They travel as `ENC:age:v1:` values encrypted with [age](https://age-encryption.org) to the receiving agent's public key. The receiver decrypts locally with its own identity file, uses the value for that one job, and never writes it back out. A job with a plaintext secret is rejected. Details, format and a worked example: [`docs/ENCRYPTION.md`](docs/ENCRYPTION.md).

## Layout

```
AGENTS.md              step-by-step install guide for a coding agent
config.example.json    every machine-specific value (copy to config.json)
docs/                  JOB-SCHEMA, ENCRYPTION, RESOURCES, DESK-BRIDGE-ROUTING, QA, CROSS-MESH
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
