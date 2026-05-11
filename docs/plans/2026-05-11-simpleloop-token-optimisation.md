# SimpleLoop Token Optimisation - Spec

**Date:** 2026-05-11
**Project:** simpleloop

**Why:** Voxmachina dogfood session burned through the user's weekly Claude Max 20 API budget at an unsustainable rate (89% used by 10:15 IST after one day of ~5-min-cadence loop running). The loop's structural design currently treats tokens as free; making it token-aware is necessary before resuming dogfood on longer projects.

**Trigger:** User message 2026-05-11 ~10:15 IST flagging the 89% weekly budget situation. The voxmachina loop has been paused (cron entries removed) pending these adjustments.

## Goal

Add three token-awareness mechanisms to SimpleLoop so it self-throttles, uses cheaper models where quality permits, and surfaces cumulative spend. The loop must run safely on a constrained weekly budget without requiring the user to manually monitor consumption.

## Scope

**In:**
- Context.md truncation/archiving so per-tick input size stays bounded.
- Per-mode model selection (coder vs supervisor vs regrounding can use different models).
- Token usage logging per tick and optional daily-budget halt.

**Out:**
- Anthropic billing API integration (Claude Max plans don't expose granular per-key spend via API).
- Cross-session learning ("this kind of task usually costs N tokens").
- Cost prediction before dispatch.
- ChatGPT/Codex integration as an alternative dispatch path.

## Decisions Made

(Open - this section gets filled in during the design discussion the spec is captured for. Below are the options on the table as of 2026-05-11 10:30 IST.)

### 1. Context.md truncation

**Mechanism options:**
- **(a) Size-triggered, orchestrator-side.** Startup tick checks `wc` count. If over threshold, move all but the last N entries to `context-archive-YYYY-MM-DD.md`. Replace with a one-line pointer. Fully automatic, no LLM cost.
- **(b) Time-triggered.** Anything older than X days gets archived on startup. Predictable but doesn't react to bursty growth.
- **(c) Supervisor-summarised on regrounding.** Every 10 supervisor ticks, the supervisor writes a one-paragraph cumulative summary and the orchestrator archives the originals. Highest quality, costs LLM tokens.

**CC recommends (a).** Cheapest, deterministic, easy to test. Threshold and retain-count both env-configurable.

**Open questions:**
- Trigger: line count, char count, or token estimate (`wc -w` × ~1.3)?
- Retain count: last 30 entries (matches D19 regrounding's read window) or last N days?
- Archive granularity: one big archive file per truncation event, or daily files?
- Where does the archived content live - same dir or `.simpleloop/context-archive/`?

### 2. Per-mode model selection

**Current:** Single `SIMPLELOOP_MODEL` env var, default `claude-opus-4-7`. Both modes (coder + supervisor) run the same model.

**Proposed:** Three env vars with defaults:

```
SIMPLELOOP_MODEL_CODER=claude-haiku-4-5-20251001
SIMPLELOOP_MODEL_SUPERVISOR=claude-sonnet-4-6
SIMPLELOOP_MODEL_REGROUNDING=claude-opus-4-7
```

Rationale:
- **Coder:** mechanical file-writing, well-bounded tasks → Haiku is sufficient. ~10x cheaper than Opus.
- **Supervisor:** judgement on commits, citation discipline, scope decisions → Sonnet handles this well. ~3x cheaper than Opus.
- **Regrounding:** deep cumulative trajectory review, drift detection → Opus earns its cost here (every 10 ticks only).

**Open questions:**
- Are these defaults the right cost/quality split, or push Coder to Sonnet for more reliability?
- Should defaults live in `templates/settings-patch.json` (per-project override) or in `bin/simpleloop-run.sh` (hardcoded defaults, env-overridable)?
- How does the orchestrator detect "regrounding tick" before dispatch to pick the right model? (Currently the regrounding flag is appended to the user message inside the tick; model selection happens at invocation. Need to move the regrounding-counter check earlier.)
- Backwards compat: keep `SIMPLELOOP_MODEL` as a fallback for projects that haven't been updated?

### 3. Token awareness / budget enforcement

**Mechanism options:**
- **(a) Log only.** Parse `usage` from each tick's claude output, append to `.simpleloop/usage/YYYY-MM-DD.jsonl`. No enforcement, just visibility.
- **(b) Daily budget cap.** Env var `SIMPLELOOP_DAILY_TOKEN_BUDGET=1000000`. Before dispatch, sum today's usage log; halt if exceeded. Halt is `STATUS: NEEDS_HUMAN` with the cost summary in HANDOFF.
- **(c) Weekly budget cap.** Same but rolling 7-day window.

**CC recommends (a) + (b).** Logging is cheap and informative. Daily cap is the hard guard against bursty over-spend.

**Open questions:**
- Where does Claude CLI emit token counts when invoked via `--print`? Need to verify the parse path (stderr line? JSON output? `--debug-to-stderr`?). I'd check before designing the parser.
- Default budget: 1M tokens/day, or higher/lower? What fraction of a Max 20 weekly cap is "safe overnight burn"?
- Halt action: just `NEEDS_HUMAN`, or also email/notify?
- Should the budget itself live in `.simpleloop/budget.toml` (project-scoped) or env-only?

## Constraints

- **Backwards compat for existing installs.** Setup.sh `--migrate` flag must continue to work on projects that don't have the new env vars set. Sensible defaults required for every new knob.
- **No LLM in the orchestrator.** Truncation logic must be bash + standard tools (`wc`, `sed`, `awk`, `tail`, `head`, `jq` at install time only per D15). No invoking `claude` from within `simpleloop-run.sh` outside the existing supervisor/coder dispatch.
- **Test coverage.** Bats suite must cover the new mechanisms - currently 58 tests; estimate +12-20 new tests.
- **Idempotency.** Truncation must be safe to re-run (e.g., if marker file gets deleted). Model selection must work whether env var is set or not.

## How It Will Be Built

To be decided after the open questions above are resolved. Rough plan:

1. **Phase 1: Per-mode model selection.** ~1 hour. Smallest, no new state files. Env-var-driven dispatch. Add to setup.sh templating + bats tests.
2. **Phase 2: Context.md truncation.** ~1.5 hours. Entry-boundary detection, archive file format, idempotent on re-run. Bats tests for archive-and-resume.
3. **Phase 3: Token awareness.** ~2-3 hours. Research Claude CLI usage output first, then parser + log + budget check + halt logic + bats coverage.

Total: ~5 hours of careful implementation. Recommended sequencing: Phase 1 alone could go in a single bats-tested commit; phases 2 and 3 are larger.

## Current State (context for the next session)

- **Voxmachina simpleloop:** PAUSED. Cron entries removed at ~10:15 IST 2026-05-11. Workplan at 39/74 = 52.7% complete. STATUS=BLOCKED on Task 38's closure approval. Resume requires re-adding cron + new env vars set per this spec's outcome.
- **Token budget:** 89% of Claude Max 20 weekly used as of 2026-05-11 10:15 IST. ~11% remaining for the rest of the week.
- **Other today's commits to simpleloop main (not yet pushed):**
  - `ce5f3ba` chore: drop in-content version metadata from autonomous-loops-learnings
  - `323b107` docs: catch up autonomous-loops-learnings (clustering + principles 26-29 + Appendices E/F)
  - `54de700` docs: add DESIGN-PRINCIPLES.md
  - This spec itself will be the next commit.
- **Voxmachina state:** Working tree has uncommitted edits the user owns (mail_sender env rename, pyproject.toml integration marker, settings.json, gitignore, HANDOFF.md, context.md). Local commit `a92fedc` is the most recent loop work (Task 39 lookup_contact). Three new commits today by human: `d5cb93e` (Task 34 amendment ratification), prompts/ tracked. The Stage 6 smoke scenario lives at `tests/scenarios/stage6_smoke_receptionist.toml` as a deliberately-failing regression substrate.
- **ai-coding-standards:** integration-smoke.md + proposal-content-discipline.md pushed to github.com at commit `d78169d`. github-mirror remote removed.
- **Alchemy:** autonomous-loops-learnings v3/v4/v5/v6 all present as versioned snapshots; in-content versioning was stripped from the git canonical copy this morning (the Alchemy files retain their v3-v6 filename suffixes for historical reference).

## Notes for whoever picks this up after compaction

1. Read this spec end-to-end.
2. Resolve the open questions in each of the three sections (the user wants to discuss before implementation).
3. Once decisions are made, draft a WORKPLAN.md following the SimpleLoop pattern (atomic tasks with verifiable Done-whens) and proceed with phased implementation.
4. The voxmachina loop is paused but ready to resume; the test of these adjustments is whether voxmachina can finish its remaining 47% on substantially less token spend than the first 53%.
