# SimpleLoop Outstanding Work

Ideas surfaced during real-world dogfood that aren't urgent enough to spec
immediately but valuable enough to keep on the radar. Each entry has a
`Why:` (rationale) and a `Trigger:` (the incident or observation that
produced the idea), per the project's CLAUDE.md discipline rules.

Items with no `Why:` + `Trigger:` are candidates for immediate close
during sweep. Don't add anything here without both.

---

## Plan-and-approve front end (`simpleloop-plan`, 2026-09-30)

- [ ] Owner runs the two STAGE GATES in
  `docs/plans/2026-09-30-plan-and-approve-front-end-WORKPLAN.md` (Task 6: real plans on two
  real requests; Task 12: one full new -> modify -> go cycle with the success-criterion request).

  **Why:** the bet is plan QUALITY - whether a capsule is answerable without opening the code.
  Tests prove the plumbing; only real use proves the plans.
  **Trigger:** feature shipped 2026-09-30 (commit 511e1db); gates are human-only by design.

---

## Multi-provider routing follow-ups

### Pass --permission-mode to the coder invocation

- [x] Have `bin/simpleloop-run.sh` pass `--permission-mode acceptEdits` (or
  equivalent) to the `claude` invocation at both call sites, so the
  `.claude/settings.json` allow-list is sufficient without a human at the
  read-loop.

  **Why:** The orchestrator invokes `claude --print` with no `--permission-mode`
  flag, so it runs in DEFAULT mode, which blocks on interactive approval for
  any tool not explicitly matched in the allow-list. In cron-fired autonomous
  mode there is no human to approve, so the prompt never resolves. The real
  loop works only because target projects pre-approve exact source-file paths
  in their settings.json. But the Phase 0b dogfood found that even broad
  `Edit(*)` / `Write(*)` / `Bash(*)` allow rules do NOT auto-approve in default
  mode. This is a latent SimpleLoop gap that affects Anthropic too, not just
  OpenRouter - the multi-provider work surfaced it, it is not a provider issue.

  **Trigger:** Phase 0b mini-dogfood (session 2026-08-07, commit `836edb1`,
  `tools/phase0b-dogfood.sh`). The first three 0b ticks had glm-5.2 correctly
  diagnose a one-line bug then get denied on every write channel despite broad
  allow rules; the dogfood works around it by injecting
  `--permission-mode acceptEdits` via a PATH wrapper. Recorded in the spec's
  Open Questions: `docs/plans/2026-08-07-simpleloop-multi-provider-routing.md`.

  **Done when:** `bin/simpleloop-run.sh` passes a permission-mode flag to both
  `claude` call sites, a bats test proves a coder tick with an allow-listed
  Edit succeeds without interactive approval in `--print` mode, and the Phase
  0b dogfood runs green without its PATH-wrapper workaround.

  **Out of scope:** `bypassPermissions` (full yolo) - `acceptEdits` is the
  narrower, safer mode that respects the allow/deny lists. The deny-list
  sibling-deny patterns (D14) must still gate.

  **Done 2026-08-07.** `SIMPLELOOP_PERMISSION_MODE` (default `acceptEdits`)
  is resolved once and expanded at both `claude` call sites. Covered by
  `tests/permission_mode.bats` (8 tests); suite 259/259 green.

  Two decisions beyond the literal ask, both fail-closed in the house style:
  an unrecognised mode refuses pre-dispatch with `STATUS: NEEDS_HUMAN`
  instead of becoming three non-zero ticks into FATAL, and
  `bypassPermissions` is refused rather than passed through - honouring the
  "out of scope" line above as a runtime guarantee rather than a note.

  Safe-default review (`.claude/rules/safe-defaults.md`) is in the code
  comment at the resolver. The short version: the OLD default's worst silent
  failure was an unattended loop doing nothing all night while looking
  healthy on the timer; the new default's is an unwanted edit, visible in
  `git diff` at morning review and still deny-list gated. An EMPTY value
  resolves to the default rather than omitting the flag, so
  `export SIMPLELOOP_PERMISSION_MODE=$UNSET_VAR` cannot silently restore the
  broken behaviour; `=none` is the explicit escape hatch.

  Third Done-when clause (0b dogfood green without the PATH wrapper):
  **satisfied by an authorised full-verdict run, `VERDICT: PASS`**
  (`/tmp/simpleloop-0b-20260807-193533`, kept). The wrapper is removed from
  `tools/phase0b-dogfood.sh` and `binwrap/` does not exist in the scratch, so
  the permission mode came from the orchestrator - every tick log carries
  `permission_mode=acceptEdits`. glm-5.2 on OpenRouter closed both WORKPLAN
  tasks in 2 ticks (cap 6): `1b808bd` fixed the seeded `add()` bug, `560e3aa`
  added `sub()` + `test_sub`; final pytest 3 passed, final STATUS COMPLETE,
  WORKPLAN ticked by the supervisor only. Cost $1.6972.

  An earlier partial run of the same configuration
  (`/tmp/simpleloop-0b-20260807-192322`, $1.2986) was accidental - a
  `--dry-run` / `--dry` typo that the old arg loop ignored. That is what
  prompted the arg-guard hardening below; it is not the verdict evidence.

