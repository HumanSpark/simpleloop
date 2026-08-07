# D20 Cross-Tracker Citation Rot Detection - Implementation Plan

> ## ✅ COMPLETE — SHIPPED 2026-05-10. THE UNTICKED BOXES BELOW ARE NOT OPEN WORK.
>
> This plan was executed to completion, but its 64 step-level checkboxes were
> never ticked during execution. **`- [ ]` in this file means "nobody ticked
> it", not "not done"** — the exact trap `.claude/rules/specs.md` warns about
> on the consumer side. Do not pick work up from here.
>
> Shipped evidence (verified 2026-08-07):
> - `tests/cites.bats` — **8 tests**, matching the 8 this plan specifies. Green
>   in the current suite (259/259).
> - The rot-check block is live in `bin/simpleloop-run.sh` (`SIMPLELOOP_CITES_EVERY`,
>   startup-once marker + periodic cadence, all four rot checks).
> - Eight commits, `99ee9ae` (scaffold + first test) through `6a5a9ee`
>   (periodic cadence).
> - D20 is documented as a shipped Key Pattern in `CLAUDE.md`.
>
> The boxes are deliberately left unticked rather than back-filled: the
> outcome is verifiable, but that each of 64 TDD micro-steps happened exactly
> as written is not, and inventing that record would be worse than this note.

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Why:** Implementation plan derived from the D20 spec. The spec's full Why is preserved at `docs/plans/2026-05-10-d20-cross-tracker-citation-rot.md`. In short: cross-tracker citation rot survives across sessions because each fresh session re-reads the citing HANDOFF / WORKPLAN and treats stale citations as authoritative. SimpleLoop's existing drift checks (D16/D18/D19) cover same-tracker drift and trajectory drift, not this class.

**Trigger:** SimpleLoop session 2026-05-10, user feedback "I'm not happy about stale superseded stuff like this being a blocker. Also this is the second or third time I tried to move past it." Spec committed in `c545fa7`.

**Goal:** Add a fourth deterministic drift check to SimpleLoop that detects cross-tracker citation rot via opt-in `Cites: <path>[#<task-id>]` lines under WORKPLAN tasks, halting the loop with `STATUS: NEEDS_HUMAN` and a structured drift table when any cited dependency rots.

**Architecture:** ~60-line block in `bin/simpleloop-run.sh` between the D18 sweep (line 149) and the D17 NEXT_TICK_AFTER skip (line 151). The block parses WORKPLAN for `Cites:` lines under open `- [ ]` tasks, runs four rot checks per cite (first-match-wins: `missing-file`, `file-archived`, `task-id-missing`, `task-already-closed`), and on any rot writes a markdown drift table to HANDOFF and rewrites STATUS. Cadence: startup-once via marker file, periodic thereafter via counter+modulo. 8 bats tests in `tests/cites.bats` mirror the `tests/sweep.bats` fixture pattern (stub claude on PATH, fake `$HOME`).

**Tech Stack:** Bash 4+ (existing runtime constraint D4), `grep`/`head`/`sed` (POSIX), bats-core 1.x (existing test runner D5). No new dependencies.

**Spec:** `docs/plans/2026-05-10-d20-cross-tracker-citation-rot.md` (commit `c545fa7`).

---

## File Structure

**Created:**
- `tests/cites.bats` - 8 tests covering all rot reasons, marker behaviour, and periodic cadence. Mirrors `tests/sweep.bats` shape.

**Modified:**
- `bin/simpleloop-run.sh` - new ~60-line block inserted between D18 sweep (ends line 149) and D17 NEXT_TICK_AFTER skip (starts line 151).
- `templates/WORKPLAN.md` - new "Optional `Cites:` line" paragraph parallel to the existing "Optional `Check:` line" paragraph (around line 23).
- `templates/prompts/coding-agent.md` - new paragraph on cross-tracker dependency discipline.
- `templates/prompts/supervisor.md` - new paragraph on verifying `Cites:` lines on cross-project work.
- `CLAUDE.md` - new "Cross-tracker citation rot detection (D20)" entry in Key Patterns section.
- `docs/plans/2026-05-07-simpleloop-v1.md` - new Decision 20 entry under "Decisions Made".

**Decomposition rationale:** The orchestrator block and bats file are tightly coupled (TDD demands the test fail before the code exists). The five doc files are independent: each touches a different file with no shared imports, no shared types, no execution order between them. Stage B exploits this for parallel subagent dispatch.

---

## Stage A: Parser core (sequential, TDD)

Each task is one TDD pair: write failing test, run red, write minimum-viable implementation, run green, commit. The first task establishes the scaffold (case wrap + marker write); subsequent tasks extend the parser one rot-check at a time.

### Task 1: Scaffold + no-Cites silent-skip behaviour

**Files:**
- Create: `tests/cites.bats`
- Modify: `bin/simpleloop-run.sh` (insert new block after line 149, before line 151)

- [ ] **Step 1: Write tests/cites.bats with setup/teardown scaffold + first failing test**

Create `tests/cites.bats` with:

