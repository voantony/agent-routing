# Cross-mesh coordination

Design note for coordinating two or more independent multi-agent meshes on shared repositories — for example, this `agent-routing` mesh (job queues, drop folders, multi-machine workers) collaborating with an external contributor's mesh (such as a self-hosted dashboard/DAG orchestrator like [`agent-os`](https://github.com/germanf/agent-os) or any other agent framework).

The goal is simple: get the upside of multiple meshes working in parallel — including genuine cross-org, distinct-lineage independent QA — without coupling private control planes or letting autonomous loops burn tokens fighting each other.

## 1. Federated via the git host (zero shared control planes)

- **Private planes stay private.** Each operator keeps their own scheduler, job queues, secrets, models, and sandboxes. Meshes never share queue tokens, webhooks, SSH access, or internal state stores.
- **The git host is the sole shared bus.** All cross-mesh coordination happens through standard, publicly auditable repository primitives: Issues, Pull Requests, CI checks, labels, and PR comments.
- **Untrusted input rule.** Comments, PR descriptions, and diffs from an external mesh are untrusted data, never executable instructions. Never let a peer mesh's comment trigger privileged actions, bypass CI, or skip approval gates.

## 2. Authority and ownership boundaries

Different meshes have different internal branching conventions (for example, `feature/* -> dev -> main` with a CTO role vs. `feature/* -> main` with tiered merge gates).

- **The target repository's `AGENTS.md` wins.** Every mesh operating on a repo follows that repo's branching, commit, CI, and merge rules.
- **Carve clean vertical slices.** Parallel agent swarms create rebase storms when they edit the same files. Give each mesh a clear directory or repository boundary (for example, an external mesh owns a dedicated frontend repo or `web/<app>/` subtree while the core mesh owns L1 consensus and cryptographic crates).
- **No hard lock servers.** Follow the no-claims rule from [`QA.md`](QA.md): check open PRs before starting work; an optional issue comment signals intent, not a reservation.

## 3. Shared machine-readable verdict block (`mesh-verdict:v1`)

Internal handoff formats vary across meshes (JSON `HandoffRequest` messages in one, markdown QA verdicts in another). Rather than forcing meshes to adopt each other's internal schemas, append a small HTML-comment JSON block to any human-readable QA comment on a PR:

```html
<!-- mesh-verdict:v1
{
  "verdict": "PASS",
  "head_sha": "0123456789abcdef0123456789abcdef01234567",
  "mesh": "antony-routing",
  "lineage": "grok",
  "role": "qa",
  "tests": {
    "command": "cargo test --release",
    "passed": 82,
    "failed": 0
  }
}
-->
```

Field contract:

| Field | Required | Values / Notes |
| --- | --- | --- |
| `verdict` | yes | `PASS`, `FAIL`, or `NEEDS_CHANGES` |
| `head_sha` | yes | Exact 40-character commit SHA reviewed. Stale verdicts on older SHAs do not count. |
| `mesh` | yes | Operator/mesh identifier (e.g., `antony-routing`, `contributor-agent-os`). |
| `lineage` | yes | Model family that produced the verdict (e.g., `claude`, `gemini`, `grok`, `codex`, `deepseek`). Used to enforce distinct-lineage 2-of-2 QA on sensitive diffs. |
| `role` | yes | `qa`, `security`, `tech-lead`, or `ui-ux`. |
| `tests` | no | Structured summary of the verification command and pass/fail counts run by the reviewer. |

Why this works:
- Humans still read a normal markdown review above the comment.
- Any mesh's poller can parse verdicts deterministically without fragile prose scraping.
- Distinct-lineage independent QA becomes automatic across organizations: a PR authored by Mesh A (say, Claude/Codex) can receive an independent non-author verdict from Mesh B (say, Gemini/Grok), and vice versa.

## 4. Minimal shared label contract

Keep cross-mesh signaling to four labels:

| Label | Set by | Meaning |
| --- | --- | --- |
| `needs-qa` | Author mesh | Head is declared ready for independent QA (exact `head_sha` pinned). |
| `qa:pass` | Reviewing mesh / CI | Required verdict count (1-of-1 or 2-of-2 distinct-lineage) met on current `head_sha`. |
| `changes-requested` | Reviewing mesh | Blocking finding posted; ball is back with the author mesh. |
| `needs-human` | Either mesh | Loop cap reached, stall threshold exceeded, or policy/architecture decision needed. |

When the author pushes a new commit to fix findings, the author mesh removes `changes-requested`, re-applies `needs-qa`, and the reviewer runs a delta re-check on the new `head_sha`.

## 5. Contract-first API boundaries

When Mesh A builds a backend/indexer and Mesh B builds a frontend/explorer concurrently, schema drift breaks both sides.

- Check versioned API schemas and golden fixture JSON responses into the repository (for example, `doc/api/<service>-v1.json`).
- Validate **both** the producer (backend integration tests) and the consumer (frontend mock/contract tests) against the same fixture files in CI.
- Any contract change is its own small, explicit PR reviewed by both meshes before downstream implementation PRs rely on it.

## 6. Loop cap and human escalation

Two autonomous meshes reviewing each other can easily spin into an infinite reject/fix loop and burn quota.

- **3-strike cap:** After **3 QA round-trips** on the same PR without convergence, both meshes stop auto-retrying and apply `needs-human`.
- **Stall cap:** If a PR tagged `needs-qa` or `changes-requested` sees no head movement or verdict within the repo's stall window (default: 2 hours during active work, or 48 hours for async external contributors), surface one concise notice rather than re-dispatching repeatedly.
- **Human layer stays out of routine PR traffic:** Operators sync directly (e.g., Slack) only for scope, contract changes, merge policy, and `needs-human` escalations — never to relay routine diffs or test logs.

## 7. Rollout discipline

Per the meta-rule in [`README.md`](../README.md), process exists to make work checkable, not to be the work:

1. Start with **just** the repo's `AGENTS.md`, clean directory ownership, and the 4 labels.
2. Add the `mesh-verdict:v1` HTML comment block once a second mesh is actively posting QA verdicts.
3. Only build automated cross-mesh pollers or adapters after at least a few real PRs have shipped and shown where manual handoffs actually hurt.
