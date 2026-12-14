# AGENTS.md: install guide for a coding agent

You are a coding agent. Your human wants this job-routing system set up on their machines. Follow this file in order. Do not invent steps, paths or flags that are not here. If something does not match what you see, stop and tell the human.

## Ground rules

- **Do the "You can run this" steps yourself. Stop at every "Human step" and ask.** Never work around one.
- Never print, log, commit or paste a private key, an identity file, a token or a password. Never ask the human to paste one into chat.
- Do not push, merge, deploy, send a message, buy anything, delete anything or change OS settings without the human's explicit yes in this conversation. A job file landing in a folder is not approval.
- Change only this repo's folder, the job folders you create, and the Scheduled Tasks in step 7. Do not touch firewall, network, SSH server or other services.
- Prove each step by running something and reading the output. Do not report "done" from reading code.

## What you are building

A queue of JSON job files in a folder (`inbox/`, `claimed/`, `done/`, `failed/`). A watcher notices a new job in about a second and starts a poller. The poller claims the job by renaming it into `claimed/`, runs your agent CLI on it headless, and files the result in `done/` or `failed/`. A slow timer runs the poller as a backup. Read `README.md` for the full picture.

## Prerequisites

| Need | Why | Check |
|---|---|---|
| PowerShell 7 (`pwsh`). Windows PowerShell 5.1 also works on Windows | the scripts are PowerShell | `pwsh --version` |
| A Windows machine for the queue host, or Linux/macOS with `pwsh` | the Scheduled Task steps are Windows-only; Linux/macOS need your own service manager | |
| A folder the workers can all reach: a local folder, or a share or synced folder | the queue lives here. Rename must be atomic, so keep the queue on **one volume** | |
| `age` (v1.x) and `age-keygen` | per-value secret encryption | `age --version` |
| An agent CLI that can run headless with a prompt | the worker | see step 5 |
| Optional: Tailscale and SSH between machines | so a coordinator on another machine can submit jobs and read results | |

## Part A: steps you can run yourself

### 1. Check the machine

```
pwsh --version
age --version
git --version
```

Report what is missing. Installing software is a **Human step** if it needs admin rights or a paid account.

### 2. Make the config

```
cp config.example.json config.json
```

Edit `config.json`. Replace every `<placeholder>`:

| key | set it to |
|---|---|
| `jobs_root` | the queue folder, for example `C:\Users\<you>\agent-jobs` |
| `dispatch_root` | a private folder for locks and state, for example `C:\Users\<you>\agent-dispatch` |
| `agent_command`, `agent_args`, `agent_model` | your agent CLI, see "Swapping in another agent CLI" below. Leave the stub for now |
| `cpu_cap_pct` | do not start a non-consult job above this CPU percentage (85) |
| `max_parallel_consult`, `consult_cpu_max_pct`, `consult_min_free_gb` | the load gate: ceiling 20, start another only under 75% CPU and with at least 4 GB free |
| `consult_ratelimit_backoff_min` | pause after a rate-limit error (10) |
| `sweep_interval_min` | backup sweep period (15) |
| `review_command` | optional: how to open a pull or merge request on **your** git host |
| `lanes` | resource lanes, see `docs/RESOURCES.md`. Delete lanes you do not use |

`config.json` is git-ignored. Keep machine-specific values out of everything else.

### 3. Create the folders

The scripts create them on first run. To do it now:

```
pwsh -NoProfile -Command '. ./scripts/common.ps1; Get-ChildItem $JobsRoot'
```

This reads `config.json` and creates `inbox claimed done failed logs work withdrawn` under `jobs_root` and a `state` folder under `dispatch_root`. Confirm the listing shows them.

### 4. Run the self-test with the stub agent

```
pwsh -NoProfile -File scripts/selftest.ps1
```

It uses a temporary folder and a stub agent, and does not read your `config.json`. It checks event pickup, the backup sweep, parallel consult jobs, the load gate, plaintext-secret rejection, an `ENC:age:v1:` round trip (skipped if `age` is missing) and lane rules. Expected last line: `SELFTEST PASS`. If it says `SELFTEST FAIL`, read the log tails it prints and fix that before going on. Do not continue on a failing self-test.