```bash
#!/usr/bin/env bats
# File: tests/cites.bats
# Purpose: Verify cross-tracker citation rot detection (spec Decision 20).
# Project: simpleloop | Date: 2026-05-10
#
# Eight tests:
#   (a) WORKPLAN with no Cites: lines -> silent skip, marker created
#   (b) Cites: missing-file -> rot detected, STATUS=NEEDS_HUMAN
#   (c) Cites: file-archived (^> **ARCHIVED YYYY-MM-DD in first 20 lines)
#       -> rot detected
#   (d) Cites: task-id-missing -> rot detected
#   (e) Cites: task-already-closed (line matches ^- \[x\].*\b<tid>\b)
#       -> rot detected
#   (f) Cites: live tracker, live [ ] task with task-id present -> no rot
#   (g) marker behaviour: written once, skipped on tick 2,
#       SIMPLELOOP_FORCE_CITES=1 re-runs
#   (h) periodic cadence: SIMPLELOOP_CITES_EVERY=10 default fires every
#       10th tick post-marker; SIMPLELOOP_CITES_EVERY=0 disables periodic
#
# Pattern mirrors tests/sweep.bats: stub-claude on PATH so we can verify
# whether dispatch occurred.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/claude-invocations"
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
echo "MOCK-CLAUDE called" >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

current_status() {
    grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'
}

@test "(cites) WORKPLAN with no Cites: lines -> silent skip, marker created" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: do something. Done when: green.
- [ ] Task 2: do another. Done when: green.
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"
}
```

- [ ] **Step 2: Run test to verify it fails**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: FAIL on `[ -f "$TESTDIR/.simpleloop/cites_checked_once" ]` (file does not exist because no orchestrator code creates it yet).

- [ ] **Step 3: Insert the scaffold block in bin/simpleloop-run.sh**

After line 149 (the end of the D18 sweep `case` block, the line containing only `esac`), and before line 151 (the comment `# --- Self-regulating skip (NEXT_TICK_AFTER, spec Decision 17) ---`), insert:

```bash
# --- Cross-tracker citation rot check (spec Decision 20) ---
# Verifies that opt-in `Cites: <path>[#<task-id>]` lines under WORKPLAN
# tasks point at live work, not at archived plans or completed tasks.
# Four rot modes (first match wins): missing-file, file-archived,
# task-id-missing, task-already-closed. Runs once at install (marker:
# .simpleloop/cites_checked_once; force re-run via
# SIMPLELOOP_FORCE_CITES=1) and periodically thereafter (every
# SIMPLELOOP_CITES_EVERY ticks, default 10; counter:
# .simpleloop/cites_check_count; 0 disables periodic but startup-once
# still runs). On rot: STATUS=NEEDS_HUMAN, drift table appended to
# HANDOFF, exit 0 (skip-style, no fail-count bump). Trigger:
# 2026-05-10 user feedback re sparkforge 18i/18j/18k surviving as
# fake blockers across 2-3 sessions despite supersession.
CITES_MARKER="$PROJECT_DIR/.simpleloop/cites_checked_once"
CITES_COUNT_FILE="$PROJECT_DIR/.simpleloop/cites_check_count"
CITES_EVERY="${SIMPLELOOP_CITES_EVERY:-10}"
[[ "$CITES_EVERY" =~ ^[0-9]+$ ]] || CITES_EVERY=10
case "$STATUS" in
    READY|BLOCKED)
        if [ ! -f "$CITES_MARKER" ] || [ "${SIMPLELOOP_FORCE_CITES:-0}" = "1" ]; then
            mkdir -p "$(dirname "$CITES_MARKER")"
            touch "$CITES_MARKER"
            echo "Cites check: scaffold ran (no Cites: parsing yet)." | tee -a "$LOG_FILE"
        fi
        ;;
esac
```

This is the minimum scaffold to pass Task 1's test. Subsequent tasks extend the body inside the `if` block.

- [ ] **Step 4: Run test to verify it passes**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: PASS on the single test. Output shows `1 test, 0 failures`.

- [ ] **Step 5: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats bin/simpleloop-run.sh
git commit -m "feat(cites): D20 scaffold + first bats test (no-Cites silent skip)"
```

---

### Task 2: missing-file rot detection

**Files:**
- Modify: `tests/cites.bats` (append second test)
- Modify: `bin/simpleloop-run.sh` (extend the cites block with parser + missing-file check + drift writer)

- [ ] **Step 1: Append the failing test**

Append to `tests/cites.bats` (after the first `@test`):

```bash
@test "(cites) Cites: pointing at non-existent file -> missing-file rot" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: /tmp/this-file-definitely-does-not-exist-d20-test
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]
    [ ! -f "$CLAUDE_LOG" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'Task 30' "$TESTDIR/HANDOFF.md"
    grep -qF 'missing-file' "$TESTDIR/HANDOFF.md"
}
```

- [ ] **Step 2: Run tests to verify the new one fails**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 1 PASS, 1 FAIL. The new test fails because the orchestrator does not yet parse `Cites:` lines or write a drift section.

- [ ] **Step 3: Replace the scaffold body with the parser + missing-file check + drift writer**

In `bin/simpleloop-run.sh`, replace the body of the `if [ ! -f "$CITES_MARKER" ] || ...` block (the `mkdir`/`touch`/`echo` triple) with:

