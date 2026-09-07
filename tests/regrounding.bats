#!/usr/bin/env bats
# File: tests/regrounding.bats
# Purpose: Verify periodic supervisor regrounding (spec Decision 19).
# Project: simpleloop | Date: 2026-05-09
#
# Six tests:
#   (a) coder ticks (STATUS=READY) do not touch supervisor_count
#   (b) first supervisor tick: counter becomes 1, no regrounding text
#       in the user message
#   (c) at threshold: REGROUNDING TICK text appears in user message
#       and counter resets to 0
#   (d) SIMPLELOOP_REGROUND_EVERY=0 disables regrounding entirely
#       (counter file untouched, no regrounding text ever)
#   (e) SIMPLELOOP_REGROUND_EVERY=1: every supervisor tick is a
#       regrounding tick
#   (f) corrupted counter file (non-numeric) resets to 0 and
#       proceeds as if first tick
#
# Stub claude records its args (incl. user message) so we can grep
# for the REGROUNDING TICK marker in the recorded payload.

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
{
    echo "MOCK-CLAUDE called"
    for arg in "\$@"; do echo "  arg: \$arg"; done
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

current_count() {
    cat "$TESTDIR/.simpleloop/supervisor_count" 2>/dev/null || echo "absent"
}

@test "(regrounding) coder tick (STATUS=READY) does not touch supervisor_count" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_count)" = "absent" ]
    # No regrounding text in user message either.
    ! grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
}

@test "(regrounding) first supervisor tick: counter becomes 1, no regrounding text" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_REGROUND_EVERY=10 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_count)" = "1" ]
    ! grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
}

@test "(regrounding) at threshold: REGROUNDING TICK in user message, counter resets" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    # Pre-seed counter at threshold-1 so this tick is the threshold tick.
    mkdir -p "$TESTDIR/.simpleloop"
    echo "2" > "$TESTDIR/.simpleloop/supervisor_count"
    SIMPLELOOP_REGROUND_EVERY=3 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_count)" = "0" ]
    grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
    # Also verify regrounding-prompt content is present.
    grep -qF "re-read WORKPLAN.md from line 1" "$CLAUDE_LOG"
}

@test "(regrounding) SIMPLELOOP_REGROUND_EVERY=0 disables regrounding entirely" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_REGROUND_EVERY=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_count)" = "absent" ]
    ! grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
}

@test "(regrounding) SIMPLELOOP_REGROUND_EVERY=1: every supervisor tick reground" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_REGROUND_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_count)" = "0" ]
    grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
}

@test "(regrounding) corrupted counter file resets to 0 and treats as first tick" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    mkdir -p "$TESTDIR/.simpleloop"
    echo "garbage-not-a-number" > "$TESTDIR/.simpleloop/supervisor_count"
    SIMPLELOOP_REGROUND_EVERY=10 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_count)" = "1" ]
    ! grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
}