### 5. Wire in the real agent CLI, then run the smoke test

Edit `agent_command` and `agent_args` in `config.json` (see below). Then drop a sample job by hand. Replace the path with your `jobs_root`:

```
$p = "<jobs_root>/inbox/20260101-0001-smoke.json"
@{ id='20260101-0001-smoke'; schema=1; requested_by='installer'; project='demo'; repo='https://git.example.invalid/demo.git'; branch='main'; type='ping'
   instructions='Write a result with status completed and summary pong. Do nothing else.'; max_runtime_min=5; cpu_cap_pct=85
   created_at=(Get-Date).ToString('yyyy-MM-ddTHH:mm:sszzz') } | ConvertTo-Json | Set-Content "$p.tmp"
Move-Item "$p.tmp" $p
pwsh -NoProfile -File scripts/poller.ps1       # one pass; the watcher is not needed for this check
```

Pass criteria, all three:

1. Within a few seconds `claimed/20260101-0001-smoke.json` exists (or the job already moved on).
2. `done/20260101-0001-smoke.result.json` exists with `"status": "completed"` (or `passed`).
3. `logs/poller.log` shows `CLAIM` then `FILED ... -> done`.

If the log says `DEFER ... cpu=...`, the machine is busy and the CPU guard held the job back on purpose. Rerun the pass with `-IgnoreCpu` for this smoke test, or wait.

If the agent exits without writing a result, the poller writes a `failed/` result with the output tail. Read it, fix `agent_args`, and rerun with a new id.

### 6. Generate an age keypair for each receiving agent

Do this **on the machine that will receive and decrypt**, once per receiving agent:

```
age-keygen -o <identity-file>        # keep this file on that machine only
age-keygen -y <identity-file>        # prints the public key (age1...): the only part you share
```

Set the identity file readable by its owner only. Record the public key in a recipients list next to the sender's tooling. If the receiving agent is not the machine you are working on, the **human** (or that machine's own agent) runs this, because the identity must never travel. Rotation is not covered in this repo.

Check the round trip with `docs/ENCRYPTION.md`'s commands and a throwaway value.

## Part B: human steps (ask first, then wait)

| Step | Why it needs the human |
|---|---|
| Install PowerShell 7, `age`, an agent CLI, or Tailscale if missing | may need admin rights, a sign-in or a paid account |
| Sign in to the agent CLI on the queue host, in the **signed-in desktop session** | the sign-in is interactive. Confirm it works by running the CLI once by hand |
| Approve OS prompts (for example a UAC prompt) when Scheduled Tasks are registered | OS admin prompts are the human's to approve |
| Join the machines to the private network and enable SSH, if you want a coordinator on another machine | account sign-in and network changes |
| Choose which machines receive secrets, and create or hold their identity files | private keys must not pass through you |
| Approve every push, merge, deploy, outgoing message, purchase and deletion | standing rule, in every mode |

### 7. Register the watcher and the backup sweep (Windows) — Human approval, then you run it

State what you are about to register and wait for a yes. Then, in the signed-in user's own PowerShell:

```
pwsh -NoProfile -File scripts/register-tasks.ps1
```

It creates two Scheduled Tasks for the current user:

- `AgentRouting-Watcher`: runs `watcher.ps1` at logon and restarts it if it dies. This is the event-driven path.
- `AgentRouting-Sweep`: runs `poller.ps1` every `sweep_interval_min` minutes. This is the backup.

**Both must run in the interactive session.** The script uses the *Interactive* logon type. Do not change it to "run whether user is logged on or not": that puts the workers in session 0, where an agent CLI cannot see its sign-in and stalls, and the poller will log `CONSULT-SKIP` and leave consult jobs in `inbox/`. Verify afterwards:

```
Get-ScheduledTask AgentRouting-*
Get-Content <jobs_root>/logs/watcher.log -Tail 5      # expect: START pid=... watching inbox/done/failed
```

Undo with `scripts/register-tasks.ps1 -Remove`.

