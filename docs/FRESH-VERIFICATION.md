# Fresh verification contract

**Contract version: 5** (2026-09-07). Builds on `docs/RUNNER-AUTHORITY.md`
(v4), `docs/SPEC-AUTHORITY.md` (v3) and `docs/CANDIDATE-IDENTITY.md` (v2).

> **What this governs.** Who accepts work, what they are allowed to know
> when they accept it, and what a deterministic gate's silence means.

---

## Part 1 — the gate says which kind of thing it is saying

`GATE=skip` carried two meanings that must never be indistinguishable:
*no gate is required* and *the gate did not run*. It is gone. The record now
separates policy from observation:

| Field | Kind | Values |
|---|---|---|
| `GATE_REQUIREMENT` | **policy** | `required`, `none` |
| `GATE_VERDICT` | **observation** | `PASS`, `FAIL`, `ERROR`, `UNAVAILABLE`, `NOT_REQUIRED` |

Only two pairings authorise completion:

```
required + PASS           -> may authorise
required + anything else  -> may NOT authorise
none     + NOT_REQUIRED   -> may authorise (the weaker claim, said out loud)
```

**`NOT_REQUIRED` is policy. `UNAVAILABLE` is an observation.** A project that
deliberately has no gate can still complete. A configured gate that could not
run can never look like that case.

`ERROR` is split from `FAIL` for the same reason one layer down: exit 126/127
means the gate could not be *executed*, which is no measurement at all, not a
failing suite.

### Requirement resolution, and the stickiness rule

`SIMPLELOOP_GATE_REQUIREMENT` is `auto` (default), `required` or `none`. An
unknown value exits 2 before dispatch, like an unknown profile.

`auto` resolves to `required` when a gate command is discoverable. It does
**not** resolve to `none` for a project that has had one: the first discovery
writes `.simpleloop/gate_requirement`, and a later tick that can no longer
find a gate records `UNAVAILABLE`. Deleting `checks.sh` must not silently buy
a green light. The escape hatch is explicit policy — declare the project
gate-free with `SIMPLELOOP_GATE_REQUIREMENT=none`, and the record then says
`NOT_REQUIRED`, which is a claim someone made rather than a run that vanished.

A gate result that predates this contract (no `GATE_REQUIREMENT` /
`GATE_VERDICT`) **fails closed**. The old `GATE=skip` line cannot be replayed
into an authorisation.

Freshness metadata from v4 is unchanged: a verdict authorises only while
`GATE_CANDIDATE_ID`, `GATE_CANDIDATE_GENERATION` and `GATE_POLICY_ID` still
match. This is still **not** `EVIDENCE_ID`.

## Part 2 — two roles, because they are two jobs

The original supervisor did continuity *and* review. Those separate:

| | **Supervisor** | **Verifier** |
|---|---|---|
| Orientation | continuity | adversarial acceptance |
| Reads | `context.md`, `HANDOFF.md`, the repo | the runner-built packet, the repo |
| Handles | coder blockers, bounded alternatives, in-scope ambiguity, escalation | acceptance, evidence challenge, false-green detection, material defects |
| Emits | `UNBLOCK` / `REJECT` / `ESCALATE-NEEDS-HUMAN` (and `APPROVE` on the legacy path) | `APPROVE` / `MATERIAL_DEFECTS` |

The shared narrative that makes the supervisor good at unblocking is exactly
what makes it bad at acceptance. So the verifier does not get it.

### Routing

The coder emits one structured line; the runner records it and routes the
next `BLOCKED` tick.

| Coder emits | Next BLOCKED tick |
|---|---|
| `REVIEW_REQUEST:` | **verifier** |
| `BLOCKER:` | **supervisor** |
| neither | **supervisor** — the pre-v5 path, so legacy installs and hand-set `BLOCKED` keep working |

`SIMPLELOOP_VERIFIER=0` routes acceptance back to the supervisor entirely.

## Part 3 — the review packet is runner-generated

**The builder does not prepare the evidence that proves its own work.** The
runner writes `.simpleloop/review/` before dispatching the verifier:

```
packet.md        identity tuple, task under review, spec verbatim,
                 diff excerpt, raw gate output
candidate.diff   the exact base -> candidate diff
gate.out         raw deterministic gate output (captured, not summarised)
```

The packet carries `BASE_SHA`, `SPEC_ID`, `SPEC_GENERATION`, `CANDIDATE_ID`,
`CANDIDATE_GENERATION`, `CANDIDATE_POLICY_ID`, `TASK_KEY`, the gate
requirement and verdict, and the gate's own identity binding.

No builder summary, rationale or claim of correctness appears in it, by
construction. If the verifier wants a factual artefact it cannot get from the
packet, it reads the repository — inspecting code is not inheriting the
author's conclusions.

