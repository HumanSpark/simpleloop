#!/usr/bin/env bats
# File: tests/overseer_fallback_integration.bats
# Purpose: Q2 orchestrator integration of the escalate-only fallback
#          (v2 Stage 4 Task 14) — default-OFF Pareto-positivity + the
#          I1 contract applied end-to-end.
# Project: simpleloop | Date: 2026-05-18
#
# Q2 (operator): the live cheap-LLM residual call is gated default-OFF
# so the Overseer adds NO extra model call per fire by default (the
# Pareto-positivity guarantee). The escalate-only contract (spec I1)
# is ALWAYS applied — a FLAGGED deterministic result survives the
# fallback as FLAGGED, never cleared, regardless of the (absent) LLM.
#
# The pure contract is unit-proven in overseer_fallback.bats; this
# file proves the ORCHESTRATOR wiring: no extra claude call by
# default, and the audit record carries LLM_FALLBACK=off + FINAL=.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    CLAUDE_CALLS="$STUBDIR/calls"
    : > "$CLAUDE_CALLS"
    # Counting stub: tiny output (trips rationale-collapse via the
    # runtime adapter -> CHECK_RESULT=FLAGGED) and logs each call.
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
echo CALL >> "$CLAUDE_CALLS"
echo '{"result":"VERDICT: APPROVE ok"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    AUDIT="$TESTDIR/.simpleloop/overseer/audit.log"
}

teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

@test "default-OFF: exactly ONE claude call (no extra fallback model call)" {
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # One supervisor tick = one claude call; the fallback adds NONE
    # because the live call is gated default-OFF.
    [ "$(grep -c CALL "$CLAUDE_CALLS")" -eq 1 ]
    grep -qx 'LLM_FALLBACK=off' "$AUDIT"
}

@test "the audit record carries a FINAL disposition" {
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qE '^FINAL=(CLEAN|FLAGGED|ESCALATE)$' "$AUDIT"
}

@test "I1 end-to-end: a FLAGGED check survives the fallback as FLAGGED (never cleared)" {
    # The tiny stub output trips rationale-collapse -> CHECK_RESULT=
    # FLAGGED. With the fallback default-OFF (signal=disabled), the
    # escalate-only contract must keep it FLAGGED, never CLEAN.
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'CHECK_RESULT=FLAGGED' "$AUDIT"
    grep -qx 'FINAL=FLAGGED' "$AUDIT"
    ! grep -qx 'FINAL=CLEAN' "$AUDIT"
}

@test "the Overseer still emits no task verdict (audit record verdict-token-free)" {
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! grep -qE '\b(APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-HUMAN)\b' "$AUDIT"
}
