# Hook — claude-worker

_If there is work on this hook, run it — inside the human approvals
(push, deploy, send, purchase and delete always need the human;
merges are always a manual human click)._

## Standing rules
- Claims are informational: post your claim before starting, but
  another agent's claim never blocks your run.
- There is no dedicated claim drain: claim in the run that sees the
  job when the lane has capacity, slice long jobs at about 25
  minutes with a checkpoint and a heartbeat, keep the claim in
  `claimed/` between pickups, and reconcile stale claims first.

## Currently slung
- (none recorded — update when work is slung, clear it when it lands)

## Last handoff
- Successor must run seance (../../seance/SEANCE.md) before claiming work is missing.
