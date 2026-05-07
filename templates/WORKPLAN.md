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

## Tasks

- [ ] Task 1: REPLACE WITH YOUR FIRST REAL TASK. Done when: a one-
  sentence testable condition lives in this slot (e.g. "`pytest
  tests/test_foo.py` reports green with at least three assertions",
  or "the file `output/2026-05-08.pdf` exists and is non-empty").
- [ ] Task 2: REPLACE WITH YOUR SECOND REAL TASK. Done when: same
  shape as Task 1. Do not start the loop until both placeholders
  are gone — the supervisor will not gracefully refuse to act on a
  REPLACE-marked task; it will simply waste a tick rejecting it.
