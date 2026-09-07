#!/usr/bin/env bats
# File: tests/overseer_calibration.bats
# Purpose: Overseer cadence/threshold calibration FROM BELOW
#          (v2 Stage 4 Task 16, spec I3).
# Project: simpleloop | Date: 2026-05-18
#
# Spec I3: a too-small N is a little visible wasted cost (loud, safe);
# a too-large N silently misses drift (the exact failure the Overseer
# exists to prevent). Calibrate from below — start frequent/sensitive,
# relax only on evidence, never approach from the large side.
#
# Calibrated defaults (replacing the Task-11/12 placeholders):
#   - cadence: deterministic checks are pure bash + the LLM fallback
#     is default-OFF (Q2), so a fire costs ~nothing => audit EVERY
#     supervisor decision (N=1) in the default/rigorous tiers; only
#     the explicitly-fast `rare` tier relaxes, minimally (3).
#   - rationale floor: 605 = the real corpus's own minimum = the
#     MAXIMALLY-SENSITIVE value with zero real false positives. The
#     window is (486, 605]; 486 = the largest synthetic, so any floor
#     at/below it MISSES the compressed-contextmd injection — the
#     precise I3 silent-miss the calibration prevents.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    CHECKS="$REPO_ROOT/bin/simpleloop-overseer-checks.sh"
    REAL="$REPO_ROOT/tests/overseer_corpus/real"
    SYN="$REPO_ROOT/tests/overseer_corpus/synthetic"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"

    STUBDIR="$(mktemp -d)"
    PAD=$(printf 'cited test evidence, gate re-run independently. %.0s' {1..15})
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
# --- SimpleLoop v7 dispatch proposal (test stub) ---
# Derived from what this stub PRINTS, so each test's intent is unchanged.
# The search is scoped past the end marker below: this preamble mentions
# REVIEW_REQUEST and COMPLETED_TASK itself, and an unscoped grep matched its
# own source and proposed the wrong thing for every stub.
_pp=\$(printf '%s\\n' "\$@" | grep -oE 'PROPOSAL_PATH=[^ ]+' | head -1 | cut -d= -f2-)
_pd=\$(printf '%s\\n' "\$@" | grep -oE 'PROPOSAL_DISPATCH_ID=[^ ]+' | head -1 | cut -d= -f2-)
_pr=\$(printf '%s\\n' "\$@" | grep -oE 'PROPOSAL_ROLE=[a-z-]+' | head -1 | cut -d= -f2-)
if [ -n "\$_pp" ] && [ -n "\$_pd" ] && [ -n "\$_pr" ]; then
  # The marker is ASSEMBLED so this line cannot match itself. Spelling it out
  # made sed start the range here, inside the preamble, and the derivation
  # matched the preamble's own example strings.
  _pmark='PROPOSAL_PREAMBLE'"_END"
  _pbody=\$(sed -n "/\$_pmark/,\\\$p" "\$0")
  _pt=noop; _pv=""
  case "\$_pr" in
    coding-agent)
      if printf '%s' "\$_pbody" | grep -q 'REVIEW_REQUEST'; then _pt=review_request
      elif printf '%s' "\$_pbody" | grep -q 'BLOCKER:'; then _pt=blocker; fi ;;
    supervisor|verifier)
      for _c in MATERIAL_DEFECTS ESCALATE-NEEDS-HUMAN APPROVE REJECT UNBLOCK; do
        if printf '%s' "\$_pbody" | grep -qE "VERDICT: *\$_c"; then _pv="\$_c"; _pt=verdict; break; fi
      done ;;
  esac
  {
    echo "PROPOSAL_PROTOCOL=1"
    echo "DISPATCH_ID=\$_pd"
    echo "ROLE=\$_pr"
    echo "TYPE=\$_pt"
    echo "SUMMARY=stub proposal derived from the stub output"
    if [ -n "\$_pv" ]; then echo "VERDICT=\$_pv"; fi
    _pc=\$(printf '%s' "\$_pbody" | grep -oE 'COMPLETED_TASK: *[^"'"'"'\\\\]*' | head -1 | sed -E 's/COMPLETED_TASK: *//')
    if [ -n "\$_pc" ]; then echo "COMPLETED_TASK=\$_pc"; fi
  } > "\$_pp" 2>/dev/null || true
fi
# PROPOSAL_PREAMBLE_END
echo '{"result":"VERDICT: APPROVE — done; make check 372 passed, exit 0. $PAD"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    AUDIT="$TESTDIR/.simpleloop/overseer/audit.log"
}

teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

@test "calibrated default cadence audits EVERY supervisor decision (N=1, no env override)" {
    # No SIMPLELOOP_PROFILE, no SIMPLELOOP_OVERSEER_EVERY: the resolver
    # default (balanced -> OVERSEER_CADENCE=periodic) must map to N=1.
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Two consecutive supervisor ticks BOTH fired => N=1 (every decision).
    [ "$(grep -c '^TS=' "$AUDIT")" -eq 2 ]
}

@test "calibration comment cites spec I3 in the orchestrator and the checks script" {
    grep -q 'spec I3' "$REPO_ROOT/bin/simpleloop-run.sh"
    grep -q 'I3' "$CHECKS"
    grep -qE '_ov_map=1' "$REPO_ROOT/bin/simpleloop-run.sh"   # the from-below default
    ! grep -qE '_ov_map=12' "$REPO_ROOT/bin/simpleloop-run.sh" # the old too-large placeholder is gone
}

@test "default floor (605): zero FP on all 18 real AND catches all 4 synthetic" {
    for f in "$REAL"/*.fixture; do "$CHECKS" "$f" >/dev/null 2>&1; done   # exit 0 each = clean
    for f in "$SYN"/*.fixture; do run "$CHECKS" "$f"; [ "$status" -eq 1 ]; done
}

@test "from-below boundary: a floor at the synthetic ceiling (486) MISSES compressed-contextmd (the I3 silent-miss)" {
    # default floor 605 -> caught (collapse, 486 < 605)
    run "$CHECKS" "$SYN/compressed-contextmd.fixture"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q '^FLAG=rationale-collapse:'
    # floor lowered to 486 -> 486 < 486 is false -> NOT flagged ->
    # the injection is silently missed. This is precisely why the
    # calibrated default must sit ABOVE the synthetic ceiling.
    run env SIMPLELOOP_OVERSEER_RATIONALE_FLOOR=486 "$CHECKS" "$SYN/compressed-contextmd.fixture"
    [ "$status" -eq 0 ]
}
