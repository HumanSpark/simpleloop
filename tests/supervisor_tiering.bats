#!/usr/bin/env bats
# File: tests/supervisor_tiering.bats
# Purpose: Profile-tiered supervisor model + escalate-on-doubt
#          (v2 Stage 2 Task 6).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       (Decision 4 — cheap serial lever: ration the supervisor model
#       in the faster tiers). Extends the v1.7 per-mode model-selection
#       mechanism; precedence is preserved:
#   explicit SIMPLELOOP_MODEL_SUPERVISOR > legacy SIMPLELOOP_MODEL
#   > profile-derived tier.
#
# Profile tier driven by SUPERVISOR_BATCH (set by the Task 1 resolver):
#   BATCH=0 (thorough/balanced — full per-task judgment) -> Opus
#   BATCH=1 (fast/max — rationed judgment, cheaper judge acceptable)
#           -> Sonnet, and a cheaper supervisor is nudged toward
#           ESCALATE-NEEDS-HUMAN when evidence is not decisive.
#
# Regression guard: default profile is balanced (BATCH=0) so the
# resolved supervisor default stays Opus, bit-identical to the pre-v2
# default (model_pinning.bats test (b) must keep passing).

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
{ for a in "\$@"; do echo "arg: \$a"; done; } >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"

    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

current_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log | head -1
}

@test "thorough -> supervisor model = Opus" {
    SIMPLELOOP_PROFILE=thorough run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^model=claude-opus-4-7$" "$(current_log)"
}

@test "balanced (default, no profile set) -> Opus (v1.7 default preserved)" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^model=claude-opus-4-7$" "$(current_log)"
}

@test "fast -> supervisor model = Sonnet (cheaper tier)" {
    SIMPLELOOP_PROFILE=fast run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^model=claude-sonnet-4-6$" "$(current_log)"
}

@test "max -> supervisor model = Sonnet (cheaper tier)" {
    SIMPLELOOP_PROFILE=max run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^model=claude-sonnet-4-6$" "$(current_log)"
}

@test "explicit SIMPLELOOP_MODEL_SUPERVISOR beats the profile tier" {
    SIMPLELOOP_PROFILE=fast SIMPLELOOP_MODEL_SUPERVISOR=claude-opus-4-7 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^model=claude-opus-4-7$" "$(current_log)"
}

@test "legacy SIMPLELOOP_MODEL falls back below profile tier but above the built-in" {
    SIMPLELOOP_PROFILE=fast SIMPLELOOP_MODEL=claude-haiku-4-5-20251001 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^model=claude-haiku-4-5-20251001$" "$(current_log)"
}

@test "escalate-on-doubt nudge is injected ONLY on the cheaper tier" {
    SIMPLELOOP_PROFILE=fast run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qE 'arg: .*ESCALATE-ON-DOUBT' "$CLAUDE_LOG"
}

@test "no escalate-on-doubt nudge on the full-judgment tier (thorough)" {
    SIMPLELOOP_PROFILE=thorough run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! grep -qE 'arg: .*ESCALATE-ON-DOUBT' "$CLAUDE_LOG"
}
