# Seance — check the predecessor's record before you say the work is lost

Adapted from Gas Town's `gt seance`, which lets a worker interrogate
its predecessor in the same role. Here the workers are different
tools on different machines, so the predecessor is a *record*, and
seance is the mandatory interrogation of that record.

## Rule

No agent may report work as missing, lost, not handed off, or not
done until it has run every applicable check below and cited what
each one showed. "I don't see it" without the checks is a protocol
violation, not a finding.

## The checks (in order)

1. **Hook** — read the predecessor's hook file
   (`registry/hooks/<agent>.md`). What was slung on it, what was
   cleared?
2. **Handoff record** — the predecessor's last handoff
   (see `HANDOFF.template.md`). What does it say is done, in
   flight, blocked — and what is the exact next step?
3. **Control plane** — the shared result folders the coordinators
   and workers write to. A result file that *points* to a branch
   or PR is a completed handoff, not a missing deliverable: code
   lives on the git host, the control plane carries the pointer.
4. **Job folders** — `done/`, `failed/`, `claimed/` and the logs,
   for the job id. A claim file with no live worker behind it is
   stale, not running — reconcile it (Witness rule).
5. **Work plane** — the issue or PR itself. Read *all* comments
   for claims ("Claiming #N — …", "QAing head <sha> — …"), QA
   counts, verdicts, and the current head SHA.
6. **Shared notes and the conversation** — search the notes and
   the originating conversation for the item, the job id and the
   PR number. A decision the human made in another conversation
   is still their decision.

## Output

A seance produces one short record, appended to the successor's
first result on the item:

```
Seance: hook=<…> handoff=<id/none> results=<file/none>
jobs=<done|failed|claimed-stale|none> github=<claim/verdict/none>
notes=<…> → conclusion: <work is at X; next step is Y>
```

## When the predecessor is actually reachable

If the predecessor is a live agent, seance is not a substitute for
asking: send it a query naming the item, the head/job id, and the
exact question — and run the checks above in the meantime. Do not
idle waiting for a reply the record may already answer.
