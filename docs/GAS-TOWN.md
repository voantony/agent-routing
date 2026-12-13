# What we stole from Gas Town

Steve Yegge's [Gas Town](https://steve-yegge.medium.com/welcome-to-gas-town-4f25ee16dd04)
(January 2026) is an orchestrator for running many coding agents at
once: a town of named workers with roles, a git-backed issue system
(Beads), a merge queue with a dedicated engineer (the Refinery),
patrol agents that keep everyone moving, and workflows expressed as
chained, resumable steps.

We had already built most of that shape independently — job folders,
claim-by-rename, peer agents on several machines, load-gated
pickup — because running several agents at once forces the same
problems on anyone who tries it. One difference matters: there is no
fixed rank among the agents here. It is a daily mesh of peer agents —
whoever is dispatching work at the moment routes it, and any peer
can hand a job to any other. Three of Gas Town's ideas
were better than our versions, so we took them:

## 1. Persistent agent identity (from Beads)

In Gas Town an agent is not a session. Sessions are cattle; the
agent is a persistent, git-tracked record — its role, its inbox,
its hook (the work currently hung on it), its history.

Ours: [`registry/`](../registry) holds one pinned record per role
(`roles.jsonl`) and per agent (`agents.jsonl`), plus one hook file
per agent (`registry/hooks/`). The registry is the single place
that answers: who is this agent, what is its role, where does it
run, how does work reach it, where is its history. When a route
changes, the record changes in the same commit — the registry is
never the stale copy.

## 2. Seance

Gas Town lets a worker interrogate its predecessor in the same
role ("where did you leave my stuff?"). Work here passes between
different tools on different machines, so the predecessor is a
record, not a session — and the interrogation is a checklist.

Ours: [`seance/SEANCE.md`](../seance/SEANCE.md). No agent may
report work as missing, lost or still pending until it has checked
the predecessor's hook, its handoff record, the result folders,
the job folders, the issue/PR comments, and the shared notes —
and cited what each one showed. Sessions end by leaving the
handoff record the next agent would otherwise have to dig for
([`seance/HANDOFF.template.md`](../seance/HANDOFF.template.md)).

## 3. Formulas

Gas Town composes work from template workflows ("formulas" cooked
into step-lists) so a long job survives its worker: the steps are
written down in advance, checked off in order, and a successor
resumes at the first unchecked step.

Ours: [`formulas/`](../formulas) — TOML step-lists for the
workflows that actually repeat: QA of a pull request, building an
issue into a PR, a measured eval run, the human's daily decision
pile, and the end-of-session handoff. A formula plus its filled-in
variables cooks into a job file in the queues that already exist
(see [`formulas/COOK.md`](../formulas/COOK.md)). No new queue.

## Rules the mesh runs on now

Four operating rules settled after the steals above, recorded here
because they changed how the planes fit together:

- **One queue.** Each project's git-host repo is the single queue
  and source of truth for all agents — claims, verdicts, fix pushes
  and re-review requests live on its issues and pull requests. The
  file exchange between machines (the desk-bridge) is the control
  plane only: dispatch, acknowledgements, status, and pointers to
  results. Deliverables that are documents or code live in the repo,
  and the control-plane result file points at them instead of
  carrying them.
- **Local desktop-agent pattern.** A desktop agent that works a
  project locally gets a project folder holding a standing-
  instructions file plus one task file per assignment, opened as
  the agent's local project. The folder carries the mesh rules with
  it, so the agent works the same queue the same way as everyone
  else.
- **Backup routing.** Tasking is lateral: an agent that is backed up
  hands suitable work to a peer instead of queueing behind it, and
  peers do the same for each other — there is no fixed direction
  (adopted 12 Dec 2026). The queue stays the record either way; only
  the worker changes.
- **Storage default.** Everything stored on the Windows workstation
  goes on its data drive by default — projects, clones, artifacts
  and data alike, no exceptions carved out for the system drive.

## What we did not take

- **No single orchestrator binary, no terminal-multiplexer UI, no
  separate issue database.** The planes stay what they were: the
  git host is the source of truth for code, shared folders carry
  jobs and results, and the job folders are the queue.
- **Not a single-vendor swarm.** Gas Town runs many instances of
  one coding CLI. Here the workers are different agents from
  different vendors on different machines, routed by task: the
  hardest reasoning tier for review and architecture, an everyday
  tier for coding and QA, a fast tier for bulk work.
- **The human's attention is a first-class resource.** Gas Town's
  operator stays hands-on. Here, routine decisions wait for one
  batched daily pile per project; only a blocker on a running job
  or a security alert interrupts. And the safeguard Gas Town calls
  out stays: the human approves every push, deploy, send and
  delete, and gates merges by class — contrib/docs-class merges may
  land on verified-green suites, core source and consensus changes
  wait for the human's tap. Work hanging on a hook gets run —
  inside those approvals, not around them.
