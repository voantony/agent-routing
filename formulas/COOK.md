# Cooking a formula into a job

A **formula** (`*.toml` in this folder) is a template workflow.
**Cooking** is: substitute the run's variables into the formula and
emit a concrete, ordered step-list — as a job file in the queues
that already exist (a job folder, a shared control folder, or an
issue checklist when the work lives entirely on the git host).

Rules:

1. Every step can be checked off, in order, against its
   `done_when`. Steps with `wait = true` are wait-states (CI,
   another agent, a merge): the worker records the wait and
   re-checks on the next sweep. It never nags the human about a
   wait-state.
2. A cooked job survives its worker. If a session dies mid-job, the
   successor runs seance (`../seance/SEANCE.md`), finds the
   step-list, and resumes at the first unchecked step. Never
   restart from step 1 without checking which steps already
   landed.
3. Variables are never guessed. A missing required variable (say
   `head_sha` or `hypothesis`) stops the cook, not the run — the
   job goes back with the missing variable named.
4. The human's approvals are steps, not vibes: any step marked
   `needs_human = true` halts the job at that step and routes the
   question to the next decision pile (or immediately, if it
   blocks a running job).
