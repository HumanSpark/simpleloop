# Multi-Provider Routing for SimpleLoop - Implementation Report

**Date:** 2026-08-07
**Project:** simpleloop
**Author:** user (Claude Code, session 2026-08-07)
**Status:** Implemented, tested, committed (unpushed). Ready for owner review + push.

**Why:** The multi-provider routing spec (this file's sibling) was
implemented across six commits in this session. A report distinct from the
spec lets a reviewer see what actually shipped and was empirically learned
versus what the spec promised - including two findings beyond the spec (a
latent permission-mode gap, a security-review fix) the spec alone wouldn't
capture.

**Trigger:** Owner request, session 2026-08-07 - "write a full report and
push it to alchemy." The spec itself was pushed to Alchemy earlier in the
session; this is the implementation report covering the completed work.

---

## 1. Context (for a reviewer who doesn't know the project)

**SimpleLoop** is a minimal harness that runs a Claude-based
supervisor + coding-agent pair autonomously overnight on a single project.
Coordination is file-based (WORKPLAN/HANDOFF/context.md), no daemons. A cron
tick fires `bin/simpleloop-run.sh`, which reads `STATUS` from `HANDOFF.md`,
dispatches one mode of the `claude` CLI, logs, exits. Four logical LLM modes:
coder, supervisor, regrounding, overseer-fallback — across two physical
`claude` call sites.

**The problem:** an autonomous loop on a single Claude Max subscription burns
weekly quota faster than the human can replenish it (a prior dogfood hit 89%
of the weekly cap in one day). The cheapest lever is to put the highest-volume
mode — the coder — on a third-party per-dollar model (OpenRouter), while
keeping the judgement-heavy modes (supervisor, regrounding) on Anthropic Opus.

**The gap:** the loop had no concept of *provider* — only *model*. Per-mode
model selection existed (`SIMPLELOOP_MODEL_<MODE>`), but every `claude` call
inherited the cron shell's credentials, so all modes used the same provider.
Mixing providers within one orchestrator process (supervisor → Anthropic,
coder → OpenRouter, five minutes apart, same shell) had no mechanism.

**What already existed outside the loop:** the HumanSpark fleet's interactive
`tc`/`claude-profile` tooling (workstation-dotfiles, spec dated 2026-08-06)
already routes the `claude` CLI through OpenRouter via four env vars:
`ANTHROPIC_BASE_URL` + `ANTHROPIC_AUTH_TOKEN` + `ANTHROPIC_API_KEY=""` +
`--model`. But `tc` is *session-scoped* (one provider per shell session) — the
loop needs *per-invocation* routing. The owner confirmed in session:
"we have control over the wrapper here, so we can use or create a different
wrapper other than tco if needed, something more suitable to hands-off coding."

## 2. What was done

A spec (`docs/plans/2026-08-07-simpleloop-multi-provider-routing.md`, 922
lines) was written, reviewed by an external software architect, revised to
incorporate all twelve review findings plus an owner-level Zero-Data-Retention
hard constraint, then implemented across six commits. The framing the review
prompted — "make every LLM call carry an explicit route, billing scope and
data boundary" — drove the design.

### The six commits (chronological)

| Commit | Phase | Lines | What |
|--------|-------|-------|------|
| `d775944` | docs | +922 | The spec (v2, with 12 architect findings + owner ZDR constraint) |
| `f5cefd6` | 0a | +136 | Real OpenRouter output captured as sanitised fixture; proved parser needs no fork |
| `eddb8d4` | 1 | +406 | Per-mode provider routing + clean-baseline isolation (both directions, both call sites) |
| `a004907` | 2 | +225 | `budget_scope` accounting + three-way legacy budget + parser-failure-loud |
| `0fe778e` | 3 | +119 | Setup emits routing env vars + spend-limit/ZDR operational note |
| `836edb1` | 0b | +416 | The mini-dogfood tool + PASS verdict (incl. security fix) |

### Test coverage

The bats suite grew from 221 → 238 tests across 4 new files, 0 regressions:
- `tests/openrouter_fixture.bats` (3) — proves the existing parser extracts from real OpenRouter JSON.
- `tests/provider_routing.bats` (8) — clean-baseline isolation both directions, mixed-provider same-shell, missing-token halt, egress opt-in, four-mode map, overseer-fallback own-provider.
- `tests/budget_scope.bats` (6) — budget_scope field, external_usd excluded, legacy no-field counts, mixed, parser-failure-loud.
- `tests/setup_provider_routing.bats` (3) — setup emits vars, prints spend-limit+ZDR note, --migrate is a routing no-op.

## 3. How the pieces fit together

### Routing mechanism (Phase 1)

A new per-mode **provider** axis, orthogonal to the existing per-mode **model**
axis. Each mode resolves a provider (`anthropic` default, or a named third
party) via `SIMPLELOOP_PROVIDER_<MODE>` env vars, validated against an explicit
four-mode map (coder / supervisor / regrounding / overseer-fallback — the
hyphenated names map explicitly to underscored env vars, no `tr` coercion).

Each `claude` call runs in a subshell that establishes its routing environment
from a **clean baseline**:

- **`anthropic` route** — actively *unsets* `ANTHROPIC_BASE_URL`,
  `ANTHROPIC_AUTH_TOKEN`, `ANTHROPIC_API_KEY` (native Max/OAuth, no inherited
  gateway override). This is the architect-review finding that mattered most:
  isolation must work *both* directions. A naive "set nothing for anthropic"
  would inherit a polluted cron env and silently route a "native" tick through
  OpenRouter while logged as Max-quota — the exact silent mis-accounting the
  budget exists to prevent.
- **Third-party route** — exports its own `ANTHROPIC_BASE_URL` +
  `ANTHROPIC_AUTH_TOKEN` + `ANTHROPIC_API_KEY=` (unconditional empty). Provider
  config is bash env vars (`SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL` +
  `_TOKEN_ENV`), bash-only at runtime (D4). No `CLAUDE_CONFIG_DIR` (would break
  D14 cwd-anchored permission discovery). Secrets travel as subshell exports,
  never a word-split env string.

Both physical `claude` call sites route through the same `run_routed` helper.
The overseer fallback resolves its *own* provider fresh (doesn't inherit the
supervisor tick's route), with save/restore that's `set -u` safe.

### Accounting (Phase 2)

The usage log gains `provider` + `budget_scope` (`max_quota` | `external_usd`)
fields. The Max-quota budget sums only `max_quota` ticks — with a **three-way
legacy rule**: absent `budget_scope` (pre-upgrade same-day entries) count as
`max_quota`, so a mid-day upgrade doesn't silently widen the 500k guard to
800k. OpenRouter ticks are logged for visibility but excluded from the Max
budget (Design Principle 31: the metric must match the constraint). A
successful `max_quota` tick that emitted JSON but no parseable usage is a **loud
`NEEDS_HUMAN` accounting failure**, not a zero-token tick (which would silently
disable the budget).

### Prerequisites + egress (Phase 3 + the spec's data boundary)

`simpleloop-setup.sh` documents the routing knobs in the generated
`.simpleloop/run.sh` and prints two out-of-band prerequisites the loop does NOT
enforce in-loop:

- **Zero Data Retention** (owner hard constraint): the dedicated OpenRouter key
  must have account-level privacy controls (opt out of data-collecting
  providers) configured out of band.
- **External spend limit**: the dedicated OpenRouter key must have an enforced
  hard USD `limit`. The in-loop daily token budget bounds only Max-quota ticks;
  OpenRouter spend is bounded by the key's limit, not the loop. (A null limit =
  unbounded overnight spend.)

A per-project `THIRD_PARTY_EGRESS_OK=1` opt-in gates third-party routing, so a
fleet-wide inherited provider var can't silently egress every project.

## 4. Phase 0: the empirical gates

The spec required spike-first (the owner's call), with two gates before any
production claim.

### Phase 0a — real output spike (PASS)

One real `claude --print --output-format json` call through OpenRouter
(`z-ai/glm-5.2[1m]`) exercising the Read tool. Findings:
- `--output-format json` is honored through OpenRouter.
- The `usage` block uses the **same field names as Anthropic** — the existing
  underscore-grep parser extracts correctly with no fork.
- The camelCase `modelUsage` block cannot match the parser (so `head -1` still
  takes top-level totals — no double-count).
- Tool use worked in `--print` mode (the Read returned the correct line).

Sanitised fixture committed at `tests/fixtures/openrouter-print-usage.json`
(session_id/uuid/result redacted to placeholders; raw capture deleted). This
collapsed Phase 2's parser work to "add fields + scope the sum" rather than
"fork the parser by provider."

### Phase 0b — mini-dogfood (PASS)

A reusable tool, `tools/phase0b-dogfood.sh`, drives glm-5.2 as coder over
multi-turn ticks against a disposable repo with a 2-task WORKPLAN. The
supervisor is a deterministic bash stand-in (so Max quota is NOT spent — only
the coder variable is under test). Result over a clean run:

- **Task 1** (fix `add()`): correct Edit + Bash(pytest green) + git commit
  (conventional message) + `STATUS=BLOCKED` completion-claim citing the commit.
- **Task 2** (add `sub()` + test): Edit two files + add test + pytest 3 green +
  commit + completion-claim.
- **Green-to-green** (2→3 tests), **WORKPLAN left untouched by the coder**,
  **two conventional-commit messages**.

A notably strong signal: on an earlier iteration, the coder *refused* to
advance to Task 2 while the supervisor-standin hadn't ticked the Task 1 box
(it correctly cited "Current task still names Task 1" and the supervisor's
"roamed outside the current task" REJECT reason). That's contract adherence
taking priority over progress — exactly what you want unattended overnight.

**0b cost:** ~$10.81 across all iterations (each tick carries a ~50k-token
harness floor; the permission-debugging iterations added up). A clean single
run is ~$1–2.

## 5. Findings beyond the spec

### A latent SimpleLoop gap: permission mode (follow-up, not fixed)

0b surfaced something bigger than the multi-provider question. The
orchestrator invokes `claude --print` with **no `--permission-mode` flag**, so
it runs in *default* mode — which blocks on interactive approval for any tool
not explicitly allow-listed in `.claude/settings.json`. The real loop works
because target projects pre-approve exact source-file paths there. But 0b
found that even broad `Edit(*)`/`Write(*)`/`Bash(*)` allow rules do NOT
auto-approve in default mode. The dogfood works around it by injecting
`--permission-mode acceptEdits` via a PATH wrapper.

This affects **Anthropic too, not just OpenRouter** — it's a latent SimpleLoop
gap, not a provider issue. The clean fix (the orchestrator passing the mode
flag itself) is a separate, focused change, logged in the spec's Open
Questions so it isn't lost. Deliberately not fixed here to keep the
multi-provider change focused.

### Security review (addressed)

An automated security review flagged a dynamic-code-evaluation issue in the
0b dogfood tool: a WORKPLAN task line was interpolated into an *unquoted*
Python heredoc, so a malformed WORKPLAN line could break the Python string and
inject code. Both review points were valid and applied:

1. The heredoc delimiter is now quoted (`<<'PY'`); the task line passes through
   the `NEXT_TASK` environment variable (read with `os.environ`), so WORKPLAN
   content is data, never Python source.
2. The supervisor-standin now **aborts** on a WORKPLAN contract violation
   (returns non-zero) instead of warning-and-continuing.

The fix was amended into the Phase 0b commit (`836edb1`).

## 6. Decisions honoured / deviated

- **Owner decision O1 (no in-loop USD budget):** honoured. No USD engine in
  SimpleLoop; spend bounded by the external OpenRouter key `limit`. The
  budget still needed a scope fix (D5) to stay correct under mixed providers —
  that's a correctness fix to the *existing* budget, not a new budget.
- **Owner decision O2 (coder→OpenRouter, rest Anthropic):** honoured as the
  *recommended profile after validation*. Runtime safe default remains
  all-Anthropic (byte-clean native path). 0b validated the recommended profile.
- **Owner decision O3 (spike first):** honoured. 0a preceded the parser change;
  0b validated the coder before declaring it recommended.
- **Owner hard constraint (Zero Data Retention):** honoured as a prerequisite
  (dedicated key account-level setting, verified out of band) + per-project
  egress opt-in.
- **All twelve architect-review findings:** incorporated (the spec's v2
  "Decisions Made" section documents each).

## 7. Evidence

- Bats suite: 238 tests, 0 failures (was 221 at session start; +17 across 4
  new files). Full suite green after every phase.
- Real OpenRouter spend verified across 0b runs (~$10.81 total; a clean run
  ~$1–2).
- Real captured + sanitised fixture: `tests/fixtures/openrouter-print-usage.json`
  (validates against the parser; no real UUIDs/secrets).
- Git: 6 commits ahead of `origin/main` (unpushed, per owner). Working tree
  clean except a pre-existing `M .claude/skills/modular-design/SKILL.md` that
  predates this session and was not touched.
- Remote hygiene: `origin` is the canonical devhost FQDN; `forge` is the
  backup remote; no github.com remote. (Pre-commit secrets gate blocked two
  test-sentinel false positives during Phase 1 — fixed by using short
  non-secret markers + a separated credential check, never `--no-verify`.)

## 8. Remaining / next actions

1. **Push** (owner action). The 6 commits are local on `main`, ahead of
   `origin/main`. `git push origin main` (devhost FQDN), optionally also the
   `forge` backup.
2. **Permission-mode follow-up** (optional, separate change): the orchestrator
   could pass `--permission-mode acceptEdits` itself so the allow-list is
   sufficient without a human. Affects Anthropic too. Not part of this work.
3. **Adopt the recommended profile on a real project** (owner action):
   uncomment the provider stanza + `SIMPLELOOP_PROVIDER_CODER=openrouter` +
   `THIRD_PARTY_EGRESS_OK=1` in `.simpleloop/run.sh`, with the dedicated
   OpenRouter key's ZDR + spend limit configured out of band. The setup script
   documents these; the routing mechanism is provider-agnostic and ships
   regardless of which model the operator picks.

## 9. Addendum — post-review corrections (2026-08-07, later same day)

A quality review of this work found one shipped-unimplemented decision and two
claims above that have since gone stale. The original text is left intact as
the historical record; this section is the correction.

**D9 was specified but not implemented — now fixed.** §6 says "all twelve
architect-review findings incorporated", which was true of the findings but
skipped a *decision*: D9 ("provider + model compatibility validated before
unattended dispatch ... the first runtime incompatibility is loud, not
three-ticks-to-FATAL"). Nothing checked the pair, so
`SIMPLELOOP_PROVIDER_CODER=openrouter` with the default `claude-sonnet-4-6`
would send a bare Anthropic slug to OpenRouter and fail three times into
FATAL. `_model_provider_incoherence()` in `bin/simpleloop-run.sh` now refuses
both directions before dispatch, naming the exact `SIMPLELOOP_MODEL_*` var to
set; the escalate-only overseer fallback skips itself loudly instead of
halting. Covered by `tests/provider_model_coherence.bats`.

**The usage summary was provider-blind.** Phase 2 correctly scoped the *budget*
to `max_quota`, but `bin/simpleloop-usage-summary.sh` still summed
`external_usd` ticks into the same TOTAL — reporting a Max-quota figure that
was not one, the same metric/constraint mismatch (Principle 31) one layer up.
It now segments by `budget_scope`, prints one TOTAL per scope, and refuses to
print a grand total across scopes.

**The permission-mode follow-up is closed, and 0b re-verified.** §8 item 2
listed it as optional and separate; it is now shipped
(`SIMPLELOOP_PERMISSION_MODE`, default `acceptEdits`, both call sites) and the
0b dogfood was re-run to `VERDICT: PASS` *without* its PATH wrapper —
`/tmp/simpleloop-0b-20260807-193533`, glm-5.2 on OpenRouter closing both
WORKPLAN tasks in 2 ticks, final pytest 3 passed, $1.6972, every tick log
carrying `permission_mode=acceptEdits`. That makes the 0b PASS in §4 no longer
contingent on a workaround.

**Corrections to §7:** the suite is now **259 tests across 45 files** (was 238
at the time of writing). The "6 commits ahead of `origin/main` (unpushed)"
line is no longer true — everything through `8c87ebe` is pushed; verify with
`git status -sb` rather than trusting either statement.

## 10. Approval needed

None for what was done (implementation + tests + commits + this report + the
Alchemy upload of it). The push and the permission-mode follow-up are the
owner's to authorize. The spec document itself was already pushed to Alchemy
(52361 bytes, byte-verified) earlier in the session and updated with the 0b
PASS + permission-mode finding.
