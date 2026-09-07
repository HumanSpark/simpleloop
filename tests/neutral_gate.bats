#!/usr/bin/env bats
# File: tests/neutral_gate.bats
# Purpose: Neutral deterministic gate run by the orchestrator
#          (v2 Stage 2 Task 4, additive).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       (Decision 2 / C3 — the bash orchestrator, a neutral non-LLM
#       actor, runs the deterministic gate; generalises "an agent
#       cannot mark its own homework" one level up).
#
# Task 4 is ADDITIVE: the orchestrator records the gate outcome to
# .simpleloop/gate_result before the supervisor is invoked, but
# supervisor.md still also runs checks.sh this commit (Task 5 makes
# the supervisor consume the file instead of executing the suite).
# So this task must change NO existing behaviour and keep the suite
# green; it only adds a recorded artefact.
#
# Three outcomes — pass / fail / skip. `skip` (neither checks.sh nor a
# `make check` target) preserves v1 "no deterministic gate ->
# supervisor judges alone" semantics loudly, instead of recording a
# spurious fail that would (under Task 5) reject every claim forever.
# safe-defaults.md: absence-of-gate must degrade toward v1, not toward
# silent reject-all.
#
# Contract:
#   - gate runs ONLY on supervisor (BLOCKED) dispatch, never on coder
#     (READY) dispatch
#   - checks.sh present, exits 0      -> GATE=pass  EXIT=0   CMD=checks.sh
#   - checks.sh present, exits !=0    -> GATE=fail  EXIT=!=0 CMD=checks.sh
#   - no checks.sh, `make check` ok   -> GATE=pass           CMD=make check
#   - no checks.sh, no make target    -> requirement=none, NOT_REQUIRED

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
    cat > "$STUBDIR/claude" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"

    GATE_FILE="$TESTDIR/.simpleloop/gate_result"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

@test "checks.sh that passes -> GATE=pass, EXIT=0, CMD=checks.sh" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TESTDIR/checks.sh"
    chmod +x "$TESTDIR/checks.sh"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$GATE_FILE" ]
    grep -qx 'GATE=pass' "$GATE_FILE"
    grep -qx 'EXIT=0' "$GATE_FILE"
    grep -qx 'CMD=checks.sh' "$GATE_FILE"
}

@test "checks.sh that fails -> GATE=fail with the real non-zero exit" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    printf '#!/usr/bin/env bash\nexit 3\n' > "$TESTDIR/checks.sh"
    chmod +x "$TESTDIR/checks.sh"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'GATE=fail' "$GATE_FILE"
    grep -qx 'EXIT=3' "$GATE_FILE"
    grep -qx 'CMD=checks.sh' "$GATE_FILE"
}

@test "no checks.sh but a passing 'make check' target -> GATE=pass, CMD=make check" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    printf 'check:\n\t@true\n' > "$TESTDIR/Makefile"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'GATE=pass' "$GATE_FILE"
    grep -qx 'CMD=make check' "$GATE_FILE"
}

@test "no checks.sh and no make-check target -> requirement=none, verdict=NOT_REQUIRED" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # v5: `skip` conflated "no gate required" with "gate did not run".
    grep -qx 'GATE_REQUIREMENT=none' "$GATE_FILE"
    grep -qx 'GATE_VERDICT=NOT_REQUIRED' "$GATE_FILE"
    ! grep -qx 'GATE=skip' "$GATE_FILE"
    grep -qx 'CMD=(no deterministic gate required by policy)' "$GATE_FILE"
}

@test "gate runs only on supervisor dispatch, not on coder (READY) dispatch" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TESTDIR/checks.sh"
    chmod +x "$TESTDIR/checks.sh"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # A coder tick must not produce a gate_result — gating is the
    # neutral actor judging the coder's output, which only happens
    # on the coder->supervisor transition.
    [ ! -f "$GATE_FILE" ]
}
