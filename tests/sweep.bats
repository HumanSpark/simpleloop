#!/usr/bin/env bats
# File: tests/sweep.bats
# Purpose: Verify startup-tick Done-when sweep (spec Decision 18).
# Project: simpleloop | Date: 2026-05-09
#
# Six tests:
#   (a) WORKPLAN with no Check: lines -> no drift, marker created
#   (b) Check: command exits non-zero -> no drift, marker created
#   (c) Check: command exits 0 on open '- [ ]' task -> STATUS rewritten
#       to NEEDS_HUMAN, drift section appended to HANDOFF, marker created
#   (d) Check: on closed '- [x]' task is ignored even if it would pass
#   (e) marker exists -> sweep skipped on subsequent ticks (claude
#       invoked normally, no drift detection)
#   (f) SIMPLELOOP_FORCE_SWEEP=1 -> sweep runs even with marker
#
# Pattern: dispatch.bats stub-claude on PATH so we can verify the
# orchestrator skipped/proceeded with claude as expected.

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

@test "(sweep) WORKPLAN with no Check: lines -> no drift, marker created" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: do something. Done when: green.
- [ ] Task 2: do another. Done when: green.
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$TESTDIR/.simpleloop/sweep_done" ]
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
}

@test "(sweep) Check: that exits non-zero -> no drift, marker created" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: build the report. Done when: report exists.
  Check: test -f /tmp/this-file-definitely-does-not-exist-$$
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$TESTDIR/.simpleloop/sweep_done" ]
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
}

@test "(sweep) Check: that passes on open task -> NEEDS_HUMAN + drift section" {
    # A check that always passes (true exits 0).
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 5: ship the thing. Done when: it ships.
  Check: true
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    [ -f "$TESTDIR/.simpleloop/sweep_done" ]
    # Claude was NOT invoked (sweep short-circuited before dispatch).
    [ ! -f "$CLAUDE_LOG" ]
    # Drift section appended to HANDOFF.
    grep -q '## Tracker drift detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'Task 5' "$TESTDIR/HANDOFF.md"
    grep -qF 'true' "$TESTDIR/HANDOFF.md"
}

@test "(sweep) Check: on closed [x] task is ignored even if it passes" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [x] Task 5: already shipped. Done when: shipped.
  Check: true
- [ ] Task 6: still open. Done when: green.
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "READY" ]
    [ -f "$TESTDIR/.simpleloop/sweep_done" ]
    [ -f "$CLAUDE_LOG" ]
}

@test "(sweep) marker exists -> sweep skipped on subsequent ticks" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 5: ship the thing. Done when: it ships.
  Check: true
EOF
    # Pre-create marker as if a previous tick already swept.
    mkdir -p "$TESTDIR/.simpleloop"
    touch "$TESTDIR/.simpleloop/sweep_done"

    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Despite passing Check on open task, sweep was skipped.
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
    # No drift section appended.
    ! grep -q '## Tracker drift detected' "$TESTDIR/HANDOFF.md"
}

@test "(sweep) SIMPLELOOP_FORCE_SWEEP=1 re-runs even with marker present" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 5: ship the thing. Done when: it ships.
  Check: true
EOF
    mkdir -p "$TESTDIR/.simpleloop"
    touch "$TESTDIR/.simpleloop/sweep_done"

    SIMPLELOOP_FORCE_SWEEP=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Tracker drift detected' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}
