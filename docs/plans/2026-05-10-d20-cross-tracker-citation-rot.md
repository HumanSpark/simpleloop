# D20 Cross-Tracker Citation Rot Detection - Spec

**Date:** 2026-05-10
**Project:** simpleloop

**Why:** SimpleLoop's existing drift discipline (D16 tracker reconciliation,
D18 startup-tick Done-when sweep, D19 supervisor regrounding) catches
*same-tracker* drift and *long-horizon trajectory* drift, but does not catch
**cross-tracker citation rot** - a HANDOFF or WORKPLAN in project A citing
work in project B as a blocker, where project B's tracker has since been
archived, the cited file moved, or the cited boxes superseded. Citations
survive across sessions because each fresh session re-reads the citing
file and treats the citation as fresh.

**Trigger:** SimpleLoop session 2026-05-10 - user feedback verbatim:
*"I'm not happy about stale superseded stuff like this being a blocker.
Also this is the second or third time I tried to move past it."* Concrete
case: simpleloop HANDOFF cited sparkforge tasks 18i / 18j / 18k as the
gate on T30 from 2026-05-08 onwards. Sparkforge pivoted twice
(page_balance, then Forge Patterns Phase F) and finally archived the
parent WORKPLAN on 2026-05-10 (commit `aa0eecd`), but the simpleloop
citation was never re-checked. Three sessions tripped on the same dead
citation. Closure of the three boxes shipped today in sparkforge commit
`aaea381`; this spec inoculates against the class so it does not recur.

## Goal

Add a fourth deterministic drift check to SimpleLoop, sibling to D18
(same-tracker shipped-but-unticked) and D19 (long-horizon trajectory).
The check verifies that cross-project dependencies declared in WORKPLAN
tasks via a new opt-in `Cites:` syntax are still pointing at live work,
not at archived plans or completed tasks. On detected rot, the
orchestrator flips `STATUS: NEEDS_HUMAN`, appends a structured
`## Cross-tracker citation rot detected` section to HANDOFF, and halts
the loop until a human reconciles. Loud-failure default per
`.claude/rules/safe-defaults.md`: the silent-failure mode of "warn and
continue" is exactly the failure this spec is inoculating against.

## Scope

**In:**
- New `Cites: <path>[#<task-id>]` syntax under WORKPLAN tasks. Opt-in,
  silent-skip for tasks without it (D18 pattern).
- Orchestrator startup-tick check (once per install, marker file
  `.simpleloop/cites_checked_once`, force re-run via
  `SIMPLELOOP_FORCE_CITES=1`).
