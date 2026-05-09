#!/usr/bin/env bats
# File: tests/next_tick_after.bats
# Purpose: Verify NEXT_TICK_AFTER skip logic (spec Decision 17).
# Project: simpleloop | Date: 2026-05-09
#
# Five tests:
#   (a) future epoch in HANDOFF -> skip, claude not invoked, counters untouched
#   (b) past epoch in HANDOFF -> proceed normally, claude invoked
#   (c) absent field -> proceed normally (v1 backwards-compat)
#   (d) unparseable field (non-numeric) -> proceed normally (backwards-compat)
#   (e) skip path does NOT increment fail_count or stagnation_count
#
# Relies on the same fake-PATH stub-claude pattern as dispatch.bats.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"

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

tick_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log 2>/dev/null | head -1
}

@test "future NEXT_TICK_AFTER skips; claude not invoked" {
    FUTURE=$(($(date +%s) + 3600))
    cat > "$TESTDIR/HANDOFF.md" <<EOF
STATUS: READY
NEXT_TICK_AFTER: $FUTURE

# HANDOFF
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$CLAUDE_LOG" ]
    LOG=$(tick_log)
    grep -q "Skipping: agent requested wait until" "$LOG"
}

@test "past NEXT_TICK_AFTER proceeds; claude invoked" {
    PAST=$(($(date +%s) - 60))
    cat > "$TESTDIR/HANDOFF.md" <<EOF
STATUS: READY
NEXT_TICK_AFTER: $PAST

# HANDOFF
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

@test "absent NEXT_TICK_AFTER falls through to v1 behaviour" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

@test "unparseable NEXT_TICK_AFTER falls through to v1 behaviour" {
    cat > "$TESTDIR/HANDOFF.md" <<'EOF'
STATUS: READY
NEXT_TICK_AFTER: tomorrow

# HANDOFF
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

@test "skip path does not bump fail_count or stagnation_count" {
    FUTURE=$(($(date +%s) + 3600))
    cat > "$TESTDIR/HANDOFF.md" <<EOF
STATUS: READY
NEXT_TICK_AFTER: $FUTURE

# HANDOFF
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$TESTDIR/.simpleloop/fail_count" ]
    [ ! -f "$TESTDIR/.simpleloop/stagnation_count" ]
    [ ! -f "$TESTDIR/.simpleloop/last_closures" ]
}
