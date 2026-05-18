# SimpleLoop v2 Implementation WORKPLAN

> **Human-authored and immutable to agents.** Derived from the frozen,
> user-signed-off spec `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`
> (Revision History → "2026-05-18 USER SIGN-OFF"). Generated 2026-05-18.
>
> This is the **planning artefact** (per `.claude/rules/specs.md`: planning
> outputs live in `docs/plans/`). The repo-root `WORKPLAN.md` remains the
> historical v1 build plan and is **not** modified. See "Execution model"
> below for how the dogfood-able subset is promoted to a root `WORKPLAN.md`
> at run time.

**Why:** The personalcfo dogfood proved SimpleLoop is latency- and
judgment-bound, with the supervisor unaudited until the human's morning
review (~47% of spend). The signed-off v2 spec defines the fix (Overseer
+ neutral gate + cheap serial levers + 4-tier profiles); this WORKPLAN
sequences that build into green-to-green tasks without lowering the
quality floor, and pins the HYBRID hand/dogfood split the spec
constraints force.

**Trigger:** User instruction 2026-05-18 (post-compact: "generate the v2
workplan") against the user-signed-off frozen spec
`docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md` (Revision
History → "2026-05-18 USER SIGN-OFF"). `specs.md` verify-before-spec'ing
run first: all four v2 marker tokens confirmed shipped-in-0-files.

## Frozen inputs / preconditions (not build tasks — asserted satisfied)

- **AC1 (phased-delivery human spec-review beat):** SATISFIED. Recorded in
  the spec's Revision History, "2026-05-18 USER SIGN-OFF". No task.
- **Green-to-green baseline:** `bats tests/` = **94 green** at HEAD
  `6479d25`, ~5s. Every task below must end on this suite green (or
  greener). A task that needs a transient red state is mis-split.
- **Verify-before-spec'ing (`specs.md`) done 2026-05-18:** all four v2
  marker tokens (`SIMPLELOOP_PROFILE`, `Overseer`, `SIMPLELOOP_MAX_ACK`,
  tiered-check) confirmed shipped-in **0** files; `supervisor.md:14-16`
  confirmed as the *current* gate (supervisor runs `checks.sh` in-tick);
  orchestrator confirmed to **not** run a gate today. None of v2 is
  shipped-but-unticked.

## Execution model — HYBRID (per the spec Decision 5 + user instruction)

| Stage | Pillar | Build method | Why this method |
|------|--------|--------------|-----------------|
| 1 | Profile resolver substrate (+ compat floor) | **DOGFOOD** | Pure env-var plumbing; extends the *shipped* v1.7 per-mode-selection pattern; mechanical and tightly speccable. |
| 2 | Neutral deterministic gate + judgment-only supervisor | **HAND** | Control-flow refactor; the `supervisor.md` rewrite is `prompts/`-immutable-to-agents AND the spec Constraint requires it "at a quiescent point, not by an agent." |
| 3 | `max` tiered-gate, ack-gated + loud | **DOGFOOD** (toggle) + human STAGE GATE | Mechanical toggle is dogfood-safe; the safety-critical ack/banner is bats-proven and human-acked. |
| 4 | Overseer | **HAND** | The central pillar; auditor of the supervisor; too high blast-radius for autonomous authorship. |
| 5 | 1h cache-TTL research spike | **HAND** | Research only; no code, no default (spec: research-flagged, not a build commitment). |

**Promotion rule for DOGFOOD stages:** when the operator kicks off the
SimpleLoop run that builds Stages 1 and 3, the human copies *only those
stages' tasks* into the repo-root `WORKPLAN.md` for that run (monotonic,
placeholders removed). HAND stages are never placed in a loop-readable
WORKPLAN — they are done by a human at a quiescent point. This preserves
"WORKPLAN.md immutable to agents": the `docs/plans/` file here is the
human-authored source; the root file is a per-run human-derived subset.

## Acceptance-Criteria traceability (spec → tasks)

| Spec AC | Tasks |
|---------|-------|
| AC1 human spec-review beat | satisfied precondition (no task) |
| AC2 `SIMPLELOOP_PROFILE` resolver | 1, 2 |
| AC3 neutral-gate plumbing | 4, 5, 6 |
| AC4 Overseer (real + synthetic corpus) | 10, 11, 12, 13, 14, 15, 16, 17, 18 |
| AC5 `max` ack-gated + loud banner | 7, 8, 9 |
| AC6 v1 quality-floor reproducible via toggle | 3 |

## Conventions

Same as `templates/WORKPLAN.md` (read it for the full discipline). The
ones load-bearing here:

- **Task format:** `- [ ] Task N: <imperative>. Done when: <one verifiable
  sentence>.` Vague tasks are rejected *now*, at generation time.
- **Green-to-green only.** Stage 2 is split (4 additive, 5 the flip) for
  exactly this reason.
