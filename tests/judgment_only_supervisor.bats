#!/usr/bin/env bats
# File: tests/judgment_only_supervisor.bats
# Purpose: The supervisor is judgment-only — it consumes the
#          orchestrator's recorded gate verdict, never runs the suite
#          (v2 Stage 2 Task 5, the flip).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       (C3 — the supervisor stops executing the suite; the gain is
#       token + trust + shorter ticks, NOT fewer suite runs).
#
# Contract (Task 5 Done-when):
#   - shipped templates/prompts/supervisor.md contains NO suite-
#     execution instruction (no run-verb on checks.sh / make check /
#     pytest / the suite). It MAY still NAME checks.sh — it must, in
#     order to forbid running it — so the assertion targets the
#     imperative (speech act), not the keyword.
#   - it still specifies a structured verdict field (VERDICT:)
#   - it consumes the orchestrator-recorded gate verdict (gate_result)
#   - the orchestrator passes the recorded verdict into the
#     supervisor's user message (so a regression that stops surfacing
#     it is caught here, not silently in production)

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    SUPERVISOR_MD="$REPO_ROOT/templates/prompts/supervisor.md"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$SUPERVISOR_MD" "$TESTDIR/prompts/"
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
{ for a in "\$@"; do echo "ARG: \$a"; done; } >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

@test "supervisor.md issues NO suite-execution imperative" {
    # No run-verb directed at the suite. (It may still NAME checks.sh
    # to prohibit running it — that is required, not a violation.)
    ! grep -qiE 'run it\b|run `?checks\.sh|run `?make check|run the (test )?suite|execute (the )?(suite|checks)' "$SUPERVISOR_MD"
    # The old v1 step-3 instruction must be gone verbatim.
    ! grep -qF 'If `checks.sh` exists in the project root, run it' "$SUPERVISOR_MD"
}

@test "supervisor.md consumes the orchestrator-recorded gate verdict" {
    grep -qF 'gate_result' "$SUPERVISOR_MD"
    grep -qiE 'do NOT run|never run' "$SUPERVISOR_MD"
    # All three recorded outcomes must be handled.
    grep -qF 'GATE_REQUIREMENT' "$SUPERVISOR_MD"
    grep -qF 'GATE_VERDICT' "$SUPERVISOR_MD"
    grep -qF 'PASS' "$SUPERVISOR_MD"
    grep -qF 'FAIL' "$SUPERVISOR_MD"
    grep -qF 'UNAVAILABLE' "$SUPERVISOR_MD"
    grep -qF 'NOT_REQUIRED' "$SUPERVISOR_MD"
    # v5: the ambiguous token is gone from the prompt entirely.
    ! grep -qF 'GATE=skip' "$SUPERVISOR_MD"
}

@test "supervisor.md still mandates a structured verdict field" {
    grep -qE '^`?VERDICT:' "$SUPERVISOR_MD"
}

@test "orchestrator injects the recorded gate verdict into the supervisor user message" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$TESTDIR/checks.sh"
    chmod +x "$TESTDIR/checks.sh"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # The user-message arg to claude must carry the recorded verdict.
    grep -qE 'ARG: .*GATE_REQUIREMENT=required' "$CLAUDE_LOG"
    grep -qE 'ARG: .*GATE_VERDICT=PASS' "$CLAUDE_LOG"
    grep -qiE 'ARG: .*deterministic-gate result' "$CLAUDE_LOG"
}
