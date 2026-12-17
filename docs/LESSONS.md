# Lessons from building SimpleLoop

SimpleLoop began as a deliberately small coordination mechanism. Its more interesting evolution was in the rules around that mechanism: who may decide, what they may know, what they must prove and when the system should refuse to continue.

These are lessons from the repository's recorded development, not claims that the architecture is novel in the academic literature or that an AI verifier can guarantee correctness.

## 1. Don't let an agent mark its own homework

A builder has useful context about its work, but that context can anchor subsequent judgement. A continuity supervisor needs much of that shared context to resolve blockers. A verifier has a different job: challenge the implementation against the agreed specification and evidence.

SimpleLoop separates these roles. The runner assembles the review packet and materialises a fresh candidate workspace without the builder's narrative in it. The verifier may identify repairs, but it may not make them and still retain its verdict.

See [fresh verification](FRESH-VERIFICATION.md) and [workspace isolation](WORKSPACE-ISOLATION.md).

## 2. An agent's claim is not a state transition

A model saying "complete" is a proposal, not an authoritative fact. The runner distinguishes a proposal, a deterministic observation, a state transition and an operator intervention.

Earlier implementations extracted consequential decisions from conversational output. That proved brittle when the provider returned only the final message. A structured proposal file, validated for the specific dispatch and role, replaces the reliance on prose. The protocol establishes the shape and provenance of a claim, not its truth.

See [runner authority](RUNNER-AUTHORITY.md) and [proposal protocol](PROPOSAL-PROTOCOL.md).

## 3. A check that did not run cannot pass

An early gate representation used a single skip value for two different cases: a check was not required, or a required check did not run.

Those states have different meanings. The newer contract separates gate policy from the observed outcome and refuses to let an unavailable required check authorise closure. Deleting a previously discovered check must not silently lower the standard.

See [fresh verification](FRESH-VERIFICATION.md).

## 4. Approval belongs to a specific implementation and specification

A verdict about version A cannot automatically apply to version B. Even returning to apparently identical content can be misleading if intervening work happened and the evidence is no longer fresh.

SimpleLoop uses candidate and specification identities, policy identity and generation counters to govern review validity. It also distinguishes a human's specification from the runner's record of progress.

See [candidate identity](CANDIDATE-IDENTITY.md) and [specification authority](SPEC-AUTHORITY.md).

## 5. A green synthetic suite is not proof of a real interface

In September 2026 the repository recorded four output extractors treating the real Claude Code JSON envelope as plain text. The fresh verifier was not dispatched, task closure failed and the process auditor misread identifiers as commit claims. All 389 synthetic tests passed because their stubs did not reproduce the real envelope.

The corrected frozen harness recorded 412 passing synthetic tests at a specific revision. Subsequent proposal-protocol documentation records the separate real-provider preflight. The important distinction is what each layer can establish: a synthetic suite can test the runner's logic; a real-provider exercise can check whether the actual interface behaves as assumed. Neither measures the quality of AI judgement by itself.

See [experiment harness](EXPERIMENT-02-HARNESS.md) and [proposal protocol](PROPOSAL-PROTOCOL.md).

## How the design evolved

| Period | What changed | Why it mattered |
| --- | --- | --- |
| May 2026 | Manual two-context simulation, then sequential file-based implementation | A small coordination mechanism was enough to explore the idea. |
| May 2026 | Permission fixes, stagnation detection, token accounting, neutral checks and Overseer | Real use exposed failure modes that an initial design could not anticipate. |
| August 2026 | Model-provider routing and provider-path checks | Cost, permissions and data boundaries became explicit concerns. |
| September 2026 | Identity, authority, fresh verification, workspace isolation and proposal contracts | The system became more explicit about what a claim means and what evidence can authorise action. |

The historical [37 design principles](DESIGN-PRINCIPLES.md), [detailed learnings](2026-05-10-autonomous-loops-learnings.md) and [evolution log](HISTORY.md) preserve the longer reasoning and observed incidents.

The broader question remains open: under which conditions does additional independent review improve outcomes enough to justify its cost and complexity? The [A/B harness](EXPERIMENT-02-HARNESS.md) is a way to investigate that question, not a result.
