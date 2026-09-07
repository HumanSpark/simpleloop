#!/usr/bin/env bats
# File: tests/budget_scope.bats
# Purpose: Verify budget_scope accounting + the three-way legacy budget rule
#          + parser-failure-loud (spec 2026-08-07 multi-provider-routing Phase 2).
# Project: simpleloop | Date: 2026-08-07
#
# When modes route to different providers, the Max-quota budget must sum only
# the ticks that consume Max quota (budget_scope=max_quota), NOT external-USD
# ticks (budget_scope=external_usd). Three-way rule (architect finding 2):
#   - log line with budget_scope=max_quota       -> counts toward Max budget
#   - log line with budget_scope=external_usd    -> excluded from Max budget
#   - log line with NO budget_scope field (legacy, pre-upgrade same-day) -> counts
#     as max_quota, so a mid-day upgrade does not silently widen the guard.
#
# Parser-failure-loud (architect finding 11): a successful max_quota tick whose
# quota_tokens cannot be parsed is a loud NEEDS_HUMAN accounting failure, NOT a
# zero-token tick (which would silently disable the budget).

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
    # Default stub: anthropic-shaped usage JSON (quota_tokens = 650).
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
echo CALL >> "$CLAUDE_LOG"
cat <<'JSON'
{"type":"result","result":"ok","usage":{"input_tokens":100,"cache_creation_input_tokens":500,"cache_read_input_tokens":8000,"output_tokens":50},"total_cost_usd":0.0234}
JSON
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$USAGE_DIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR" "$USAGE_DIR"
}

today_jsonl() {
    echo "$USAGE_DIR/$(date '+%Y-%m-%d').jsonl"
}

# === budget_scope field on the usage log line ===

@test "(scope) anthropic tick logs budget_scope=max_quota + provider=anthropic" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"provider":"anthropic"' "$JSONL"
    grep -q '"budget_scope":"max_quota"' "$JSONL"
}

@test "(scope) openrouter tick logs budget_scope=external_usd + provider=openrouter" {
    export SIMPLELOOP_PROVIDER_OPENROUTER_BASE_URL=https://openrouter.ai/api
    export SIMPLELOOP_PROVIDER_OPENROUTER_TOKEN_ENV=SLOOP_OR_CRED
    export SLOOP_OR_CRED=c1
    # A third-party route needs a third-party model id to be a coherent pair
    # (D9) - the default claude-* coder model would refuse before dispatch.
    SIMPLELOOP_PROVIDER_CODER=openrouter SIMPLELOOP_MODEL_CODER='z-ai/glm-5.2[1m]' \
        THIRD_PARTY_EGRESS_OK=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"provider":"openrouter"' "$JSONL"
    grep -q '"budget_scope":"external_usd"' "$JSONL"
}

# === Three-way legacy rule (architect finding 2) ===

@test "(scope) budget EXCLUDES external_usd ticks (openrouter does not consume Max)" {
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    # Seed 400k of external_usd (openrouter) usage + 100k max_quota usage.
    cat > "$JSONL" <<'EOF'
{"ts":"t1","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":400000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":400000,"cache_hit_ratio":0,"total_cost_usd":0.5,"is_regrounding":0,"exit_code":0,"provider":"openrouter","budget_scope":"external_usd"}
{"ts":"t2","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":100000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":100000,"cache_hit_ratio":0,"total_cost_usd":0.1,"is_regrounding":0,"exit_code":0,"provider":"anthropic","budget_scope":"max_quota"}
EOF
    # Budget = 500k. If the budget wrongly summed external_usd, prior total
    # = 500000 (400k external + 100k max) -> over 500k -> halt (BUG). Correctly
    # scoped: prior max_quota = 100000 only, under 500k -> proceeds. The budget
    # check runs at the START of the tick (before this tick's record is
    # written), so the "so far" message reports the prior max_quota sum.
    SIMPLELOOP_DAILY_TOKEN_BUDGET=500000 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
    LOG=$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)
    grep -q "100000 / 500000" "$LOG"
}

@test "(scope) legacy same-day entries (no budget_scope) count as max_quota" {
    # The upgrade-migration bug (finding 2): pre-upgrade lines lack budget_scope.
    # They MUST count toward Max budget so the guard doesn't widen on upgrade day.
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    cat > "$JSONL" <<'EOF'
{"ts":"t1","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":499000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":499000,"cache_hit_ratio":0,"total_cost_usd":0.4,"is_regrounding":0,"exit_code":0}
EOF
    # Legacy 499000 counts as max_quota (no budget_scope field). Budget check
    # runs at START of tick (before this tick's record is written), so "so far"
    # reports the prior legacy sum = 499000, under 500k -> proceeds.
    SIMPLELOOP_DAILY_TOKEN_BUDGET=500000 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
    LOG=$(ls "$TESTDIR/.simpleloop/log/"*.log | head -1)
    grep -q "499000 / 500000" "$LOG"
}

@test "(scope) legacy + external_usd mixed: legacy counts, external excluded" {
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    cat > "$JSONL" <<'EOF'
{"ts":"t1","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":499000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":499000,"cache_hit_ratio":0,"total_cost_usd":0.4,"is_regrounding":0,"exit_code":0}
{"ts":"t2","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":400000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":0,"quota_tokens":400000,"cache_hit_ratio":0,"total_cost_usd":0.5,"is_regrounding":0,"exit_code":0,"provider":"openrouter","budget_scope":"external_usd"}
EOF
    # Legacy 499000 counts (max_quota); external 400000 excluded. + this tick 650.
    # If external were wrongly counted, total = 899650 -> over 500k -> halt (BUG).
    # Correct: 499000 + 650 = 499650, under 500k -> proceeds.
    SIMPLELOOP_DAILY_TOKEN_BUDGET=500000 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
}

# === Parser-failure-loud (architect finding 11) ===

@test "(scope) max_quota tick with unparseable usage => loud NEEDS_HUMAN, not zero" {
    # A successful (exit 0) anthropic tick whose JSON has no usage fields must
    # NOT log quota_tokens=0 (which silently disables the budget). It must halt
    # loudly.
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
echo '{"type":"result","result":"ok, no usage block here"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -qi "usage.*pars\|accounting\|quota_tokens" "$TESTDIR/HANDOFF.md"
}
