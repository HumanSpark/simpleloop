#!/usr/bin/env bats
# File: tests/model_pinning.bats
# Purpose: Verify --model flag selection by dispatch mode (spec D14 + 2026-05-11 token-opt).
# Project: simpleloop | Date: 2026-05-11
#
# Per-mode model selection (resolved 2026-05-11):
#   - coding-agent default: claude-sonnet-4-6 (was claude-opus-4-7 pre-2026-05-11).
#   - supervisor default:   claude-opus-4-7.
#   - regrounding default:  claude-opus-4-7 (same as supervisor floor; both Opus).
#
# Precedence (first non-empty wins):
#   1. SIMPLELOOP_MODEL_{CODER,SUPERVISOR,REGROUNDING}
#   2. Legacy SIMPLELOOP_MODEL (fallback for unmigrated installs)
#   3. Built-in defaults
#
# Tests:
#   (a) STATUS=READY -> coder default = sonnet
#   (b) STATUS=BLOCKED -> supervisor default = opus
#   (c) SIMPLELOOP_MODEL_CODER override on coder tick
#   (d) SIMPLELOOP_MODEL_SUPERVISOR override on supervisor tick
#   (e) Legacy SIMPLELOOP_MODEL falls back when per-mode unset
#   (f) Per-mode wins over legacy SIMPLELOOP_MODEL on coder tick
#   (g) Regrounding tick on supervisor dispatch uses SIMPLELOOP_MODEL_REGROUNDING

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

current_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log | head -1
}

# --- Defaults ---

@test "coder default: --model claude-sonnet-4-6 and model= line agrees" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: --model" "$CLAUDE_LOG"
    grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    ! grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-sonnet-4-6$" "$LOG"
}

@test "supervisor default: --model claude-opus-4-7 and model= line agrees" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: --model" "$CLAUDE_LOG"
    grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    ! grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-opus-4-7$" "$LOG"
}

# --- Per-mode overrides ---

@test "SIMPLELOOP_MODEL_CODER override on coder tick wins over default" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_MODEL_CODER=claude-haiku-4-5-20251001 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: claude-haiku-4-5-20251001" "$CLAUDE_LOG"
    ! grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-haiku-4-5-20251001$" "$LOG"
}

@test "SIMPLELOOP_MODEL_SUPERVISOR override on supervisor tick wins over default" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_MODEL_SUPERVISOR=claude-sonnet-4-6 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    ! grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-sonnet-4-6$" "$LOG"
}

# --- Legacy fallback ---

@test "legacy SIMPLELOOP_MODEL alone applies when per-mode vars unset (coder)" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_MODEL=claude-opus-4-7 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Legacy var wins over the built-in coder default of sonnet, because
    # per-mode SIMPLELOOP_MODEL_CODER is unset.
    grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    ! grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-opus-4-7$" "$LOG"
}

@test "per-mode SIMPLELOOP_MODEL_CODER wins over legacy SIMPLELOOP_MODEL" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_MODEL=claude-opus-4-7 \
    SIMPLELOOP_MODEL_CODER=claude-haiku-4-5-20251001 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: claude-haiku-4-5-20251001" "$CLAUDE_LOG"
    ! grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-haiku-4-5-20251001$" "$LOG"
}

# --- Regrounding model selection ---

@test "regrounding tick uses SIMPLELOOP_MODEL_REGROUNDING, not supervisor default" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    # Pre-seed counter at threshold-1 so this tick is the regrounding tick.
    mkdir -p "$TESTDIR/.simpleloop"
    echo "2" > "$TESTDIR/.simpleloop/supervisor_count"
    # Use distinctive values so we can prove the regrounding model was selected,
    # not the supervisor default.
    SIMPLELOOP_REGROUND_EVERY=3 \
    SIMPLELOOP_MODEL_SUPERVISOR=claude-sonnet-4-6 \
    SIMPLELOOP_MODEL_REGROUNDING=claude-opus-4-7 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "REGROUNDING TICK" "$CLAUDE_LOG"
    grep -q "arg: claude-opus-4-7" "$CLAUDE_LOG"
    ! grep -q "arg: claude-sonnet-4-6" "$CLAUDE_LOG"
    LOG=$(current_log)
    grep -q "^model=claude-opus-4-7$" "$LOG"
}
