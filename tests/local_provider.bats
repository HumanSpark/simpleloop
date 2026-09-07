#!/usr/bin/env bats
# File: tests/local_provider.bats
# Purpose: Verify the `local` provider route - a model served on this box via
#          llama-server's Anthropic-compatible /v1/messages endpoint.
# Project: simpleloop | Date: 2026-08-29
#
# `local` differs from a third-party provider on three axes, and each is a
# test below:
#   1. No egress. THIRD_PARTY_EGRESS_OK deliberately does NOT gate it, so that
#      flag keeps meaning "data leaves the fleet" rather than "not the default
#      provider".
#   2. Its own budget scope, `local_free`. A local tick consumes neither Max
#      quota nor external USD, so the Max-quota budget guard must exclude it -
#      a new scope that fell through would be counted as max_quota by the
#      "no budget_scope = legacy = max_quota" rule and wrongly halt the loop.
#   3. The token still must be non-empty. A local llama-server ignores it, but
#      claude does not: with an empty ANTHROPIC_AUTH_TOKEN it falls back to
#      OAuth and silently runs on Anthropic while this tick is logged as
#      `local`, which would credit a local model with Claude's work.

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
    [ -n "\${ANTHROPIC_AUTH_TOKEN:-}" ] && echo "  AUTH_TOKEN_SET=yes" || echo "  AUTH_TOKEN_SET=no"
    [ -n "\${ANTHROPIC_API_KEY:-}" ] && echo "  AK_SET=yes" || echo "  AK_SET=no"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
cat <<'JSON'
{"type":"result","result":"ok","usage":{"input_tokens":10,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":5},"total_cost_usd":0}
JSON
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$USAGE_DIR"
    export SIMPLELOOP_PROVIDER_LOCAL_BASE_URL=http://127.0.0.1:8500
    LOCAL_MODEL='qwen3-coder'
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR" "$USAGE_DIR"
}

today_jsonl() {
    echo "$USAGE_DIR/$(date '+%Y-%m-%d').jsonl"
}

# ============================================================
# 1. No egress gate
# ============================================================

@test "(local) dispatches WITHOUT THIRD_PARTY_EGRESS_OK (on-box is not egress)" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=yes: http://127.0.0.1:8500" "$CLAUDE_LOG"
    grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
}

@test "(local) openrouter STILL requires the egress flag (the gate keeps its meaning)" {
    export SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
    export SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=SLOOP_OR_CRED
    export SLOOP_OR_CRED=c1
    SIMPLELOOP_PROVIDER_CODER=openrouter SIMPLELOOP_MODEL_CODER='z-ai/glm-5.2[1m]' \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    ! grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

# ============================================================
# 2. Credential isolation, both directions
# ============================================================

@test "(local) uses its own base url and ignores polluted parent env" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
    ANTHROPIC_BASE_URL=https://p1.example/api \
    ANTHROPIC_AUTH_TOKEN=p1 \
    ANTHROPIC_API_KEY=p1 \
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=yes: http://127.0.0.1:8500" "$CLAUDE_LOG"
    ! grep -q "BASE_URL_SET=yes: https://p1.example" "$CLAUDE_LOG"
    ! grep -q "AK_SET=yes" "$CLAUDE_LOG"
}

@test "(local) AUTH_TOKEN is always non-empty (else claude silently falls back to OAuth)" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "AUTH_TOKEN_SET=yes" "$CLAUDE_LOG"
}

@test "(local) a named-but-empty TOKEN_ENV halts rather than dispatching tokenless" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
    SIMPLELOOP_PROVIDER_LOCAL_TOKEN_ENV=SLOOP_LOCAL_CRED \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    ! grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

# ============================================================
# 3. Incomplete stanza
# ============================================================

@test "(local) missing BASE_URL => NEEDS_HUMAN naming the var, no dispatch" {
    unset SIMPLELOOP_PROVIDER_LOCAL_BASE_URL
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "SIMPLELOOP_PROVIDER_LOCAL_BASE_URL" "$TESTDIR/HANDOFF.md"
    ! grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

# ============================================================
# 4. Budget scope
# ============================================================

@test "(local) tick logs budget_scope=local_free + provider=local" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"provider":"local"' "$JSONL"
    grep -q '"budget_scope":"local_free"' "$JSONL"
}

@test "(local) budget EXCLUDES local_free ticks (on-box consumes no Max quota)" {
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    # 400k local_free + 100k max_quota. If local_free wrongly counted, the
    # prior total is 500000 -> at/over a 500k budget -> halt (BUG).
    # Correctly excluded: prior max_quota = 100000 -> proceeds.
    cat > "$JSONL" <<'EOF'
{"ts":"t1","mode":"coding-agent","model":"qwen3-coder","model_family":"local","input_tokens":400000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":400000,"cache_hit_ratio":0,"total_cost_usd":0,"is_regrounding":0,"exit_code":0,"provider":"local","budget_scope":"local_free"}
{"ts":"t2","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":100000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":100000,"cache_hit_ratio":0,"total_cost_usd":0.1,"is_regrounding":0,"exit_code":0,"provider":"anthropic","budget_scope":"max_quota"}
EOF
    SIMPLELOOP_DAILY_TOKEN_BUDGET=500000 \
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
    LOG=$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)
    grep -q "100000 / 500000" "$LOG"
}

# ============================================================
# 5. Model/provider coherence (D9 regression for the new provider)
# ============================================================

@test "(local) a bare claude-* model on the local route => NEEDS_HUMAN" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER='claude-opus-5' \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    ! grep -q "MOCK-CLAUDE called" "$CLAUDE_LOG"
}

@test "(local) mixed: coder local, supervisor anthropic, in one orchestrator env" {
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=yes: http://127.0.0.1:8500" "$CLAUDE_LOG"
    : > "$CLAUDE_LOG"
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"
    SIMPLELOOP_PROVIDER_CODER=local SIMPLELOOP_MODEL_CODER="$LOCAL_MODEL" \
        run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "BASE_URL_SET=no" "$CLAUDE_LOG"
}