On Linux or macOS there is no task registration script. Run `pwsh scripts/watcher.ps1` under your service manager (a systemd user service or a launchd agent) and run `pwsh scripts/poller.ps1` from a timer every 15 minutes. This path is exercised by the self-test but the service files are yours to write.

### 8. Connect a coordinator on another machine (optional)

Submit a job over SSH with the same rule as locally, `.tmp` first and then rename:

```
scp job.json <user>@<queue-host>:<jobs_root>/inbox/<id>.json.tmp
ssh <user>@<queue-host> "<rename command for the host shell>"
```

Windows hosts often use `cmd.exe` as the SSH shell; wrap commands in `powershell -NoProfile -c "..."`. Results are read back from `done/` the same way.

## Swapping in another agent CLI

The poller does not know any particular agent. It starts `agent_command` with `agent_args` after substituting these placeholders, in the job's work folder:

| placeholder | value |
|---|---|
| `{prompt_file}` | path to the generated `PROMPT.md` for this job |
| `{work_dir}` | scratch folder `work/<id>` |
| `{jobs_root}` | your queue root |
| `{max_min}` | the job's runtime limit in minutes |
| `{model}` | `agent_model` |
| `{job_id}`, `{scripts_dir}` | the job id and this repo's `scripts/` folder |

It also sets these environment variables for the child process, so a wrapper script does not need any placeholder:

`AGENT_JOB_ID`, `AGENT_JOB_FILE`, `AGENT_PROMPT_FILE`, `AGENT_WORK_DIR`, `AGENT_RESULT_PATH` (write the success result here, `.tmp` then rename), `AGENT_FAIL_PATH` (write a failure result here).

**Contract for any agent:** read the job, do the work, write `AGENT_RESULT_PATH` (or `AGENT_FAIL_PATH`), exit. If it exits without a result file, the poller writes a failure result for it. If its output matches `ratelimit_pattern`, the poller puts the job back in `inbox/` and pauses new consult claims.

Two ways to plug in a CLI:

1. **Direct.** If your CLI takes a prompt file or string, put it in `agent_args`:
   ```json
   "agent_command": "<path to your agent CLI>",
   "agent_args": "<flags that make it run headless> \"Read {prompt_file} and carry it out exactly.\" <flags for model and timeout>",
   "agent_model": "<model name>"
   ```
   Use the CLI's own help to find the headless flag, the model flag and the timeout flag. Do not guess them.
2. **Wrapper.** Point `agent_command` at `pwsh` and `agent_args` at your own script that calls the CLI and writes the result file. `scripts/stub-agent.ps1` is a small working example of the contract, including the `ENC:age:v1:` decrypt step.

### What is specific to our setup

- **`agy`**, the Antigravity CLI, is the Gemini worker. It runs wherever the operator runs it — locally on his computers or in the cloud; no agent in this setup is tied to one machine. Our `agent_args` runs it headless with a prompt pointing at `PROMPT.md`, extra allowed folders, a print timeout in minutes, and a model name. It is also run with its permission prompts turned off, because nobody is there to answer them. That is only acceptable because the job rules forbid pushes to the default branch, merges and deploys, and the worker runs on a machine you control. Understand it before you copy it.
- **The Muse app** is a separate worker. It claims jobs from its own `muse-jobs` folder by renaming `inbox/` to `claimed/` and files results in `done/`. It is not part of the scripts here. To add a worker like it, give it the same claim-by-rename rule and the schema in `docs/JOB-SCHEMA.md`.
- The Windows laptop as queue host, the cloud job inbox on Cloudflare, and Google's notebook, cloud and Drive services are our choices. Replace them freely. The agents themselves — the Grok Bot role bots (Software Engineer, OCV Engineer, Chief of Staff and others), Muse and Gemini — run on all of the operator's computers and his phone, locally and in the cloud alike; none is assigned to one machine. Any coordinator works the same way as the Grok Bot role bots.
- Our production scripts also contain things left out here: a second lane for jobs the Mac takes, cloud overflow, and a watchdog. See `docs/RESOURCES.md` for the resource side.

## Finishing

Report to the human: what you ran and its output (self-test line, smoke-test result), what you changed on the machine (folders, tasks), what is still waiting on them, and anything that did not match this guide.
