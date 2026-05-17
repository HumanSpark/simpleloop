# Loop economics estimator + dataset - Spec

**Date:** 2026-05-17
**Project:** simpleloop

**Why:** Autonomous-loop builds are currently estimated by anecdote
("voxmachina cost ~$36"). With two datasets (voxmachina dogfood,
personalcfo greenfield) the project can turn anecdote into a calibrated
estimator that, given a WORKPLAN, predicts wall-clock, token usage,
$ cost, and the dominant risk factor with explicit confidence bands -
so scope, cadence, and the daily token cap are decided once at kickoff
instead of via repeated mid-run interventions.

**Trigger:** User request 2026-05-17 ("use both to inform future
sessions, help predict wall clock time, token usage, token cost,
token usage rate and predicted build speed - brainstorm it") following
the personalcfo build, during which the operator raised the token cap
four times (500k→1.5M→2M→3.5M) and changed cadence once for lack of an
up-front estimate. Capture: `docs/loop-economics/2026-05-17-personalcfo-capture.md`.

## Goal

A repeatable economics model for SimpleLoop builds: a standardized
per-task-cycle dataset that grows with every dogfood, an estimator that
predicts a new build's nights/tokens/$/risk from that dataset, and a
live burn-down/ETA view. The model must report its own confidence
honestly (n=2 is a weak prior; say so) and must encode the empirically
refuted hypotheses as negative knowledge so they are not re-proposed.

## Scope

**In:**
- Per-task-cycle dataset schema + a `project` tag added to
  `~/.simpleloop/usage/*.jsonl` records (removes the global-log
  attribution-by-inference caveat).
- `bin/simpleloop-estimate.sh WORKPLAN.md` — task-type bucketing →
  prior lookup → predicted {nights, quota_tokens, $, p50/p90} + the
  dominant risk multiplier, with a printed confidence/sample-size banner.
- Live ETA extension to `bin/simpleloop-usage-summary.sh` (prior +
  tonight's observed cycles → projected completion ± band).
- Risk-flag heuristics (settings.json allow-list completeness →
  bootstrapping-tax multiplier; STAGE GATE count → human-wait stalls;
  cross-project Cites: → escalation risk).
- The post-run personalcfo economics appendix (Appendix H in
  `docs/2026-05-10-autonomous-loops-learnings.md`) + distilled
  DESIGN-PRINCIPLES entries — authored at run terminus.

**Out:**
- Auto-applying the recommended cap/cadence (advisory only; operator
  still decides — consistent with the supervisor-cannot-mark-own-
  homework discipline).
- ML/regression beyond simple task-type lookup + bands until n is
  large enough to justify it (currently n=2; false precision is the
  failure mode to avoid).
- Per-tick orchestrator alerting on p90 cost overruns (noted as a
  future extension, not v1).

## Decisions Made

1. **Unit = the task-cycle**, bucketed by task *type* (skeleton /
   models / loaders / adapter / rules / tools / CLI / gate), not task
   count - task heterogeneity is the largest source of variance.
2. **Bootstrapping tax is a separate one-off line item**, never
   amortised into marginal task cost (personalcfo: tick 1-2 + ~2h
   out-of-loop human gap; voxmachina mid-build: ~0).
3. **Cron cadence is modelled as wall-clock/latency only, NOT a token
   lever.** The personalcfo capture falsified the "tighter cadence →
   cheaper" hypothesis: cache_read is intra-invocation and
   cadence-independent (first-ever tick already 0.95 hit ratio; 2h-gap
   tick also 0.95). Recorded as negative knowledge.
4. **Predict "time to first human gate" separately from "time to
   done."** Operators care about *when it needs me* distinctly from
   *when it's finished*; wall-clock is bimodal (active build vs
   parked-at-NEEDS_HUMAN).
5. **Confidence is reported, not hidden.** Estimator prints n (builds
   informing the prior) and which archetype it extrapolates from.

   *Safe-default review (new defaults introduced):*
   - `estimator low-n behaviour {default = wide-band + "n=2 weak
     prior" banner}`. Worst silent failure: a false-precise ETA from
     n=2 that an operator trusts to set a cap, then silently
     overspends a weekly quota. Why safe: the default degrades to a
     loud "low confidence, wide band" statement, not a confident
     number. Escape hatch: the printed sample-size banner; the band
     widths. Disposition: default stands (loud, not silent).
   - `usage-record project tag {default = "unknown" when absent}`.
     Worst silent failure: one project's spend mis-attributed to
     another → poisoned priors for years. Why safe: absent tag maps to
     "unknown" and is excluded from per-project priors, never
     inferred. Escape hatch: the tag is additive and present on all
     new records; old records visibly "unknown". Disposition: stands.

## Constraints

- Bash-only at runtime (D4); the estimator and summary extension are
  bash + awk, no jq, consistent with the existing tool family.
- Dataset is append-only JSONL under `docs/loop-economics/`; raw
  per-build snapshots preserved (perishable: v1.7 context truncation +
  second-resolution log naming degrade reconstruction over time).
- The estimator is advisory; it never gates or halts the loop.

## Prior Art

- `bin/simpleloop-usage-summary.sh`: the awk-parser convention the
  estimator and ETA view follow.
- `bin/simpleloop-permission-gap-tax.sh`: inferred-from-absence +
  loud-uncertainty pattern; bootstrapping-tax risk flag reuses it.
- `docs/2026-05-10-autonomous-loops-learnings.md` Appendix G: the
  writeup structure the personalcfo appendix mirrors.

## Dependencies

**Internal:**
- `~/.simpleloop/usage/*.jsonl`: per-tick token records (schema known:
  ts, mode, model_family, input/cache_creation/cache_read/output,
  quota_tokens, cache_hit_ratio, total_cost_usd, is_regrounding,
  exit_code).
- `docs/loop-economics/raw/`: captured raw datasets (voxmachina to be
  back-captured from its logs/Appendix G; personalcfo captured today).

**External:** none (intentionally; runtime stays dependency-free).

## Acceptance Criteria

- `docs/loop-economics/dataset.jsonl` exists with ≥2 builds' per-task
  rows conforming to the documented schema.
- `bin/simpleloop-estimate.sh templates/WORKPLAN.md` runs, prints
  predicted nights/tokens/$/risk and a sample-size confidence banner,
  exits 0; bats coverage for the bucketer + a no-data path.
- Usage-summary ETA extension: given a partial day, prints a projected
  completion time + band; bats coverage.
- Usage records carry a `project` field; back-compat (absent→"unknown")
  covered by a test.
- Post-run: Appendix H in the learnings doc + DESIGN-PRINCIPLES entries
  citing the personalcfo dataset, including the refuted cadence
  hypothesis as negative knowledge.

## Open Questions

(None blocking. The post-run appendix is gated on the personalcfo run
reaching its overnight terminus - a sequencing dependency, not an
unresolved design question.)
