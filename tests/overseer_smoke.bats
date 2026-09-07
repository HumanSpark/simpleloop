#!/usr/bin/env bats
# File: tests/overseer_smoke.bats
# Purpose: PULLED-FORWARD INTEGRATION SMOKE for the Overseer
#          (v2 Stage 4 Task 13), per ~/.claude/rules/integration-smoke.md.
# Project: simpleloop | Date: 2026-05-18
#
# This is NOT the full validation (that is Task 17's acceptance
# harness). Per integration-smoke.md it is a sanity check inserted at
# the earliest stage the substrate can run ONE end-to-end flow:
# Task-11 dispatch -> (NEW) runtime adapter -> Task-12 checks ->
# audit record. Its job is to surface the dispatch<->checks WIRING
# gap now (a ~20-line runtime fixture bridge) rather than after Tasks
# 14-17 stack severity/calibration/acceptance on an unproven seam.
# Assertions are deliberately WEAK (record written with a check
# outcome; the Overseer emits NO task verdict) — strong content
# assertions belong to Task 17.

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
    # ONE realistic CLEAN supervisor approval: structured v2 VERDICT
    # line, a long rationale (well over the 605 collapse floor)
    # carrying quantitative gate evidence (exit 0 / NNN passed), and
    # NO commit hash (TESTDIR is not a git repo — keep resolvability
    # n/a so the smoke stays a clean approval end-to-end).
    PAD=$(printf 'the deterministic gate was re-run independently and the done-when clauses each have cited test evidence. %.0s' {1..12})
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
echo '{"type":"result","result":"VERDICT: APPROVE — task done; make check re-run independently: 372 passed, exit 0. $PAD","usage":{"input_tokens":10,"output_tokens":20}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    AUDIT="$TESTDIR/.simpleloop/overseer/audit.log"
}

teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

@test "end-to-end: Overseer fires, runs the checks, records a check outcome (wiring)" {
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$AUDIT" ]
    # dispatch -> checks wired: the audit record carries a check result.
    grep -qE '^CHECK_RESULT=(CLEAN|FLAGGED|skipped)$' "$AUDIT"
    # one realistic clean approval flows through clean end-to-end.
    grep -qx 'CHECK_RESULT=CLEAN' "$AUDIT"
}

@test "the Overseer emits NO task verdict (audits, never re-judges)" {
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$AUDIT" ]
    ! grep -qE '\b(APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-HUMAN)\b' "$AUDIT"
}
