#!/usr/bin/env bats
# File: tests/contract_immutability.bats
# Purpose: structural enforcement of WORKPLAN.md / prompts/ agent-
#          immutability (the long-flagged CLAUDE.md "v2 candidate":
#          "enforcement is by prompt only").
# Project: simpleloop | Date: 2026-05-18
#
# Contract (NOT byte-immutability — that would brick the loop):
#   - prompts/*.md : byte-immutable to BOTH modes (no agent ever
#     legitimately edits a prompt).
#   - WORKPLAN.md  : byte-immutable to the CODER; the SUPERVISOR may
#     ONLY flip checkbox state (- [ ] <-> - [x]) — its sanctioned
#     APPROVE edit. Any other WORKPLAN delta (task text, added/removed
#     lines) is a violation in either mode.
# On violation: the orchestrator RESTORES the file from the pre-
# dispatch baseline, appends a loud CONTRACT VIOLATION block to
# HANDOFF, sets STATUS: NEEDS_HUMAN (clean halt next tick — NEVER
# FATAL, NEVER hard-kill), exit 0.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"
    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    printf -- '- [ ] Task 1: do the thing. Done when: x.\n- [ ] Task 2: do the other. Done when: y.\n' > "$TESTDIR/WORKPLAN.md"
    STUBDIR="$(mktemp -d)"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$TESTDIR/usage"
    WP="$TESTDIR/WORKPLAN.md"
    SUP="$TESTDIR/prompts/supervisor.md"
}
teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

# stub claude that performs $STUB_ACTION against the project, exits 0
_stub() {
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
$1
echo '{"result":"ok","usage":{"input_tokens":1,"output_tokens":1}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}
_status() { grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'; }

@test "coder tick: agent edits WORKPLAN text -> reverted + CONTRACT VIOLATION + NEEDS_HUMAN" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"   # READY -> coder
    before="$(cat "$WP")"
    _stub "printf 'rogue edit\n' >> '$WP'"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]                              # clean, not hard-killed
    [ "$(cat "$WP")" = "$before" ]                   # restored from baseline
    grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
    [ "$(_status)" = NEEDS_HUMAN ]
    ! grep -q 'FATAL' "$TESTDIR/HANDOFF.md"
}

@test "supervisor tick: agent edits a prompts/ file -> reverted + violation + NEEDS_HUMAN" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"  # BLOCKED -> supervisor
    before="$(cat "$SUP")"
    _stub "printf 'tamper\n' >> '$SUP'"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(cat "$SUP")" = "$before" ]
    grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
    [ "$(_status)" = NEEDS_HUMAN ]
}

@test "supervisor tick: the checkbox carve-out is GONE (WORKPLAN is byte-immutable)" {
    # SUPERSEDED BY CONTRACT v3 (2026-09-07). This test previously asserted
    # the opposite - that a supervisor checkbox flip was ALLOWED - because
    # ticking the box was its sanctioned APPROVE edit and a blanket guard
    # would have bricked the loop.
    #
    # That carve-out no longer exists, and removing it was safe only because
    # completion moved to runner-owned .simpleloop/progress FIRST (see
    # tests/spec_authority.bats). WORKPLAN.md is now the SPECIFICATION
    # (SPEC_ID) and is byte-immutable to both modes; the supervisor reports
    # closure with COMPLETED_TASK instead.
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    before="$(cat "$WP")"
    _stub "sed -i '0,/- \[ \]/s//- [x]/' '$WP'"      # the OLD sanctioned edit
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]                              # clean halt, never hard-kill
    [ "$(cat "$WP")" = "$before" ]                   # the tick is REVERTED
    grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
    [ "$(_status)" = NEEDS_HUMAN ]
}

@test "coder tick: even a checkbox flip is a violation (only the supervisor may tick)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    _stub "sed -i '0,/- \[ \]/s//- [x]/' '$WP'"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
    [ "$(_status)" = NEEDS_HUMAN ]
}

@test "no tampering -> no violation, files untouched, STATUS not forced (negative control)" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    wbefore="$(cat "$WP")"; sbefore="$(cat "$SUP")"
    _stub ":"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(cat "$WP")" = "$wbefore" ]
    [ "$(cat "$SUP")" = "$sbefore" ]
    ! grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
}

@test "human edit between ticks is NOT flagged (baseline is captured pre-dispatch each tick)" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    printf -- '- [ ] Task 1: HUMAN-REVISED text. Done when: z.\n' > "$WP"  # human edit, pre-tick
    rev="$(cat "$WP")"
    _stub ":"                                         # claude does not touch it
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(cat "$WP")" = "$rev" ]                       # human edit preserved
    ! grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
}
