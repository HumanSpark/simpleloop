# WORKPLAN

> **Human-authored and immutable to agents.**
> SimpleLoop's supervisor and coder will refuse to modify this file.
> If you regenerate from a spec via the `workplan-generation` skill,
> do so before the loop starts — do not edit by hand once the loop
> is running.

## Conventions

- **Task format:** `- [ ] Task N: <imperative description>. Done when:
  <one sentence naming a verifiable condition>.` SimpleLoop's
  supervisor is exactly as reliable as these conditions. Vague tasks
  ("improve X", "make it nicer") are rejected at workplan-generation
  time, not approved at runtime.
- **Green-to-green only.** A task that requires temporarily breaking
  the test suite must be split into smaller steps or done outside
  SimpleLoop. The "commit only on green" rule means the loop will
  refuse to advance through a red test state.
- **Stage gates** are human-only review checkpoints:
  `- [ ] Task N: STAGE GATE - <criteria>. Human review required.`
  The supervisor will not check these off; only the human does.
- **Optional `Check:` line** for the startup-tick Done-when sweep
  (spec Decision 18). After a task line, on the next line indented
  by two spaces, write `Check: <bash command>`. The orchestrator
  runs this command (cwd=PROJECT_DIR, 30s timeout) once on the
  first tick after install. If it exits 0 on an open `- [ ]` task,
  the loop sets `STATUS: NEEDS_HUMAN` with a "tracker drift
  detected" note — the task appears already done. Tasks without a
  `Check:` line are silently skipped (the human verifies them).
  Example:
    `- [ ] Task 5: build the report. Done when: report exists.`
    `  Check: test -f output/report.pdf`
  Re-run on demand via `SIMPLELOOP_FORCE_SWEEP=1` or by deleting
  `.simpleloop/sweep_done`.
- **Optional `Cites:` line** for the cross-tracker citation rot
  check (spec Decision 20). After a task line, on the next line
  indented by two spaces, write `Cites: <path>[#<task-id>]`. Multiple
  `Cites:` lines per task are allowed (one per line, not
  comma-separated). The orchestrator verifies the cited file exists,
  does not contain a `> **ARCHIVED YYYY-MM-DD` header in its first
  20 lines, and (if `#<task-id>` is supplied) that the task ID
  appears in the file and is not already `- [x]`. Tasks without a
  `Cites:` line are silently skipped. Runs once at install (marker
  `.simpleloop/cites_checked_once`; force re-run via
  `SIMPLELOOP_FORCE_CITES=1`) and periodically thereafter (every
  `SIMPLELOOP_CITES_EVERY` ticks, default 10; `0` disables periodic
  but startup still runs). On rot: `STATUS: NEEDS_HUMAN` plus a
  "Cross-tracker citation rot detected" section appended to HANDOFF.
  Example:
    `- [ ] Task 30: re-deploy on sparkforge.`
    `  Cites: ~/sparkforge/WORKPLAN.md#19`

## Tasks

- [ ] Task 1: REPLACE WITH YOUR FIRST REAL TASK. Done when: a one-
  sentence testable condition lives in this slot (e.g. "`pytest
  tests/test_foo.py` reports green with at least three assertions",
  or "the file `output/2026-05-08.pdf` exists and is non-empty").
- [ ] Task 2: REPLACE WITH YOUR SECOND REAL TASK. Done when: same
  shape as Task 1. Do not start the loop until both placeholders
  are gone — the supervisor will not gracefully refuse to act on a
  REPLACE-marked task; it will simply waste a tick rejecting it.