**Both sides of the diff are filtered through the same candidate policy.**
Diffing the raw base commit against the filtered candidate tree renders every
policy-excluded path (`HANDOFF.md`, `context.md`, `WORKPLAN.md`) as a
deletion — work nobody did, in a document whose only job is to show what
changed. The test that asserts the builder's narrative is absent from the
packet is what caught it, having found the whole of `context.md` in the diff
as a minus-block.

## Part 4 — the verifier is subject to the invariants it enforces

Captured before dispatch, re-checked after: `SPEC_ID`, `SPEC_GENERATION`,
`CANDIDATE_ID`, `CANDIDATE_GENERATION`, `CANDIDATE_POLICY_ID`, and the
authoritative-state identity from v4.

**A verifier that changed the candidate has its verdict discarded — APPROVE
included, and especially APPROVE.** Same for the specification, the policy,
or `.simpleloop/state`. The loop halts `NEEDS_HUMAN` with the specific
reason; nothing is recorded and no task is closed.

> **Verifiers may discover repairs. They may never perform repairs.**

The builder gets the finding on the next turn. That is what keeps the
epistemic separation real rather than declared.

## Part 5 — the repair state machine

```
coder ──REVIEW_REQUEST──▶ gate ──▶ packet ──▶ FRESH VERIFIER
                                                   │
                        ┌──────────────────────────┴────────────┐
                     APPROVE                            MATERIAL_DEFECTS
                        │                                       │
              review recorded against              findings recorded by the
              the full tuple; COMPLETE             runner; cycle counted
              becomes reachable                            │
                                                   cycles > 2 ?
                                                   ├── no ──▶ STATUS=READY, builder repairs
                                                   │            writer dispatch bumps
                                                   │            CANDIDATE_GENERATION,
                                                   │            old verdict is dead,
                                                   │            NEW verifier next time
                                                   └── yes ─▶ NEEDS_HUMAN
                                                              reason=review_exhausted
```

`MAX_REPAIR_CYCLES` defaults to 2 (`SIMPLELOOP_MAX_REPAIR_CYCLES`). Repeated
repair without acceptance is a signal about the task or the specification,
not a reason to keep looping.

**Freshness after repair is not a new mechanism.** Every writer dispatch bumps
`CANDIDATE_GENERATION` by construction (v2), so a repaired candidate cannot
carry the previous verdict, and the review that follows is necessarily a new
invocation against a new candidate. Nothing resumes a verifier session —
there is no session to resume, since each tick is its own `claude --print`
process and no `--resume`/`--continue` is ever passed.

Findings reach the builder through **runner state**
(`.simpleloop/review/defects.md`), not through the verifier addressing the
coder. The two agents never speak.

## The gap: shared OS authority still prevents true read-only verification

**Stated plainly, because the previous contract's honesty about this is the
reason it was worth shipping.**

The verifier runs under the **same OS identity** as the runner and the
builder, with shell authority under `acceptEdits`. It can open `context.md`.
It can edit source. It can write `.simpleloop/state`. Nothing here makes any
of that impossible.

What is enforced by construction:

- the packet is built by the runner from the repository and runner-owned
  state, and contains no builder prose;
- the verifier's user message points at the packet and forbids the narrative;
- each verification is a separate process with no inherited conversation;
- a verifier that modified the candidate, the spec, the policy or the runner
  state has its verdict **rejected**, with the tick halted for a human.

What is enforced by prompt alone:

- that the verifier does not go and read `context.md` and `HANDOFF.md` anyway.

That last one is the real gap, and it is not closeable at this layer. A
verifier reading the builder's narrative leaves no trace distinguishable from
a verifier reading source, because both are ordinary file reads by a process
entitled to make them. Detection is not available here, so the mitigation is
containment: a sandboxed worktree containing the packet and a checkout of the
candidate — with no `context.md` in it to read.

> **Superseded in part by contract v6** (`docs/WORKSPACE-ISOLATION.md`,
> 2026-09-07). The verifier now runs in its own workspace, materialised from
> `CANDIDATE_ID`, with no `context.md`, no `HANDOFF.md` and no runner state in
> it. What v6 does NOT do is make the narrative unreachable: same uid, so an
> absolute path still reads the builder's checkout. Content isolation and
> mutation detection are achieved; mutation prevention is not. Read v6's
> "Three claims, kept separate" before repeating any guarantee from this page.

## Explicitly NOT in this contract

`EVIDENCE_ID` and content-addressed evidence binding; topology auto-routing;
fleet dispatch; OS-level identity separation. (Workspace isolation was listed
here and landed as contract v6.)
