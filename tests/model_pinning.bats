#!/usr/bin/env bats
# File: tests/model_pinning.bats
# Purpose: Verify --model flag and per-tick model log line (spec AC 10, 6).
# Project: simpleloop | Date: 2026-05-08
#
# Two tests:
# (a) default invocation: --model claude-opus-4-7 + log line model=claude-opus-4-7
# (b) SIMPLELOOP_MODEL override: both flag and log line reflect override

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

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

current_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log | head -1
}

@test "default model: --model claude-opus-4-7 in claude args, model= line in tick log" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]

    grep -q "arg: --model" "$CLAUDE_LOG"
    grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"

    LOG=$(current_log)
    grep -q "^model=claude-opus-4-7$" "$LOG"
}

@test "SIMPLELOOP_MODEL override: claude args and log line both reflect override" {
    SIMPLELOOP_MODEL=claude-sonnet-4-6 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]

    grep -q "arg: --model" "$CLAUDE_LOG"
    grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    # Default value does not appear when override is set
    ! grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"

    LOG=$(current_log)
    grep -q "^model=claude-sonnet-4-6$" "$LOG"
}