```bash
            if [ -f "$WORKPLAN" ]; then
                echo "Running cross-tracker citation rot check..." | tee -a "$LOG_FILE"
                rot_lines=()
                current_task=""
                while IFS= read -r line; do
                    if [[ "$line" =~ ^-\ \[\ \]\ (Task[^.:]*) ]]; then
                        current_task="${BASH_REMATCH[1]}"
                    elif [[ "$line" =~ ^[[:space:]]+Cites:[[:space:]]*(.+)$ ]] && [ -n "$current_task" ]; then
                        cite_raw="${BASH_REMATCH[1]}"
                        cite_path="${cite_raw%%#*}"
                        cite_path="${cite_path/#\~/$HOME}"
                        cite_tid=""
                        if [[ "$cite_raw" == *"#"* ]]; then
                            cite_tid="${cite_raw#*#}"
                        fi
                        rot=""
                        if [ ! -f "$cite_path" ]; then
                            rot="missing-file"
                        fi
                        if [ -n "$rot" ]; then
                            rot_lines+=("| ${current_task} | \`${cite_raw}\` | ${rot} |")
                            echo "  rot: ${current_task} -> ${cite_raw} (${rot})" | tee -a "$LOG_FILE"
                        fi
                    elif [[ "$line" =~ ^- ]]; then
                        current_task=""
                    fi
                done < "$WORKPLAN"

                if [ "${#rot_lines[@]}" -gt 0 ]; then
                    sed -i 's/^STATUS:.*/STATUS: NEEDS_HUMAN/' "$HANDOFF"
                    {
                        echo ""
                        echo "## Cross-tracker citation rot detected ($(date '+%Y-%m-%d %H:%M:%S'))"
                        echo ""
                        echo "The following \`Cites:\` dependencies are no longer live:"
                        echo ""
                        echo "| WORKPLAN task | Cites | Rot reason |"
                        echo "|---------------|-------|------------|"
                        printf '%s\n' "${rot_lines[@]}"
                        echo ""
                        echo "Reconcile (close the task, retarget the citation, or remove"
                        echo "the \`Cites:\` line) and reset STATUS to READY. Re-run the"
                        echo "check ahead of schedule with \`SIMPLELOOP_FORCE_CITES=1\` for"
                        echo "the next tick."
                    } >> "$HANDOFF"
                    mkdir -p "$(dirname "$CITES_MARKER")"
                    touch "$CITES_MARKER"
                    echo "Citation rot detected. STATUS rewritten to NEEDS_HUMAN. ${#rot_lines[@]} cite(s) flagged." | tee -a "$LOG_FILE"
                    exit 0
                fi
                mkdir -p "$(dirname "$CITES_MARKER")"
                touch "$CITES_MARKER"
                echo "Cites check: no rot detected." | tee -a "$LOG_FILE"
            fi
```

