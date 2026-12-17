# QA model

Accepted by Antony, 16 Dec 2026. This is how the mesh handles QA: who gives the verdict, how deep it goes, and when a PR is ready for the maintainer's merge tap.

## One verdict of record

Muse is QA of record for the mesh. Author self-checks — by Gemini, Grok Bot or Muse — are verification, not verdicts. A self-check is still worth doing; it just does not clear a PR.

Every open PR carries its state on its face: **claimed / verdict / CI**. A PR reaches the maintainer only when all three are green. The maintainer's step is the merge tap, nothing upstream of it.

## Standing merge authority (Antony, 16 Dec 2026)

To keep the merge tap from becoming the bottleneck as builder output grows, the maintainer grants standing authority by class:

- **Tier (a) diffs — docs-only and tests-only PRs: Muse merges on its own QA PASS plus green CI on the exact head**, no per-merge tap. (This extends the earlier `contrib/`-only exception.) Every such merge is reported in the one-line completion notices, which are the audit trail.
- **Everything else** — production code, consensus, crypto, CI/release config, activations — still needs the maintainer's tap. Green PRs in these classes batch into one short list the maintainer clears in a single pass; a 👍 from him is an approval, same weight as a typed yes.

## Tier the verdict by the diff

How deep QA goes depends on what the diff touches:

| Tier | Diff | Verdict requires |
|---|---|---|
| (a) Fast | Docs or tests only | Diff read plus the targeted tests |
| (b) Standard | Ordinary code | Targeted tests plus the affected suites, compared against a cached baseline at the merge-base, so only new failures count |
| (c) Full | Consensus or crypto | Two independent verdicts from different lineages (per mastercoin-core PR #380), the full suite, and adversarial / mutation checks where applicable |

For tier (c), the two verdicts run **in parallel**: both lineages pin the same head and start at the same time. Sequential doubling — the second verdict waiting for the first to pass — is where the two-verdict rule gets expensive, and it buys nothing. Either verdict can block.

## Run QA in parallel with CI

Claim the PR at open, pin the exact head, and run while GitHub's suites run — not after them. The verdict and CI should land at roughly the same time, leaving the merge tap as the only remaining step.

Claiming happens at open for tiers (a) and (b). A PR sitting unclaimed until someone notices it is a process failure, not a queue state.

**Tier (c) is the exception: it claims when the author declares the head ready**, not at open. A full-bar pass is the most expensive verdict in the system; spending one on a head the author is about to redraft is waste. Cheap tiers claim early, the expensive tier claims on a declared-final head.

## Spend QA where CI does not go

CI's green runs are evidence — trust them for the identical run on the identical environment. Re-running a suite byte-identically buys nothing. QA's own cycles go where CI does not: a different environment or exact-head check when that adds information, adversarial diff review, checking the PR's claims against its code, and mutation spot-checks that prove the tests test something.

## Re-QA the delta

When a head moves, re-check what changed plus the affected tests against the cached baseline. A rebase or a small fix-up is a delta re-check, not a fresh full suite.

## Route heavy runs to idle capacity

Full suites and long test runs go where the capacity is — the Lenovo linux-ci guest, Colab — not necessarily where the verdict is given. The verdict stays with Muse regardless of where the tests ran.

## Waste to cut

- Duplicate QA: two runners independently QAing the same PR.
- Full-suite reruns on trivial head moves.
- PRs sitting unclaimed until noticed.
- Identical suite reruns of runs CI already covers.
- Sequential tier-(c) verdicts, and full-bar passes spent on heads the author is about to redraft.
