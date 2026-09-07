s is a strong closure. I would accept the remaining three residuals as **known boundaries rather than reasons to keep expanding this change**.

The sampled `SPEC_GENERATION` asymmetry is acceptable for now. If a human changes A→B→A entirely between ticks and no writer acts against B, the final specification is again byte-identical and no implementation was produced against the transient state. Solving that would require filesystem monitoring or a stronger human-control plane, which is disproportionate at this stage.

Likewise, deleting all of `.simpleloop/` causing historical progress re-adoption is a real recovery limitation, but not one I would solve here. Once run state eventually lives outside the worktree/project, that problem largely disappears. And `.gitignore` being part of the assurance boundary should remain a documented assumption for now.

## Next: make the runner the authority

I now think this should precede fresh-review packets and `EVIDENCE_ID`.

You currently have increasingly rigorous assertions about:

```text
what specification was reviewed
what candidate was reviewed
whether a writer acted afterwards
what candidate-scope policy applied
```

But the final state transition still fundamentally depends on text an agent can write.

So the weak point has moved to:

```text
Agent says:
STATUS: COMPLETE
or
COMPLETED_TASK: X

          ↓

does that constitute state?
```

The answer should become **no**.

An agent proposes. The runner transitions.

### I would not expand the five public statuses yet

Keep compatibility:

```text
READY
BLOCKED
NEEDS_HUMAN
FATAL
COMPLETE
```

but give the runner a richer internal record, for example:

```json
{
  "status": "BLOCKED",
  "phase": "review",
  "reason": "awaiting_review",
  "task_key": "...",
  "spec_id": "...",
  "spec_generation": 3,
  "candidate_id": "...",
  "candidate_generation": 7,
  "candidate_policy_id": "...",
  "review": {
    "verdict": null
  }
}
```

Then `HANDOFF.md` becomes a **rendered/operator narrative**, not the state authority.

That lets you preserve the existing SimpleLoop interface while fixing the authority model underneath it.

## `COMPLETED_TASK` should become a proposal

You don't even necessarily need to rename the supervisor output immediately.

Interpret:

```text
COMPLETED_TASK: abc123
```

as:

> Supervisor proposes that task `abc123` may be closed.

The orchestrator then checks the preconditions.

Conceptually:

```text
supervisor emits COMPLETED_TASK
             ↓
      runner validates
             ↓
  task exists in current SPEC
             +
   review tuple is valid
             +
 candidate/spec unchanged
             +
 existing deterministic gate
       is genuinely green
             ↓
 runner writes DONE=<task>
```

So the supervisor no longer owns closure.

This also resolves the authority ambiguity the implementation just identified **without yet inventing `EVIDENCE_ID`**.

You can use the deterministic gate state SimpleLoop already has as a transition prerequisite today. Later, `EVIDENCE_ID` will make that gate evidence content-addressed and independently inspectable.

That's a useful distinction:

> **State authority now. Evidence attestation later.**

## Human override becomes explicit too

I would remove the semantic significance of a human hand-editing:

```text
STATUS: COMPLETE
```

Eventually that should just be prose somebody edited.

Human authority should instead be exercised through an explicit operation:

```bash
simpleloop override COMPLETE \
  --reason "Owner accepts remaining unverified deployment state"
```

which records something like:

```text
previous_status
new_status
timestamp
reason
override_type=operator
```

You don't yet have a separate OS identity proving cryptographically that this was Alastair rather than Claude. That's okay. This first step gives you **logical authority separation and an audit surface**.

Structural OS-level separation can come later with worktrees/sandboxing.

### Important migration order

Again, don't brick the existing loop while changing authority.

The safe sequence is:

```text
1. introduce authoritative state.json
2. mirror existing HANDOFF status into it
3. make runner transitions update both
4. make agents' status/closure output proposals only
5. prove normal loops still finish
6. stop reading HANDOFF STATUS as authority
7. render HANDOFF status from state.json
8. add explicit operator override
```

At each stage you have a functioning loop.

## This also gives you a clean place for progress

I would probably consolidate:

```text
.simpleloop/progress
```

into the authoritative runner state as part of this migration **only if it stays mechanically simple**.

For example:

```json
"progress": {
  "requirement-key-1": "DONE",
  "requirement-key-2": "OPEN"
}
```

If that creates unnecessary migration risk, leave `.simpleloop/progress` separate but declare both files runner-owned. The important property is authority, not file-count elegance.

## One invariant I would add immediately

Runner-owned state must be immutable during agent dispatch.

Before invoking Claude:

```text
hash runner state
```

After Claude exits:

```text
runner state changed?
        ↓
FATAL / NEEDS_HUMAN
```

