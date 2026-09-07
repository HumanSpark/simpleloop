#!/usr/bin/env bats
# File: tests/provider_model_coherence.bats
# Purpose: Verify D9 - provider + model compatibility is validated BEFORE
#          unattended dispatch (spec 2026-08-07 multi-provider-routing).
# Project: simpleloop | Date: 2026-08-07
#
# D9: "The two axes are orthogonal but not unrestricted (`anthropic` +
# `z-ai/glm-5.2` is syntactically valid, meaningless) ... the first runtime
# incompatibility is loud, not three-ticks-to-FATAL."
#
# The coherence rule is symmetric: a `claude-*` model id is an Anthropic-native
# slug and belongs on the `anthropic` route; anything else belongs on a
# third-party route. Either mismatch is a configuration error that must refuse
# BEFORE any spend, using the same pre-dispatch refusal path as the other
# routing failures (STATUS=NEEDS_HUMAN, no claude invocation).
#
# Motivating case: an operator sets SIMPLELOOP_PROVIDER_CODER=openrouter and
# forgets SIMPLELOOP_MODEL_CODER, so the default `claude-sonnet-4-6` is sent to
# OpenRouter. Without this guard that is three failed ticks into FATAL.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    USAGE_DIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/claude-invocations"
    : > "$CLAUDE_LOG"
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
cat <<'JSON'
{"type":"result","result":"ok","usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5},"total_cost_usd":0.01}
JSON
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$USAGE_DIR"
    export SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
    export SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=SLOOP_OR_CRED
    export SLOOP_OR_CRED=c1
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR" "$USAGE_DIR"
}

# ============================================================
# The motivating mismatch: Anthropic model id on a third-party route
# ============================================================

@test "(D9) third-party provider + claude-* model => NEEDS_HUMAN, no dispatch" {
    # Operator routes the coder to OpenRouter but forgets the model, so the
    # default claude-sonnet-4-6 would be sent to OpenRouter.
    SIMPLELOOP_PROVIDER_CODER=openrouter THIRD_PARTY_EGRESS_OK=1 \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    # The refusal names both halves of the incoherent pair.
    grep -q "claude-sonnet-4-6" "$TESTDIR/HANDOFF.md"
    grep -q "openrouter" "$TESTDIR/HANDOFF.md"
    # Nothing was spent.
    [ ! -s "$CLAUDE_LOG" ]
}

@test "(D9) third-party provider + third-party model => dispatches normally" {
    SIMPLELOOP_PROVIDER_CODER=openrouter THIRD_PARTY_EGRESS_OK=1 \
    SIMPLELOOP_MODEL_CODER='z-ai/glm-5.2[1m]' \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
    grep -q "arg: z-ai/glm-5.2\[1m\]" "$CLAUDE_LOG"
}

# ============================================================
# The reverse direction the spec names explicitly
# ============================================================

@test "(D9) anthropic provider + non-claude model => NEEDS_HUMAN, no dispatch" {
    # The spec's own example: `anthropic` + `z-ai/glm-5.2` is syntactically
    # valid and meaningless - native Max/OAuth cannot serve a glm model.
    SIMPLELOOP_MODEL_CODER='z-ai/glm-5.2[1m]' run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "z-ai/glm-5.2" "$TESTDIR/HANDOFF.md"
    grep -q "anthropic" "$TESTDIR/HANDOFF.md"
    [ ! -s "$CLAUDE_LOG" ]
}

@test "(D9) anthropic provider + claude-* model => dispatches (regression guard)" {
    # The default configuration must be completely unaffected by the guard.
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

@test "(D9) supervisor mode is checked against the supervisor model, not the coder's" {
    # A coherent supervisor tick must not be refused because the (unused this
    # tick) coder pair is incoherent - the guard is per logical mode.
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_PROVIDER_CODER=openrouter THIRD_PARTY_EGRESS_OK=1 \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

# ============================================================
# Same defect class at the second call site (overseer LLM fallback)
# ============================================================

@test "(D9) overseer-fallback mismatch => fallback skipped loudly, tick still completes" {
    # The fallback is escalate-only and must never halt the loop, so an
    # incoherent fallback pair degrades to "no LLM fallback" with a loud log
    # rather than the pre-dispatch NEEDS_HUMAN used for the main call site.
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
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
echo '{"result":"VERDICT: APPROVE ok"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    : > "$CLAUDE_LOG"
    # Fallback routed to openrouter but left on the default claude-haiku model.
    SIMPLELOOP_OVERSEER_LLM_FALLBACK=1 \
    SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK=openrouter \
    THIRD_PARTY_EGRESS_OK=1 \
    SIMPLELOOP_OVERSEER_EVERY=1 \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Supervisor call happened; the incoherent fallback call did NOT.
    [ "$(grep -c 'MOCK-CLAUDE called' "$CLAUDE_LOG")" -eq 1 ]
    # And it was loud about why.
    echo "$output" | grep -qi "fallback.*refused\|fallback.*skip"
    # The orchestrator still ran to completion rather than taking the
    # pre-dispatch refusal path used at the main call site.
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -q "Provider routing refused"
    # NOTE: deliberately no assertion on final STATUS here. The overseer's
    # severity containment reacts to the stub's tiny output independently of
    # routing (verified: an identical run with a COHERENT fallback pair also
    # ends NEEDS_HUMAN), so asserting on STATUS would test the overseer's
    # severity logic - which has its own tests - not D9.
}