- Orchestrator periodic check (every Nth tick, default
  `SIMPLELOOP_CITES_EVERY=10`, `0` disables periodic but startup-once
  still runs). Counter file `.simpleloop/cites_check_count` (separate
  from D19's `supervisor_count`).
- Four rot reasons, checked in order, first match wins:
  `missing-file`, `file-archived`, `task-id-missing`,
  `task-already-closed`.
- Halt action on rot: STATUS rewrite to `NEEDS_HUMAN`, structured drift
  section appended to HANDOFF.md, no fail_count or stagnation increment
  (skip-style exit, mirrors D17/D18).
- Bats coverage: 8 tests in `tests/cites.bats` (6 rot/no-rot scenarios
  + 2 marker/counter-behaviour tests).
- Prompt-template updates: `coding-agent.md`, `supervisor.md`,
  `WORKPLAN.md` (template), CLAUDE.md "Key Patterns".

**Out:**
- HANDOFF prose detection. Discipline is: cross-project dependencies
  belong in WORKPLAN's `Cites:`, not in HANDOFF prose. Citations the
  human only writes in HANDOFF will not be detected. This is a feature,
  not a gap - it forces the dependency to be formalised in the
  contract-bearing artefact.
- Task IDs containing spaces or special regex characters in the
  `#<task-id>` part. Use task numbers (`#19`, `#T30`, `#18i`),
  not titles.
- Stale-completion detection. A `Cites:` to an `[x]` task always reports
  `task-already-closed`; we do not try to judge whether the completion
  is "stale enough" to matter.
- Cross-machine citations (citing trackers on remote hosts via SSH).
  Local filesystem only.
- Standalone CLI (`simpleloop-cites-check <project>`). Easy follow-on
  if asked for; not in scope here.
- HANDOFF, context.md, prompts/ as `Cites:` host surfaces. WORKPLAN
  only.

## Decisions Made

1. **Explicit opt-in `Cites:` syntax (not prose detection)** - mirrors
   D18's `Check:` precedent. Deterministic, parseable, silent-skip for
   tasks without it. Prose detection was rejected as too fragile and
   inconsistent with the SimpleLoop idiom of explicit-over-implicit.

2. **WORKPLAN-only host surface** - HANDOFF and context.md were
   considered. Rejected because the discipline shift ("cross-project
   deps belong in WORKPLAN, not HANDOFF prose") is itself the inoculation
   - if the human is unwilling to formalise the dependency in WORKPLAN,
   the system cannot reasonably be expected to verify it.

3. **Four checks per Cites line, first-match-wins** - file-existence,
   ARCHIVED-header, task-id-present, task-not-closed. Each captures a
   distinct rot mode observed or anticipated.

4. **Startup-once marker + periodic counter** - both, not one or the
   other. Startup catches rot present at install time (would have caught
   the sparkforge case immediately on first author of T30). Periodic
   catches rot that develops after install. Independent mechanisms for
   independent failure modes.

5. **`SIMPLELOOP_CITES_EVERY=10` periodic default** - matches D19's
   regrounding cadence. Cross-tracker rot and trajectory drift are
   similar shapes (slow drift over time), so similar cadences make sense.
   Safe-default four-question review:
   - **Default value:** `SIMPLELOOP_CITES_EVERY = 10` ticks.
   - **Worst silent failure of "10 too high":** rot accumulates for
     up to 10*INTERVAL minutes (~2.5h at the 15-min default cron
     cadence) before being detected. Bounded; an order of magnitude
     better than the weeks-long silent rot this spec is inoculating
     against.
   - **Worst silent failure of "10 too low":** wasted bash invocations
     on a tight modulo. No correctness impact, only CPU cost. Bounded.
   - **Why this default is safe:** bounded in both directions; matches
     D19 mental model; the startup-once check independently catches
     install-time rot regardless of this value.
   - **Loud-failure escape hatch:** `SIMPLELOOP_CITES_EVERY=N` env
     override; `SIMPLELOOP_CITES_EVERY=0` disables periodic but
     startup-once still runs; `SIMPLELOOP_FORCE_CITES=1` triggers an
     ad-hoc check on the next tick.

6. **Halt loop on rot (STATUS=NEEDS_HUMAN)** - safe-default per
   `.claude/rules/safe-defaults.md` four-question review:
   - **Default value:** `rot-action = halt`.
   - **Worst silent failure of the alternative ("warn-only"):** the
     citation continues to be cited as a live blocker for weeks, agents
     and humans both treat it as authoritative, downstream work is
     mis-prioritised. Exactly the failure mode that triggered this spec.
   - **Why this default is safe:** `Cites:` is opt-in; the human
     deliberately wrote it as "this dependency is real". When it rots,
     halting is the contract-honouring action. False positives are
     bounded by the four checks (each is precise).
   - **Loud-failure escape hatch:** if the rot is intentional or
     temporarily tolerable, the human reads the drift section and either
     (a) updates / removes the `Cites:` line, or (b) acks by resetting
     STATUS to READY. The drift section names the rotted line and the
     reason explicitly.

7. **Skip-style exit on no-rot, no fail_count increment** - mirrors D17
   and D18. The check is a side-condition, not a unit of work.

8. **`grep -F` for task ID matching** - task IDs are literal strings; no
   regex needed; `-F` avoids accidental dot/dash interpretation.

9. **Look at first 20 lines for ARCHIVED header** - sparkforge's archive
   header lives in lines 1-10. 20 is a safety margin without scanning
   whole multi-thousand-line plans.

10. **Drift table format with named rot reasons** - structured markdown
    table (task ID, cite, reason). Reasons are enum-like strings:
    `missing-file`, `file-archived`, `task-id-missing`,
    `task-already-closed`. Easy to grep, easy to reason about.

## Constraints

- Bash-only at runtime (D4). No Python, no Node, no jq for the
  Cites parser - bash + grep + head + sed only.
- WORKPLAN.md is human-authored and immutable to agents (existing
  invariant). The orchestrator parses but never writes WORKPLAN.
- HANDOFF.md is the only file the orchestrator rewrites on rot
  (STATUS line + drift section). Existing pattern.
- Marker / counter files live under `.simpleloop/` (existing convention,
  gitignored).
- The check must be fast enough to run on every Nth tick without
  noticeable per-tick overhead. Budget: < 100ms total for a WORKPLAN
  with up to 50 `Cites:` lines (typical projects will have 0-5).

## Prior Art

- `bin/simpleloop-run.sh` D18 sweep block (~50 lines): canonical pattern
  for "scan WORKPLAN tasks for opt-in directive lines, run check, on
  failure rewrite STATUS + append HANDOFF section". D20 follows the same
  shape.
- `bin/simpleloop-run.sh` D19 regrounding counter block: canonical
  pattern for "increment counter on every tick, fire side-action on
  modulo". D20 reuses this shape but with an independent counter file
  (different cadence, different responsibility).
- `tests/sweep.bats` (6 tests, D18 coverage): canonical bats shape for
  WORKPLAN-driven orchestrator tests. D20 mirrors fixture setup and
  STATUS-assertion idioms.
- `tests/regrounding.bats` (6 tests, D19 coverage): canonical bats
  shape for counter / threshold tests. D20 borrows the
  reset-counter-between-tests setup.
- `templates/WORKPLAN.md` "Optional Check syntax" section: canonical
  documentation shape for opt-in WORKPLAN directives. D20 adds a
  parallel "Optional Cites syntax" section.

## Dependencies

**Internal:**
- `bin/simpleloop-run.sh` - the orchestrator gets a new ~50-line block
  for the Cites parser + check + rot-action.
- `templates/WORKPLAN.md` - new "Cross-tracker citations (optional)"
  paragraph mirroring the existing "Check" paragraph.
- `templates/prompts/coding-agent.md` - new "When proposing tasks with
  cross-project dependencies" paragraph.
- `templates/prompts/supervisor.md` - new "When approving cross-project
  work" paragraph.
- `tests/cites.bats` (new file) - 8 tests.
- `CLAUDE.md` Key Patterns section - new D20 entry.
- `docs/plans/2026-05-07-simpleloop-v1.md` - Decision 20 added.

**External:**
- bash 4.0+ (already required), `grep`, `head`, `sed` (POSIX, already
  required by D17/D18). No new dependencies.

## Acceptance Criteria

1. `tests/cites.bats` exists with 8 tests, all green under `bats tests/`.
   Total bats suite goes 50 -> 58.
2. WORKPLAN with no `Cites:` lines: on the first tick the startup check
   runs (parser finds zero lines, no rot possible), the marker file
   `.simpleloop/cites_checked_once` is written, and the periodic
   counter `.simpleloop/cites_check_count` increments. No STATUS
   change, no HANDOFF write, exit 0. Subsequent ticks increment the
   counter and fire the parser at the configured cadence; with zero
   `Cites:` lines, no action is ever taken.
3. WORKPLAN with one `Cites:` line pointing at the live root
   `WORKPLAN.md` of another project, where the cited task ID is present
   as `- [ ]`, produces no rot, no STATUS change, no HANDOFF write, exit
   0.
4. WORKPLAN with one `Cites:` line pointing at a non-existent file
   produces rot reason `missing-file`, STATUS becomes `NEEDS_HUMAN`,
   `## Cross-tracker citation rot detected` section appended to HANDOFF
   with task ID + cite + reason in a markdown table row.
5. WORKPLAN with one `Cites:` line pointing at a file whose first 20
   lines contain `> **ARCHIVED YYYY-MM-DD` produces rot reason
   `file-archived`. (The exact sparkforge case.)
6. WORKPLAN with one `Cites:` line where the cited file is live but
   `grep -qF "<task-id>"` against it returns no match produces rot
   reason `task-id-missing`.
7. WORKPLAN with one `Cites:` line where the cited file contains the
   task ID on a line matching `^- \[x\].*\b<task-id>\b` produces rot
   reason `task-already-closed`.
8. After a successful (or rot-detected) startup check, the marker file
   `.simpleloop/cites_checked_once` exists. On tick 2, the startup check
   does not re-run (verified by absence of side-effects). Setting
   `SIMPLELOOP_FORCE_CITES=1` on tick 3 re-runs the check.
9. After 10 ticks past the marker write (with `SIMPLELOOP_CITES_EVERY=10`,
   the default), the periodic check fires. Tick 11 fires it again only
   if 10 more ticks pass.
10. `SIMPLELOOP_CITES_EVERY=0` disables the periodic check. The startup
    check still runs once.
11. `templates/WORKPLAN.md` documents the `Cites:` syntax with at least
    one example.
12. `templates/prompts/coding-agent.md` and
    `templates/prompts/supervisor.md` each gain a paragraph about the
    new discipline.
13. `CLAUDE.md` "Key Patterns" section gains a "Cross-tracker citation
    rot detection (D20)" entry.
14. `docs/plans/2026-05-07-simpleloop-v1.md` gains Decision 20 with the
    summary "Cross-tracker citation rot detection via opt-in `Cites:`
    syntax in WORKPLAN tasks. Four rot reasons. Startup-once + periodic
    cadence. Halt-on-rot safe default."

## Open Questions

(none - resolved during intake)
