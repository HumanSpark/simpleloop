# Architecture overview

SimpleLoop is a file-based development loop with a deterministic runner and separately scoped AI roles. The architecture evolved from a two-role prototype into the contract chain documented below. This overview explains the current intended implementation represented by the public repository, not a live deployment audit.

## Who owns what?

| Surface | Owner or role |
| --- | --- |
| WORKPLAN.md and prompt contract | Human; guarded against in-dispatch agent changes |
| Project implementation | Builder, with scoped repair work |
| HANDOFF.md and context.md | Narrative and continuity, not authoritative completion state |
| .simpleloop/state and progress | Runner; explicit operator interventions via control script |
| Deterministic gate result and review packet | Runner |
| Review verdict | Verifier proposal, accepted only after runner checks |
| Overseer audit log | Process auditor; no task-closure authority |

The runner reads its authoritative state, dispatches one role per tick and records the outcome. A project lock prevents overlapping ticks. The verifier path receives a fresh candidate workspace and runner-generated evidence, not the builder's narrative. A supervisor handles continuity and blockers. The Overseer checks supervisory behaviour and can escalate concerns.

## The acceptance path

```mermaid
flowchart TD
    A["Builder submits review request"] --> B["Measure candidate and specification"]
    B --> C["Run deterministic gate"]
    C --> D["Build review packet and materialise candidate"]
    D --> E["Fresh verifier"]
    E --> F{"Runner validates proposal and identities"}
    F -->|Authorised approval| G["Record task closure"]
    F -->|Material defects within repair limit| H["Builder repairs"]
    H --> A
    F -->|Invalid evidence or exhausted repairs| I["Stop for operator"]
```

This is a conceptual view of the fresh-verification topology, not a complete state-transition table. Required checks must pass for acceptance; the explicit gate-free path makes a weaker claim. The runner can also route legacy or comparison acceptance through the continuity supervisor. Exact transitions and exceptions are in the contracts.

A review is bound to the candidate tree, its generation, the specification and its generation, the policy identity and the task. This prevents a previous approval from silently authorising changed work. Agent proposals are dispatch-specific and validated, rather than inferred from conversational output.

## Current contracts

Read these in order to see how the design evolved. Later contracts supersede explicitly identified parts of earlier ones.

| Contract | Question it answers |
| --- | --- |
| [Candidate identity (v2)](CANDIDATE-IDENTITY.md) | What exactly was reviewed, and when does that review expire? |
| [Specification authority (v3)](SPEC-AUTHORITY.md) | Who owns the requirements and progress? |
| [Runner authority (v4)](RUNNER-AUTHORITY.md) | Which actor may change authoritative execution state? |
| [Fresh verification (v5)](FRESH-VERIFICATION.md) | What counts as a valid gate result, and how is acceptance separated from continuity? |
| [Workspace isolation (v6)](WORKSPACE-ISOLATION.md) | What does the verifier receive, and what isolation does that actually provide? |
| [Proposal protocol (v7)](PROPOSAL-PROTOCOL.md) | How does an agent deliver a consequential, dispatch-bound proposal? |

## Evidence and limits

The reviewer is independent of the builder's narrative in its prepared workspace, not necessarily a different model or a separate OS security principal. Content isolation and mutation detection are implemented; mutation prevention against an agent with the same OS authority is not. The operator control boundary is logical, not a security sandbox.

The human retains responsibility for requirements, human gates, environment permissions and final deployment decisions. No claim of production safety or correctness follows merely from a green test suite.

Useful supporting material:

- [Experiment 02 harness](EXPERIMENT-02-HARNESS.md): frozen comparative topology and evidence packet.
- [Configuration](CONFIGURATION.md): model routing, scrutiny profiles and resource constraints.
- [Lessons](LESSONS.md): the decisions and incidents that explain why these contracts exist.
- [Evolution history](HISTORY.md): archived implementation chronology.
- [Original design conversation](ARCHITECTURE.md): a historical record of the early two-agent proposal, not current architecture.
