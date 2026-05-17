# Loop economics — personalcfo greenfield build, capture 2026-05-17

Point-in-time data capture (snapshot taken ~18:45 IST, run still live).
Raw artefacts in `raw/`: `2026-05-17-usage.jsonl` (global usage log,
9 records), `2026-05-17-personalcfo-ticklogs/` (17 tick logs, 76K).
This is the input dataset for the post-run economics appendix; analysis
proper is authored at the run's overnight terminus per the spec
`docs/plans/2026-05-17-loop-economics-estimator.md`.

## Dataset cleanliness (read before trusting these numbers)

`~/.simpleloop/usage/*.jsonl` is GLOBAL (no `project` field). Evidence
this day's file is effectively clean personalcfo-only:

- 0 `voxmachina` string references.
- Earliest record `14:49:48`, ≥ personalcfo's first tick (`14:45:01`).
- Only 9 records total — inconsistent with voxmachina's `*/5` cadence
  having run all day (that would be ~100+ records); voxmachina was
  stopped this session before it logged billable ticks today.
- Modes are only `coding-agent`/`supervisor`, matching personalcfo's
  two modes.

Residual caveat: cleanliness is *inferred*, not field-enforced. The
spec proposes adding a `project` tag to usage records to remove this
inference for future builds.

## Confounder timeline (the build was NOT a clean uninterrupted run)

The economics are uninterpretable without the operator interventions:

| ~Time | Event | Confounder class |
|------|-------|------------------|
| ~14:35 | Install (`*/15`, cap=500k default) | baseline |
| 14:45 | Tick 1: coder hits `Write` permission gap → escalate | bootstrapping tax |
| 14:49–15:04 | Escalation tick + supervisor review | bootstrapping tax |
| 15:04→17:03 | ~2h gap: escalation awaited human fix (out-of-loop) | **wall-clock ≠ build time** |
| 17:03 | Human permission fix + baseline commit `22873dc` | real build start |
| 17:16 | Task 1 `68fdae3` | — |
| 17:50 | Task 2 `31bb5cd` | — |
| ~18:00 | Cap 500k→1.5M→2M | budget knob |
| 18:22 | Task 3 `8a01791` | — |
| ~18:25 | Cap →3.5M; cadence `*/15`→`*/10` | budget + cadence knob |
| 18:44 | Task 4 `55e7322` | — |

Net: ~4 task-cycles of real build (Tasks 1-4) in ~1h40m of *active*
build wall-clock (17:03→18:44), wrapped in ~2.5h of bootstrapping +
out-of-loop human latency. The bootstrapping tax (~tick 1-2 + 2h human
gap) must be reported as a separate one-off line item, not amortised
into per-task cost.

## Headline finding: cron cadence does NOT reduce token cost (hypothesis refuted)

A brainstormed hypothesis this session held that a sub-5-min cron
cadence would keep the Anthropic prompt cache warm *between ticks* and
make each task-cycle "dramatically cheaper". **The captured per-tick
series falsifies this.**

| ts | mode | quota | cache_read | hit_ratio | inter-tick gap |
|----|------|------:|-----------:|----------:|----------------|
| 14:49:48 | coding | 81451 | 1,159,861 | 0.947 | **first tick — no prior cache possible** |
| 15:04:01 | super | 99377 | 642,016 | 0.886 | 15 min |
| 17:17:07 | coding | 59232 | 1,014,184 | 0.950 | **~2h gap** |
| 17:32:04 | super | 148946 | 459,792 | 0.766 | 15 min |
| 17:50:48 | coding | 87744 | 1,144,348 | 0.945 | 19 min |
| 18:02:14 | super | 75353 | 728,127 | 0.917 | 11 min |
| 18:22:53 | coding | 134549 | 3,158,945 | 0.970 | 20 min |
| 18:34:09 | super | 106369 | 1,229,631 | 0.934 | 11 min |
| 18:44:22 | coding | 87791 | 2,571,289 | 0.972 | 10 min |

The decisive rows:

- The **first personalcfo tick ever** (14:49) has a 0.947 cache-hit
  ratio with zero possibility of inheriting cache from a prior tick.
- The tick after a **~2-hour gap** (17:17) has a 0.950 ratio — *higher*
  than the 15-min-gap supervisor ticks.

If inter-tick cache survival drove cache_read, the 2h-gap tick would be
cold (low ratio). It is not. Conclusion: **cache_read is dominated by
*intra-invocation* reuse** — a single coding/supervisor tick runs many
internal agentic turns (read → edit → test → commit), each re-reading
the large cached context within one multi-minute claude call, all well
inside the cache TTL regardless of when the next cron tick fires.
Cron cadence is therefore a **wall-clock/latency lever only, with no
measurable effect on quota_tokens**. quota variance (59k–149k) tracks
*work size and review depth*, not the clock (e.g. the 148k supervisor
tick at 17:32 has the lowest hit ratio 0.766 — heavy new content to
evaluate, not a cadence artefact).

This refuted hypothesis is recorded so no future session re-proposes
it. A negative result is institutional memory: do not tighten cron
cadence expecting a token saving — there is none to harvest.
