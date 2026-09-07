# Specification authority contract

**Contract version: 3** (2026-09-07). Extends `docs/CANDIDATE-IDENTITY.md` (v2).

> **What this governs.** Who owns `WORKPLAN.md`, where task progress lives, and
> how a change to the *requirement* invalidates a review of the *implementation*.

---

## The separation

SimpleLoop's original doctrine was that **WORKPLAN.md is human-owned and
immutable to agents**. That had drifted: the supervisor flipped checkboxes in it
to record progress, which mixed specification with execution state. Contract v2
could then only exclude WORKPLAN from `CANDIDATE_ID` entirely, and shipped a test
asserting the resulting gap — *a human editing acceptance criteria did not
invalidate a standing review*.

v3 restores the separation by giving each thing its own home:

```
WORKPLAN.md      -> SPEC_ID                  what success means   (human-owned)
implementation   -> CANDIDATE_ID             what was built
progress         -> .simpleloop/progress     execution state      (runner-owned)
candidate scope  -> CANDIDATE_POLICY_ID      what "candidate" means
```

**WORKPLAN stays excluded from `CANDIDATE_ID`.** `SPEC_ID` owns that dimension.
One file participating in two identities for two different reasons is the
confusion this split removes — a spec edit must invalidate for exactly one
reason, not two.

## `SPEC_ID`

The Git **blob OID** of the exact WORKPLAN bytes: `git hash-object WORKPLAN.md`.

Measured properties:

| Property | Result |
|---|---|
| Works on an uncommitted, untracked file | **yes** — the specification needs no commit to have an identity |
| Identical before and after committing | **yes** — identity is content, not history |
| `hash-object` without `-w` writes to the object database | **no** — unlike `write-tree`, this leaves no objects behind |
| A checkbox flip changes `SPEC_ID` | **yes** — which is precisely why progress cannot live there |

## Where progress lives

`.simpleloop/progress`, runner-owned and authoritative for task completion:

```
SEED_SOURCE=WORKPLAN
SEED_SPEC_ID=<blob oid at adoption>
SEED_ADOPTED_AT=<iso8601>
DONE=<task key>
DONE=<task key>
```

A task key is the SHA-1 of the task's text with the checkbox stripped, so it is
derived from the **requirement** and survives a completion flip or a reordering.

**The supervisor no longer writes WORKPLAN.** On APPROVE it emits:

```
COMPLETED_TASK: <the task line's text>
```

and the *orchestrator* records the closure. This is the write that used to
mutate the specification. The stagnation detector counts `DONE=` entries rather
than `- [x]` lines, since WORKPLAN checkboxes can no longer advance.

## Backward compatibility: one-time adoption

Historical WORKPLANs carry `[x]` boxes written by past supervisors. Ignoring them
would make finished tasks look open and risk re-executing them, so they are
**adopted once** as initial runner progress — explicitly, recorded, and **never
written back**. WORKPLAN bytes are not touched.

After adoption, checkbox text in WORKPLAN is stale historical content. It is part
of the specification's bytes (so editing it changes `SPEC_ID`), but it is no
longer read as progress, and SimpleLoop never updates it.

### Idempotence, and failing closed

Adoption is gated on its own marker, `.simpleloop/progress_adopted`:

| progress | marker | Action |
|---|---|---|
| present | — | Use it. Never re-seed. |
| absent | absent | **Adopt once.** This is the real v2→v3 upgrade case. |
| absent | present | **FAIL CLOSED** — `NEEDS_HUMAN`. Adoption already happened and the data was lost; re-seeding would resurrect stale completion state and discard newer runner progress. |

**"Has the loop run before?" is deliberately NOT the gate.** An install upgrading
from v2 has run many times and has no progress file, and must still adopt.
Gating on prior-run evidence halted every upgrade — a defect the test suite
caught, and the reason the marker is dedicated rather than inferred.

**Residual:** deleting the whole of `.simpleloop/` removes both progress and
marker, and the next run re-adopts from WORKPLAN's stale boxes. That is a
deliberate reset, but it is a real way to lose v3-era progress silently.

## Review validity — the full tuple

```
REVIEWED_SPEC_ID         == SPEC_ID                  was THIS REQUIREMENT reviewed?
AND REVIEWED_SPEC_GENERATION == SPEC_GENERATION      has the spec moved since?
AND REVIEWED_CANDIDATE_ID    == CANDIDATE_ID         was THIS IMPLEMENTATION reviewed?
AND REVIEWED_GENERATION      == CANDIDATE_GENERATION has a writer acted since?
AND REVIEWED_POLICY_ID       == CANDIDATE_POLICY_ID  did "candidate" mean the same?
AND VERDICT                  == APPROVE
```

Any unknown identity fails closed. An `APPROVE` is recorded **only if the
identities still hold after the review invocation** — a reviewer that altered
what it was reviewing has not reviewed the thing it approved.

## `SPEC_GENERATION`, and an honest asymmetry

Blob OIDs are content-addressed, so a spec edited A→B→A returns to *exactly* the
original OID (measured). Blob equality alone therefore cannot distinguish "never
changed" from "changed and restored", and freshness governs here as it does for
the candidate: `SPEC_GENERATION` bumps whenever an observed `SPEC_ID` differs
from the last observed one.

**But it cannot be closed by construction the way `CANDIDATE_GENERATION` was, and
the reason is worth stating plainly.** The loop *owns* the writer turn for the
candidate, so it bumps that counter on dispatch — no sampling. The
specification's writer is the **human**, editing asynchronously between ticks,
and the loop has no hook on that event. So this counter is sampled once per tick.

**Residual:** a human edits A→B→A entirely between two ticks. The loop never
observes B, so the generation does not advance and a verdict for A stays valid.

**Why that residual is tolerable:** any *work* against the intermediate spec B
requires a coder tick, and a coder tick bumps `CANDIDATE_GENERATION`
independently. So the unobserved case is reachable only when nothing was built
against B — byte-identical spec, byte-identical candidate, no writer turn. The
limit is a property of who owns the write, not an oversight.

## New authority ambiguity this exposed

Removing agent writes to WORKPLAN sharpened a question v3 does **not** answer:
**`COMPLETED_TASK` is still an agent's unverified claim.** The runner records
what the supervisor declares, matching it against a WORKPLAN line — so the
supervisor can no longer *edit* the specification, but it can still assert a
closure the evidence does not support. The structural protection moved one step
back, it did not become complete. Binding a closure to the gate result that
justified it is evidence-layer work (`EVIDENCE_ID`).

Also unresolved, and unchanged by this contract: a human hand-writing
`STATUS: COMPLETE` in HANDOFF is still indistinguishable from an agent doing it.
That is the runner-authoritative-state / explicit-override work.

## Explicitly NOT in this contract

`EVIDENCE_ID` and runtime/time freshness; topology routing; worktree isolation;
fleet dispatch; runner-authoritative state and explicit human override.
