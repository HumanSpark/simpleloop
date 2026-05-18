#!/usr/bin/env bats
# File: tests/profile_resolver.bats
# Purpose: Verify the SIMPLELOOP_PROFILE resolver (v2 Stage 1 Task 1).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       (Decisions 4-5). WORKPLAN: docs/plans/2026-05-18-simpleloop-v2-WORKPLAN.md
#       Stage 1 Task 1.
#
# Contract under test (the resolver runs BEFORE mode dispatch and emits
# a loud per-tick log line - safe-defaults.md: a wrong profile must be
# visible every tick, never silent):
#   - absent/empty SIMPLELOOP_PROFILE                -> balanced
#   - thorough  : GATE_RELAX=0 SUPERVISOR_BATCH=0 TERSE=0 OVERSEER_CADENCE=frequent
#   - balanced  : GATE_RELAX=0 SUPERVISOR_BATCH=0 TERSE=1 OVERSEER_CADENCE=periodic
#   - fast      : GATE_RELAX=0 SUPERVISOR_BATCH=1 TERSE=1 OVERSEER_CADENCE=rare
#   - max       : GATE_RELAX=1 SUPERVISOR_BATCH=1 TERSE=1 OVERSEER_CADENCE=rare
#   - explicit per-toggle env var wins over the profile preset
#   - unknown profile string -> LOUD failure (exit non-zero, claude not
#     invoked, valid profiles named) per safe-defaults.md (a typo'd
#     profile must not silently degrade the quality floor)
#
# Same fake-project + stub-claude harness as model_pinning.bats so the
# resolver is exercised through the real orchestrator end-to-end.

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
{
    echo "MOCK-CLAUDE called"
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

# --- Absent -> balanced (the documented safe default) ---

@test "absent SIMPLELOOP_PROFILE resolves to balanced" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "^profile=balanced$" "$LOG"
}

# --- One assertion per profile ---

@test "thorough profile = no-relaxation preset" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=thorough run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "^profile=thorough$" "$LOG"
    grep -q "^profile_toggles=GATE_RELAX=0 SUPERVISOR_BATCH=0 TERSE=0 OVERSEER_CADENCE=frequent$" "$LOG"
}

@test "balanced profile = Pareto-positive preset, gate strict" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=balanced run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "^profile=balanced$" "$LOG"
    grep -q "^profile_toggles=GATE_RELAX=0 SUPERVISOR_BATCH=0 TERSE=1 OVERSEER_CADENCE=periodic$" "$LOG"
}

@test "fast profile rations judgment but keeps gate strict" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=fast run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "^profile=fast$" "$LOG"
    grep -q "^profile_toggles=GATE_RELAX=0 SUPERVISOR_BATCH=1 TERSE=1 OVERSEER_CADENCE=rare$" "$LOG"
}

@test "max profile relaxes the gate (the loud, acknowledged tier)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=max run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "^profile=max$" "$LOG"
    grep -q "^profile_toggles=GATE_RELAX=1 SUPERVISOR_BATCH=1 TERSE=1 OVERSEER_CADENCE=rare$" "$LOG"
}

# --- Per-toggle override precedence ---

@test "explicit per-toggle env var wins over the profile preset" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # balanced would set GATE_RELAX=0; an explicit export must win.
    SIMPLELOOP_PROFILE=balanced SIMPLELOOP_GATE_RELAX=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "^profile=balanced$" "$LOG"
    # GATE_RELAX overridden to 1; the other three stay balanced's preset.
    grep -q "^profile_toggles=GATE_RELAX=1 SUPERVISOR_BATCH=0 TERSE=1 OVERSEER_CADENCE=periodic$" "$LOG"
}

# --- Loud failure on an unknown profile (safe-defaults.md) ---

@test "unknown profile fails loud: non-zero exit, claude not invoked, valid set named" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=thoroughh run "$ORCHESTRATOR"
    [ "$status" -ne 0 ]
    [ ! -f "$CLAUDE_LOG" ]
    echo "$output" | grep -qiE 'unknown.*profile|invalid.*profile'
    echo "$output" | grep -q 'thorough'
    echo "$output" | grep -q 'balanced'
}
