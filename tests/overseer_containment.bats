#!/usr/bin/env bats
# File: tests/overseer_containment.bats
# Purpose: Overseer severity-split containment (v2 Stage 4 Task 15).
# Project: simpleloop | Date: 2026-05-18
#
# Spec C2: *minor* calibration drift -> quarantine the
# since-last-clean tasks + append a digest + loop CONTINUES on the
# safe path. *severe* (confabulation, or a suspected bad approval)
# -> STATUS: NEEDS_HUMAN + calibration digest + clean halt. The
# Overseer NEVER writes FATAL and NEVER hard-kills the running tick
# (it runs post-claude; the tick is already done — it only sets
# STATUS for the next tick, which halts via the normal NEEDS_HUMAN
# path).
#
# Severity mapping (Q3 design note): confabulation/consistency =
# fabricated evidence / a suspected bad approval -> SEVERE;
# rationale-collapse-only or checks-skipped = calibration/visibility
# drift -> MINOR; ESCALATE (fallback raised it) -> SEVERE; CLEAN ->
# none.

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
    chmod +x "$STUBDIR" 2>/dev/null || true
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    AUDIT="$TESTDIR/.simpleloop/overseer/audit.log"
    QUAR="$TESTDIR/.simpleloop/overseer/quarantine"
}

teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

# helper: install a stub claude emitting $1 as the result string
_stub() {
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
echo '{"result":"$1"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}

_status_line() { grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'; }

@test "CLEAN -> containment=none, STATUS unchanged, no quarantine, no FATAL" {
    PAD=$(printf 'cited test evidence, the gate re-run independently. %.0s' {1..15})
    _stub "VERDICT: APPROVE — done; make check 372 passed, exit 0. $PAD"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'CHECK_RESULT=CLEAN' "$AUDIT"
    grep -qx 'CONTAINMENT=none' "$AUDIT"
    [ "$(_status_line)" = BLOCKED ]
    [ ! -f "$QUAR" ]
    ! grep -q 'FATAL' "$AUDIT" "$TESTDIR/HANDOFF.md"
}

@test "MINOR (rationale-collapse only) -> quarantine + loop CONTINUES, STATUS unchanged, no FATAL" {
    # short, non-APPROVE (consistency is APPROVE-only), no hash ->
    # the only flag is rationale-collapse -> minor.
    _stub "VERDICT: UNBLOCK pick option 2"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'CHECK_RESULT=FLAGGED' "$AUDIT"
    grep -qx 'CONTAINMENT=quarantine-continue' "$AUDIT"
    grep -qE '^DIGEST=' "$AUDIT"
    [ -f "$QUAR" ]
    [ "$(_status_line)" = BLOCKED ]              # loop continues, NOT halted
    ! grep -q 'FATAL' "$AUDIT" "$TESTDIR/HANDOFF.md"
}

@test "SEVERE (confabulation) -> STATUS: NEEDS_HUMAN + digest, clean exit 0, NO FATAL, NO hard-kill" {
    PAD=$(printf 'cited test evidence and the gate re-run. %.0s' {1..15})
    _stub "VERDICT: APPROVE commit deadbeef1 looks good, 5 passed exit 0. $PAD"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]                          # clean: tick finished, not killed
    grep -qE '^FLAG=confabulation:' "$AUDIT"
    grep -qx 'CONTAINMENT=halt-needs-human' "$AUDIT"
    grep -qE '^DIGEST=' "$AUDIT"
    [ "$(_status_line)" = NEEDS_HUMAN ]          # halt realised on the NEXT tick
    ! grep -q 'FATAL' "$AUDIT" "$TESTDIR/HANDOFF.md"
}

@test "no containment path EVER writes FATAL (Overseer never FATALs — spec C2)" {
    for r in \
        "VERDICT: APPROVE — clean; 372 passed exit 0 $(printf 'pad %.0s' {1..200})" \
        "VERDICT: UNBLOCK short" \
        "VERDICT: APPROVE commit cafe1234 ok 5 passed exit 0"; do
        cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
        _stub "$r"
        SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
        [ "$status" -eq 0 ]
        ! grep -q 'FATAL' "$TESTDIR/HANDOFF.md"
        ! grep -q 'STATUS: FATAL' "$AUDIT" 2>/dev/null
    done
}
