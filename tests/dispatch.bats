#!/usr/bin/env bats
# File: tests/dispatch.bats
# Purpose: Verify bin/simpleloop-run.sh dispatches correctly for each
#          STATUS value (spec Acceptance Criteria 1, 5, 6).
# Project: simpleloop | Date: 2026-05-08
#
# Five tests, one per STATUS value:
#   READY       -> coding-agent.md prompt is appended to claude
#   BLOCKED     -> supervisor.md prompt is appended to claude
#   NEEDS_HUMAN -> claude not invoked; "Halt status detected" in log
#   FATAL       -> claude not invoked; "Halt status detected" in log
#   COMPLETE    -> claude not invoked; "Halt status detected" in log
#
# Each test seeds a fresh tmp project from tests/fixtures, places a
# stub `claude` (records args to a file, exits 0) on PATH, runs the
# orchestrator, and asserts on the recorded args + tick log content.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    # Empty WORKPLAN keeps the stagnation detector from grepping a
    # missing file (works either way, but explicit beats implicit).
    : > "$TESTDIR/WORKPLAN.md"

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/claude-invocations"
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
{
    echo "MOCK-CLAUDE called"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

@test "STATUS=READY dispatches coding-agent with all four flags" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
    grep -q "arg: --append-system-prompt" "$CLAUDE_LOG"
    grep -q "arg: --print" "$CLAUDE_LOG"
    grep -q "arg: --model" "$CLAUDE_LOG"
    # Default coder model changed to claude-sonnet-4-6 on 2026-05-11
    # (per-mode model selection - see tests/model_pinning.bats).
    grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    # The system-prompt arg should be the coding-agent.md content
    grep -q "coding agent in a SimpleLoop" "$CLAUDE_LOG"
}

@test "STATUS=BLOCKED dispatches supervisor with all four flags" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
    grep -q "arg: --append-system-prompt" "$CLAUDE_LOG"
    grep -q "arg: --print" "$CLAUDE_LOG"
    grep -q "arg: --model" "$CLAUDE_LOG"
    grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    # The system-prompt arg should be the supervisor.md content
    grep -q "supervisor agent in a SimpleLoop" "$CLAUDE_LOG"
}

@test "STATUS=NEEDS_HUMAN halts without invoking claude" {
    cp "$FIXTURES/handoff_needs_human.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$CLAUDE_LOG" ]
    LOG=$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)
    grep -q "Halt status detected: NEEDS_HUMAN" "$LOG"
}

@test "STATUS=FATAL halts without invoking claude" {
    cp "$FIXTURES/handoff_fatal.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$CLAUDE_LOG" ]
    LOG=$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)
    grep -q "Halt status detected: FATAL" "$LOG"
}

@test "STATUS=COMPLETE halts without invoking claude" {
    cp "$FIXTURES/handoff_complete.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$CLAUDE_LOG" ]
    LOG=$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)
    grep -q "Halt status detected: COMPLETE" "$LOG"
}
