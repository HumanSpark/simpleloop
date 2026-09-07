#!/usr/bin/env bats
# File: tests/cwd_anchoring.bats
# Purpose: Regression test — orchestrator must `cd "$PROJECT_DIR"` before
#          invoking claude, so claude's cwd is anchored to the target
#          project (not whatever cron set, typically $HOME).
# Project: simpleloop | Date: 2026-05-08
#
# Why this test exists: the v1 dogfood on sparkforge surfaced a real
# defect — the briefing's run.sh sketch had `cd "$PROJECT_DIR"` but my
# implementation dropped it. Consequence: cron-fired claude inherited
# cwd=$HOME, could not find project-scoped .claude/settings.json,
# could not edit HANDOFF.md (denied), and risked auto-discovering
# sibling-project context. See context.md (2026-05-08 ~07:30 entry).
#
# Class-level inoculation: this is the regression guard for the class
# "orchestrator's cwd handling for autonomous claude invocations".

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
    # Stub records its cwd (via $PWD) so the test can assert anchoring.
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
echo "claude_cwd=\$PWD" >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

@test "orchestrator cd's to PROJECT_DIR before invoking claude (READY path)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    # mktemp paths can have a /private/ prefix on some systems (macOS);
    # match the trailing component to avoid that fragility.
    grep -q "claude_cwd=.*$(basename "$TESTDIR")\$" "$CLAUDE_LOG"
}

@test "orchestrator cd's to PROJECT_DIR before invoking claude (BLOCKED path)" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$CLAUDE_LOG" ]
    grep -q "claude_cwd=.*$(basename "$TESTDIR")\$" "$CLAUDE_LOG"
}

@test "claude cwd is NOT the orchestrator's caller cwd" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Run from a deliberately different cwd to prove the cd actually moved.
    OUTER_CWD=$(mktemp -d)
    cd "$OUTER_CWD"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # claude_cwd should be PROJECT_DIR, not OUTER_CWD
    ! grep -q "claude_cwd=$OUTER_CWD" "$CLAUDE_LOG"
    grep -q "claude_cwd=.*$(basename "$TESTDIR")\$" "$CLAUDE_LOG"
    rm -rf "$OUTER_CWD"
}
