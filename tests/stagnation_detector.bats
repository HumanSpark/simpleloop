#!/usr/bin/env bats
# File: tests/stagnation_detector.bats
# Purpose: Verify stagnation detector (spec AC 9, 6).
# Project: simpleloop | Date: 2026-05-08
#
# Three tests:
# (a) five unchanging supervisor ticks rewrite STATUS to NEEDS_HUMAN
# (b) closure between ticks resets the stagnation counter
# (c) coder ticks (STATUS=READY) do NOT touch stagnation state

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"

    STUBDIR="$(mktemp -d)"
    # Stub claude that always succeeds (failure counter unaffected).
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

current_status() {
    grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'
}

current_stag() {
    cat "$TESTDIR/.simpleloop/stagnation_count" 2>/dev/null || echo "absent"
}

current_last_closures() {
    cat "$TESTDIR/.simpleloop/last_closures" 2>/dev/null || echo "absent"
}

@test "five unchanging supervisor ticks rewrite STATUS to NEEDS_HUMAN at tick 5" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    : > "$TESTDIR/WORKPLAN.md"

    run "$ORCHESTRATOR"; [ "$(current_stag)" = "1" ]; [ "$(current_status)" = "BLOCKED" ]
    run "$ORCHESTRATOR"; [ "$(current_stag)" = "2" ]; [ "$(current_status)" = "BLOCKED" ]
    run "$ORCHESTRATOR"; [ "$(current_stag)" = "3" ]; [ "$(current_status)" = "BLOCKED" ]
    run "$ORCHESTRATOR"; [ "$(current_stag)" = "4" ]; [ "$(current_status)" = "BLOCKED" ]

    run "$ORCHESTRATOR"
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    [ "$(current_stag)" = "absent" ]            # cleared on threshold trigger
    [ "$(current_last_closures)" = "absent" ]   # cleared on threshold trigger
}

@test "closure between ticks resets the stagnation counter" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    : > "$TESTDIR/WORKPLAN.md"

    run "$ORCHESTRATOR"; [ "$(current_stag)" = "1" ]
    run "$ORCHESTRATOR"; [ "$(current_stag)" = "2" ]
    run "$ORCHESTRATOR"; [ "$(current_stag)" = "3" ]

    # Simulate the supervisor approving a task. Since contract v3 closures are
    # recorded in RUNNER-OWNED progress, not by ticking WORKPLAN - the
    # supervisor no longer writes the specification at all.
    echo "DONE=1111111111111111111111111111111111111111" >> "$TESTDIR/.simpleloop/progress"

    run "$ORCHESTRATOR"
    [ "$(current_stag)" = "absent" ]            # reset on progress
    [ "$(current_last_closures)" = "1" ]        # new baseline recorded

    # Subsequent unchanged tick increments stag again, starting fresh
    run "$ORCHESTRATOR"
    [ "$(current_stag)" = "1" ]
    [ "$(current_last_closures)" = "1" ]
}

@test "coder ticks (STATUS=READY) do not touch stagnation state" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    : > "$TESTDIR/WORKPLAN.md"

    for _ in 1 2 3; do
        run "$ORCHESTRATOR"
        [ "$status" -eq 0 ]
        [ "$(current_stag)" = "absent" ]
        [ "$(current_last_closures)" = "absent" ]
        [ "$(current_status)" = "READY" ]
    done
}