(The `mkdir -p`/`touch` lines now live inside the `if [ -f "$WORKPLAN" ]` block, both for the no-rot and rot-detected branches. The earlier scaffold's standalone touch goes away.)

- [ ] **Step 4: Run tests to verify both pass**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 2 PASS, 0 FAIL.

- [ ] **Step 5: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats bin/simpleloop-run.sh
git commit -m "feat(cites): parser + missing-file rot detection"
```

---

### Task 3: file-archived rot detection

**Files:**
- Modify: `tests/cites.bats` (append third test)
- Modify: `bin/simpleloop-run.sh` (add the second `elif` branch)

- [ ] **Step 1: Append the failing test**

Append to `tests/cites.bats`:

```bash
@test "(cites) Cites: file with ARCHIVED header -> file-archived rot" {
    # Create a fake archived plan file with the canonical header.
    ARCHIVED_FILE="$TESTDIR/fake_archived_plan.md"
    cat > "$ARCHIVED_FILE" <<'EOF'
> **ARCHIVED 2026-05-10.** This was WORKPLAN.md at the repo root from
> 2026-04-22 through 2026-05-10. Stage 1 + the first half of Stage 2b
> shipped; remaining work was superseded by downstream pivots.

# WORKPLAN - Fill-blank Component System

- [ ] Task 18i: Refresh the fixture book.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $ARCHIVED_FILE#18i
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'file-archived' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}
```

- [ ] **Step 2: Run tests to verify the new one fails**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 2 PASS, 1 FAIL. The new test fails because the orchestrator only checks `missing-file` (the file exists, so no rot is reported despite the ARCHIVED header).

- [ ] **Step 3: Add the second rot check in bin/simpleloop-run.sh**

In the cites block, after the `if [ ! -f "$cite_path" ]; then rot="missing-file"; fi` line, replace with:

```bash
                        if [ ! -f "$cite_path" ]; then
                            rot="missing-file"
                        elif head -20 "$cite_path" 2>/dev/null | grep -qE '^> \*\*ARCHIVED [0-9]{4}-[0-9]{2}-[0-9]{2}\b'; then
                            rot="file-archived"
                        fi
```

- [ ] **Step 4: Run tests to verify all three pass**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 3 PASS, 0 FAIL.

- [ ] **Step 5: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats bin/simpleloop-run.sh
git commit -m "feat(cites): file-archived rot detection (ARCHIVED header in first 20 lines)"
```

---

### Task 4: task-id-missing rot detection

**Files:**
- Modify: `tests/cites.bats` (append fourth test)
- Modify: `bin/simpleloop-run.sh` (add the third `elif` branch)

- [ ] **Step 1: Append the failing test**

Append to `tests/cites.bats`:

```bash
@test "(cites) Cites: file live but task-id absent -> task-id-missing rot" {
    LIVE_FILE="$TESTDIR/fake_live_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 5: build the report.
- [ ] Task 6: ship the report.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $LIVE_FILE#999
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'task-id-missing' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}
```

- [ ] **Step 2: Run tests to verify the new one fails**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 3 PASS, 1 FAIL. The new test fails because the orchestrator does not yet check for task-id presence.

- [ ] **Step 3: Add the third rot check in bin/simpleloop-run.sh**

Extend the rot-check chain to:

```bash
                        if [ ! -f "$cite_path" ]; then
                            rot="missing-file"
                        elif head -20 "$cite_path" 2>/dev/null | grep -qE '^> \*\*ARCHIVED [0-9]{4}-[0-9]{2}-[0-9]{2}\b'; then
                            rot="file-archived"
                        elif [ -n "$cite_tid" ] && ! grep -qF "$cite_tid" "$cite_path"; then
                            rot="task-id-missing"
                        fi
```

- [ ] **Step 4: Run tests to verify all four pass**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 4 PASS, 0 FAIL.

- [ ] **Step 5: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats bin/simpleloop-run.sh
git commit -m "feat(cites): task-id-missing rot detection"
```

---

### Task 5: task-already-closed rot detection

**Files:**
- Modify: `tests/cites.bats` (append fifth test)
- Modify: `bin/simpleloop-run.sh` (add the fourth `elif` branch)

- [ ] **Step 1: Append the failing test**

Append to `tests/cites.bats`:

```bash
@test "(cites) Cites: task already [x] -> task-already-closed rot" {
    LIVE_FILE="$TESTDIR/fake_closed_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [x] Task 19: FillBlankGate. Shipped 2026-04-30.
- [ ] Task 20: next thing.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $LIVE_FILE#19
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'task-already-closed' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}
```

- [ ] **Step 2: Run tests to verify the new one fails**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 4 PASS, 1 FAIL. The new test fails because the cite passes the first three checks (file exists, not archived, task-id present) but no fourth check exists.

- [ ] **Step 3: Add the fourth rot check in bin/simpleloop-run.sh**

Extend the chain to:

```bash
                        if [ ! -f "$cite_path" ]; then
                            rot="missing-file"
                        elif head -20 "$cite_path" 2>/dev/null | grep -qE '^> \*\*ARCHIVED [0-9]{4}-[0-9]{2}-[0-9]{2}\b'; then
                            rot="file-archived"
                        elif [ -n "$cite_tid" ] && ! grep -qF "$cite_tid" "$cite_path"; then
                            rot="task-id-missing"
                        elif [ -n "$cite_tid" ] && grep -E "^- \[x\].*\b${cite_tid}\b" "$cite_path" >/dev/null 2>&1; then
                            rot="task-already-closed"
                        fi
```

- [ ] **Step 4: Run tests to verify all five pass**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 5 PASS, 0 FAIL.

- [ ] **Step 5: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats bin/simpleloop-run.sh
git commit -m "feat(cites): task-already-closed rot detection"
```

---

### Task 6: live-tracker live-task no-rot regression

**Files:**
- Modify: `tests/cites.bats` (append sixth test)
- (No orchestrator change expected.)

- [ ] **Step 1: Append the regression test**

Append to `tests/cites.bats`:

```bash
@test "(cites) Cites: live tracker, live [ ] task with id present -> no rot" {
    LIVE_FILE="$TESTDIR/fake_healthy_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 19: FillBlankGate.
  Done when: gate fires.
- [ ] Task 20: next thing.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $LIVE_FILE#19
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "READY" ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]
    [ -f "$CLAUDE_LOG" ]
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"
}
```

- [ ] **Step 2: Run tests; expect immediate green**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 6 PASS, 0 FAIL. (No code change because this is a regression test — the four-check chain should already let this case through cleanly.)

If the test fails: investigate which rot check fired incorrectly. Most likely cause is a regex too greedy in `task-id-missing` (e.g. partial-string match). Fix to ensure `grep -qF` semantics are honoured.

- [ ] **Step 3: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats
git commit -m "test(cites): regression test for live-tracker live-task no-rot path"
```

---

### Task 7: marker startup behaviour + force-override

**Files:**
- Modify: `tests/cites.bats` (append seventh test combining marker-skip and force-rerun)
- (No orchestrator change expected — the marker logic was added in Task 1 and force-check was already in the `if` condition.)

- [ ] **Step 1: Append the marker behaviour test**

Append to `tests/cites.bats`:

```bash
@test "(cites) marker prevents re-run on tick 2; SIMPLELOOP_FORCE_CITES=1 re-runs" {
    # Tick 1: WORKPLAN with passing cite, no rot, marker created.
    LIVE_FILE="$TESTDIR/fake_healthy_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 19: FillBlankGate.
EOF
    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Cites: $LIVE_FILE#19
EOF
    SIMPLELOOP_CITES_EVERY=0 run "$ORCHESTRATOR"  # disable periodic for this test
    [ "$status" -eq 0 ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]

    # Tick 2: archive the cited file. Without force, the cites check must NOT
    # fire (marker present, periodic disabled), so STATUS stays READY.
    cat > "$LIVE_FILE" <<'EOF'
> **ARCHIVED 2026-05-15.** Whole file is now archived.

# WORKPLAN

- [ ] Task 19: FillBlankGate.
EOF
    rm -f "$CLAUDE_LOG"
    SIMPLELOOP_CITES_EVERY=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"

    # Tick 3: same archived state, but SIMPLELOOP_FORCE_CITES=1 -> rot detected.
    rm -f "$CLAUDE_LOG"
    SIMPLELOOP_CITES_EVERY=0 SIMPLELOOP_FORCE_CITES=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    [ ! -f "$CLAUDE_LOG" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'file-archived' "$TESTDIR/HANDOFF.md"
}
```

- [ ] **Step 2: Run tests; expect immediate green**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 7 PASS, 0 FAIL. The scaffold from Task 1 already handles the marker-presence check and the force override; this test just exercises both paths.

If the test fails on the tick-2 assertion (STATUS changed to NEEDS_HUMAN despite marker present): the `if [ ! -f "$CITES_MARKER" ] || [ "${SIMPLELOOP_FORCE_CITES:-0}" = "1" ]` condition is wrong — verify it short-circuits correctly.

- [ ] **Step 3: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats
git commit -m "test(cites): marker startup-once + SIMPLELOOP_FORCE_CITES override"
```

---

### Task 8: periodic cadence (SIMPLELOOP_CITES_EVERY)

**Files:**
- Modify: `tests/cites.bats` (append eighth test)
- Modify: `bin/simpleloop-run.sh` (add the periodic counter+modulo branch)

- [ ] **Step 1: Append the periodic cadence test**

Append to `tests/cites.bats`:

```bash
@test "(cites) periodic: SIMPLELOOP_CITES_EVERY=N fires every Nth post-marker; N=0 disables" {
    # Setup: passing cite, marker pre-created (simulate post-tick-1 state).
    LIVE_FILE="$TESTDIR/fake_healthy_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 19: FillBlankGate.
EOF
    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Cites: $LIVE_FILE#19
EOF
    mkdir -p "$TESTDIR/.simpleloop"
    touch "$TESTDIR/.simpleloop/cites_checked_once"

    # SIMPLELOOP_CITES_EVERY=3: counter increments to 3 on tick 3, fires.
    # Archive the cited file so the firing tick will detect rot.
    cat > "$LIVE_FILE" <<'EOF'
> **ARCHIVED 2026-05-15.** Archived for the test.

# WORKPLAN
EOF

    # Tick 1 (counter goes 0 -> 1, no fire).
    SIMPLELOOP_CITES_EVERY=3 run "$ORCHESTRATOR"
    [ "$(current_status)" = "READY" ]
    [ "$(cat "$TESTDIR/.simpleloop/cites_check_count")" = "1" ]

    # Tick 2 (counter 1 -> 2, no fire).
    SIMPLELOOP_CITES_EVERY=3 run "$ORCHESTRATOR"
    [ "$(current_status)" = "READY" ]
    [ "$(cat "$TESTDIR/.simpleloop/cites_check_count")" = "2" ]

    # Tick 3 (counter 2 -> 3, fires + resets to 0).
    SIMPLELOOP_CITES_EVERY=3 run "$ORCHESTRATOR"
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    [ "$(cat "$TESTDIR/.simpleloop/cites_check_count")" = "0" ]

    # Reset for next sub-scenario: human resets STATUS, removes drift section.
    cp "$REPO_ROOT/tests/fixtures/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    # SIMPLELOOP_CITES_EVERY=0 disables periodic; 100 ticks, no fire.
    rm -f "$TESTDIR/.simpleloop/cites_check_count"
    for i in $(seq 1 5); do
        SIMPLELOOP_CITES_EVERY=0 run "$ORCHESTRATOR"
        [ "$(current_status)" = "READY" ]
    done
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"
    [ ! -f "$TESTDIR/.simpleloop/cites_check_count" ]
}
```

- [ ] **Step 2: Run tests to verify the new one fails**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 7 PASS, 1 FAIL. The new test fails because the orchestrator does not yet have the periodic counter logic (only startup-once + force).

- [ ] **Step 3: Add the periodic counter branch to bin/simpleloop-run.sh**

Restructure the cites block's outer `if` condition to handle three paths: startup-once, periodic, or skip. Replace the current condition:

```bash
        if [ ! -f "$CITES_MARKER" ] || [ "${SIMPLELOOP_FORCE_CITES:-0}" = "1" ]; then
            if [ -f "$WORKPLAN" ]; then
                # ... parser body ...
            fi
        fi
```

with:

```bash
        run_cites_check=0
        if [ ! -f "$CITES_MARKER" ] || [ "${SIMPLELOOP_FORCE_CITES:-0}" = "1" ]; then
            run_cites_check=1  # startup-once or forced (no counter touch)
        elif [ "$CITES_EVERY" -gt 0 ]; then
            CCOUNT=$(cat "$CITES_COUNT_FILE" 2>/dev/null || echo 0)
            [[ "$CCOUNT" =~ ^[0-9]+$ ]] || CCOUNT=0
            CCOUNT=$((CCOUNT + 1))
            if [ "$CCOUNT" -ge "$CITES_EVERY" ]; then
                run_cites_check=1
                echo "0" > "$CITES_COUNT_FILE"
            else
                echo "$CCOUNT" > "$CITES_COUNT_FILE"
            fi
        fi

        if [ "$run_cites_check" -eq 1 ] && [ -f "$WORKPLAN" ]; then
            # ... parser body unchanged ...
        fi
```

The parser body (the `while IFS= read -r line` loop and the rot-write block) stays the same; only the gating logic above it changes.

- [ ] **Step 4: Run tests to verify all eight pass**

Run: `cd ~/simpleloop && bats tests/cites.bats`
Expected: 8 PASS, 0 FAIL.

- [ ] **Step 5: Commit**

```bash
cd ~/simpleloop
git add tests/cites.bats bin/simpleloop-run.sh
git commit -m "feat(cites): periodic cadence via SIMPLELOOP_CITES_EVERY counter"
```

---

## Stage B: Documentation harmonisation (parallel-safe)

The five doc updates touch independent files. They can be dispatched in parallel via subagents, each owning exactly one file. No shared state, no shared imports, no execution order constraint.

### Task 9: Documentation harmonisation (5 parallel subagents)

**Files (one subagent each):**
- Modify: `templates/WORKPLAN.md`
- Modify: `templates/prompts/coding-agent.md`
- Modify: `templates/prompts/supervisor.md`
- Modify: `CLAUDE.md`
- Modify: `docs/plans/2026-05-07-simpleloop-v1.md`

- [ ] **Step 1: Dispatch five subagents in parallel (one per file)**

Send a single message with five `Agent` tool calls. Each agent gets a self-contained brief. **Use `general-purpose` subagent type for each.** Confirmed independent: no file imports another, no test depends on multiple files in this set.

**Subagent 1 — `templates/WORKPLAN.md`:**

> Add an "Optional `Cites:` line" paragraph immediately after the existing "Optional `Check:` line" paragraph (currently around lines 23-35). The new paragraph documents the spec D20 syntax. Mirror the existing `Check:` paragraph's structure: introductory sentence, Then a multi-line description, then an `Example:` block, then a re-run note.
>
> The new paragraph (drop in verbatim, adapting to surrounding indentation):
>
> ```markdown
> - **Optional `Cites:` line** for the cross-tracker citation rot
>   check (spec Decision 20). After a task line, on the next line
>   indented by two spaces, write `Cites: <path>[#<task-id>]`. Multiple
>   `Cites:` lines per task are allowed (one per line, not
>   comma-separated). The orchestrator verifies the cited file exists,
>   does not contain a `> **ARCHIVED YYYY-MM-DD` header in its first
>   20 lines, and (if `#<task-id>` is supplied) that the task ID
>   appears in the file and is not already `- [x]`. Tasks without a
>   `Cites:` line are silently skipped. Runs once at install (marker
>   `.simpleloop/cites_checked_once`; force re-run via
>   `SIMPLELOOP_FORCE_CITES=1`) and periodically thereafter (every
>   `SIMPLELOOP_CITES_EVERY` ticks, default 10; `0` disables periodic
>   but startup still runs). On rot: `STATUS: NEEDS_HUMAN` plus a
>   "Cross-tracker citation rot detected" section appended to HANDOFF.
>   Example:
>     `- [ ] Task 30: re-deploy on sparkforge.`
>     `  Cites: ~/sparkforge/WORKPLAN.md#19`
> ```
>
> Verify by running: `grep -A 1 'Optional .Cites' templates/WORKPLAN.md` and confirming the example block appears.

**Subagent 2 — `templates/prompts/coding-agent.md`:**

> Append a paragraph to the existing prompt content (typical position: after the existing "Self-pacing (optional)" section that mentions D17). The paragraph teaches the coding-agent to use the `Cites:` syntax when proposing tasks with cross-project dependencies.
>
> Drop in verbatim:
>
> ```markdown
> ## Cross-tracker citations (optional, spec Decision 20)
>
> When you propose a WORKPLAN task that depends on work in another
> project's tracker (a sibling repo's WORKPLAN.md, an upstream package,
> a paired service), add `Cites: <path>[#<task-id>]` lines under the
> task so the orchestrator can detect citation rot. Use one `Cites:`
> line per dependency. The path is filesystem-local (tilde-expanded);
> the optional `#<task-id>` is the literal task identifier as it
> appears in the cited file (e.g. `#19`, `#T30`, `#18i`).
>
> Do NOT paraphrase external dependencies in HANDOFF prose alone -
> the loop will not see them, and stale citations will silently
> compound across sessions (the failure mode that bit
> sparkforge 18i/18j/18k across three sessions in May 2026).
> Cross-project dependencies belong in the WORKPLAN contract, not in
> runtime narrative.
> ```
>
> Verify by running: `grep -c 'Cites:' templates/prompts/coding-agent.md` and confirming at least 2 hits.

**Subagent 3 — `templates/prompts/supervisor.md`:**

> Append a paragraph to the existing prompt content (typical position: after the existing "Regrounding ticks" section that mentions D19). The paragraph teaches the supervisor to verify cross-tracker citations are formalised.
>
> Drop in verbatim:
>
> ```markdown
> ## Cross-tracker citation discipline (spec Decision 20)
>
> When approving coder work that introduces a cross-project dependency
> (mentions another repo's WORKPLAN.md, awaits another project's
> attestation, blocks on external work), verify the affected WORKPLAN
> task carries a `Cites: <path>[#<task-id>]` line. If the dependency
> is only described in HANDOFF prose, request that the next coder tick
> add the formal `Cites:` line before further work proceeds. Untracked
> cross-project dependencies silently rot across sessions; the
> orchestrator can only verify what the WORKPLAN contract makes
> explicit.
> ```
>
> Verify by running: `grep -c 'Cites:' templates/prompts/supervisor.md` and confirming at least 2 hits.

**Subagent 4 — `CLAUDE.md`:**

> Add an entry to the "Key Patterns" section. The section currently lists patterns like "STATUS-driven dispatch", "Asynchronous handoff", "Three-strikes circuit breaker", "Supervisor cites evidence", "Cwd anchoring (D14)", "Done-when sweep (D18)", "NEXT_TICK_AFTER self-pacing (D17)", "Periodic regrounding (D19)". Append a new bullet at the end of that list:
>
> ```markdown
> - **Cross-tracker citation rot detection (D20):** opt-in `Cites: <path>[#<task-id>]` syntax under WORKPLAN tasks. Four rot reasons checked first-match-wins: missing-file, file-archived (`> **ARCHIVED YYYY-MM-DD` header in first 20 lines), task-id-missing, task-already-closed. Cadence: startup-once (marker `.simpleloop/cites_checked_once`, force re-run via `SIMPLELOOP_FORCE_CITES=1`) plus periodic (every `SIMPLELOOP_CITES_EVERY=10` ticks; `0` disables periodic). On rot: `STATUS: NEEDS_HUMAN` plus a "Cross-tracker citation rot detected" markdown table appended to HANDOFF. Loud-failure default per `.claude/rules/safe-defaults.md`.
> ```
>
> Also update the "How It Evolved" section: append a new entry **4** under the existing list (entries 1-3 are present already), reading:
>
> ```markdown
> 4. **v1.6 D20 (2026-05-10):** Cross-tracker citation rot detection shipped as Decision 20 - opt-in `Cites:` syntax under WORKPLAN tasks, four rot checks (missing/archived/missing-id/closed), startup-once + periodic cadence (`SIMPLELOOP_CITES_EVERY=10`), halt-on-rot. Trigger: sparkforge 18i/18j/18k surviving as fake blockers across 2-3 simpleloop sessions despite supersession by Forge Patterns Phase F. Bats suite 50 -> 58.
> ```
>
> Verify by running: `grep -c 'D20' CLAUDE.md` and confirming at least 3 hits (Key Patterns entry, How It Evolved entry, plus possibly the test count update).
>
> Also bump the test count in the Testing section from "50 tests across 12 files" to "58 tests across 13 files".

**Subagent 5 — `docs/plans/2026-05-07-simpleloop-v1.md`:**

> Add a "Decision 20" entry to the "Decisions Made" section, immediately after the existing Decision 19. The spec for D20 lives at `docs/plans/2026-05-10-d20-cross-tracker-citation-rot.md` (commit `c545fa7`); this entry is the cross-reference, not a re-statement.
>
> Drop in verbatim:
>
> ```markdown
> - D20: Cross-tracker citation rot detection. New opt-in `Cites: <path>[#<task-id>]` syntax under WORKPLAN tasks. Four rot reasons checked first-match-wins: missing-file, file-archived (regex on first 20 lines for `> **ARCHIVED YYYY-MM-DD`), task-id-missing, task-already-closed. Cadence: startup-once (marker `.simpleloop/cites_checked_once`, force via `SIMPLELOOP_FORCE_CITES=1`) plus periodic (every `SIMPLELOOP_CITES_EVERY` ticks; default 10; counter `.simpleloop/cites_check_count`; 0 disables periodic but startup still runs). On rot: `STATUS: NEEDS_HUMAN` plus structured "Cross-tracker citation rot detected" markdown table appended to HANDOFF. Halt-on-rot is the safe-default per `.claude/rules/safe-defaults.md` four-question review (warn-only is the exact silent-failure mode that triggered this spec). Full spec at `docs/plans/2026-05-10-d20-cross-tracker-citation-rot.md`. Trigger: sparkforge 18i/18j/18k surviving as fake blockers across 2-3 simpleloop sessions despite supersession by Forge Patterns Phase F. Shipped 2026-05-10.
> ```
>
> Verify by running: `grep -c '^- D20:' docs/plans/2026-05-07-simpleloop-v1.md` and confirming exactly 1 hit.

- [ ] **Step 2: After all five subagents return, verify each file with the named verification command**

For each subagent, run its verification command. If any verification fails, dispatch a follow-up to that subagent (not all five) with the specific gap.

- [ ] **Step 3: Commit the doc updates as one commit**

```bash
cd ~/simpleloop
git add templates/WORKPLAN.md templates/prompts/coding-agent.md templates/prompts/supervisor.md CLAUDE.md docs/plans/2026-05-07-simpleloop-v1.md
git commit -m "docs(d20): documentation harmonisation for cross-tracker citation rot

Updates the templates, agent prompts, CLAUDE.md key patterns, How It
Evolved, test count, and v1 spec Decision 20 entry to reflect the
shipped D20 feature. Each file independently authored by a parallel
subagent; no cross-file coordination required."
```

---

## Stage C: Verification + STAGE GATE

### Task 10: Full bats suite green at 58/58, class-level inoculation sweep

**Files:**
- (No edits expected; this is a verification + sweep task.)

- [ ] **Step 1: Run the full bats suite**

Run: `cd ~/simpleloop && bats tests/`
Expected: 58 tests, 0 failures, runtime under 10 seconds.

If any non-cites test breaks: investigate. Most likely culprit is a regression in the orchestrator block where the new code interferes with an existing flow (e.g. the new `case` block consumes a STATUS that should have fallen through). Read the failure carefully, fix the orchestrator, re-run.

- [ ] **Step 2: Class-level inoculation sweep**

Per `.claude/rules/development-discipline.md` "Class-level inoculation": when a new class of bug is fixed, sweep for sibling instances. Class here is "tracker invariant declared but unenforced".

Run these greps and inspect each hit:

```bash
cd ~/simpleloop
# Look for prose citations of other-project trackers in HANDOFF and context.md
grep -nE '~/[a-z][a-z0-9_-]+/(WORKPLAN|HANDOFF)\.md' HANDOFF.md context.md docs/plans/*.md
# Look for "blocked on" / "pending" / "awaiting" prose that might reference other projects
grep -niE 'blocked on|pending|awaiting' HANDOFF.md | grep -i 'sparkforge\|voxmachina\|sparkdash\|sparkcore\|clearmail'
```

For each hit:
- If the cited tracker is the live root WORKPLAN of the cited project AND the cited task is open `[ ]`: leave it (this is the target case).
- If the cited tracker is archived OR the cited task is closed: this is rot. Reconcile: either close the citing task with a deviation note, retarget the citation, or open a follow-up issue.
- If no other-project citations exist: record in HANDOFF.md "Class-level sweep result" subsection: `2026-05-10 D20 sweep: zero other-project citations in HANDOFF / context / docs.`

- [ ] **Step 3: Sanity-check the orchestrator runs cleanly on simpleloop's own project (smoke test)**

Run: `cd ~/simpleloop && SIMPLELOOP_PROJECT=$PWD bash bin/simpleloop-run.sh 2>&1 | tail -20`
Expected: a real tick log including "Running cross-tracker citation rot check..." (because simpleloop's own WORKPLAN has no `Cites:` lines yet, so it should silently no-op and write the marker).

If the smoke test reports rot: investigate the WORKPLAN — there is real rot to reconcile.

- [ ] **Step 4: Commit any sweep-result artefacts**

If the sweep produced changes (deviation notes, citation reconciliations, "swept clean" record), commit:

```bash
cd ~/simpleloop
git add HANDOFF.md  # or whichever files the sweep touched
git commit -m "docs(d20): class-level inoculation sweep result"
```

If the sweep produced no changes (clean repo), no commit is needed.

---

### Task 11: STAGE GATE (D20 ready for human attestation)

**Files:** none.

- [ ] **Step 1: Update HANDOFF.md to reflect D20 ship and reset Current Task**

Open `HANDOFF.md` and:
- Update the `**Last updated:** ...` line to `**Last updated:** 2026-05-10 (D20 cross-tracker citation rot detection shipped)`.
- Update the Current Task block to note D20 is shipped, T30 is unblocked of the cross-tracker concern (it remains decision-pending from the prior session), and the Bats suite is at 58/58.
- Append a "Last Action" entry summarising the D20 ship (cite the new commits).

- [ ] **Step 2: Stop here. Do NOT mark this STAGE GATE complete.**

Per project rule "Coder cannot tick STAGE GATE tasks": leave this task unchecked. Report to the human:

> "D20 implementation complete. Bats suite 58/58 green. Sweep clean (or N reconciliations applied). Smoke test passes. Spec D20 fully implemented. STAGE GATE T11 awaits your sign-off."

- [ ] **Step 3: Commit the HANDOFF refresh**

```bash
cd ~/simpleloop
git add HANDOFF.md
git commit -m "docs(handoff): D20 shipped — bats 58/58, awaiting STAGE GATE sign-off"
```

---

## Self-Review Notes

**Spec coverage:** All 14 acceptance criteria from `docs/plans/2026-05-10-d20-cross-tracker-citation-rot.md` map to tasks above:
- AC #1 (8 bats green, suite 50→58): Tasks 1-8 + verification in Task 10.
- AC #2 (no Cites silent skip): Task 1.
- AC #3 (live cite no rot): Task 6.
- AC #4 (missing-file rot): Task 2.
- AC #5 (file-archived rot): Task 3.
- AC #6 (task-id-missing rot): Task 4.
- AC #7 (task-already-closed rot): Task 5.
- AC #8 (marker behaviour + force): Task 7.
- AC #9 (periodic cadence default): Task 8.
- AC #10 (CITES_EVERY=0 disables): Task 8.
- AC #11 (templates/WORKPLAN.md docs): Task 9 subagent 1.
- AC #12 (prompt updates): Task 9 subagents 2 + 3.
- AC #13 (CLAUDE.md Key Patterns): Task 9 subagent 4.
- AC #14 (Decision 20 entry): Task 9 subagent 5.

**Placeholder scan:** No "TBD" / "TODO" / "implement later" / "fill in details" anywhere. Every code block is complete and runnable.

**Type consistency:** Variable names used consistently across tasks: `CITES_MARKER`, `CITES_COUNT_FILE`, `CITES_EVERY`, `cite_raw`, `cite_path`, `cite_tid`, `rot`, `rot_lines`, `current_task`, `run_cites_check`, `CCOUNT`. The four rot-reason strings (`missing-file`, `file-archived`, `task-id-missing`, `task-already-closed`) appear identically in spec, plan, code, and tests.

**Class-level inoculation:** explicit sweep step in Task 10 step 2.
