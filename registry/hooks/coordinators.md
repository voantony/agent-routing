# Hook — coordinators

_If there is work on this hook, run it — inside the human approvals
(push, deploy, send, purchase and delete always need the human;
merges are always a manual human click)._

## Standing rules
- The mesh is peer-to-peer: routing is a per-task role held by
  whichever peer is dispatching, and any agent can task any other —
  including asking a peer to task a third. Routine, reversible
  decisions inside the human's standing scope (routing, lane choice,
  claim and QA flow) do not wait for the human.
- Claims are informational: post your claim before starting, but
  another agent's claim never blocks your run.
- There is no dedicated claim drain: claim in the run that sees the
  job, slice long jobs at about 25 minutes with a checkpoint and a
  heartbeat, and reconcile stale claims before claiming new work.

## Currently slung
- (none recorded — update when work is slung, clear it when it lands)

## Last handoff
- Successor must run seance (../../seance/SEANCE.md) before claiming work is missing.
