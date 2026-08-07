#!/usr/bin/env bats
# File: tests/permission_mode.bats
# Purpose: Verify the orchestrator passes --permission-mode to claude at both
#          call sites, so a project's allow-list is sufficient unattended.
# Project: simpleloop | Date: 2026-08-07
#
# Before this, the orchestrator invoked `claude --print` with NO
# --permission-mode flag, leaving it in DEFAULT mode - which blocks on
# interactive approval for tools the allow-list does not match. In a cron-fired
# tick there is no human to approve, so the loop looked healthy on the timer
# while accomplishing nothing: the same silent-success failure class as the D14
# cwd bug. Phase 0b hit it directly and had to inject the flag via a PATH
# wrapper to get a coder tick to write anything at all.
#
# The deny-list (D14 sibling-deny) still gates under acceptEdits, and the
# contract-immutability guard still reverts WORKPLAN.md / prompts/ edits, so
# this widens auto-approval for ordinary edits only.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    USAGE_DIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/claude-invocations"
    : > "$CLAUDE_LOG"
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
{
    echo "MOCK-CLAUDE called"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
cat <<'JSON'
{"type":"result","result":"ok","usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5},"total_cost_usd":0.01}
JSON
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$USAGE_DIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR" "$USAGE_DIR"
}

# Assert the flag and its value appear as adjacent argv entries.
assert_mode() {
    local want="$1"
    grep -q "arg: --permission-mode" "$CLAUDE_LOG"
    grep -A1 "arg: --permission-mode" "$CLAUDE_LOG" | grep -q "arg: $want"
}

# ============================================================
# The default: acceptEdits at both call sites
# ============================================================

@test "(perm) coder tick passes --permission-mode acceptEdits by default" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    assert_mode acceptEdits
}

@test "(perm) supervisor tick passes --permission-mode acceptEdits by default" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    assert_mode acceptEdits
}

@test "(perm) the overseer LLM fallback call also carries the flag" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
{
    echo "MOCK-CLAUDE called"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
echo '{"result":"VERDICT: APPROVE ok"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    : > "$CLAUDE_LOG"
    SIMPLELOOP_OVERSEER_LLM_FALLBACK=1 SIMPLELOOP_OVERSEER_EVERY=1 \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(grep -c 'MOCK-CLAUDE called' "$CLAUDE_LOG")" -eq 2 ]
    # Both calls carry it, not just the first.
    [ "$(grep -c 'arg: --permission-mode' "$CLAUDE_LOG")" -eq 2 ]
}

# ============================================================
# Operator override and the escape hatch
# ============================================================

@test "(perm) SIMPLELOOP_PERMISSION_MODE overrides the default" {
    SIMPLELOOP_PERMISSION_MODE=plan run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    assert_mode plan
}

@test "(perm) SIMPLELOOP_PERMISSION_MODE=none omits the flag entirely" {
    # The exact pre-change invocation, for an operator who wants it back.
    SIMPLELOOP_PERMISSION_MODE=none run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
    ! grep -q "arg: --permission-mode" "$CLAUDE_LOG"
}

@test "(perm) an empty value falls back to the default, it does not silently omit" {
    # `export SIMPLELOOP_PERMISSION_MODE=\$SOME_UNSET_VAR` must not quietly
    # restore the broken pre-change behaviour - that is the silent failure
    # this default exists to remove.
    SIMPLELOOP_PERMISSION_MODE= run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    assert_mode acceptEdits
}

# ============================================================
# Fail closed on a value claude would reject or that is out of scope
# ============================================================

@test "(perm) an unrecognised mode => NEEDS_HUMAN, claude not invoked" {
    # Passing it through would be three failed ticks into FATAL.
    SIMPLELOOP_PERMISSION_MODE=acceptedits run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "acceptedits" "$TESTDIR/HANDOFF.md"
    [ ! -s "$CLAUDE_LOG" ]
}

@test "(perm) bypassPermissions is refused, not silently honoured" {
    # Deliberately out of scope: it disables the deny-list the loop's data
    # boundary (D14 sibling-deny) depends on.
    SIMPLELOOP_PERMISSION_MODE=bypassPermissions run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "bypassPermissions" "$TESTDIR/HANDOFF.md"
    [ ! -s "$CLAUDE_LOG" ]
}
