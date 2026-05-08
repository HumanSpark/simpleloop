# WORKPLAN - SimpleLoop v1

**Spec:** `docs/plans/2026-05-07-simpleloop-v1.md`
**Generated:** 2026-05-07

**CC: Never mark a STAGE GATE task as complete. Leave stage gates unchecked.
Report gate criteria status in HANDOFF.md and stop working. Only the human
marks stage gates complete. Never output the phrase WORKPLAN COMPLETE at a
stage gate. That phrase is reserved for when every non-gate task is done.**

**CC must mark each task `- [x]` in WORKPLAN.md immediately after completing it,
before moving to the next task.**

---

## Notes for the executor

- **Module-role classification:** SimpleLoop is bash-first, not the standard `client/processor/storage/output` shape. Tasks here use SimpleLoop-native roles: **template** (inert seed file), **orchestrator** (`bin/simpleloop-run.sh`), **installer** (`bin/simpleloop-setup.sh`), **test** (`tests/*.bats`), **fixture** (`tests/fixtures/*`).
- **Testing tier:** All tasks default to **Tier 2 (tests alongside)** per the testing-patterns skill. The bats test suite is consolidated in Stage 4 rather than written task-by-task; this matches the briefing's flow but means Stage 2/3 commits are green only because no test asserts the missing behaviour yet. Acceptable trade-off for a 5-day v1; tests are the entry-criterion for Stage 5.
- **Pattern reference:** `README.md` §8 contains the canonical bash sketches for both `simpleloop-run.sh` and `simpleloop-setup.sh`. Treat that section as the design contract; deviate only with reason recorded in `context.md`.
- **Constraint reference (spec):** every WORKPLAN task you generate downstream — including the sparkforge WORKPLAN authored in Stage 5 — must carry an explicit testable acceptance criterion (spec Constraint, hard gate). Green-to-green only (spec Constraint).

---

## Stage 1: Templates - inert seed files

These are the artefacts copied into target projects by the installer. They are pure markdown, no bash logic, but they are the highest-leverage files in the project: the prompts ARE the product.

