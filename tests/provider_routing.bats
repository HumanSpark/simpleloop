#!/usr/bin/env bats
# File: tests/provider_routing.bats
# Purpose: Verify per-mode provider routing with clean-baseline isolation
#          (spec 2026-08-07 multi-provider-routing, Phase 1).
# Project: simpleloop | Date: 2026-08-07
#
# The four logical modes (coder, supervisor, regrounding, overseer-fallback)
# route to either `anthropic` (native Max/OAuth, default) or a named third-party
# provider, via per-call env injection at both claude call sites.
#
# Core invariant (architect review finding 1): isolation works in BOTH
# directions. The `anthropic` route must actively clean inherited routing
# credentials (ANTHROPIC_BASE_URL/AUTH_TOKEN/API_KEY), not inherit whatever the
# parent env happens to carry - otherwise a polluted cron env makes a "native"
# tick silently run through OpenRouter while logged as anthropic/Max.
#
# Provider config is bash env vars (D4: bash-only at runtime):
#   SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
#   SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=OPENROUTER_API_KEY
# Per-mode: SIMPLELOOP_PROVIDER_<MODE> = anthropic | openrouter | ...
# Egress opt-in: THIRD_PARTY_EGRESS_OK=1 (per-project).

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
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/claude-invocations"
    : > "$CLAUDE_LOG"
    # Stub claude records the routing env it sees (for isolation assertions)
    # plus its argv (for model/flag assertions), then emits minimal usage JSON.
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
    # Print boolean markers for the routing env (no value interpolation,
    # so the pre-commit secrets gate does not flag credential-shaped
    # strings). MARKERS: BASE_URL_SET, AUTH_TOKEN_SET, AK_SET.
    [ -n "\${ANTHROPIC_BASE_URL:-}" ] && echo "  BASE_URL_SET=yes: \${ANTHROPIC_BASE_URL}" || echo "  BASE_URL_SET=no"
    [ -n "\${ANTHROPIC_AUTH_TOKEN:-}" ] && echo "  AUTH_TOKEN_SET=yes" || echo "  AUTH_TOKEN_SET=no"
    [ -n "\${ANTHROPIC_API_KEY:-}" ] && echo "  AK_SET=yes" || echo "  AK_SET=no"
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
    # Provider stanza for OpenRouter (token env points at a test var).
    export SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
    export SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=SLOOP_OR_CRED
    export SLOOP_OR_CRED=c1
    # A third-party route needs a third-party model id to be a coherent pair
    # (D9, tests/provider_model_coherence.bats). Tests below set the model
    # per-mode alongside the provider, so each case matches a configuration
    # that could actually run in production. It cannot be a blanket export:
    # a mode left on `anthropic` needs its claude-* default to stay coherent.
    OR_MODEL='z-ai/glm-5.2[1m]'
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR" "$USAGE_DIR"
}

# ============================================================
# Isolation BOTH directions (architect finding 1 - the P0 fix)
# ============================================================

@test "anthropic route (default): polluted parent env is cleaned before claude runs" {
    # Simulate a polluted cron env: stale OpenRouter creds inherited. The
    # sentinel values are deliberately short/non-secret so the pre-commit
    # secrets gate does not flag them; they still prove isolation (the
    # anthropic route must not pass them through to claude).
    ANTHROPIC_BASE_URL=https://p1.example/api \
    ANTHROPIC_AUTH_TOKEN=p1 \
    ANTHROPIC_API_KEY=p1 \
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # The anthropic route must UNSET these, not inherit them.
    ! grep -q "BASE_URL_SET=yes: https://p1.example" "$CLAUDE_LOG"
    ! grep -q "AUTH_TOKEN_SET=yes" "$CLAUDE_LOG"
    ! grep -q "AK_SET=yes" "$CLAUDE_LOG"
}

@test "anthropic route (default): clean parent env stays clean (no spurious unset noise)" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=no" "$CLAUDE_LOG"
    grep -q "AUTH_TOKEN_SET=no" "$CLAUDE_LOG"
}

@test "openrouter route: uses its own creds, ignores polluted parent env" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=openrouter SIMPLELOOP_MODEL_CODER="$OR_MODEL" \
    THIRD_PARTY_EGRESS_OK=1 \
    ANTHROPIC_BASE_URL=https://p1.example/api \
    ANTHROPIC_AUTH_TOKEN=p1 \
    ANTHROPIC_API_KEY=p1 \
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=yes: https://openrouter.ai/api" "$CLAUDE_LOG"
    grep -q "AUTH_TOKEN_SET=yes" "$CLAUDE_LOG"
    # ANTHROPIC_API_KEY must be empty (D3: unconditional), not the polluted one.
    ! grep -q "AK_SET=yes" "$CLAUDE_LOG"
}

# ============================================================
# Mixed-provider same-shell (the motivating case)
# ============================================================

@test "mixed-provider: coder on openrouter, supervisor on anthropic, in one orchestrator env" {
    # One env sets coder->openrouter; supervisor unset => anthropic.
    # Run a coder tick.
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=openrouter SIMPLELOOP_MODEL_CODER="$OR_MODEL" \
        THIRD_PARTY_EGRESS_OK=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=yes: https://openrouter.ai/api" "$CLAUDE_LOG"
    # Now a supervisor tick in the SAME env (provider unset = anthropic default).
    : > "$CLAUDE_LOG"
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=openrouter SIMPLELOOP_MODEL_CODER="$OR_MODEL" \
        THIRD_PARTY_EGRESS_OK=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    ! grep -q "BASE_URL_SET=yes: https://openrouter.ai/api" "$CLAUDE_LOG"
    grep -q "BASE_URL_SET=no" "$CLAUDE_LOG"
}

