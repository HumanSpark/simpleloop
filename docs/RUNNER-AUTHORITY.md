# Runner authority contract

**Contract version: 4** (2026-09-07). Builds on `docs/SPEC-AUTHORITY.md` (v3)
and `docs/CANDIDATE-IDENTITY.md` (v2).

> **What this governs.** Who may make a consequential statement about execution
> state, and what a statement has to survive before the runner believes it.

---

## The four categories

Kept distinct in code and in tests. If a change blurs them, it is wrong.

| Category | What it is | Trust |
|---|---|---|
| **Agent proposal** | HANDOFF `STATUS:` text, `VERDICT:`, `COMPLETED_TASK:` | **untrusted input** |
| **Deterministic observation** | the candidate-bound gate result, measured by bash | trusted as a *measurement* |
| **Runner transition** | `_runner_transition` — the only writer of `.simpleloop/state` | **authoritative** |
| **Operator action** | `bin/simpleloop-control.sh` — always audited | **authoritative, human** |

The previous weak point was that the final transition depended on text an agent
could write. It no longer does: **an agent proposes; the runner transitions.**

## Authoritative state

`.simpleloop/state`, key=value (bash-only at runtime, D4):

```
STATUS=BLOCKED           PHASE=review          REASON=awaiting_review
TASK_KEY=                SPEC_ID=…             SPEC_GENERATION=3
CANDIDATE_ID=…           CANDIDATE_GENERATION=7
CANDIDATE_POLICY_ID=…    PREVIOUS_STATUS=READY
UPDATED_AT=…             UPDATED_BY=runner|operator
```

**The five external statuses are unchanged** — `READY`, `BLOCKED`,
`NEEDS_HUMAN`, `FATAL`, `COMPLETE`. Richness went into `PHASE`/`REASON`, so
existing tooling and habits keep working.

`HANDOFF.md` is **operator narrative**. Its `STATUS:` line is *rendered from*
authoritative state at the start of every tick, and read afterwards only as a
proposal. Hand-editing it does nothing — and the revert is visible, which is
better than being silently ignored.

## Transition table

| Proposed by agent | Runner does | Why |
|---|---|---|
| `READY` / `BLOCKED` | **accept** | ordinary workflow phase; asserts nothing about assurance |
| `NEEDS_HUMAN` / `FATAL` | **accept** | escalation moves toward safety; always honoured |
| `COMPLETE` | **validate, then accept or refuse** | the one proposal that makes an assurance claim |
| unparseable / absent | **hold current status** | no proposal is not a transition |
| anything, after state mutation | **reject whole tick** → `NEEDS_HUMAN` | see below |

`COMPLETE` is accepted only when the review tuple is valid (spec id, spec
generation, candidate id, candidate generation, policy id, `VERDICT=APPROVE`)
**and** the gate authorises it. Otherwise the runner writes `NEEDS_HUMAN` with
the specific reason.

### Proposed closure

`COMPLETED_TASK:` is a *request to close*, not the closure. The runner writes
`DONE=` only when **all** hold:

1. the named task is in the **current** specification;
2. the review tuple is valid;
3. the deterministic gate authorises it (below).

Unknown, missing, malformed or stale prerequisites fail closed.

### The gate must be green *for this candidate*

A recorded `PASS` says nothing on its own about which tree it was green for, so
each gate verdict now carries `GATE_CANDIDATE_ID`, `GATE_CANDIDATE_GENERATION`,
`GATE_POLICY_ID` and `GATE_SPEC_ID`. A verdict authorises closure only when that
tuple still matches. **"The gate is green" now means "green for this candidate
generation under this scope policy"**, not "some previous run wrote PASS".

This is freshness metadata on the existing gate, **not** `EVIDENCE_ID`.
Content-addressed, independently inspectable evidence binding is later work.

> **Superseded by contract v5.** v4 shipped one documented weakening: a
> generic `GATE=skip` still authorised closure, because failing closed there
> would brick every project without a configured gate. That token carried two
> meanings — *no gate is required* and *the gate did not run* — and
> `docs/FRESH-VERIFICATION.md` replaced it with `GATE_REQUIREMENT` (policy)
> and `GATE_VERDICT` (observation). Everything else in this contract stands.

## State immutability across the agent subprocess

```
runner performs its legitimate pre-dispatch transition
    ↓
capture authoritative-state identity
    ↓
invoke the agent
    ↓
re-check identity BEFORE reading any proposal
    ↓
changed?  → reject the whole result, NEEDS_HUMAN
```

**Scoped to `.simpleloop/state` alone.** Logs, counters, usage records and gate
artefacts are legitimately written during a tick; guarding those would halt
every healthy run — the same failure shape as the WORKPLAN checkbox carve-out
and the candidate exclusion set.

The invariant: *an agent invocation may observe authoritative state but may not
successfully modify it as part of its result.*

## Operator authority

Three **semantically distinct** operations, deliberately not collapsed into one
vague "override" — an audit log is worth little if it cannot say which kind of
decision was made:

| Command | Claim it records |
|---|---|
| `resume --reason "…"` | the condition that caused the halt was **addressed** |
| `accept --status X --reason "…"` | an **unresolved** condition is knowingly accepted |
| `set --status X --reason "…"` | a plain correction, asserting nothing |

`--reason` is required; every use appends to `.simpleloop/control.log` with
previous status, requested status, timestamp, operation kind and reason.
`simpleloop-control.sh show` prints state plus recent operator actions.

**Every halt message now points at this command.** No documentation or halt
block tells an operator to edit `STATUS:` by hand — the migration would be
incomplete if the code ignored those edits while the text still asked for them.

## Migration and backward compatibility

Staged so a functioning loop exists at every point:

1. authoritative state created;
2. **seeded once from the existing HANDOFF `STATUS`** when absent — an install
   upgrading from v3 has a live status there and must keep running;
3. runner transitions write state and render HANDOFF;
4. agent status/closure output reinterpreted as proposals;
5. healthy completion proven end to end (test: *normal coder → review →
   progress → COMPLETE still succeeds*);
6. HANDOFF `STATUS` no longer read as authority;
7. HANDOFF `STATUS` rendered from runner state.

The v3 one-time WORKPLAN progress adoption is untouched, and progress stays in
`.simpleloop/progress` rather than being folded into `state` — authority was the
goal, not file-count elegance, and merging them would have added migration risk
for no assurance gain.

## The gap between logical and OS-enforced authority

**This boundary is logical, not structural, and nothing here should be read as
claiming otherwise.**

Agents run under the **same OS identity** as the runner, with shell authority
under `acceptEdits`. An agent could write `.simpleloop/state` directly, or
invoke `simpleloop-control.sh` itself. No test in this repository can prove it
*cannot*.

What this layer does establish, and what the tests actually assert:

- no ordinary runner transition invokes the operator path;
- no agent output or proposal is *interpreted* as an operator action;
- the standard agent prompts do not mention the control script;
- ordinary successful and failing workflows never require it;
- every use of the override mechanism leaves an audit record;
- an agent write to authoritative state during dispatch is **detected**, and the
  tick's verdict, closure and status proposal are all rejected.

Detection is not prevention. Real prevention needs execution containment or
identity separation — a separate OS user for the agent, or a sandboxed
worktree — so the runner's state is structurally unwritable by the process it
supervises. That is later work, and it is the honest reason this section exists.

## Explicitly NOT in this contract

`EVIDENCE_ID` and runtime/time freshness; fresh-review packets; topology
routing; worktree isolation; fleet dispatch; OS-level identity separation.
