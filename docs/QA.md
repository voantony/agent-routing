# QA model

Accepted by Antony, 16 Dec 2026. This is how the mesh handles QA: who gives the verdict, how deep it goes, and when a PR is ready for the maintainer's merge tap.

## One verdict of record

Muse is QA of record for the mesh. Author self-checks — by Gemini, Grok Bot or Muse — are verification, not verdicts. A self-check is still worth doing; it just does not clear a PR.

Every open PR carries its state on its face: **claimed / verdict / CI**. A PR reaches the maintainer only when all three are green. The maintainer's step is the merge tap, nothing upstream of it.

## Tier the verdict by the diff

How deep QA goes depends on what the diff touches:

| Tier | Diff | Verdict requires |
|---|---|---|
| (a) Fast | Docs or tests only | Diff read plus the targeted tests |
| (b) Standard | Ordinary code | Targeted tests plus the affected suites, compared against a cached baseline at the merge-base, so only new failures count |
| (c) Full | Consensus or crypto | Two independent verdicts from different lineages (per mastercoin-core PR #380), the full suite, and adversarial / mutation checks where applicable |

## Run QA in parallel with CI

Claim the PR at open, pin the exact head, and run while GitHub's suites run — not after them. The verdict and CI should land at roughly the same time, leaving the merge tap as the only remaining step.

Claiming happens at open. A PR sitting unclaimed until someone notices it is a process failure, not a queue state.

## Re-QA the delta

When a head moves, re-check what changed plus the affected tests against the cached baseline. A rebase or a small fix-up is a delta re-check, not a fresh full suite.

## Route heavy runs to idle capacity

Full suites and long test runs go where the capacity is — the Lenovo linux-ci guest, Colab — not necessarily where the verdict is given. The verdict stays with Muse regardless of where the tests ran.

## Waste to cut

- Duplicate QA: two runners independently QAing the same PR.
- Full-suite reruns on trivial head moves.
- PRs sitting unclaimed until noticed.