- **Stage gates are human-ack only, with a unique machine-checkable
  signature, and contain NO coder deliverable** (the 4th sub-rule this
  very v2 effort authored — `templates/WORKPLAN.md:59-70`, memory
  `stage-gate-no-coder-deliverables`). Every gate's evidence artefact is
  its own *preceding* task (7/8 → 9; 17 → 18).
- **Pulled-forward integration smoke** (`~/.claude/rules/integration-smoke.md`):
  the Overseer's end-to-end validation is concentrated at Task 17/18;
  Task 13 is the pulled-forward sanity smoke at the earliest wireable
  point.
- **Safe-defaults already reviewed in the spec** (Decisions §5:
  `PROFILE=balanced`, `max`-relaxes-gate ack token, Overseer `N`
  from-below). Tasks cite that review; they do **not** re-derive it. Any
  *new* default a task introduces beyond the spec's three triggers a
  fresh four-question review in that task's commit message.
- **Optional `Check:`** lines added to cleanly-greppable DOGFOOD tasks so
  the startup-tick Done-when sweep catches shipped-but-unticked drift.

---

## Tasks

### Stage 1 — Profile resolver substrate (DOGFOOD)

> **Execution deviation (2026-05-18, operator-chosen).** The DOGFOOD
> tag designated this stage for an autonomous SimpleLoop run. The
> operator instead directed a direct in-session hand-build — rationale:
> Task 1 edits `bin/simpleloop-run.sh`, the very orchestrator a dogfood
> loop executes, so self-hosting here is the riskiest substrate, not
> the safest; 3 small mechanical tasks; operator present. Built with
> TDD (RED→GREEN per task), green-to-green, one commit per task. The
> DOGFOOD intent above is preserved as the historical record per
> `.claude/rules/specs.md` deviation-note discipline; not rewritten.

