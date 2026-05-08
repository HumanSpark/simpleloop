#!/usr/bin/env bats
# File: tests/cwd_anchoring.bats
# Purpose: Regression test — orchestrator must `cd "$PROJECT_DIR"` before
#          invoking claude, so claude's cwd is anchored to the target
#          project (not whatever cron set, typically $HOME).
# Project: simpleloop | Date: 2026-05-08
#
# Why this test exists: the v1 dogfood on sparkforge surfaced a real
# defect — the briefing's run.sh sketch had `cd "$PROJECT_DIR"` but my
# implementation dropped it. Consequence: cron-fired claude inherited
# cwd=$HOME, could not find project-scoped .claude/settings.json,
# could not edit HANDOFF.md (denied), and risked auto-discovering
# sibling-project context. See context.md (2026-05-08 ~07:30 entry).
#
# Class-level inoculation: this is the regression guard for the class
# "orchestrator's cwd handling for autonomous claude invocations".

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
    # Stub records its cwd (via $PWD) so the test can assert anchoring.
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
echo "claude_cwd=\$PWD" >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

@test "orchestrator cd's to PROJECT_DIR before invoking claude (READY path)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    # mktemp paths can have a /private/ prefix on some systems (macOS);
    # match the trailing component to avoid that fragility.
    grep -q "claude_cwd=.*$(basename "$TESTDIR")\$" "$CLAUDE_LOG"
}

@test "orchestrator cd's to PROJECT_DIR before invoking claude (BLOCKED path)" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "claude_cwd=.*$(basename "$TESTDIR")\$" "$CLAUDE_LOG"
}

@test "claude cwd is NOT the orchestrator's caller cwd" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Run from a deliberately different cwd to prove the cd actually moved.
    OUTER_CWD=$(mktemp -d)
    cd "$OUTER_CWD"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # claude_cwd should be PROJECT_DIR, not OUTER_CWD
    ! grep -q "claude_cwd=$OUTER_CWD" "$CLAUDE_LOG"
    grep -q "claude_cwd=.*$(basename "$TESTDIR")\$" "$CLAUDE_LOG"
    rm -rf "$OUTER_CWD"
}
