# loop-economics dataset schema

`dataset.jsonl` — one JSON object per line, append-only. Consumed by
`bin/simpleloop-estimate.sh` (task-type prior lookup) and the
usage-summary ETA view. Grows one block per dogfooded build.

Spec: `docs/plans/2026-05-17-loop-economics-estimator.md`.
Unit = the **task-cycle, bucketed by task type** (Decision 1).
Bootstrapping tax is a **separate one-off line item**, never
amortised into marginal task cost (Decision 2). Cron cadence is
modelled as wall-clock/latency only, **never a token lever**
(Decision 3 — refuted hypothesis, negative knowledge).

## Fields

| field | type | meaning |
|---|---|---|
| `build` | string | dogfood build id (`personalcfo`, `voxmachina`) |
| `kind` | enum | `task` (a task-cycle) \| `bootstrap` (one-off setup tax) \| `run` (coarse run/phase-level when per-task is unrecoverable) |
| `task_type` | enum\|null | `skeleton\|models\|loaders\|adapter\|rules\|tools\|storage\|cli\|gate\|smoke` — the bucket the estimator keys on; null for `bootstrap`/`run` |
| `task_ref` | string\|null | e.g. `Task 5`, or a phase label for `run` rows |
| `ticks` / `coder_ticks` / `supervisor_ticks` | int\|null | tick counts (billable, claude-invoking) |
| `quota_tokens` | int\|null | input+cache_creation+output; null = unrecoverable |
| `cost_usd` | number\|null | in-loop USD; null = unrecoverable |
| `wall_clock_min` | int\|null | wall-clock minutes for the cycle |
| `quality` | enum | `per-task-verified` \| `run-level-narrative` \| `inferred` \| `unrecoverable-pre-v1.7` — **honest data-quality flag; the estimator weights/excludes by this and reports n + asymmetry, never hides it (Decision 5)** |
| `notes` | string | confounders (rebase tax, reject+retry, permission gauntlet, …) |

## Provenance & honest caveats

- **personalcfo**: per-task-verified from the live `~/personalcfo/.simpleloop/log`
  series + git (subagent gather 2026-05-18; figures corroborate the
  independently-recorded `$54.65 / 4.12M / 37 ticks`). Tasks 2-4 are
  collapsed (the v4 mid-build rebase redid them) → one combined row,
  `quality:per-task-verified` with a rebase note. Tasks 11-13 token
  data is `inferred` (point-in-time snapshot ended before them;
  supervisor-only, ≈0).
- **voxmachina**: ASYMMETRIC. May-10 pre-v1.7 portion has NO per-tick
  token logging (the feature did not exist) → `run`/`unrecoverable-pre-v1.7`,
  cost narrative-inferred (~$25-30). May-11 post-v1.7 portion is
  token-verified at run grain (51 ticks, $63.55, 4.6M) but per-task
  bucketing is not cleanly recoverable → `run`/`run-level-narrative`.
  **n=2 is a weak, ASYMMETRIC prior; do not manufacture per-task
  voxmachina rows — false precision is the failure mode the spec
  names.**