An agent should never be able to edit its own authoritative state and then have the runner accept it.

That is not yet a true security boundary because the process shares an OS identity, but it is a powerful negative control. Later, containment can make it structural.

## The goal I would give it

/goal Make the SimpleLoop runner, rather than agent-authored HANDOFF text, the authoritative owner of execution state and task completion.

The preceding v3 work has separated specification identity, candidate identity, candidate freshness, candidate-scope policy and runner-owned progress. Two remaining authority ambiguities are now demonstrated:

1. `COMPLETED_TASK` is still an agent assertion that directly causes progress closure;
2. a human-authored `STATUS: COMPLETE` is structurally indistinguishable from an agent-authored one because HANDOFF.md remains the state authority.

Close those authority gaps without implementing topology routing, worktree isolation, fresh-review packets or EVIDENCE_ID.

Preserve the existing five externally visible statuses for compatibility:
READY, BLOCKED, NEEDS_HUMAN, FATAL, COMPLETE.

Introduce a runner-owned structured state surface under `.simpleloop/`. It should contain the authoritative status plus enough phase/reason/task information to explain why that status exists. HANDOFF.md remains human-readable narrative and may display the authoritative status, but agent-written HANDOFF text must no longer constitute an authoritative state transition.

Migrate safely. Do not first remove the old HANDOFF behaviour and brick active loops.

Required transition model:

* agents may PROPOSE results, blockers, verdicts and completed tasks;
* only the orchestrator may update authoritative status or runner-owned task progress;
* `COMPLETED_TASK` must be interpreted as a proposed closure, not the closure itself;
* a proposed closure may only become runner progress when the relevant task belongs to the current specification, the standing review tuple is valid where review is required, specification/candidate/policy identities still match, and the existing deterministic gate requirements for completion are green;
* do not introduce EVIDENCE_ID in this change - use the current gate verdict as a transition prerequisite and leave content-addressed evidence binding for later;
* unknown, missing, malformed or stale prerequisites must fail closed.

Add an explicit operator override mechanism rather than preserving handwritten HANDOFF status as an authority path. An operator override must record at least previous status, requested status, timestamp and reason. Do not attempt OS-level human authentication in this change; document that as a later containment boundary.

During every agent dispatch, protect runner-owned state with a before/after immutability check. Agent mutation of authoritative state must not be accepted as a legitimate transition.

Migrate in stages so existing projects remain usable:

1. create authoritative runner state;
2. seed it from the existing state only when necessary;
3. dual-write/render during compatibility;
4. convert agent status/closure outputs to proposals;
5. prove healthy completion still works;
6. stop treating HANDOFF STATUS as authoritative input;
7. render HANDOFF status from runner state.

Preserve the existing one-time WORKPLAN progress-adoption semantics and do not silently re-seed progress.

Add negative controls proving at minimum:

* editing HANDOFF STATUS cannot change authoritative status;
* agent output claiming COMPLETE cannot directly reach authoritative COMPLETE;
* `COMPLETED_TASK` without satisfied runner prerequisites does not close progress;
* a valid proposed closure is recorded by the runner;
* malformed or missing agent result fails closed;
* agent mutation of runner-owned state during a dispatch is detected;
* a stale review tuple cannot close a task;
* a failed deterministic gate cannot close a task;
* normal coder → review → progress → COMPLETE operation still succeeds;
* explicit operator override succeeds and leaves an auditable reason;
* no ordinary agent path can exercise the operator override;
* restart/re-entry reads the runner state rather than reconstructing newer state from HANDOFF.

Report:

1. the authoritative state contract;
2. which surfaces are now proposals versus authorities;
3. the transition table;
4. migration/backward-compatibility behaviour;
5. exact tests and negative controls;
6. remaining gap between logical runner authority and actual OS-enforced authority.

## After that, I would finally do fresh verifier semantics

At that point SimpleLoop will have:

```text
Human intent           → SPEC_ID
Implementation         → CANDIDATE_ID
Writer freshness       → CANDIDATE_GENERATION
Candidate semantics    → POLICY_ID
Execution progress     → runner authority
Final state            → runner authority
```

Then we can cleanly introduce:

```text
builder context
      ≠
review packet
      ≠
fresh verifier context
```

without wondering whether the verifier itself is secretly controlling state.

And **then** `EVIDENCE_ID` becomes powerful rather than premature, because you can bind a runner-owned transition to an exact evidence manifest.

The broader pattern is now very good: every time SimpleLoop says something consequential - *this was the spec; this was the candidate; this was reviewed; this task is complete* - you are asking **who has authority to make that statement, and what independently inspectable evidence binds it?**

That's exactly the architecture you want before trusting it with substantially more autonomous overnight work.