---

## Token-economics observability

### Permission-gap tax aggregator

- [x] Build a tool that aggregates `permission_denials` across the day's
  tick logs and reports a "permission-gap tax" per-project. Surface the
  count of denials grouped by `tool_name` + `command` pattern, and
  estimate token cost waste per pattern (rough: input + output of the
  turns containing denials).

  **Why:** Permission gaps don't surface as failures - the coder iterates
  around the denial, each iteration costing input + output tokens, and
  the tick exits 0 with the work done. The waste is silent. The
  voxmachina 2026-05-11 14:30 monster tick wasted ~7 turns on rejected
  `./venv/bin/ruff check` invocations because the project's
  `.claude/settings.json` didn't allow ruff. At ~50-100k quota_tokens per
  denial-iteration cycle, that's a $1-2 silent leak per affected tick.
  Across an overnight run, this is a real and recurring cost class with
  no current visibility surface.

  **Trigger:** voxmachina tick `20260511-143001.log` showed 7
  `permission_denials` for ruff variations; the user added a ruff allow
  rule the same day in response. Documented in
  `docs/2026-05-10-autonomous-loops-learnings.md` Appendix G Phase 9
  ("Outlier ticks and what they tell us") and in this conversation
  (chat reference: "ruff rule added to avoid that in future" exchange).

  **Done when:**
  - `bin/simpleloop-permission-gap-tax.sh [YYYY-MM-DD]` exists and is
    executable, follows the same conventions as
    `bin/simpleloop-usage-summary.sh`.
  - Parses `permission_denials` JSON arrays from the day's tick logs
    (`~/<project>/.simpleloop/log/<date>-*.log`).
  - Aggregates by `tool_name` + the first ~40 chars of `command`.
  - Reports counts + per-pattern estimated waste (turn count × avg
    per-turn token cost).
  - 2-3 bats tests covering: no denials in tick → no output;
    denials present → aggregated count + estimated waste; ignores
    closed-loop (allowed-after-rule-added) patterns.

  **Out of scope for v1 of this tool:** wiring it into the orchestrator
  as a periodic check, or auto-suggesting `.claude/settings.json` rules.
  Both are reasonable v2 extensions; the immediate value is operator
  visibility.

  **Done (2026-05-17):** Shipped as `bin/simpleloop-permission-gap-tax.sh`
  + `tests/permission_gap_tax.bats` (6 tests; suite 88 → 94). Pure
  awk/bash JSON scanner (no jq, per D4/D15) since `permission_denials`
  is a nested array buried in the tick log's raw `claude
  --output-format json` blob, not clean JSONL.

  Deviation note (interpretation, not a scope change): the spec's
  "ignores closed-loop (allowed-after-rule-added) patterns" cannot be
  implemented as written, because the `json` result records denials
  *only* — a *successful* post-rule tool call is never in the data, so
  "ruff succeeded after the rule was added" is unobservable. Closed-loop
  is therefore *inferred from absence*: a pattern denied in earlier logs
  but absent from the day's latest tick log is treated as resolved and
  excluded from ACTIVE TAX (still listed for visibility). This matches
  the trigger story (operator added the ruff rule the same day) and is
  the only signal derivable from the available data.

  Also added a `SIMPLELOOP_AVG_TURN_TOKENS=75000` fallback (safe-default
  review in the script header + commit message): used only when a day's
  logs have no parseable usage; every run prints the `avg turn cost
  basis:` line so the assumption is loud, not silent.

---

## Multi-loop budget coordination

- [x] Decide how multiple concurrent SimpleLoops should coordinate token
  budget against a single user's Max-plan weekly quota.

  **Why:** SimpleLoop v1.7's daily quota cap is global-per-user
  (`~/.simpleloop/usage/` not per-project), which is correct for
  accounting. But two SimpleLoops running concurrently on different
  projects each see "I'm under my cap" while collectively exceeding the
  user's weekly quota - because they read the same usage log but only
  consult their own daily cap. The current safety net is the dashboard
  (human-monitored) and the daily cap (per-loop), neither of which
  catches cross-loop overlap.

  **Trigger:** Identified as the "next frontier" in
  `docs/2026-05-10-autonomous-loops-learnings.md` "What's still open"
  section, replacing the now-resolved "token budget transparency" item.
  Surfaced 2026-05-11 as a consequence of shipping v1.7.

  **Done when:** a spec exists in `docs/plans/` describing the chosen
  coordination mechanism (options to consider: shared budget file with
  file-locking, aggregate cap with per-project allocation, supervisor-
  side claim/release protocol, or explicit operator decision "only one
  SimpleLoop runs concurrently"). No implementation required for this
  item; the decision is the deliverable.

  **Out of scope:** Implementation. The decision needs to happen before
  implementation; this item closes when the spec lands.

  **Done (2026-05-17):** Resolved via the item's own "explicit operator
  decision: only one SimpleLoop runs concurrently" option. Decided in
  the v2 design session after a first-principles parallelism-need
  discussion: the user serialises multi-project work across nights, so
  no concurrent-loop coordination mechanism is needed (and intra-project
  parallelism is Amdahl-bounded on dependency-chain WORKPLANs). Recorded
  in `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`
  (Scope/Out + Decision 3). Shared-ledger + per-project allocation were
  considered and explicitly dropped, not deferred. Supersedes the
  related memory note [[multi-loop-coordination-now-live]].

---

## SimpleLoop v2: Overseer + neutral gate + speed profiles

- [x] Generate and execute the implementation WORKPLAN from
  `docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md`.

  **Why:** The personalcfo dogfood proved SimpleLoop is latency/
  judgment-bound and the supervisor is unaudited until human morning
  review (~47% of spend). The v2 spec defines the Overseer (mechanised
  morning-review), neutral-orchestrator deterministic gate, cheap
  serial levers, and a 4-tier safe-default profile system to push
  time+cost without lowering the quality floor.

  **Trigger:** User design session 2026-05-17 ("create a workplan to
  improve simple loop"); spec landed same day with a post-spec
  validation finding (Overseer needs its own append-only audit log -
  found by simulating it against the finished personalcfo run).

  **Done when:** the spec is human-reviewed (phased-delivery gate),
  then a WORKPLAN is generated from its Acceptance Criteria and
  executed; v1 behaviour remains reproducible via toggles; the replay
  corpus from `docs/loop-economics/raw/2026-05-17-*` passes (Overseer
  catches the Task-5 pattern, zero false positives on clean approvals,
  survives a compressed-context.md case via its own log).

  **Out of scope:** All parallelism (dropped, see item above).
  1h-cache-TTL lever is research-flagged, not committed.

  **WORKPLAN GENERATED 2026-05-18 — execution still pending (box stays
  `[ ]`).** Implementation WORKPLAN at
  `docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md`: 19 tasks / 5 stages,
  full spec-AC traceability table, green-to-green baseline asserted (bats
  94 @ `6479d25`). Build method HYBRID — Stages 1+3 (profile resolver,
  `max` ack-gate) dogfooded; Stages 2/4/5 (neutral-gate refactor,
  Overseer, cache-TTL spike) hand-authored, because the `supervisor.md`
  judgment-only rewrite is `prompts/`-immutable-to-agents and the spec
  Constraint requires it at a quiescent point, not by an agent. `specs.md`
  verify-before-spec'ing run first: all four v2 marker tokens confirmed
  shipped-in-0-files. This box closes only when the build executes and
  its two STAGE GATEs (Task 9 `max` banner, Task 18 Overseer acceptance)
  are human-acked.

  **PROGRESS 2026-05-18:** Stages 1-3 COMPLETE (Tasks 1-9, green-to-
  green; Task 9 STAGE GATE operator-acked). Suite 94→140. **Stage 4
  (Overseer) PAUSED at Task 10** by operator decision: building the
  validation corpus surfaced that the pre-v2 personalcfo supervisor
  emitted free-prose verdicts with no machine-reliable label (a real
  REJECT auto-mislabels APPROVE), and the real series is 18 supervisor
  decisions, not the WORKPLAN's estimated "12". Finding captured:
  `docs/plans/2026-05-18-overseer-corpus-finding.md`. **Open decision
  blocking Tasks 10-18:** real-corpus ground-truth method
  (human-curated manifest [recommended] vs extractable-subset). The
  finding empirically vindicates Stage 2's structured-`VERDICT:` line.

  **DONE 2026-05-18 — v2 WORKPLAN 19/19 COMPLETE (box closed).** The
  paused Stage-4 decision resolved (operator chose propose+ratify; +
  Q2 fallback contract-only/default-OFF; Q3 straight-through). All 19
  tasks shipped green-to-green, suite **94→189**, behind=0. The four
  pillars are live: profile resolver/4-tier system (S1), neutral
  deterministic gate + judgment-only supervisor (S2), `max`
  ack-gated tiered-gate + loud banner (S3, Task 9 operator-acked),
  the Overseer — corpus/dispatch/checks/smoke/escalate-only-fallback/
  severity-containment/calibrated-from-below/acceptance (S4, Task 18
  operator-acked + `corpus_manifest.tsv` ratified). Cache-TTL spike
  (S5): NO-GO, nothing shipped (`docs/plans/2026-05-18-cache-ttl-
  research-spike.md`). Done-when satisfied: spec human-reviewed;
  WORKPLAN generated + executed; v1 quality-floor reproducible via
  the `thorough` no-relaxation preset (Task 3 `compat_floor.bats`);
  the real+synthetic corpus passes via `tools/overseer_acceptance.sh
  OVR-V2-20260518` (zero-FP on the verified-18 real, catches the
  Task-5 pattern + all synthetics incl. compressed-contextmd via
  own-log). Local commits only (v1 no-push); not pushed. Two
  follow-ups remain SEPARATE/open below (loop-economics estimator;
  personalcfo economics appendix) — out of v2 scope, not blocked.

---

## Loop economics estimator + dataset

- [x] Build the calibrated build-economics estimator + standardized
  per-task-cycle dataset specified in
  `docs/plans/2026-05-17-loop-economics-estimator.md`.

  **Why:** Builds are estimated by anecdote; the operator raised the
  personalcfo token cap four times and changed cadence once for lack
  of an up-front prediction. A dataset that grows with every dogfood +
  an estimator turns anecdote into a kickoff-time decision aid
  (nights/tokens/$/risk with honest confidence bands).

  **Trigger:** User request 2026-05-17 ("use both to inform future
  sessions... predict wall clock, token usage, cost, build speed -
  brainstorm it"). Spec + data capture landed same day:
  `docs/plans/2026-05-17-loop-economics-estimator.md`,
  `docs/loop-economics/2026-05-17-personalcfo-capture.md`.

  **Done when:** acceptance criteria in the spec pass (dataset.jsonl
  with ≥2 builds, `bin/simpleloop-estimate.sh` runs with a confidence
  banner, usage-summary ETA extension, `project` tag on usage records,
  all with bats coverage).

  **Out of scope:** auto-applying recommended cap/cadence; ML beyond
  task-type lookup while n is small; per-tick orchestrator alerting.

  **DONE 2026-05-18.** All spec acceptance criteria pass, 5 units
  green-to-green: (1) `project` tag on usage records + absent→"unknown"
  back-compat (`fa876f9`); (2) `docs/loop-economics/{SCHEMA.md,
  dataset.jsonl}` — ≥2 builds, honest `quality` flags, n=2 ASYMMETRIC
  (`654568c`); (3) `bin/simpleloop-estimate.sh` — task-type bucket →
  prior → p50/p90 + risk + loud n=2 confidence banner; advisory-only;
  loud no-data path (`bdf6bdb`); (4) usage-summary `--eta` extension,
  default-off, loud-no-fake (`5ff8a45`); all with bats (suite 192→209).
  Raw snapshot refreshed to final per the runbook step 2 (62
  personalcfo logs + final usage jsonl — perishable preservation, spec
  Constraint). Subagent gathers (personalcfo + voxmachina) were
  read-only; all writes sequential (producer→consumer on dataset.jsonl
  → not subagent-parallel).

  **DEVIATION NOTE 2026-05-18 (`519e1e7`):** the Done-when was written
  against the spec's *acceptance criteria*, which did not enumerate the
  estimator's three Scope-In risk heuristics. The shipped tool carried
  only two (STAGE-GATE, cross-project Cites); the third (a co-located
  `.claude/settings.json` missing a Write/Edit grant → bootstrapping-
  tax multiplier) was Scope-In but unimplemented — a latent gap inside
  a box ticked on its literal AC. Surfaced by the post-economics
  "anything deferred?" audit and closed: missing→+0.5+named-reason,
  present→no-bump, absent→UNKNOWN-not-fabricated (the spec's false-
  precision failure mode). `tests/estimate.bats` 7→10, suite →212.
  Original Done-when preserved as the historical record of intent.

- [x] Author the personalcfo greenfield economics appendix
  (Appendix H in `docs/2026-05-10-autonomous-loops-learnings.md`) +
  distilled DESIGN-PRINCIPLES entries.

  **Why:** The personalcfo run is the cleanest economics dataset
  available (single loop, no concurrency, permission-gap-tax tool
  dogfooded live, a refuted cadence hypothesis with falsifying
  evidence). It must be written up in the same incident→lesson→
  principle structure as the voxmachina Appendix G to be reusable.

  **Trigger:** User request 2026-05-17 ("document this in the same
  way"). Raw data captured at
  `docs/loop-economics/raw/2026-05-17-*`; analysis deferred to run
  terminus by explicit operator sequencing decision (capture-now,
  write-up-post-run).

  **Done when:** Appendix H exists with the per-task empirical table,
  the bootstrapping-tax line item, the confounder timeline, and the
  refuted cadence hypothesis recorded as negative knowledge; ≥1 new
  DESIGN-PRINCIPLES entry cites it. Gated on the personalcfo loop
  reaching its overnight terminus (Task 14 gate or budget halt).

  **DONE 2026-05-18.** Appendix H added to
  `docs/2026-05-10-autonomous-loops-learnings.md` (mirrors Appendix G's
  incident→phase→meta structure): Phase 0 run totals, Phase 1 per-task
  table (steady-state $2.90-$5.45 vs confounded; machine form in
  `dataset.jsonl`), Phase 2 bootstrapping-tax one-off line item,
  Phase 3 confounder timeline (v4 rebase / Task-5 reject / permission
  gauntlet), Phase 4 the **refuted cadence hypothesis as explicit
  NEGATIVE KNOWLEDGE** (falsifying evidence cited), Phase 5 the
  qualitative v2 ground truth (STAGE-GATE bug, loud-failure
  validation, supervisor 1/13 → Overseer replay corpus). 3 distilled
  DESIGN-PRINCIPLES entries added (35 data-quality-carrying priors;
  36 bootstrapping-tax one-off; 37 cadence-not-a-token-lever negative
  knowledge), all citing Appendix H.

  **NEXT ACTION (runbook — do when the trigger fires):**
  1. Trigger check: `grep -m1 '^STATUS:' ~/personalcfo/HANDOFF.md`
     reads `NEEDS_HUMAN`/`COMPLETE`, OR
     `grep -c '^- \[x\]' ~/personalcfo/WORKPLAN.md` == 14.
  2. Refresh the raw snapshot (run is now finished, data final):
     re-copy `~/.simpleloop/usage/2026-05-17.jsonl` (+ any later
     date files) and `~/personalcfo/.simpleloop/log/` into
     `docs/loop-economics/raw/` (the live capture was point-in-time).
  3. Build the per-task table: join `git -C ~/personalcfo log`
     (task↔commit↔timestamp) against the per-tick usage series; carry
     the confounder timeline from
     `docs/loop-economics/2026-05-17-personalcfo-capture.md`.
  4. Write Appendix H in `docs/2026-05-10-autonomous-loops-learnings.md`
     mirroring Appendix G's structure; add ≥1 DESIGN-PRINCIPLES entry;
     port the refuted-cadence finding as negative knowledge.
  5. Seed `docs/loop-economics/dataset.jsonl` with personalcfo's
     per-task rows (first row of the estimator dataset).
  6. Tick this box and the estimator-spec box once the spec's
     acceptance criteria are addressed.

  **TRIGGER FIRED 2026-05-18 — note for the loop-learnings writeup
  (per user instruction this session).** personalcfo reached terminus:
  `STATUS: COMPLETE`, 14/14 (Task 14 human-accepted on substance),
  loop retired (cron removed). The runbook above is now actionable.
  Beyond the economics table, the Appendix-H writeup MUST also capture
  the *qualitative* results from this build, which are unusually rich:
  - **v4 mid-build rebase episode:** a canonical design supersession
    landed at 4/14; the human paused, rebased Tasks 2-5 to v4 while
    the loop ran one in-flight tick (cron-pause ≠ quiescent), cost
    ~4 task-cycles of rework. The "detect-design-drift-late =
    compounding rework" lesson.
  - **STAGE-GATE-bundling bug** ([[stage-gate-no-coder-deliverables]];
    WORKPLAN template now has a 4th sub-rule).
  - **Loud-failure discipline validated** incidentally (no-config /
    no-booky / bad-arg all failed loud + hinted, never a silent wrong
    number) — strong positive evidence for the deterministic-source-
    of-truth design.
  - **Supervisor reliability:** 1 reject in 13 (Task 5 contract-leak,
    correctly caught, resolved on retry, breaker did not fire) — feeds
    the v2 Overseer's calibration baseline.
  - **Final economics:** $54.65, 4.12M/5.0M quota, 37 ticks, 13 tasks
    + the rebase tax; 5 reactive cap raises + 1 cadence change (the
    friction the loop-economics estimator + v2 profiles target).
  - This run is also the v2 Overseer's replay-corpus ground truth
    (links to `2026-05-17-simpleloop-v2-overseer-and-profiles.md`).

---

## WORKPLAN-authoring discipline

### Propagate "no coder deliverables inside a STAGE GATE" from the template into the workplan-generation skill

- [x] Teach the `workplan-generation` skill to enforce the gate-purity
  invariant the WORKPLAN template already states in prose, so a
  spec-generated WORKPLAN structurally cannot ship a STAGE GATE that
  depends on an artifact no coder task builds.

  **Why:** A STAGE GATE task's text is human-ack verbs only
  (confirm/review/ack). The coder prompt makes the coder *refuse to
  act* on a gate: it detects the gate, sets `STATUS: NEEDS_HUMAN`, and
  exits without doing work. Therefore any artifact named only in a
  gate's Done-when/criteria - an acceptance script, a fixture, a
  `make smoke` recipe - is built by *nobody*. The gate becomes
  unrunnable and acceptance silently falls back to manual. The
  prevention rule already exists in two places, but both only protect
  *hand-authored or template-copied* plans:
  (1) `templates/WORKPLAN.md` lines 59-70, the 4th stage-gate sub-rule
  ("No coder deliverables inside a gate"), personalcfo Task 14 origin;
  (2) memory note [[stage-gate-no-coder-deliverables]].
  The `workplan-generation` skill - the path that *generates*
  WORKPLANs from specs - has **no such validation** (confirmed
  2026-05-18: its Stage Gates section covers placement/scaling only;
  `grep -i 'coder deliverable'` over the SKILL.md returns nothing). So
  the next spec-driven build can reintroduce the exact bug. The
  template is a convention; the skill is the enforcement point and is
  the actual leak. Deployment subtlety the resolver MUST respect: the
  canonical skill lives at
  `ai-coding-standards/project-template/.claude/skills/workplan-generation/SKILL.md`;
  `simpleloop/.claude/skills/workplan-generation/SKILL.md` is a
  byte-identical *propagated copy* (verified `diff -q` clean). Fixing
  only the deployed copy is overwritten on the next project-template
  propagation - the fix must land in the ai-coding-standards source,
  then re-propagate.

  **Trigger:** personalcfo Task 14, 2026-05-18. The v4 WORKPLAN's
  Task 14 STAGE GATE Done-when required
  `tools/acceptance_smoke.sh PCFO-V4-20260517` to print
  `ACCEPTANCE PCFO-V4-20260517 OK`; no preceding coder task built that
  script; the coder correctly never acted on the gate; acceptance fell
  back to manual substance-checking by the human (recorded in
  personalcfo `WORKPLAN.md` Task 14 deviation note + `HANDOFF.md`
  "Notes for next agent"). Already surfaced as a passing qualitative
  bullet in this file's "personalcfo greenfield economics appendix"
  item ("STAGE-GATE-bundling bug" line) and captured in memory
  [[stage-gate-no-coder-deliverables]]. This entry promotes it from
  *mention* to *resolvable work item* because the root-cause fix (skill
  enforcement, not just template prose) is still undone.

  **Done when:**
  - `ai-coding-standards/project-template/.claude/skills/workplan-generation/SKILL.md`
    Stage Gates section documents the gate-purity invariant, mirroring
    `simpleloop/templates/WORKPLAN.md` lines 59-70: gate text is human
    verbs only; any evidence artifact a gate depends on is its own
    *preceding* non-gate coder task.
  - The skill performs a generation-time check: for every `STAGE GATE`
    task, if its criteria reference a file/script/fixture/recipe path,
    a preceding non-gate task in the WORKPLAN must be the one that
    produces that path. If not, the skill **refuses to emit the
    WORKPLAN** with an actionable message naming the offending gate and
    the unbuilt artifact (loud failure by default - same posture as the
    skill's existing spec-completeness refusals; a silently-emitted bad
    WORKPLAN is the failure mode this whole item exists to kill).
  - Propagated to deployed copies (re-run setup.sh / project-template
    propagation) so `diff -q` of source vs
    `simpleloop/.claude/skills/workplan-generation/SKILL.md` stays clean
    *and* both now contain the rule.
  - A regression artefact exists: a fixture WORKPLAN with a
    gate-bundled deliverable that the skill's check rejects, or a
    greppable assertion, so the guard does not silently rot.

  **Out of scope:** Re-litigating or moving the template rule (it is
  correct and remains the human-authored canonical statement -
  the skill check enforces it, does not replace it); retrofitting
  already-shipped WORKPLANs; building a standalone WORKPLAN-linter
  binary (the validation belongs inside the skill's generation flow,
  not a separate tool, unless a later item justifies extraction).

  **Done (2026-05-18):** All four Done-when criteria met.
  (1) Canonical source
  `ai-coding-standards/project-template/.claude/skills/workplan-generation/SKILL.md`
  now carries the gate-purity invariant in its Stage Gates section
  (mirrors `templates/WORKPLAN.md` lines 59-70) + a new
  `## Gate-Purity Check (refuse-to-emit gate)` section + an
  anti-pattern bullet. (2) The check refuses to emit with an actionable
  message naming the offending gate + unbuilt artifact, same posture as
  the skill's existing Input-Validation "stop." refusals; it includes a
  **pre-existing-path branch** so a gate legitimately referencing an
  already-existing repo file (e.g. "human confirms `README.md`
  documents X") does not false-positive - the check targets only
  WORKPLAN-introduced deliverables. (3) Propagated via the prescribed
  mechanism (`ai-coding-standards/setup.sh ~/simpleloop`); `diff -q`
  source vs deployed is clean and both carry the rule. (4) Regression
  artefact `tests/skill_gate_purity.bats` (4 @tests, suite 94 -> 98
  green) asserts the rule's presence in the in-repo deployed copy
  (portable; the path the skill actually loads from) plus a skip-if-
  absent cross-repo diff-clean check (propagation-rot detector);
  discrimination proven (signature strings absent at git HEAD, present
  now).

  Note: `setup.sh` (sync-everything by design) also converged two other
  template-managed concerns that simpleloop was stale on - the
  `.claude/rules/` set (added `integration-smoke.md`,
  `proposal-content-discipline.md`; simpleloop now carries exactly the
  template's intended 5-rule set) and an additive+sorted
  `.claude/settings.json` (added `make`/`mypy`/`pip*`/`uv`/venv-bin
  Bash grants; nothing removed - an earlier "regression" read was a
  sorted-array-diff false alarm, corrected on inspection). Operator
  confirmed these are wanted convergence, not collateral.

---

## CLAUDE.md token-budget remediation

### Extract v1.7 Key-Patterns walls + long Things-to-Watch into docs/REFERENCE-GOTCHAS.md

- [x] Move the three verbose v1.7 Key-Patterns paragraphs (per-mode
  model selection / context.md truncation / daily token budget) and
  the longest "Things to Watch Out For" entries into a new
  `docs/REFERENCE-GOTCHAS.md`, leaving one-line pointers in CLAUDE.md.

  **Why:** CLAUDE.md is ~3050 tokens against a stated 2000 budget.
  `.claude/rules/claude-md-discipline.md` is explicit: every token is
  loaded into every conversation, costs money, dilutes attention;
  reference gotchas for specific subsystems belong in
  `docs/REFERENCE-GOTCHAS.md`, not the always-loaded file. The overage
  is pre-existing debt (predates v2 — the budget header lied at
  "~1900" while the file was ~2970), not v2-introduced; the v2
  phase-completion did the rule-prescribed history extraction
  (→ `docs/HISTORY.md`) but the pattern-wall bloat remains.

  **Trigger:** 2026-05-18 v2 docs sync. Recomputing CLAUDE.md size
  during the "update all relevant docs" step exposed the budget header
  as inaccurate and the file ~50% over budget. The REFERENCE-GOTCHAS
  extraction was deliberately NOT bundled into the v2-completion+push
  commit (a ~600-token content migration of v1.7 internals is
  unrelated scope; the deployment rule warns against unintended scope
  in a deploy commit).

  **Done when:** CLAUDE.md ≤ ~2000 tokens with an accurate budget
  header; `docs/REFERENCE-GOTCHAS.md` holds the extracted detail with
  pointers from CLAUDE.md; no information lost (diff-audit the moved
  prose); bats suite still green (CLAUDE.md prose is untested, so the
  guard is a careful read).

  **Out of scope:** rewriting the patterns' content; touching the
  Design Philosophy / Security Boundaries / Git Conventions sections
  (those are appropriately always-loaded).

  **Done (2026-06-17, via the `claude-md-slim` skill):** New
  `docs/REFERENCE-GOTCHAS.md` (121 lines) holds, verbatim, the three
  v1.7 mechanism walls + the full D20 citation-rot detail + the four
  long trap essays (stage-gate identity-matching, supervisor
  confabulation, `LOG_FILE` second-resolution collision, `set -euo
  pipefail` grep-in-substitution). CLAUDE.md replaced them with
  one-line pointers that retain the everyday "what" (env-var names +
  defaults inline) and route the "why/repro" to the new doc; also
  dropped 4 niche v2-S4 Overseer-internal rows from Key Files behind a
  single pointer to the v2 WORKPLAN. Design Philosophy / Security
  Boundaries / Git Conventions untouched (Out-of-scope honoured).
  No-info-loss verified by whitespace-collapsed substring audit (all
  moved keywords present in the new doc, absent from CLAUDE.md). Size:
  179→172 lines, 2469→1918 words, ~3450→~2700 tokens (words×1.4, ~22%
  cut). bats unaffected (no code touched).

  **DEVIATION NOTE (2026-06-17):** the literal Done-when said "CLAUDE.md
  ≤ ~2000 tokens". The operator decided this session to **re-baseline
  the budget small→medium (4000)** rather than cut to 2000, on the
  grounds that v2's scope (four pillars + economics) makes "medium" the
  honest tier. Final ~2700 is comfortably under the 4000 medium ceiling
  (and just above the skill's ~2500 aggressive-medium target). The
  original ≤2000 text is preserved as the historical record of intent
  per `.claude/rules/specs.md`; the accurate budget header now reads
  "budget: 4000 medium".

---

## Design-principles registry divergence

### Reconcile the two principle registries (DESIGN-PRINCIPLES.md vs learnings Appendix C)

- [x] Decide on ONE canonical principle registry and reconcile the
  divergence between `docs/DESIGN-PRINCIPLES.md` (now 37, seven
  clusters, the condensed card CLAUDE.md points at) and
  `docs/2026-05-10-autonomous-loops-learnings.md` Appendix C (34, six
  clusters, "as of 2026-05-11").

  **Why:** Two registries with the same numbering scheme that disagree
  on the count/clusters will keep drifting and confuse future agents
  about which is authoritative. Pre-existing (29-vs-34 before v8), now
  37-vs-34. CLAUDE.md key-files points at DESIGN-PRINCIPLES.md, so it
  is the natural canonical; Appendix C should either become a pointer
  or be explicitly frozen as a dated historical snapshot.

  **Trigger:** 2026-05-18 stale-doc audit during the post-economics
  cleanup. Adding DESIGN-PRINCIPLES 35-37 (v8) surfaced that
  CLAUDE.md said "29 / pending" (fixed) and the DESIGN-PRINCIPLES.md
  header said "34 / six" (fixed) — and that Appendix C is a separate
  registry that was NOT updated (deliberately not silently re-synced;
  scope discipline). DESIGN-PRINCIPLES.md now carries a registry-note
  pointing here.

  **Done when:** one registry is declared canonical; the other points
  to it or is explicitly frozen with a dated banner; CLAUDE.md key-
  files reflects the decision; no count claim disagrees with reality.

  **Out of scope:** rewriting principle content; renumbering (numbers
  are load-bearing for cross-references).

  **Done (2026-06-17):** `docs/DESIGN-PRINCIPLES.md` declared THE
  canonical registry (its registry-note updated from "pending tracker
  item" to "decided 2026-06-17"). Appendix C in
  `docs/2026-05-10-autonomous-loops-learnings.md` given a `> FROZEN
  SNAPSHOT (as of 2026-05-11) - not maintained` banner pointing at the
  canonical card; its 34/six counts preserved as historical record
  (not reconciled upward, per the Out-of-scope no-renumber rule).
  CLAUDE.md key-files entry now reads "Canonical principle registry ...
  learnings Appendix C is a frozen 2026-05-11 snapshot". All four
  Done-when criteria met: one canonical declared; the other explicitly
  frozen with a dated banner; CLAUDE.md reflects the decision; no count
  claim disagrees with reality (37/seven canonical, 34/six labelled
  historical). Freeze-with-banner chosen over convert-to-pointer to
  preserve the learnings essay's dated-appendix coherence (Appendix C
  is "principles as distilled at that run's date"). Docs-only; bats
  suite unaffected.

---

## How to add an entry to this file

1. State the work as a `- [ ]` checkbox bullet with a clear title.
2. **Why:** one paragraph. What problem does this solve? Why isn't the
   current state acceptable in the long run?
3. **Trigger:** the specific incident, chat reference, commit, log file,
   or observation that produced the idea. If you can't cite the
   trigger, this idea hasn't earned a place here yet.
4. **Done when:** verifiable acceptance criteria, ideally
   greppable/runnable.
5. **Out of scope (optional):** explicit non-deliverables to prevent
   scope creep when the work is picked up later.
