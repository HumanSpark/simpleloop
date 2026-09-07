#!/usr/bin/env bats
# File: tests/failure_counter.bats
# Purpose: Verify three-strikes failure counter (spec AC 4, 6).
# Project: simpleloop | Date: 2026-05-08
#
# Three tests:
# (a) one failed tick increments counter, STATUS unchanged
# (b) three failed ticks rewrite STATUS to FATAL, counter cleared
# (c) successful tick between failures resets the counter

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    # Stub claude that reads exit code from $STUB_EXIT env (default 0).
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
exit ${STUB_EXIT:-0}
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

current_status() {
    grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'
}

current_fail_count() {
    cat "$TESTDIR/.simpleloop/fail_count" 2>/dev/null || echo "absent"
}

@test "one failed tick increments counter to 1, STATUS unchanged" {
    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_fail_count)" = "1" ]
    [ "$(current_status)" = "READY" ]
}

@test "three consecutive failed ticks rewrite STATUS to FATAL and clear counter" {
    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$(current_fail_count)" = "1" ]
    [ "$(current_status)" = "READY" ]

    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$(current_fail_count)" = "2" ]
    [ "$(current_status)" = "READY" ]

    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$(current_status)" = "FATAL" ]
    # Counter cleared after FATAL is written (self-healing UX:
    # post-intervention failures restart from 1).
    [ "$(current_fail_count)" = "absent" ]
}

@test "successful tick between failures resets the counter" {
    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$(current_fail_count)" = "1" ]

    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$(current_fail_count)" = "2" ]

    # Success resets the counter (and STATUS stays READY)
    STUB_EXIT=0 run "$ORCHESTRATOR"
    [ "$(current_fail_count)" = "absent" ]
    [ "$(current_status)" = "READY" ]

    # Next failure starts fresh at 1, not 3 — no FATAL trip
    STUB_EXIT=1 run "$ORCHESTRATOR"
    [ "$(current_fail_count)" = "1" ]
    [ "$(current_status)" = "READY" ]
}
