# SimpleLoop v2: Overseer + neutral gate + speed profiles - Spec

**Date:** 2026-05-17 (rev. 2026-05-18: applied self-review fixes C1-C3,
I1-I3, M1-M3 - see Revision History).
**Project:** simpleloop

**Why:** A live ~14-task dogfood (personalcfo, this session) exposed that
SimpleLoop is latency- and judgment-bound, not compute-bound: the
supervisor is ~47% of spend ($23 of $49) and is itself unaudited until
the human's morning review, while the only realised speed levers were
reactive (five manual budget raises, one cadence change). The triad
(time, cost, quality) can be pushed without lowering the quality floor,
but only via deliberate architecture, not knob-twiddling.

**Trigger:** User-driven design session 2026-05-17 ("reduce time and
cost without reducing quality... create a workplan to improve simple
loop"). Grounding: `docs/loop-economics/2026-05-17-personalcfo-capture.md`,
the Task-5 reject/retry (supervisor *correctly* caught a contract
violation green tests missed), the documented supervisor-confabulation
gotcha (CLAUDE.md). Decision record: AskUserQuestion rounds 1-5 + the
parallelism-need discussion + the self-review round, this session.

## Goal

Make SimpleLoop materially cheaper and faster while *raising* the
quality floor, by (a) adding an **Overseer** - a decorrelated,
periodic process-auditor of the supervisor that mechanises the human's
morning oversight; (b) moving the deterministic gate to a neutral
actor; (c) shipping the cheap serial levers behind a **4-tier
profile system built from toggles**, default-safe. Note: with
parallelism out (Decision 3), "faster" rests entirely on
**critical-path compression** (cadence + neutral gate + tiering), not
concurrency - no reader should expect parallel speedup. [M2]

## Scope

**In:**

- **Overseer pillar.** Audits supervisor *reliability*, never code.
  Evidence: rationale-vs-diff-metadata consistency, cited-evidence
  existence (confabulation), calibration drift (rejection-rate,
  rationale-length decay, scope-creep metric). Fires *periodic +
  anomaly-driven*. **Own append-only, loop-immutable audit log**
  written at each fire - it must NOT depend on `context.md`, which the
  audited loop self-compresses (proven on the personalcfo run: the
  Task 1-6 + Task-5-reject supervisor rationales had aged out, blinding
  any context.md-reading auditor over exactly the highest-judgment
  work). Decorrelation is by construction (different question +
  deterministic evidence) for the deterministic checks; the cheap-LLM
  residual-judgment fallback is same-model-family and therefore **may
  only escalate, never clear** - a shared blind spot must fail toward
  human review, not false assurance. [I1]
  - **Containment, by severity [C2]:** *minor* calibration drift ->
    quarantine the since-last-clean-audit tasks + append digest +
    **loop continues** on the safe path. *Severe* (confabulation
    detected, or a suspected bad approval) -> `STATUS: NEEDS_HUMAN` +
    calibration digest, **loop halts** cleanly. The Overseer never
    issues `FATAL` and never hard-kills a running tick ("never halts
    outright" = never FATAL/hard-kill; a clean NEEDS_HUMAN escalation
    IS a halt and is permitted for the severe case).
  - Authority: escalate (per above) and force-deep-re-review of the
    last N approvals. Never task-level approve/reject, never mutates
    the supervisor, never edits the WORKPLAN.
  - Output: an actionable morning triage list (caught / consciously
    let-through / calibration trend / ranked human actions).
- **Neutral-orchestrator deterministic gate [C3 - corrected].** The
  bash orchestrator runs `make check` once on the coder's commit; this
  is the *authoritative* gate. The coder still self-verifies before
  committing (green-to-green is coder-enforced and unchanged - the
  coder must know its work is green to make an honest completion
  claim). The **supervisor no longer executes the suite** (becomes
  judgment-only). Honest accounting: suite executions/task are
  unchanged at two (coder self-verify + orchestrator authoritative
  gate); the gains are (i) the gate is run by a neutral deterministic
  actor, not the fallible LLM supervisor (trust/quality), (ii) the
  supervisor stops spending LLM tokens executing pytest (real cost
  saving, the ~47% line item), (iii) shorter supervisor ticks. It is
  NOT a reduction in suite-run count - the earlier draft overclaimed
  that.
- **Cheap serial levers (all four, CONFIRMED):** supervisor model
  tiering + escalate-on-doubt; terser structured supervisor output;
  tiered `make check` (**`max`-profile-only**, never reachable in
  thorough/balanced/fast); 1h prompt-cache-TTL (**research-flagged**:
  investigate the Claude Code cache-control surface; not a build
  commitment).
- **4-tier profile system, built from env-var toggles.**
  `thorough` / `balanced` (default) / `fast` / `max`. A resolver
  expands `SIMPLELOOP_PROFILE` into a toggle preset; explicit
  per-toggle env vars override the profile.
- **v1 compatibility [I2 - corrected]:** the compat contract is
  *quality-floor equivalence*, NOT bit-identical v1 control-flow.
  v1's quality floor is reproducible via a no-relaxation toggle preset
  with per-task supervisor judgment. The neutral-gate refactor
  deliberately changes the flow; reproducing v1's *flow* is a non-goal
  and no dual-path supervisor is budgeted. Existing installs keep
  working (additive; orchestrator symlinked, D21); no forced migration.
- **Validation [C1 - both, per user]:** (a) the real personalcfo
  session corpus - proves *zero false positives / no regression* on a
  known-reliable supervisor; (b) **synthetic injected supervisor
  failures** - mutated logs where the supervisor confabulates a cited
  hash, rubber-stamps the Task-5 leak instead of rejecting it, or
  shows rationale-collapse drift - proves the Overseer actually
  *catches* a failure. (a) alone is insufficient: this session's
  supervisor never failed, so the real corpus contains no true
  positive. Both are necessary.

**Out:**

- **All parallelism** (intra-project task-DAG worktrees AND
  cross-project concurrent loops). Dropped on Amdahl (well-formed
  WORKPLANs are dependency chains; ~15% ceiling for large
  complexity/quality risk) + workflow (user serialises multi-project
  work across nights). Consequently OUTSTANDING-WORK "Multi-loop
  budget coordination" closes via its operator-decision option ("one
  loop at a time", zero code); shared-ledger coordination and
  human-declared task DAG (interview round 3) are **superseded**, not
  deferred.
- The Overseer never re-judges code semantics, holds no task-level
  verdict authority, never mutates the supervisor, never FATALs.

## Decisions Made

1. **Overseer = mechanised morning-review, not a higher code-judge** -
   dissolves the infinite-regress trap. Decorrelated by different
   question + deterministic evidence; own immutable audit log (not
   context.md); periodic + anomaly trigger; severity-split containment
   [C2]; LLM-fallback may only escalate [I1]; actionable triage digest.
   [Rounds 1-2 + the personalcfo dogfood finding, all confirmed.]
2. **Neutral orchestrator owns the authoritative deterministic gate** -
   generalises "can't mark own homework" one level up. Benefit is
   token + trust + shorter supervisor ticks, NOT fewer suite runs
   [C3]. [Round 3.]
3. **No parallelism** - questioned and dropped; simplifies v2 to four
   Pareto-positive pillars. [Parallelism discussion.]
4. **4-tier ladder, deterministic gate is the `fast`|`max` bright
   line.** `fast` rations LLM judgment (batch + rare Overseer); green-
   to-green + neutral gate stay per-task (correctness invariant holds,
   blast-radius grows). `max` additionally relaxes the gate (tiered
   checks) - the loud, explicitly-acknowledged tier. [Round 4.]
5. **Phased delivery; hybrid build; quality-floor-equivalent compat;
   real+synthetic validation.** [Round 5 + C1 amendment.]

   **Safe-default review:**
   - **`{SIMPLELOOP_PROFILE = balanced}`.** Worst silent failure: a
     user expecting v1 per-task rigor silently gets batched judgment.
     Why safe: `balanced` is only Pareto-positive levers (neutral
     gate, tiering, terser output, *periodic* Overseer); it does NOT
     relax green-to-green or the gate; floor is identical to v1, only
     cheaper, with the Overseer as strictly *added* oversight. Degrades
     toward more scrutiny. Escape hatch: `SIMPLELOOP_PROFILE=thorough`,
     documented in setup output + README. Stands.
   - **`max` relaxes the gate.** Worst silent failure: a regression
     hides behind tiered checks until the stage gate. Acceptable only
     because `max` is not a default, not reachable by nudging a
     number, MUST require an explicit ack token
     (`SIMPLELOOP_MAX_ACK=i-accept-relaxed-gate`) and MUST emit a loud
     per-tick banner. Gate-relaxation forbidden in every other profile.
     The single most safety-critical default here.
   - **Overseer cadence `N` [I3].** The number is deferred to
     empirical calibration (below), but the *failure direction* is
     fixed now: too-small `N` = a little visible wasted cost (loud,
     safe); too-large `N` = silently missed drift (the exact failure
     the Overseer exists to prevent). Therefore `N` MUST be calibrated
     **from below** - start conservative-frequent, relax only on
     evidence. Approaching the right `N` from the large side is
     forbidden.

## Constraints

- Bash-only at runtime (D4); jq install-time only (D15). Resolver,
  neutral gate, Overseer deterministic checks are bash/awk.
- The Overseer must itself be Pareto-positive (catching a bad approval
  at N+1 vs human-morning at N+6 saves compounding rework - the v4
  rebase this session is the living cost-of-late-detection proof).
- WORKPLAN immutability and the STATUS control-plane contract unchanged.
- `prompts/` immutability holds; the supervisor *contract* change
  (judgment-only) is a prompt rewrite at a quiescent point, not by an
  agent.

## Prior Art

- `bin/simpleloop-permission-gap-tax.sh` + the loop-economics estimator
  (`docs/plans/2026-05-17-loop-economics-estimator.md`): already
  decorrelated, deterministic, periodic loop-health auditors - the
  Overseer is the named role those tools first organed.
- D19 periodic regrounding: supervisor *self*-recalibration; the
  Overseer is the *external* analogue.
- v1.7 per-mode model selection + env-var mechanism: the profile
  resolver extends this exact pattern.

## Dependencies

**Internal:** `bin/simpleloop-run.sh` (gate relocation, profile
resolver, Overseer dispatch + its audit-log writer);
`templates/prompts/supervisor.md` (judgment-only rewrite); replay
corpus + synthetic-injection fixtures derived from
`docs/loop-economics/raw/2026-05-17-*`.

**External:** none at runtime. Claude Code cache-control surface -
investigation only.

## Acceptance Criteria

- A human spec-review beat occurred before WORKPLAN generation
  (phased-delivery contract). [This self-review + user sign-off.]
- `SIMPLELOOP_PROFILE` resolver: the four profiles expand to
  documented toggle sets; per-toggle env overrides win; absent ->
  `balanced`; bats-covered incl. override-precedence.
- Neutral-gate plumbing (testable surface only [M1]): orchestrator
  invokes `make check` once per commit and records a deterministic
  pass/fail; the shipped `supervisor.md` contains no check-execution
  instruction; the supervisor invocation still produces a structured
  verdict field. bats-covered.
- Overseer: fires on periodic cadence AND on a tripped anomaly metric;
  writes its own append-only audit log independent of context.md;
  LLM-fallback path can only escalate. **Against the real corpus:
  zero false positives on the 12 clean approvals, never emits a
  task-verdict. Against the synthetic-injection corpus: catches each
  injected supervisor failure (confabulated hash, rubber-stamped
  Task-5 leak, rationale-collapse drift) and a compressed-context.md
  case via its own log.** bats corpus from
  `docs/loop-economics/raw/2026-05-17-*` + the synthetic fixtures.
- `max` cannot relax the gate without the ack token; loud per-tick
  banner emitted; bats-covered (no ack => gate stays strict).
- v1 quality-floor reproducible via a documented no-relaxation toggle
  preset (compat regression test asserts the floor, not the flow).

## Open Questions

- Overseer periodic cadence default `N` and anomaly thresholds:
  empirically calibrated *from below* (per the I3 safe-default
  direction) against the validation corpus during implementation.
  Not a design unknown, not a blocker - an implementation-time fit.

## Revision History

- **2026-05-17** initial spec from AskUserQuestion rounds 1-5 + the
  parallelism discussion + the post-spec dogfood finding.
- **2026-05-18** self-review applied: C1 validation now real+synthetic
  (user-decided); C2 severity-split containment; C3 honest neutral-gate
  accounting (token/trust gain, not fewer suite runs); I1 LLM-fallback
  escalate-only; I2 compat = quality-floor not bit-identical flow; I3
  Overseer-`N` safe-default direction (calibrate from below); M1
  testable acceptance phrasing; M2 "faster" = critical-path not
  concurrency; M3 resolved sections folded into Scope/Decisions.
- **2026-05-18 USER SIGN-OFF.** Phased-delivery human review gate
  satisfied (Acceptance Criterion 1). Implementation WORKPLAN
  generation is unblocked; the spec is the frozen input for it.
- **2026-05-18 implementation finding (does not amend the spec; refines
  AC interpretation).** Stages 1-3 shipped green-to-green. Stage 4
  Task 10 surfaced that the C1 "real corpus" arm cannot use
  auto-extracted labels: the pre-v2 supervisor's verdicts are free
  prose (no machine-reliable label), and the real series is 18
  supervisor decisions, not the "12" the WORKPLAN estimated. The C1
  real arm therefore requires human-verified ground-truth labels;
  "zero false positives on the 12 clean approvals" reads as "…on the
  human-verified clean-approval set (n≈16)". Method decision pending.
  Full writeup: `docs/plans/2026-05-18-overseer-corpus-finding.md`.
  Note: this is empirical post-hoc justification for Decision 2 /
  Stage 2's structured-`VERDICT:` mandate (the corpus is unparseable
  precisely because that structure did not yet exist).
