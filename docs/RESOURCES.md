# Compute and storage

Agents are only half of the routing. Jobs also land on **resources**: places that run work and places that hold data. Each one plugs in the same way: a job names it in `run_on`, `config.json` says how that lane is dispatched and which data may go there, and a driver (not the poller) does the work.

Each resource below is labelled by what the sources on our own machines actually show:

- **used in our setup**: wired into our job routing, confirmed from our scripts, schema or workflows.
- **optional, example**: not confirmed as part of our routing. Shown as an idea only. (No resource currently carries this label.)

## How a job targets a resource

```json
{ "id": "20260101-1000-train", "run_on": "gpu-notebook", "data_class": "public", "max_units": 20, "instructions": "..." }
```

`config.example.json` declares the lanes:

```json
"lanes": {
  "local":        { "dispatch": "poller" },
  "gpu-notebook": { "dispatch": "external", "data_class_allowed": ["public", "synthetic"], "budget_field": "max_units" },
  "cloud-cpu":    { "dispatch": "external", "data_class_allowed": ["public", "synthetic"], "budget_field": "max_job_min" },
  "ci-runner":    { "dispatch": "external" }
}
```

What `scripts/poller.ps1` does with that (covered by `scripts/selftest.ps1`):

- `run_on` missing or `local`: the poller runs the job itself.
- `run_on` names a lane with `"dispatch": "external"`: the poller **leaves it in `inbox/`** for that lane's driver, after checking `data_class` against `data_class_allowed`. A disallowed class is rejected, so for example private data never reaches a lane that only takes public or synthetic data.
- `run_on` names a lane that is not in config: rejected.

Everything past that point (starting a notebook, booting a VM, registering a runner) is the driver's job and is not in this repo. Those drivers are specific to the resource and to your accounts. The budget field is declared so the driver, or a guard in front of it, can enforce a limit. The poller itself does not meter spend.

Spend is always a human decision: no driver buys credits, upgrades a plan, or starts something that bills beyond what the human has set aside.

## GPU notebooks (Google Colab) — used in our setup

For GPU work such as training or vision inference. In our schema this is the `colab` lane (`run_on: "gpu-notebook"` in this repo's generic naming).

- A job carries `max_units`, a hard budget in compute units. The notebook stops the run when its estimate passes it, and a guard rejects a job that has no budget or is over a per-job ceiling or a monthly soft cap.
- Only public or synthetic data goes to the notebook. A guard hard-rejects a job that mentions private data before anything is uploaded.
- This is the cloud-burst lane: heavy jobs go here by default, and medium jobs spill here when the local lanes are backed up. Best fit means the highest-vCPU runtime class, not the biggest GPU.
- Only the orchestrator's own signed-in session drives the notebook lane — the lane workers have no sign-in there. Sessions can be reclaimed mid-run, so the driver pulls status, logs and metrics out incrementally and copies them into `artifacts/<id>/` as they appear, rather than collecting everything at the end.
- Result extras: `units_used` and the `gpu` the run got.

## Cloud compute and credits (a cloud VM, plus cloud APIs) — used in our setup

Overflow capacity and API calls, paid from a fixed credit allowance.

- `run_on: "cloud-cpu"` marks a job for a CPU VM that is started on demand and stopped afterwards. Our wrapper starts the VM, runs a script on it, copies the output back and stops the VM.
- Guards live in the wrapper, not in the poller: a monthly spend cap with a stop-starting threshold below it, a single-flight lock, a maximum job length, an idle shutdown, and a usage ledger.
- The same VM is used for CI overflow (below): when the local runner pool is saturated, an ephemeral runner starts on the VM, takes exactly one job and exits, and the VM is stopped.
- Cloud APIs (for example model-evaluation calls) draw from the same allowance, one ledger row per job.

## Self-hosted CI runners — used in our setup

CI jobs run on runners registered on our own machines instead of paid CI minutes. Our workflows target Linux, Windows and macOS self-hosted runners by label, for test suites and desktop builds. Registration is done with your git host's CI runner tooling (ours uses GitHub Actions self-hosted runners; GitLab, Forgejo and Gitea have equivalents).

- Linux and Windows test jobs both land here.
- A watchdog notices when a queued CI job has waited too long and no runner with the right label is idle, and starts the cloud VM above with a one-job ephemeral runner.
- Runner registration tokens are secrets. They are generated at trigger time, travel only inside a temp file, and are never logged.

This is a CI resource, not a job-queue lane: CI jobs are scheduled by your git host's CI, not by `poller.ps1`. The `ci-runner` lane in the example config is there so a job can say "this needs CI" and a driver can pick it up.

## Shared storage (Google Drive) — used in our setup, not for routing

Drive holds what does not belong in a git repo: datasets, footage, model weights, reports, and the handoff files for the GPU-notebook lane. A job may point at a Drive path for its inputs or outputs.

We **do not** route jobs through Drive. We tried it and retired it: job, result and acknowledgement files now move only through the local queue folders on the hub machine. Use shared storage for bulk data and artifacts, and the queue folders for routing.

## Cloud job inbox (Cloudflare Worker + Durable Object) — used in our setup, optional entry point

Local queue folders on the hub machine stay the primary route. The cloud job inbox is an extra entry point for bots that cannot reach the hub machine on the private network, and a fallback when SSH to the hub fails. It is a small Cloudflare Worker backed by a Durable Object that holds the queue.

- **Submit.** A bot sends `POST /job` with a per-bot bearer token and a JSON body naming the `lane`, an `id`, and the `content`. The Worker keeps only SHA-256 hashes of the tokens, each mapped to a bot name and a role (`submit`, `pull` or `standby`). A submit token cannot pull, and a pull token cannot submit.
- **Duplicate-safe ids.** The pair of lane and id is unique. Re-sending the same lane and id returns `"duplicate": true` and never creates a second job.
- **Encrypted jobs.** An age-encrypted job is sent as base64 with an `.age` extension. The inbox stores and forwards the ciphertext as-is and never opens it.
- **Delivery is outbound only.** Nothing connects into the hub machine. An outbound-only poller on the hub pulls pending jobs on a short interval and writes each one atomically into the matching local lane folder (`<id>.<ext>.tmp` first, then rename), then acknowledges it. The existing watcher and poller take it from there, exactly as if the job had been dropped locally. Results come back the usual way, through the result folders, not through the inbox.
- **Leases.** A pulled job is leased to its puller for a short time, so two deliverers do not write the same job. An unacknowledged lease expires and the job can be pulled again.
- **Waiting and standby.** If the hub machine is down, jobs wait in the inbox for up to 14 days. If the hub poller has been silent for a few minutes, a standby deliverer on another machine takes over delivery and stands down when the hub is back.
- **Status.** The submitter can check whether its job is still `pending` or has been `acked` (written to the folder).
- A job arriving through the inbox is never the human's approval for anything, just like a file landing in a local queue.

The same Cloudflare account also hosts our static site and routes a security mailbox, but those uses are separate from job routing.

## Adding your own resource

1. Add a lane under `lanes` in `config.json` (`dispatch: "external"`, plus `data_class_allowed` and a `budget_field` if the resource is metered).
2. Write the driver: it watches `inbox/` for jobs whose `run_on` is your lane, claims by rename, and files the result like any other worker.
3. Put the budget and approval rules in the driver or a guard in front of it, not in the job.