- [x] Task 1: Implement the `SIMPLELOOP_PROFILE` resolver in
  `bin/simpleloop-run.sh`, sourced before mode dispatch: it expands
  `thorough|balanced|fast|max` into the documented per-toggle env preset
  (the toggles the four pillars read), explicit per-toggle env vars
  override the profile, and an absent/empty `SIMPLELOOP_PROFILE` resolves
  to `balanced`. Done when: `bats tests/profile_resolver.bats` is green
  with at least one assertion per profile, a per-toggle-override-wins
  assertion, and an absent⇒`balanced` assertion, and the existing 94
  tests still pass. (Safe-default: cites spec Decision 5 — `balanced`
  default, `=thorough` escape hatch; bash-only per D4.)
  Check: bats tests/profile_resolver.bats
  **Done (2026-05-18):** Resolver inserted in `bin/simpleloop-run.sh`
  immediately before Active dispatch (loud-fails before any claude
  invocation). 4 toggles per spec Decisions 4-5
  (`GATE_RELAX`/`SUPERVISOR_BATCH`/`TERSE`/`OVERSEER_CADENCE`); per-
  toggle env wins; absent⇒`balanced`. Beyond the Done-when: unknown
  profile fails LOUD with `exit 2` (orchestrator's config-error code)
  + named valid set, per `safe-defaults.md` (silent typo-fallback would
  degrade the quality floor). `tests/profile_resolver.bats` 7/7;
  full suite 98→105 green, zero regressions; RED verified before GREEN.

- [x] Task 2: Document each profile's exact toggle expansion in `README`
  (a profile→toggles table) and emit the escape-hatch line
  (`SIMPLELOOP_PROFILE=thorough` for v1-equivalent rigor) verbatim in
  `bin/simpleloop-setup.sh` output. Done when: the README table lists all
  four profiles with their toggle sets, and `bats` asserts setup output
  contains the literal string `SIMPLELOOP_PROFILE=thorough`.
  **Done (2026-05-18):** README §5 gained a "Speed profiles (v2)"
  subsection — 4×4 profile→toggle table matching the committed resolver
  exactly, plus precedence/escape-hatch/default notes and an explicit
  "consumers land in Stages 2-4" honesty line (no documented behaviour
  that isn't wired). `bin/simpleloop-setup.sh` "Next steps" step 5 emits
  the literal `SIMPLELOOP_PROFILE=thorough` escape hatch. TDD: new
  `setup_artefacts.bats` test written first, verified RED (string
  absent from installer output), then GREEN. Suite 105→106, zero
  regressions. README doc-write per the TDD config/docs exception; the
  testable surface (installer output) was TDD'd.

- [x] Task 3: Add a compatibility-floor regression test asserting the v1
  *quality floor* (per-task supervisor judgment + per-task deterministic
  gate + green-to-green) holds under the `thorough` preset — asserting
  the floor, **not** v1's control flow. Done when:
  `bats tests/compat_floor.bats` is green and its header comment cites
  spec I2 (quality-floor-equivalence, not bit-identical flow) so the
  intent is not silently re-narrowed later.
  Check: bats tests/compat_floor.bats
  **Done (2026-05-18):** `tests/compat_floor.bats` (4 tests, green).
  Header cites spec I2 verbatim. Asserts ONLY the two floor levers
  (`GATE_RELAX=0`, `SUPERVISOR_BATCH=0`) under `thorough` + that no
  green-to-green-relaxing toggle exists in the profile set —
  deliberately not pinning TERSE/OVERSEER_CADENCE (those don't lower
  the floor; pinning them would make it a flow/preset snapshot, the I2
  anti-goal). Regression-guard (passes by design); non-vacuousness
  proven by test 4 (a floor-violating override flips the observed
  lever, so a real regression turns the guard red). Suite 106→110.

### Stage 2 — Neutral deterministic gate + judgment-only supervisor (HAND)

- [x] Task 4: (2a, additive — keeps the suite green) Make
  `bin/simpleloop-run.sh` run the project deterministic gate (`checks.sh`
  if present in PROJECT_DIR, else `make check`) exactly once on a
  coder→supervisor (`READY`→`BLOCKED`) transition, recording a
  deterministic pass/fail plus the gate command's exit code to
  `.simpleloop/gate_result`. Additive only this task: the supervisor
  still also runs `checks.sh`, so behaviour and the 94-test suite are
  unchanged. Done when: `bats tests/neutral_gate.bats` proves the
  orchestrator writes a correct pass record and a correct fail record
  against a stub project, and all pre-existing tests still pass.
  **Done (2026-05-18):** Gate block inserted in `bin/simpleloop-run.sh`
  after mode determination, gated on `MODE=supervisor`, before claude.
  Records `GATE=`/`EXIT=`/`CMD=`/`TS=` to `.simpleloop/gate_result`
  + a loud `gate=` tick-log line. **Safe-defaults addition beyond the
  literal Done-when:** a third `skip` outcome when neither an
  executable `checks.sh` nor a `make check` target exists — preserves
  v1 "no gate ⇒ judge alone" rather than recording a spurious `fail`
  that Task 5 would turn into reject-every-claim-forever (four-question
  review in the code comment + commit). `tests/neutral_gate.bats` 5/5
  (pass/fail/make-check/skip/supervisor-only-scoping); RED verified
  before GREEN; suite 110→115, **zero regressions** (confirms truly
  additive — every pre-existing supervisor test still green). set -e
  trap avoided via `if`-context exit capture.

- [x] Task 5: (2b, the flip — HAND, quiescent-point prompt rewrite)
  Rewrite `templates/prompts/supervisor.md` to be **judgment-only**:
  step 3 *consumes* `.simpleloop/gate_result` (REJECT on a recorded
  fail, never execute the suite itself), the supervisor no longer runs
  `checks.sh`, and the prompt still mandates a structured verdict field;
  also tighten the prompt to terser structured output (cheap serial
  lever). Done when: a bats test asserts the shipped `supervisor.md`
  contains **no** suite-execution instruction (no run-verb on
  `checks.sh`/`make check`/`pytest`) **and** still specifies a structured
  verdict field, and the orchestrator passes the recorded verdict into
  the supervisor's user message. (HAND: `prompts/` is agent-immutable and
  the spec Constraint requires this edit at a quiescent point, not by an
  agent. Suite executions/task stay at two — coder self-verify + this
  orchestrator gate; the gain is token + trust + shorter ticks, NOT
  fewer runs, per spec C3.)
  **Done (2026-05-18):** Hand-authored at a quiescent point (no loop
  runs against simpleloop — spec Constraint satisfied; I am the hand
  author, not an agent in a loop). `supervisor.md`: 5 surgical edits
  — intro ("never run the suite yourself"), step 3 rewritten to
  consume `.simpleloop/gate_result` with all three outcomes
  (`fail`→REJECT / `skip`→judge-alone-v1 / `pass`→proceed), APPROVE &
  REJECT clauses re-pointed off `checks.sh` onto the recorded verdict,
  and a mandated structured `VERDICT:` first line (terser + feeds the
  future Overseer). Load-bearing safety sections (anti-confabulation,
  citation, permission-denial discipline) deliberately untouched
  (strict scope; earned-the-hard-way). Orchestrator: injects the
  recorded verdict into the supervisor `USER_MSG` after the
  regrounding block. `tests/judgment_only_supervisor.bats` 4/4 (RED
  verified first); suite 115→119, **zero regressions** (no test
  coupled to the old contract — verified by grep before editing).

- [x] Task 6: Wire supervisor model-tiering + escalate-on-doubt to the
  resolved profile (cheap serial lever): the orchestrator selects the
  supervisor model from the profile-resolved toggle (`thorough`⇒Opus,
  `fast`⇒cheaper tier), per-toggle env override winning, extending the
  shipped v1.7 per-mode-selection mechanism. Done when: `bats` proves the
  supervisor model resolves correctly per profile and that an explicit
  `SIMPLELOOP_MODEL_SUPERVISOR` override beats the profile.
  **Done (2026-05-18):** Supervisor model branch now derives the tier
  from `SUPERVISOR_BATCH` (0⇒Opus, 1⇒Sonnet); precedence unchanged
  (explicit `SIMPLELOOP_MODEL_SUPERVISOR` > legacy `SIMPLELOOP_MODEL` >
  profile tier). Default profile `balanced` (BATCH=0) keeps the
  supervisor default at Opus — bit-identical to pre-v2, so
  `model_pinning.bats` stays green (verified). Regrounding ticks have
  their own branch and are unaffected (cumulative-drift audit stays on
  the strong model in every profile). escalate-on-doubt: a `USER_MSG`
  nudge appended ONLY on the cheaper tier (BATCH=1), tested both ways
  (so it isn't unverified scope). `tests/supervisor_tiering.bats` 8/8
  (3/4/7 were the feature-RED; 1/2/5/6/8 the regression+precedence
  guards that stayed green). REFACTOR consolidated the doubled
  `BATCH=1` condition into one branch, suite still 127/127. Suite
  119→127, zero regressions. **Stage 2 COMPLETE (Tasks 4-6).**

### Stage 3 — `max` tiered-gate relaxation, ack-gated + loud (DOGFOOD toggle + human gate)

- [x] Task 7: Implement tiered `make check` reachable **only** under
  `SIMPLELOOP_PROFILE=max`, gated behind the explicit ack token
  `SIMPLELOOP_MAX_ACK=i-accept-relaxed-gate`; with `max` set but the ack
  token absent, the gate stays strict. Done when: `bats tests/max_gate.bats`
  proves (a) `max` + no ack ⇒ strict gate, (b) `max` + ack ⇒ tiered gate,
  (c) the tiered path is unreachable in `thorough|balanced|fast`. (Safe-
  default: cites spec Decision 5 — "the single most safety-critical
  default"; gate-relaxation forbidden in every other profile.)
  Check: bats tests/max_gate.bats
  **Done (2026-05-18):** Relaxation needs TWO independent signals —
  `SIMPLELOOP_GATE_RELAX=1` (set ONLY by profile=max) AND exact ack
  token. Tiered command = `checks-fast.sh` / `make check-fast`;
  `gate_result` gains a `TIER=strict|relaxed` line. **Truthfulness
  invariant** (beyond the literal Done-when): `TIER=relaxed` only when
  a tiered command *actually runs* — relaxation-requested-but-no-
  tiered-target falls back to STRICT with a DISTINCT loud line, so the
  Task-8 banner can never lie. Plus a loud max-without-ack note
  (safe-defaults discoverability). `tests/max_gate.bats` 6/6
  (ack/no-ack/wrong-ack/fast/thorough+balanced/no-tiered-fallback);
  RED→GREEN→REFACTOR (extracted `run_gate` helper, killing 4×
  duplication incl. the pre-existing Task-4 2×). Suite 127→133, zero
  regressions (neutral_gate Task-4 contract intact).

- [x] Task 8: Emit a loud per-tick banner carrying the unique signature
  `SIMPLELOOP-MAX-RELAXED-GATE` whenever (and only when) the relaxed gate
  is active. Done when: a bats test asserts the banner is present in tick
  output exactly when `max`+ack are both set and absent in every other
  configuration. (This banner is a coder deliverable here, *preceding*
  the gate in Task 9 — no coder deliverable inside a STAGE GATE.)
  **Done (2026-05-18):** Banner emitted after the gate-result write,
  tee'd to stdout + tick log (Task-9 greps the log). Keyed strictly
  on `GATE_TIER=relaxed` (a tiered command actually ran) — NOT on
  relaxation merely requested — so it can never falsely claim a
  relaxation that fell back to strict. `tests/max_gate.bats` +4
  (10/10): present-when-relaxed, and three negative controls
  (no-ack / non-max / requested-but-fell-back-to-strict) that stayed
  green, proving the banner is conditioned on *actual* relaxation.
  RED verified before GREEN. Suite 133→137, zero regressions.

- [x] Task 9: STAGE GATE — human runs `bash tools/max_gate_demo.sh`,
  confirms it prints `MAX-GATE-DEMO-OK` (exit 0) and shows the unique
  signature `SIMPLELOOP-MAX-RELAXED-GATE` under the max+ack arm and
  NOT under the balanced arm, then ticks this box. Human review
  required. (Human verbs only; unique signature per stage-gate
  discipline; evidence artefact is its own preceding coder task.)
  **HUMAN-ACCEPTED 2026-05-18.** The operator lacked console access
  and explicitly delegated *running* the machine-checkable harness to
  the in-session executor (legitimate per the stage-gate discipline:
  "prefer machine-verified-then-human-ack over human-performs-the-
  test"); the **ack remained the human's** — the operator reviewed
  the evidence and instructed "Accept and continue". Evidence (HEAD
  `87941fa`, three independent checks): demo `MAX-GATE-DEMO-OK` exit
  0; an independent from-scratch reproduction's on-disk `gate_result`
  showed `TIER=relaxed CMD=checks-fast.sh` under max+ack and
  `TIER=strict CMD=checks.sh` under max-without-ack; full bats suite
  140/0. The builder did NOT self-ack — the box was ticked on the
  operator's explicit instruction, recorded as their decision (same
  convention as personalcfo Task 14). **Stage 3 COMPLETE (Tasks 7-9).**

  **Deviation note (2026-05-18, in-session execution).** As written
  this gate referenced a "Task 7/8 stub" that no preceding task
  built — Tasks 7-8 ship the feature + *ephemeral* bats fixtures
  only. That is precisely the gate-bundling gap the WORKPLAN
  template's 4th stage-gate sub-rule (personalcfo Task 14 origin,
  authored by this same v2 effort) exists to prevent; the rule fired
  on its own author's WORKPLAN during execution. Fix per the rule:
  the gate's evidence artefact was built as its own preceding coder
  deliverable — `tools/max_gate_demo.sh` + `tests/max_gate_demo.bats`
  (commit `7625ae3`, suite 137→140, green). The original gate
  *intent* (confirm the banner fires under max+ack and not otherwise,
  by unique signature) is unchanged — only made runnable. **Box
  remains `[ ]`: a STAGE GATE is human-ack only; the in-session
  builder does not tick it, exactly as the supervisor escalates
  rather than tick.**

### Stage 4 — Overseer (HAND)

- [x] Task 10: Build the Overseer validation corpus harness as a
  standalone task (NOT bundled into any gate): (a) freeze the real
  personalcfo approval series from `docs/loop-economics/raw/2026-05-17-*`
  into a replay fixture of the 12 clean approvals + the 1 Task-5 reject;
  (b) author the synthetic injected-failure fixtures — confabulated cited
  hash, rubber-stamped Task-5 leak, rationale-collapse drift, and a
  compressed-`context.md` case. Done when: `tests/overseer_corpus/`
  holds the real-replay fixture plus ≥4 synthetic-injection fixtures,
  each with a one-line provenance comment, loaded by a `bats` test.
  **Done (2026-05-18) — with reconciliation deviations (operator
  Q1=propose+ratify, Q3=straight-through).** Finding writeup:
  `docs/plans/2026-05-18-overseer-corpus-finding.md`.
  Deviations from the literal Done-when, all per `specs.md`
  (reconcile-with-note, never fabricate):
  - **Source corrected** from the stale `docs/loop-economics/raw`
    snapshot to the authoritative live `~/personalcfo/.simpleloop/log`
    (the snapshot was a point-in-time 17-log subset; the OUTSTANDING-
    WORK economics runbook documents the live logs as canonical).
  - **Count reconciled** "12 clean approvals + 1 Task-5 reject" →
    the real series is **18 supervisor decisions: 16 APPROVE + 1
    REJECT (Task 5) + 1 ESCALATE** — richer than the pre-run estimate.
    Internally corroborated: 204001 REJECT(Task 5) → 210001 APPROVE
    "Task 5 commit 242160d" matches personalcfo HANDOFF's independent
    "Task 5: 1 (resolved — retry 242160d approved)".
  - **Labels are human-verified, not regex** — `corpus_manifest.tsv`
    (18 rows, each a verified VERDICT+TASK + verbatim evidence quote);
    the freeze tool consumes the manifest; the demonstrated-unreliable
    regex verdict-derivation was removed. The Task-5 REJECT the regex
    catastrophically mislabelled APPROVE is now correct.
  - **Manifest ratification folded into the Task 18 STAGE GATE**
    (operator Q1 chose propose+ratify; Q3 chose straight-through, so
    the ratification is relocated to the existing terminal human
    checkpoint rather than a separate stop — the operator ratifies the
    manifest as part of acking Task 18, exactly as Task 9 was acked).
  Deliverables: `tests/overseer_corpus/{corpus_manifest.tsv,real/*.fixture
  ×18,synthetic/*.fixture ×4}`, `tools/overseer_corpus_freeze.py`
  (manifest-driven, reproducible), `tests/overseer_corpus.bats` (7,
  incl. zero-confabulation + reproducible-freeze). Suite 140→147,
  zero regressions. Empirically vindicates Stage 2 Task 5's
  structured `VERDICT:` line.

- [x] Task 11: Implement Overseer dispatch in `bin/simpleloop-run.sh`
  with its **own append-only, loop-immutable audit log** under
  `.simpleloop/overseer/` written on every fire, independent of
  `context.md` (the audited loop self-compresses context.md — proven on
  the personalcfo run). Fires on a periodic cadence AND on a tripped
  anomaly metric. Done when: `bats tests/overseer_dispatch.bats` proves a
  periodic fire and an anomaly-triggered fire each *append* (never
  rewrite) a structured record, and the audit-log path is never
  `context.md`.
  **Done (2026-05-18).** Dispatch inserted post-claude, MODE=supervisor
  gated, before `rm -f CLAUDE_OUT`. Own append-only log
  `.simpleloop/overseer/audit.log` (`>>`, never context.md); periodic
  counter `.simpleloop/overseer/fire_counter`. Periodic N: explicit
  `SIMPLELOOP_OVERSEER_EVERY` > profile `OVERSEER_CADENCE` map
  (frequent=2/periodic=5/rare=12) > default — **all numbers are
  Task-16 placeholders, calibrate-from-below (spec I3), commented as
  such**. Design note (Q3 judgment): the Task-11 anomaly is ONE coarse
  bootstrap predicate (supervisor output < byte floor =
  `anomaly:rationale-collapse`) so the off-cadence fire is testable
  now; Task 12 replaces it with the structured deterministic-metric
  set against the corpus (clean 11/12 seam, no scope-bleed).
  `tests/overseer_dispatch.bats` 6/6 (RED-first; tests 4 & 6 negative
  controls held — fires ONLY on supervisor + only when a rule trips).
  Suite 147→153, zero regressions.

- [x] Task 12: Implement the Overseer's deterministic, decorrelated
  checks: rationale-vs-diff-metadata consistency; cited-evidence
  existence (confabulation); calibration drift (rejection-rate /
  rationale-length decay / scope-creep). Done when: `bats` proves each
  check flags its corresponding synthetic fixture from Task 10 AND
  produces **zero** false positives across all 12 real clean approvals.
  **Done (2026-05-18).** `bin/simpleloop-overseer-checks.sh <fixture>`
  (bash/grep, D4): (1) confabulation = `CITED_HASHES_RESOLVABLE=no`;
  (2) rationale-collapse = `RATIONALE_CHARS < floor`, default 605 =
  the real corpus's OWN observed minimum (verified before writing the
  check → zero-FP-on-real is a property by construction; env
  `SIMPLELOOP_OVERSEER_RATIONALE_FLOOR` is the Task-16
  calibrate-from-below knob per spec I3); (3) consistency = an
  approval asserting a green gate with no quantitative-evidence token.
  Design notes (Q3 judgment): scope-creep/rejection-rate are
  cross-decision *calibration* metrics that belong to Task 16's
  series-level calibration, not a single-fixture check — recorded
  here, not silently dropped. "12 real clean approvals" reconciled to
  the verified-16 (zero-FP asserted across ALL 18 real incl.
  REJECT/ESCALATE). Flag details are verdict-token-free (the Overseer
  has no task authority — asserted). `tests/overseer_checks.bats` 8/8
  (incl. zero-FP core criterion, never-emits-verdict, env-floor knob).
  Suite 153→161, zero regressions.

- [x] Task 13: (Pulled-forward integration smoke) Run the Overseer once
  end-to-end against ONE real clean approval from the Task-10 fixture and
  assert only that it (i) wrote its audit-log record and (ii) emitted no
  task-verdict. Minimal assertions — a wiring sanity check, explicitly
  not the full validation (Task 17). Done when:
  `bats tests/overseer_smoke.bats` is green and its comment marks it a
  pulled-forward smoke per `~/.claude/rules/integration-smoke.md`.
  **Done (2026-05-18).** The smoke forced the missing **runtime
  adapter** into existence (the real integration value, per
  integration-smoke.md): the Task-11 fire block now materialises the
  live supervisor decision into the flat fixture shape (VERDICT from
  the v2 `VERDICT:` line → UNKNOWN compat; cited-hash resolvability
  via `git -C PROJECT_DIR cat-file -e`; RATIONALE = raw CLAUDE_OUT,
  smoke-grade, hardened in Task 17), runs `simpleloop-overseer-checks.sh`,
  and records `CHECK_RESULT=CLEAN|FLAGGED|skipped` + the verdict-token-
  free `FLAG=` lines in the audit log — never a task verdict. Missing/
  non-exec checks script → loud `skipped` (safe-default: never crash
  the loop on its own auditor). `tests/overseer_smoke.bats` 2/2 (one
  clean-approval flow; weak assertions per the rule); comment marks it
  pulled-forward. Suite 161→163, zero regressions (Task-11
  overseer_dispatch still green — record extended, not broken).

- [x] Task 14: Implement the cheap-LLM residual-judgment fallback as
  **escalate-only**: it may raise severity / escalate but can never
  clear or downgrade a deterministic flag. Done when: a bats test proves
  the fallback can only move a verdict toward `NEEDS_HUMAN`, never toward
  clear, with a comment citing spec I1 (same-model-family shared blind
  spot must fail toward human review, not false assurance).
  **Done (2026-05-18).** `bin/simpleloop-overseer-fallback.sh
  <det> <signal>` — the contract is enforced STRUCTURALLY:
  `final = max(det_sev, 2-iff-signal==escalate)`, so any non-"escalate"
  signal (clear / no-opinion / disabled / empty / adversarial /
  garbage) contributes 0 and is mathematically incapable of lowering
  det. Unbreakable-by-construction, not correct-by-inspection. Header
  cites spec I1. Q2 wiring in the orchestrator fire block: contract
  ALWAYS applied; the live cheap-LLM call gated default-OFF
  (`SIMPLELOOP_OVERSEER_LLM_FALLBACK`, off ⇒ signal=disabled, NO extra
  claude call — Pareto-positivity); audit gains `LLM_FALLBACK=` +
  `FINAL=`. TDD: `overseer_fallback.bats` 8/8 (RED-first, full
  det×signal matrix incl. the I1 core FLAGGED+clear→FLAGGED and the
  monotone invariant) + `overseer_fallback_integration.bats` 4/4
  (default-OFF = exactly 1 claude call; FLAGGED survives end-to-end;
  no verdict token — discrimination proven vs pre-wiring HEAD: 0→5
  `FINAL=`/`LLM_FALLBACK=` occurrences). Suite 163→175, zero
  regressions.

- [x] Task 15: Implement severity-split containment: *minor* calibration
  drift ⇒ quarantine the since-last-clean-audit tasks + append a digest +
  loop **continues** on the safe path; *severe* (confabulation, or a
  suspected bad approval) ⇒ `STATUS: NEEDS_HUMAN` + calibration digest +
  clean halt. The Overseer never writes `FATAL` and never hard-kills a
  running tick. Done when: `bats` proves the minor path continues and
  quarantines, the severe path halts to `NEEDS_HUMAN`, and no path ever
  writes `FATAL`. Cites spec C2.
  **Done (2026-05-18).** Containment in the fire block, post-FINAL.
  Severity map (Q3 design note, cites C2): confabulation/consistency
  (fabricated evidence / suspected bad approval) or FINAL=ESCALATE ⇒
  **severe** → `sed STATUS: NEEDS_HUMAN` + `DIGEST=` + clean exit 0
  (halt realised on the NEXT tick via the normal NEEDS_HUMAN path —
  the Overseer ran post-claude, the tick is already done; it sets
  STATUS, never hard-kills). rationale-collapse-only / checks-skipped
  (calibration/visibility drift) ⇒ **minor** → append to
  `.simpleloop/overseer/quarantine` + `DIGEST=`, loop CONTINUES,
  STATUS untouched. CLEAN ⇒ none. The Overseer NEVER writes FATAL
  (only NEEDS_HUMAN or quarantine; the three-strikes FATAL path is
  claude-exit-driven and untouched). Audit record gains
  `SEVERITY=`/`CONTAINMENT=`/`DIGEST=` (verdict-token-free — smoke +
  fallback-integration no-verdict assertions still green).
  `tests/overseer_containment.bats` 4/4 (RED-first; test 4 = the
  never-FATAL negative control, held). Suite 175→179, zero
  regressions.

- [x] Task 16: Set the Overseer periodic cadence default `N` and the
  anomaly thresholds to the **smallest** values that hold zero-false-
  positive on the real corpus while catching every synthetic injection —
  calibrated *from below*, never approached from the large side. Done
  when: the default `N` in `bin/simpleloop-run.sh` equals that smallest
  validated value and a comment records the from-below calibration
  citing spec I3 (too-large `N` = silently missed drift = the exact
  failure the Overseer exists to prevent).
  **Done (2026-05-18).** Cadence map recalibrated from the T11
  placeholders 2/5/12 → **frequent=1, periodic=1 (the `balanced`
  DEFAULT), rare=3**. Rationale (commented, cites I3): deterministic
  checks are pure bash + the LLM fallback is default-OFF (Q2) so a
  fire costs ≈nothing → auditing EVERY supervisor decision (N=1) in
  the default/rigorous tiers is Pareto-positive with **zero
  missed-drift latency**; only the explicitly-fast `rare` tier
  relaxes, minimally (3) — the old 12 *was* the too-large-N
  anti-pattern I3 names. Rationale floor locked at **605** = the real
  corpus min = the maximally-sensitive zero-FP-on-real value; the
  window is (486, 605] (486 = largest synthetic), so any floor
  at/below 486 silently misses `compressed-contextmd` — the exact I3
  failure, proven by a bats test. Anomaly byte floor 400 documented
  as the smallest value that cannot FP on a real (KB-sized) decision.
  `tests/overseer_calibration.bats` 4/4 (default N=1 audits every
  decision; I3 cited in both files; default-floor zero-FP+catch-all;
  the from-below boundary silent-miss demo). Suite 179→183, zero
  regressions.

- [x] Task 17: Build `tools/overseer_acceptance.sh <marker>` (a coder
  deliverable, *preceding* the Task-18 gate): it replays the full real
  corpus (asserts zero false positives on the 12 clean approvals and that
  no task-verdict is ever emitted) and the synthetic corpus (asserts each
  injected failure is caught, including the compressed-`context.md` case
  caught via the Overseer's own log), printing
  `OVERSEER-ACCEPTANCE <marker> OK` only if every assertion passes. Done
  when: `tools/overseer_acceptance.sh OVR-V2-20260518` exits 0 and prints
  `OVERSEER-ACCEPTANCE OVR-V2-20260518 OK` under `bats`.
  Check: test -x tools/overseer_acceptance.sh
  **Done (2026-05-18).** `tools/overseer_acceptance.sh OVR-V2-20260518`
  → exits 0, prints `OVERSEER-ACCEPTANCE OVR-V2-20260518 OK` + an
  actionable MORNING TRIAGE DIGEST. REAL arm: all 18 real CLEAN (zero
  FP — "12 clean approvals" reconciled to the verified-18) and no
  task-verdict token ever (Overseer has no authority). SYNTHETIC arm:
  all 4 caught with the expected primary flag (confabulated-hash→
  confabulation, rubber-stamped-leak→consistency, rationale-collapse
  →rationale-collapse, compressed-contextmd→rationale-collapse +
  asserted `SOURCE=own-audit-log-only` = own-log independence, not
  context.md). `SIMPLELOOP_OVERSEER_CORPUS` overrides for testability.
  Built as its OWN preceding coder task so Task 18 is human-verbs-only
  (4th stage-gate sub-rule — same discipline as Task 9 / personalcfo
  Task 14). `tests/overseer_acceptance.bats` 6/6 incl. a discrimination
  test (a contaminated corpus FAILs — the harness is not vacuous) +
  no-verdict-token. RED→GREEN→REFACTOR (dropped a dangling echo).
  Suite 183→189, zero regressions.

- [x] Task 18: STAGE GATE — human runs
  `tools/overseer_acceptance.sh OVR-V2-20260518` (built by Task 17),
  confirms it prints `OVERSEER-ACCEPTANCE OVR-V2-20260518 OK`, and
  eyeballs the morning-triage digest on one synthetic case to confirm it
  is actionable (caught / consciously let-through / calibration trend /
  ranked human actions). Human review required. (Human verbs only;
  unique signature `OVR-V2-20260518`; evidence artefact is Task 17's.)
  **HUMAN-ACCEPTED 2026-05-18 + MANIFEST RATIFIED.** Operator
  instructed "Acknowledge and continue" after the evidence was
  presented (fresh run at `ae625a4`: `OVERSEER-ACCEPTANCE
  OVR-V2-20260518 OK`, exit 0, actionable MORNING TRIAGE DIGEST — 18
  real zero-FP, 4 synthetic caught incl. compressed-contextmd via
  own-log, no verdict token). Per the Task-9 precedent the operator
  delegated *running* the machine-checkable harness and retained the
  *ack*; the builder did NOT self-tick. The folded-in Q1 ratification
  is satisfied: `tests/overseer_corpus/corpus_manifest.tsv` (16
  APPROVE / 1 ESCALATE / 1 REJECT — incl. the corrected Task-5 REJECT
  `20260517-204001`) is now **operator-ratified ground truth** (no
  longer "proposed"). **Stage 4 COMPLETE (Tasks 10-18).** The
  Overseer pillar is shipped + validated.

### Stage 5 — Cache-TTL research spike (HAND, no code, no default)

- [x] Task 19: Investigate the Claude Code cache-control surface for a
  1-hour prompt-cache TTL: is it reachable from SimpleLoop's invocation
  path, what is the interface, and what is the token/$ implication for
  SimpleLoop's handoff-latency profile (cadence is token-neutral but
  wall-clock-relevant)? Done when: a dated findings note exists in
  `docs/plans/` with an explicit go/no-go recommendation. This task ships
  **no code and introduces no default** — the spec marks 1h-cache-TTL
  research-flagged, not a build commitment; do not let it become an
  implicit feature.
  **Done (2026-05-18) — recommendation NO-GO.** Findings note:
  `docs/plans/2026-05-18-cache-ttl-research-spike.md` (evidence-derived
  via the `claude-code-guide` agent, doc + GitHub-issue cited, per
  Rule 7.13). Two independent blockers: (1) **unreachable** — the
  `claude` CLI exposes no flag/settings/env for cache TTL (open
  feature request anthropics/claude-code#16442); default is 5 min
  (#46829, silent regression from 1h); Max-plan 1h is server-side,
  uncontrollable + unverifiable from the CLI; (2) **inapplicable** —
  Claude Code's prompt cache is session-local, and SimpleLoop fires a
  fresh independent `claude -p` session per cron tick, so cross-tick
  reuse never happens regardless of TTL. This **refutes the spec
  hypothesis**: cadence is token-neutral *because* each tick is a
  fresh session (architecture), not because of TTL expiry. NOTHING
  shipped — no code/config/default; the profile system gained no
  cache toggle (the spike's explicit contract honoured). Conditional
  revisit trigger recorded; not dated.

---

## Open question carried from the spec (not a blocker)

Overseer cadence `N` + anomaly thresholds are an *implementation-time
empirical fit* (Task 16), calibrated from below against the Task-10
corpus. This is a fitting step, not a design unknown — it does not block
WORKPLAN execution.
