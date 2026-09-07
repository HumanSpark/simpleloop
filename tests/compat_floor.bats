#!/usr/bin/env bats
# File: tests/compat_floor.bats
# Purpose: v1 quality-floor regression guard under the `thorough`
#          preset (v2 Stage 1 Task 3).
# Project: simpleloop | Date: 2026-05-18
#
# Spec invariant — I2 (quality-floor-equivalence, NOT bit-identical
# flow): the v2 compat contract is that `thorough` reproduces v1's
# QUALITY FLOOR, not v1's control flow. Reproducing v1's flow is an
# explicit non-goal (the neutral-gate refactor deliberately changes
# the flow; no dual-path supervisor is budgeted). This guard therefore
# asserts the FLOOR, not the flow:
#
#   - per-task DETERMINISTIC GATE  -> `thorough` ⇒ GATE_RELAX=0
#   - per-task SUPERVISOR JUDGMENT -> `thorough` ⇒ SUPERVISOR_BATCH=0
#   - GREEN-TO-GREEN               -> not a profile-relaxable lever:
#       the profile toggle set contains NO green-to-green switch, so
#       no profile (not even `max`) can disable commit-on-green.
#
# It deliberately does NOT pin TERSE / OVERSEER_CADENCE: those do not
# lower the quality floor (terser output is Pareto-positive; the
# Overseer is strictly *added* oversight), so pinning them would make
# this a flow/preset snapshot — exactly the I2 anti-goal. Asserting
# only the two floor levers keeps it a floor guard, robust to
# legitimate non-floor tuning.
#
# Regression-guard discipline: this guards an invariant that already
# holds (the Task 1 resolver makes `thorough` no-relaxation), so it
# passes on first run by design. Non-vacuousness is proven by an
# explicit discrimination test below: a floor-violating input flips
# the observed value, so a regression WOULD turn this guard red.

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
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

current_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log | head -1
}

@test "thorough keeps the deterministic gate strict (floor: GATE_RELAX=0)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=thorough run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -qE '^profile_toggles=.*\bGATE_RELAX=0\b' "$LOG"
    ! grep -qE '^profile_toggles=.*\bGATE_RELAX=1\b' "$LOG"
}

@test "thorough keeps per-task supervisor judgment (floor: SUPERVISOR_BATCH=0)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=thorough run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -qE '^profile_toggles=.*\bSUPERVISOR_BATCH=0\b' "$LOG"
    ! grep -qE '^profile_toggles=.*\bSUPERVISOR_BATCH=1\b' "$LOG"
}

@test "green-to-green is not a profile-relaxable lever (no such toggle exists)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROFILE=thorough run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    # The profile toggle set is exactly these four keys; none names a
    # green-to-green / commit-on-green relaxation. Commit-on-green is a
    # structural orchestrator invariant, not a profile knob, so no
    # profile can switch it off.
    grep -qE '^profile_toggles=GATE_RELAX=[01] SUPERVISOR_BATCH=[01] TERSE=[01] OVERSEER_CADENCE=(frequent|periodic|rare)$' "$LOG"
    ! grep -qiE 'GREEN[_A-Z]*=|COMMIT_ON_GREEN' "$LOG"
}

@test "discrimination: a floor-violating override flips the observed lever (guard is not vacuous)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Force a floor breach: thorough preset, but GATE_RELAX explicitly
    # overridden to 1. If this resolves to GATE_RELAX=1, then the
    # floor-assertion in the first test WOULD fail under a regression
    # that relaxed thorough — proving that test actually bites.
    SIMPLELOOP_PROFILE=thorough SIMPLELOOP_GATE_RELAX=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -qE '^profile_toggles=.*\bGATE_RELAX=1\b' "$LOG"
}
