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

Resolved 2026-05-11 11:00 IST after one round of design discussion. The
open questions captured below the resolutions are kept for audit trail.

### 1. Context.md truncation - RESOLVED

- **Mechanism:** size-triggered, orchestrator-side. Pre-dispatch check
  on every tick; if `context.md` exceeds threshold, archive older
  portion before invoking claude.
- **Threshold:** `SIMPLELOOP_CONTEXT_MAX_CHARS=40000` (~10-12k tokens).
- **Boundary detection:** truncate at the nearest `## ` or `### `
  section boundary in the latter half of the file. Char-based with
  boundary snap, not entry-counting - avoids parsing entry structure.
- **Archive target:** `.simpleloop/context-archive/YYYY-MM-DD-HHMM.md`,
  one file per truncation event.
- **Replacement:** the archived portion is replaced in context.md with
  a one-line pointer: `*(earlier entries archived to <path>; load if
  you need pre-truncation history)*`.

**Why this default is safe:** char-count is deterministic, fast, and
the boundary-snap preserves entry coherence. 40k chars retains
substantially more than the D19 regrounding read-window (last 30
entries). Worst silent failure: file grows past threshold and we
truncate too aggressively, losing context the supervisor needs. Loud
escape: agents read the archive pointer and can `cat` the archive
file deliberately. Re-truncation is idempotent (file under threshold
→ no-op).

### 2. Per-mode model selection - RESOLVED

```
SIMPLELOOP_MODEL_CODER=claude-sonnet-4-6
SIMPLELOOP_MODEL_SUPERVISOR=claude-opus-4-7
SIMPLELOOP_MODEL_REGROUNDING=claude-opus-4-7
```

**Why Sonnet for the coder (not Haiku):** the user's rule -
"Haiku only for tightly-specced, zero-judgement work" - is a hard
requirement. Coder tasks routinely make judgement calls (test
structure, error-handling shape, when to invoke the 2-5-candidates
discipline, how to bound scope). Sonnet is the floor. This is a
sharper version of Principle 6 (deterministic checks gate LLM
judgement): once a surface needs judgement, undercutting the model
selection produces retries that eat any cost saving.

**Why Opus for supervisor and regrounding:** highest-stakes judgement
work in the loop (commit-scope policing, anti-confabulation discipline,
cumulative drift detection). Opus earns its cost here. Regrounding
keeps Opus because the cumulative-review prompt is the model's hardest
single ask.

**Legacy precedence:** `SIMPLELOOP_MODEL_X` wins if set; legacy
`SIMPLELOOP_MODEL` is fallback if the per-mode var is unset; built-in
defaults (Sonnet/Opus/Opus) win only if neither is set. This means
existing installs with `SIMPLELOOP_MODEL=opus` keep their current
behaviour until they explicitly set the new vars - no silent
quality regression on `--migrate`.

**Defaults live in `bin/simpleloop-run.sh`,** not
`templates/settings-patch.json`. Settings-patch.json is for
permissions; env-var defaults are for behaviour.

### 3. Token awareness / budget enforcement - RESOLVED

- **Log:** capture each tick's usage via `--output-format=json`,
  parse with grep+sed (no jq; D15 keeps jq install-time only).
  Append per-tick JSON line to
  `~/.simpleloop/usage/YYYY-MM-DD.jsonl` (global, user-home, NOT
  per-project).
- **Daily cap:** `SIMPLELOOP_DAILY_TOKEN_BUDGET=1000000`. Pre-dispatch
  on every tick, sum today's log and compare. If over: rewrite STATUS
  to `NEEDS_HUMAN`, append summary table to HANDOFF, exit 0.
- **Why global scope:** the user's actual constraint (one weekly
  Claude Max 20 quota) is global. Per-project budgets create the
  illusion that two projects each under 1M can run, when their sum
  is 2M and the quota only supports one.
- **Halt action:** `NEEDS_HUMAN` only in v1. No email/desktop
  notification - notification surfaces are out of scope and would
  require config we don't have yet.

**Implementation order:** Phase 1 ships first (smallest, biggest win).
Phase 2 and Phase 3 land together since they share the
`.simpleloop/` surface and the orchestrator's pre-dispatch insertion
point.

### Open questions (closed)

All four open questions per section above are resolved by the choices
recorded here. Audit trail preserved: read git diff for this commit
against `0fa9a49`.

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