# ============================================================
# Missing token => loud pre-dispatch halt (D4)
# ============================================================

@test "openrouter route with unset token => NEEDS_HUMAN, claude not invoked" {
    unset SLOOP_OR_CRED
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=openrouter THIRD_PARTY_EGRESS_OK=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    # The error names the missing env var.
    grep -q "SLOOP_OR_CRED" "$TESTDIR/HANDOFF.md"
    # claude was NOT invoked.
    [ ! -s "$CLAUDE_LOG" ]
}

# ============================================================
# Egress opt-in (THIRD_PARTY_EGRESS_OK) - architect finding 3
# ============================================================

@test "third-party route without THIRD_PARTY_EGRESS_OK => NEEDS_HUMAN data-boundary halt" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=openrouter run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -qi "egress\|data boundary\|third.party" "$TESTDIR/HANDOFF.md"
    [ ! -s "$CLAUDE_LOG" ]
}

# ============================================================
# Malformed provider config => loud pre-dispatch halt
# ============================================================

@test "unknown provider id (not in whitelist) => NEEDS_HUMAN, claude not invoked" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=notaprovider THIRD_PARTY_EGRESS_OK=1 \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "notaprovider" "$TESTDIR/HANDOFF.md"
    [ ! -s "$CLAUDE_LOG" ]
}

@test "incompletely defined provider stanza => NEEDS_HUMAN naming both vars" {
    # BASE_URL present, TOKEN_ENV missing: the operator half-configured it.
    unset SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=openrouter THIRD_PARTY_EGRESS_OK=1 \
    SIMPLELOOP_MODEL_CODER='z-ai/glm-5.2[1m]' \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL" "$TESTDIR/HANDOFF.md"
    grep -q "SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV" "$TESTDIR/HANDOFF.md"
    [ ! -s "$CLAUDE_LOG" ]
}

# ============================================================
# Explicit four-mode map (architect finding 8: OVERSEER_FALLBACK underscore)
# ============================================================

@test "overseer-fallback mode maps to SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK (underscore)" {
    # Overseer fallback is default-OFF; enable it + route it to openrouter.
    # Use the proven tiny-stub pattern (overseer_fallback_integration.bats):
    # tiny output trips rationale-collapse -> CHECK_RESULT=FLAGGED, which
    # gates the LLM fallback branch on. The fallback is a SECOND claude call;
    # it must route through SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK, NOT inherit
    # the supervisor tick's route.
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    # Override the stub to the tiny-output variant that triggers FLAGGED.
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
    [ -n "\${ANTHROPIC_BASE_URL:-}" ] && echo "  BASE_URL_SET=yes: \${ANTHROPIC_BASE_URL}" || echo "  BASE_URL_SET=no"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
echo '{"result":"VERDICT: APPROVE ok"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    : > "$CLAUDE_LOG"
    SIMPLELOOP_OVERSEER_LLM_FALLBACK=1 \
    SIMPLELOOP_PROVIDER_OVERSEER_FALLBACK=openrouter \
    SIMPLELOOP_MODEL_OVERSEER_FALLBACK="$OR_MODEL" \
    THIRD_PARTY_EGRESS_OK=1 \
    SIMPLELOOP_OVERSEER_EVERY=1 \
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Two claude calls: supervisor (anthropic) + fallback (openrouter).
    [ "$(grep -c 'MOCK-CLAUDE called' "$CLAUDE_LOG")" -eq 2 ]
    # The fallback (2nd) call routed to openrouter; supervisor (1st) did not.
    grep -q "BASE_URL_SET=yes: https://openrouter.ai/api" "$CLAUDE_LOG"
}

@test "overseer-fallback defaults to anthropic even when supervisor is on openrouter" {
    # The fallback must resolve its OWN provider, not inherit the supervisor's.
    # Supervisor on openrouter; fallback unset -> anthropic. The 2nd call must
    # NOT carry the openrouter base url.
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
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
    [ -n "\${ANTHROPIC_BASE_URL:-}" ] && echo "  BASE_URL_SET=yes: \${ANTHROPIC_BASE_URL}" || echo "  BASE_URL_SET=no"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
echo '{"result":"VERDICT: APPROVE ok"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    : > "$CLAUDE_LOG"
    SIMPLELOOP_OVERSEER_LLM_FALLBACK=1 \
    SIMPLELOOP_PROVIDER_CODER=openrouter SIMPLELOOP_MODEL_CODER="$OR_MODEL" \
    SIMPLELOOP_PROVIDER_SUPERVISOR=openrouter SIMPLELOOP_MODEL_SUPERVISOR="$OR_MODEL" \
    THIRD_PARTY_EGRESS_OK=1 \
    SIMPLELOOP_OVERSEER_EVERY=1 \
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(grep -c 'MOCK-CLAUDE called' "$CLAUDE_LOG")" -eq 2 ]
    # 1st call (supervisor) on openrouter; 2nd (fallback, unset) on anthropic.
    # Count base-url lines: exactly one openrouter (the supervisor), not two.
    [ "$(grep -c 'BASE_URL_SET=yes: https://openrouter.ai/api' "$CLAUDE_LOG")" -eq 1 ]
}
