#!/usr/bin/env bats
# File: tests/max_gate.bats
# Purpose: max-profile tiered-gate relaxation, ack-gated (v2 Stage 3
#          Task 7) + the loud relaxation banner (Task 8).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       Decision 5 — "the single most safety-critical default". `max`
#       relaxing the deterministic gate MUST require an explicit ack
#       token and be loud; relaxation is forbidden in every other
#       profile.
#
# Two independent signals are required to actually relax the gate:
#   1. SIMPLELOOP_GATE_RELAX=1 — set ONLY by profile=max (Task 1
#      resolver); no other profile sets it.
#   2. SIMPLELOOP_MAX_ACK == 'i-accept-relaxed-gate' (exact match).
# Missing/mistyped either -> strict (safe-default: degrades toward
# MORE rigor; the dangerous direction is silent relaxation).
#
# Truthfulness rule: TIER=relaxed (and the Task-8 banner) only when a
# tiered command ACTUALLY ran. Relaxation requested but no tiered
# target (checks-fast.sh / `make check-fast`) -> fall back to STRICT
# + a distinct loud note (NOT the relaxed banner).
#
# gate_result gains a TIER= line (strict|relaxed) alongside
# GATE/EXIT/CMD/TS from Task 4.

ACK='i-accept-relaxed-gate'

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

    # Project provides BOTH a strict and a tiered checks script so the
    # CMD recorded tells us unambiguously which path the gate took.
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TESTDIR/checks.sh"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TESTDIR/checks-fast.sh"
    chmod +x "$TESTDIR/checks.sh" "$TESTDIR/checks-fast.sh"

    STUBDIR="$(mktemp -d)"
    cat > "$STUBDIR/claude" <<'EOF'
#!/usr/bin/env bash
# --- SimpleLoop v7 dispatch proposal (test stub) ---
# Derived from what this stub PRINTS, so each test's intent is unchanged.
# The search is scoped past the end marker below: this preamble mentions
# REVIEW_REQUEST and COMPLETED_TASK itself, and an unscoped grep matched its
# own source and proposed the wrong thing for every stub.
_pp=$(printf '%s\n' "$@" | grep -oE 'PROPOSAL_PATH=[^ ]+' | head -1 | cut -d= -f2-)
_pd=$(printf '%s\n' "$@" | grep -oE 'PROPOSAL_DISPATCH_ID=[^ ]+' | head -1 | cut -d= -f2-)
_pr=$(printf '%s\n' "$@" | grep -oE 'PROPOSAL_ROLE=[a-z-]+' | head -1 | cut -d= -f2-)
if [ -n "$_pp" ] && [ -n "$_pd" ] && [ -n "$_pr" ]; then
  # The marker is ASSEMBLED so this line cannot match itself. Spelling it out
  # made sed start the range here, inside the preamble, and the derivation
  # matched the preamble's own example strings.
  _pmark='PROPOSAL_PREAMBLE'"_END"
  _pbody=$(sed -n "/$_pmark/,\$p" "$0")
  _pt=noop; _pv=""
  case "$_pr" in
    coding-agent)
      if printf '%s' "$_pbody" | grep -q 'REVIEW_REQUEST'; then _pt=review_request
      elif printf '%s' "$_pbody" | grep -q 'BLOCKER:'; then _pt=blocker; fi ;;
    supervisor|verifier)
      for _c in MATERIAL_DEFECTS ESCALATE-NEEDS-HUMAN APPROVE REJECT UNBLOCK; do
        if printf '%s' "$_pbody" | grep -qE "VERDICT: *$_c"; then _pv="$_c"; _pt=verdict; break; fi
      done ;;
  esac
  {
    echo "PROPOSAL_PROTOCOL=1"
    echo "DISPATCH_ID=$_pd"
    echo "ROLE=$_pr"
    echo "TYPE=$_pt"
    echo "SUMMARY=stub proposal derived from the stub output"
    if [ -n "$_pv" ]; then echo "VERDICT=$_pv"; fi
    _pc=$(printf '%s' "$_pbody" | grep -oE 'COMPLETED_TASK: *[^"'"'"'\\]*' | head -1 | sed -E 's/COMPLETED_TASK: *//')
    if [ -n "$_pc" ]; then echo "COMPLETED_TASK=$_pc"; fi
  } > "$_pp" 2>/dev/null || true
fi
# PROPOSAL_PREAMBLE_END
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

@test "max + ack -> tiered gate runs (CMD=checks-fast.sh, TIER=relaxed)" {
    SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'CMD=checks-fast.sh' "$GATE_FILE"
    grep -qx 'TIER=relaxed' "$GATE_FILE"
}

@test "max + NO ack -> gate stays strict (CMD=checks.sh, TIER=strict)" {
    SIMPLELOOP_PROFILE=max run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'CMD=checks.sh' "$GATE_FILE"
    grep -qx 'TIER=strict' "$GATE_FILE"
}

@test "max + WRONG ack value -> strict (exact match required)" {
    SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK=yes run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'TIER=strict' "$GATE_FILE"
}

@test "fast + ack -> relaxation UNREACHABLE outside max (strict)" {
    SIMPLELOOP_PROFILE=fast SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'TIER=strict' "$GATE_FILE"
    grep -qx 'CMD=checks.sh' "$GATE_FILE"
}

@test "thorough + ack and balanced + ack -> strict (relaxation forbidden)" {
    SIMPLELOOP_PROFILE=thorough SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'TIER=strict' "$GATE_FILE"
    SIMPLELOOP_PROFILE=balanced SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'TIER=strict' "$GATE_FILE"
}

@test "max + ack but NO tiered target -> falls back to STRICT, loudly (not a false relaxed)" {
    rm -f "$TESTDIR/checks-fast.sh"   # only the strict checks.sh remains
    SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'TIER=strict' "$GATE_FILE"
    grep -qx 'CMD=checks.sh' "$GATE_FILE"
    echo "$output" | grep -qiE 'relax.*requested.*no tiered|no tiered.*ran strict'
}

# --- Task 8: loud relaxation banner (unique signature) ---

@test "banner SIMPLELOOP-MAX-RELAXED-GATE emitted when the gate is actually relaxed" {
    SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF 'SIMPLELOOP-MAX-RELAXED-GATE'
    # And it must land in the tick log (the Task-9 human criterion).
    grep -qF 'SIMPLELOOP-MAX-RELAXED-GATE' "$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)"
}

@test "NO banner when max but ack absent (gate stayed strict)" {
    SIMPLELOOP_PROFILE=max run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -qF 'SIMPLELOOP-MAX-RELAXED-GATE'
}

@test "NO banner outside max even with ack (fast + ack)" {
    SIMPLELOOP_PROFILE=fast SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -qF 'SIMPLELOOP-MAX-RELAXED-GATE'
}

@test "NO banner when relaxation requested but it fell back to strict (truthfulness)" {
    rm -f "$TESTDIR/checks-fast.sh"
    SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK="$ACK" run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Gate ran STRICT; the banner must NOT claim a relaxation that
    # did not happen.
    ! echo "$output" | grep -qF 'SIMPLELOOP-MAX-RELAXED-GATE'
}