- [x] Task 1: Author `templates/HANDOFF.md` seed. Required fields, in this order: a top line `STATUS: READY`; H1 `# HANDOFF`; H2 `## Current task`; H2 `## Most recent action`; H2 `## Blocker` (with sub-fields for problem statement and 2-5 candidate solutions); H2 `## Rejection counter` (per-task integer, used by supervisor to escalate to NEEDS_HUMAN after 2 rejections per spec briefing risk #2); H2 `## Notes for next agent`. Acceptance: `head -1 templates/HANDOFF.md` outputs `STATUS: READY`; the file contains all six headers above; `grep -c '^STATUS:' templates/HANDOFF.md` returns `1`.

- [x] Task 2: Author `templates/context.md` seed. Required sections: H1 `# Context`; H2 `## Project overview` (placeholder, to be filled at install time); H2 `## Known gotchas`; H2 `## Decisions made during the loop` (the accreting notebook). Acceptance: file contains all three H2 sections; total length under 50 lines so the seed does not bias the agents' notebook.

- [x] Task 3: Author `templates/WORKPLAN.md` seed. This is the SEED a target project starts with — not this workplan. Required: H1 `# WORKPLAN`; an explicit note that the file is human-authored and immutable to agents; H2 `## Tasks` with two example checkboxes that demonstrate the testable-acceptance-criterion convention (e.g. "Task 1: short description AND a sentence beginning with 'Done when:'"). Acceptance: file contains the immutability notice; example tasks include "Done when:" sentences; the seed cannot be confused with this workplan (different H1, no Stages).

- [x] Task 4: Author `templates/prompts/supervisor.md`. Must explicitly cite ALL of the following constraints (spec Acceptance Criterion 8 + the v1.1 amendments): WORKPLAN immutability ("Do not modify WORKPLAN.md"); STAGE GATE rule ("Never check off STAGE GATE tasks; those remain for human review"); blocker handling on the supervisor side ("If STATUS is BLOCKED, read the coder's 2-5 candidate solutions, pick one, write decision and rationale to HANDOFF.md, set STATUS to READY"); evidence-on-approval rule ("Cite specific evidence — commit hash, test report, output file path — for every approval. Do not approve based on general impression"); two-rejection escalation ("After two rejections on the same task, set STATUS to NEEDS_HUMAN"); green-to-green-only boundary ("Reject any coder commit that requires temporarily breaking the test suite; such work must be split into smaller tasks at WORKPLAN time"); deterministic-checks-first ("If `checks.sh` exists in the project root, run it before exercising judgment; only proceed if it exits 0"); WORKPLAN-completion path ("If WORKPLAN.md is fully complete, set STATUS to COMPLETE"). Acceptance: every constraint above is present as a numbered or bulleted instruction in the file; `grep -c` for each of WORKPLAN, STAGE GATE, BLOCKED, READY, NEEDS_HUMAN, COMPLETE, evidence, green-to-green returns ≥1.

- [x] Task 5: Author `templates/prompts/coding-agent.md`. Must explicitly cite: WORKPLAN immutability; prompts/ immutability ("Do not modify prompts/"); STAGE GATE rule (same as supervisor); the implement-then-check-then-commit loop ("Implement the task. Run `make check` (or the project's equivalent). Commit only if it exits 0"); blocker handling on the coder side ("If you hit a problem you cannot resolve unilaterally, do not guess. Write the problem to HANDOFF.md with 2 to 5 candidate solutions, each with brief reasoning. Set STATUS to BLOCKED. Exit"); commit-message convention from CLAUDE.md (conventional prefix, no Co-Authored-By, present-tense, references the task identifier from WORKPLAN); green-to-green boundary (mirror of supervisor's; coder must not attempt "big bang" multi-commit changes that break tests in between). Acceptance: every constraint above is present; `grep -c` for each of WORKPLAN, prompts/, STAGE GATE, BLOCKED, READY, make check, Co-Authored-By, green-to-green returns ≥1.

- [ ] Task 6: STAGE GATE - prompt review. The two prompt files in `templates/prompts/` are the highest-leverage artefacts in v1; everything the agents do is downstream of them. Human reads `templates/prompts/supervisor.md` and `templates/prompts/coding-agent.md` end-to-end and confirms the constraint checklist matches Task 4 and Task 5 acceptance criteria. Human review required. Do NOT continue to Stage 2.

---

## Stage 2: Orchestrator (`bin/simpleloop-run.sh`)

The control loop. Pattern reference: `README.md` §8 "The orchestrator script" — a working draft is already there; this stage is making it real, adding the v1.1 features, and wiring it to log artefacts that downstream tests will consume.

- [x] Task 7: Create `bin/simpleloop-run.sh` skeleton. Shebang `#!/usr/bin/env bash`; HumanSpark file header (`# File:`, `# Purpose:`, `# Project: simpleloop | Date: 2026-05-07`, blank `#`, `# Overview:` paragraph per CLAUDE.md global rule); `set -euo pipefail`; env defaults: `PROJECT_DIR="${SIMPLELOOP_PROJECT:-$HOME/project}"`, `MODEL="${SIMPLELOOP_MODEL:-claude-opus-4-7}"`, `STAGNATION_THRESHOLD="${SIMPLELOOP_STAGNATION_THRESHOLD:-5}"`; derived paths for `PROMPTS_DIR`, `LOG_DIR`, `HANDOFF`, `WORKPLAN`, `FAIL_COUNT_FILE`, `STAGNATION_COUNT_FILE`; `mkdir -p` for log dir; timestamped log file path. Make executable with `chmod +x`. Acceptance: `bash -n bin/simpleloop-run.sh` exits 0 (parses cleanly); the script is executable; running it with no env produces a log file in `$HOME/project/.simpleloop/log/` (or fails fast if the dir is missing — either is acceptable, document the choice in `context.md`).

- [x] Task 8: Implement halt dispatch in `bin/simpleloop-run.sh` for `NEEDS_HUMAN`, `FATAL`, `COMPLETE` (spec Acceptance Criterion 5). Read STATUS via `STATUS=$(grep -m1 '^STATUS:' "$HANDOFF" | awk '{print $2}' || echo "UNKNOWN")`. `case` statement that exits 0 without invoking `claude` for the three halt values; logs the halt reason to the tick log and to stdout. Acceptance: with a `HANDOFF.md` whose first line is `STATUS: FATAL`, the script exits 0, writes `Halt status detected: FATAL` to the log, and never appears to call `claude`. Same for `NEEDS_HUMAN` and `COMPLETE`.

- [x] Task 9: Implement active dispatch in `bin/simpleloop-run.sh` for `READY` (run coding agent) and `BLOCKED` (run supervisor). The `claude` invocation must include: `--append-system-prompt "$(cat "$PROMPT_FILE")"`, `--print`, `--model "$MODEL"`, and a minimal user-message argument that points the agent at HANDOFF/context/WORKPLAN. Before invocation, write a single line `model=$MODEL` into the tick log (spec Acceptance Criterion 10). Capture `claude`'s exit code into `EXIT_CODE`. Acceptance: with `STATUS: READY`, the script invokes `claude` with all four flags above; the tick log contains a `model=claude-opus-4-7` line (or whatever `SIMPLELOOP_MODEL` is set to); with `STATUS: BLOCKED`, the supervisor prompt file is selected instead.

- [x] Task 10: Implement three-strikes failure counter in `bin/simpleloop-run.sh` (spec Acceptance Criterion 4). After `claude` exits, if `EXIT_CODE != 0`, increment the integer in `$FAIL_COUNT_FILE` (creating it if missing); if `EXIT_CODE == 0`, delete `$FAIL_COUNT_FILE`. When the count reaches 3, use `sed -i 's/^STATUS:.*/STATUS: FATAL/' "$HANDOFF"` and log the escalation. Acceptance: simulating three consecutive non-zero `claude` exits (via a stub) results in `STATUS: FATAL` written to HANDOFF.md; the fourth tick short-circuits via Task 8's halt dispatch. A successful tick after one or two failures resets the counter.

- [x] Task 11: Implement stagnation detector in `bin/simpleloop-run.sh` (spec Decision 12, Acceptance Criterion 9). After a successful supervisor tick (only — coder ticks do not close tasks), count the number of `- [x]` lines in `WORKPLAN.md` and compare against the count stored in `$STAGNATION_COUNT_FILE`. If unchanged, increment a stagnation counter; if changed (one or more new closures), reset to 0. When the stagnation counter reaches `$STAGNATION_THRESHOLD` (default 5), use sed to write `STATUS: NEEDS_HUMAN` and log the escalation. Skip this counter on coder ticks (coder does not close STAGE GATE tasks; closures happen via supervisor approval flowing through). Acceptance: simulating five consecutive supervisor ticks with no change in the `- [x]` count of a stub WORKPLAN produces `STATUS: NEEDS_HUMAN`; a sixth tick short-circuits. A new closure between ticks 1-4 resets the counter.

---

## Stage 3: Installer (`bin/simpleloop-setup.sh`)

Pattern reference: `~/ai-coding-standards/setup.sh` is the gold standard for idempotent file creation in bash. The "create or skip if exists" idiom there is exactly what spec Acceptance Criterion 3 requires.

- [x] Task 12: Create `bin/simpleloop-setup.sh` skeleton + arg parsing. Shebang, HumanSpark file header (per CLAUDE.md global rule), `set -euo pipefail`; positional args `PROJECT_DIR` (required) and `INTERVAL` (default 15); resolve `PROJECT_DIR` to absolute via `cd ... && pwd`; `mkdir -p` for `prompts/` and `.simpleloop/log/` under PROJECT_DIR. Acceptance: `bin/simpleloop-setup.sh /tmp/sl-test-$$` creates `/tmp/sl-test-$$/prompts/` and `/tmp/sl-test-$$/.simpleloop/log/`; running with no args exits non-zero with a usage message.

- [x] Task 13: Implement seed-file copying in `bin/simpleloop-setup.sh` with idempotency (spec Acceptance Criteria 2 + 3). For each of `WORKPLAN.md`, `HANDOFF.md`, `context.md`, `prompts/supervisor.md`, `prompts/coding-agent.md`: copy from `templates/` into `$PROJECT_DIR` IF the destination does not already exist (`if [ ! -f "$dest" ]`); never overwrite. Acceptance: first run on `/tmp/sl-test-$$` copies all five files; second run on the same dir leaves all five files byte-identical (`diff` reports no differences); modifying `HANDOFF.md` between runs preserves the modification.

- [x] Task 14: Implement runner-script generation and crontab installation in `bin/simpleloop-setup.sh`. Generate `$PROJECT_DIR/.simpleloop/run.sh` as a thin wrapper that exports `SIMPLELOOP_PROJECT="$PROJECT_DIR"` and execs `$HOME/bin/simpleloop-run.sh` (matching the briefing's shape — assume the user has already copied `simpleloop-run.sh` to `~/bin/`); `chmod +x` it. Then install/update the crontab line `*/$INTERVAL * * * * $PROJECT_DIR/.simpleloop/run.sh` using the `( crontab -l 2>/dev/null | grep -v "$RUN_SCRIPT" ; echo "$CRON_LINE" ) | crontab -` idempotency idiom from the briefing. Print clear next-step instructions including the tail-logs command. Acceptance: `crontab -l` after running setup contains exactly one line referencing the project's run.sh; running setup twice leaves the crontab with exactly one line, not two.

- [ ] Task 15: STAGE GATE - manual smoke test of installer. Human runs `./bin/simpleloop-setup.sh /tmp/sl-smoke-$$ 30` against an empty throwaway directory and inspects: (a) all expected files present, (b) prompts copied verbatim from templates/, (c) crontab entry installed correctly, (d) re-running does not duplicate or overwrite. Human then `crontab -l | grep -v sl-smoke | crontab -` to clean up. Human review required. Do NOT continue to Stage 4.

---

## Stage 4: Tests (`tests/*.bats`)

bats-core, single dependency. Each test file is independent; the suite must complete in under 30 seconds (spec Acceptance Criterion 6).

- [x] Task 16: Create `tests/fixtures/` with a HANDOFF stub for each STATUS value. Files: `tests/fixtures/handoff_ready.md`, `handoff_blocked.md`, `handoff_needs_human.md`, `handoff_fatal.md`, `handoff_complete.md`. Each contains a minimal valid HANDOFF (top line `STATUS: <VALUE>`, H1 `# HANDOFF`, dummy current-task field). Also create `tests/fixtures/workplan_3_closed.md` (a stub WORKPLAN with three `- [x]` lines and two `- [ ]` lines) and `tests/fixtures/workplan_3_closed_stagnant.md` (identical, used to assert "no change" detection). Acceptance: `ls tests/fixtures/` lists the five HANDOFF files plus the two WORKPLAN files; each HANDOFF starts with `STATUS:` on line 1.

- [x] Task 17: Author `tests/dispatch.bats` covering all five STATUS dispatch paths (spec Acceptance Criterion 1 + 5 + 6). Five `@test` blocks: one per STATUS value. Each test sets `SIMPLELOOP_PROJECT` to a temp dir seeded from the matching fixture, stubs `claude` on `PATH` (a script that prints its args and exits 0), runs `bin/simpleloop-run.sh`, and asserts: for the three halt values, the stub was NOT called and the tick log contains "Halt status detected"; for READY and BLOCKED, the stub WAS called with `--append-system-prompt`, `--print`, `--model`, and the matching prompt file path. Acceptance: `bats tests/dispatch.bats` reports 5/5 passing in under 5 seconds.

- [x] Task 18: Author `tests/failure_counter.bats` covering three-strikes → FATAL (spec Acceptance Criterion 4 + 6). Three `@test` blocks: (a) one failed tick increments the counter file but does NOT change STATUS; (b) three consecutive failed ticks rewrite STATUS to FATAL; (c) a successful tick after two failures resets the counter (the third failure does not trip FATAL). Use a `claude` stub that takes its exit code from an env var so each test can drive deterministic outcomes. Acceptance: `bats tests/failure_counter.bats` reports 3/3 passing.

- [x] Task 19: Author `tests/stagnation_detector.bats` covering 5-consecutive-zero-closure → NEEDS_HUMAN (spec Acceptance Criterion 9 + 6). Three `@test` blocks: (a) five consecutive supervisor ticks against an unchanging WORKPLAN trigger the rewrite to NEEDS_HUMAN; (b) a closure (one extra `- [x]` line) at any point in the run resets the counter; (c) coder ticks (STATUS: READY in fixture) do NOT increment the stagnation counter even when WORKPLAN is unchanged — only supervisor ticks (STATUS: BLOCKED) do. Acceptance: `bats tests/stagnation_detector.bats` reports 3/3 passing.

- [x] Task 20: Author `tests/model_pinning.bats` covering --model flag + log line (spec Acceptance Criterion 10 + 6). Two `@test` blocks: (a) default invocation passes `--model claude-opus-4-7` to the stubbed `claude` and writes `model=claude-opus-4-7` into the tick log; (b) with `SIMPLELOOP_MODEL=claude-sonnet-4-6` exported, both the flag and the log line reflect the override. Acceptance: `bats tests/model_pinning.bats` reports 2/2 passing.

- [x] Task 21: Author `tests/setup_idempotency.bats` covering re-run-leaves-human-files-alone (spec Acceptance Criterion 2 + 3 + 6). Three `@test` blocks: (a) first run creates all five seed files; (b) second run leaves them byte-identical (`diff` returns 0 for each); (c) modifying `HANDOFF.md` between runs preserves the modification. Use `mktemp -d` for the target dir; clean up the test crontab entry in a `teardown` hook. Acceptance: `bats tests/setup_idempotency.bats` reports 3/3 passing; no stray crontab entries remain after the suite runs.

- [ ] Task 22: STAGE GATE - full bats suite green in under 30 seconds (spec Acceptance Criterion 6). Run `bats tests/`. Confirm: all five files green, total wall-clock under 30s. Human spot-checks that the orchestrator and installer work in a real ad-hoc smoke test (run setup against `/tmp/sl-final-$$`, manually edit HANDOFF.md to `STATUS: COMPLETE`, fire one tick, confirm halt, clean up). Human review required. Do NOT continue to Stage 5.

---

## Stage 5: Dogfood on sparkforge

The acceptance test for v1: one full unattended night on sparkforge produces at least one closed task with no FATAL escalation and a coherent morning HANDOFF (spec Acceptance Criterion 7).

- [x] Task 27: Spec invariant audit (class-level inoculation, added 2026-05-08 after the byte-identical fixture drift was caught). Read `docs/plans/2026-05-07-simpleloop-v1.md` and `README.md` end-to-end. For every "must / never / exactly / always / byte-identical / no more than / at least / consecutive / immutable / single source of truth" claim, identify which test (or commit-time gate, or runtime assertion) enforces it. Output a table to `context.md` under "Decisions made during the loop" with columns: `claim | location | enforcing test or gate (or "accepted unenforced — reason")`. While reading, watch for the same drift class that produced the fixture-byte-identity bug (declarative invariant + no active assertion + well-intentioned drift). Done when: the table is in context.md, every claim has a row, every row points at a real test/gate or carries an explicit "accepted unenforced" with reason. Acceptance: `grep -c '^|' context.md` (or equivalent line count of the table) is at least 15; no row says "TODO" or "to verify".

- [x] Task 23: Verify sparkforge prerequisites. Confirm `~/sparkforge/` exists, is a git repository, has a check command that returns non-zero on failure (likely `make check` or `pytest`), and has at least one staging area where green-to-green incremental tasks make sense. Document findings in `context.md` under "Decisions made during the loop" so the morning review is anchored. Acceptance: `context.md` contains a "sparkforge readiness" entry with the discovered check command and a one-paragraph readiness assessment.

- [x] Task 24: Run installer against sparkforge. `cp bin/simpleloop-run.sh ~/bin/simpleloop-run.sh && chmod +x ~/bin/simpleloop-run.sh`, then `bin/simpleloop-setup.sh ~/sparkforge 15`. Confirm crontab line is installed and the seeded files are present in sparkforge. Acceptance: `crontab -l` shows the sparkforge entry; `ls ~/sparkforge/prompts/ ~/sparkforge/.simpleloop/` shows the expected files; `tail -1 ~/sparkforge/HANDOFF.md` includes the seeded `STATUS: READY`.

- [x] Task 25: Author the first sparkforge `WORKPLAN.md` collaboratively with the human. Three or more tasks, each with an explicit `Done when:` testable acceptance criterion (spec hard gate). Human confirms the tasks are real and bounded. Replace the seeded `WORKPLAN.md` from Task 24's install. Acceptance: `~/sparkforge/WORKPLAN.md` contains ≥3 `- [ ]` lines, each with a "Done when:" sentence; human has signed off.

- [x] Task 28: Installer-side fix — extend `bin/simpleloop-setup.sh` to additively patch the target project's `.claude/settings.json` with the three SimpleLoop-required Edit allows (`Edit(HANDOFF.md)`, `Edit(context.md)`, `Edit(WORKPLAN.md)`) and the sibling-deny `Read` patterns. Pattern reference: the existing `merge_settings_json()` in `~/ai-coding-standards/setup.sh` already does additive permission merging; mirror that idiom. If `.claude/settings.json` does not exist, create one with these rules. Acceptance: a bats test seeds a target project's `.claude/settings.json` (or omits it), runs setup, asserts the three Edit allows are present and the sibling-deny set is non-empty; idempotent re-run leaves the file byte-stable.

- [x] Task 29: Add a setup-time validator — after the install, the installer prints a summary of the target project's effective allow/deny rules so the human can sanity-check before the first cron tick. Acceptance: setup output ends with a "Permission summary" block listing the count of allow + deny rules and a one-line warning if `Edit(HANDOFF.md)` is not effectively allowed.

- [ ] Task 30: Re-deploy on sparkforge after Tasks 28-29 land. Pre-flight: kill any existing cron entry, `git stash` any uncommitted state in sparkforge from the first dogfood attempt, re-run `simpleloop-setup.sh ~/sparkforge 15`, verify the permission summary, set `STATUS: READY` after picking a real WORKPLAN task. Acceptance: same as Task 26 — first two ticks live, no FATAL, no permission-denied messages in the tick log, at least one closed task by morning.

- [ ] Task 26: STAGE GATE - final go/no-go before unattended overnight. Watch the first two ticks live (30 minutes if interval is 15): confirm cron fires, the first tick produces a coherent supervisor or coder action, no FATAL is written, the user-level pre-commit hook does not block any commit. If all checks pass, the human leaves the loop running overnight. The next morning, the human reads HANDOFF.md and context.md, runs `git log --oneline ~/sparkforge` to see what closed, and confirms the spec's overnight acceptance criterion is met (≥1 task closed, no FATAL, coherent HANDOFF). Human review required. **Do NOT mark this stage gate complete or output WORKPLAN COMPLETE; the human owns the final sign-off after the morning review.**
