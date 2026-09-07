#!/usr/bin/env bats
# File: tests/token_budget.bats
# Purpose: Verify token logging + daily quota_tokens budget (spec 2026-05-11 §3, revised).
# Project: simpleloop | Date: 2026-05-11
#
# Schema (per spec revision after research into Anthropic Max plan
# accounting + prompt cache semantics):
#   - quota_tokens = input + cache_creation_input + output
#     (the three token types that count toward Max plan rate limits)
#   - cache_read_input_tokens logged for visibility but NOT counted
#     toward the budget (10% billed in $, but bypasses ITPM for quota)
#   - cache_hit_ratio = cache_read / (input + cache_creation + cache_read)
#     (denominator includes input_tokens so fresh-paste loads correctly
#     reduce the ratio)
#   - total_cost_usd captured as-is for cross-tick comparison
#   - model_family derived from model string (sonnet/opus/haiku)
#
# Tests cover schema field extraction, double-count avoidance (head -1),
# budget enforcement on quota_tokens, cache_hit_ratio formula
# correctness on light + heavy input loads, and graceful degradation
# for text-only stubs.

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
    # Default stub emits JSON with realistic field ordering matching
    # claude --output-format=json. Includes BOTH a top-level usage AND
    # an iterations[0] usage so the double-count regression is testable.
    # Top-level: input=100, cache_creation=500, cache_read=8000, output=50
    # iterations[0]: input=10, cache_creation=50, cache_read=800, output=5
    # If parser correctly takes head -1, it captures the top-level only.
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
cat <<JSON
{"type":"result","result":"ok","usage":{"input_tokens":100,"cache_creation_input_tokens":500,"cache_read_input_tokens":8000,"output_tokens":50,"iterations":[{"input_tokens":10,"cache_creation_input_tokens":50,"cache_read_input_tokens":800,"output_tokens":5}]},"total_cost_usd":0.0234}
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

current_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log | head -1
}

today_jsonl() {
    echo "$USAGE_DIR/$(date '+%Y-%m-%d').jsonl"
}

# Helper: emit a custom-token stub.
custom_stub() {
    local input="$1" cc="$2" cr="$3" out="$4" cost="${5:-0.05}"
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
cat <<JSON
{"type":"result","result":"ok","usage":{"input_tokens":$input,"cache_creation_input_tokens":$cc,"cache_read_input_tokens":$cr,"output_tokens":$out},"total_cost_usd":$cost}
JSON
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}

text_only_stub() {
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
echo "MOCK-CLAUDE plain text response"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}

# --- Schema extraction + double-count avoidance ---

@test "(budget) full schema captured: 4 token fields + quota + ratio + cost + model_family" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    [ -f "$JSONL" ]
    [ "$(wc -l < "$JSONL")" = "1" ]
    grep -q '"input_tokens":100' "$JSONL"
    grep -q '"cache_creation_input_tokens":500' "$JSONL"
    grep -q '"cache_read_input_tokens":8000' "$JSONL"
    grep -q '"output_tokens":50' "$JSONL"
    grep -q '"quota_tokens":650' "$JSONL"             # 100 + 500 + 50
    grep -q '"total_cost_usd":0.0234' "$JSONL"
    grep -q '"model_family":"sonnet"' "$JSONL"
    grep -q '"mode":"coding-agent"' "$JSONL"
}

@test "(budget) head -1 avoids double-counting iterations" {
    # Stub emits top-level (100/500/8000/50) PLUS iterations[0]
    # (10/50/800/5). Parser must take FIRST match (top-level totals).
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    # If iterations were summed: input would be 110, output 55, etc.
    grep -q '"input_tokens":100' "$JSONL"
    grep -q '"output_tokens":50' "$JSONL"
    ! grep -q '"input_tokens":110' "$JSONL"
    ! grep -q '"output_tokens":55' "$JSONL"
}

@test "(budget) text-only claude -> no usage record (graceful degradation)" {
    text_only_stub
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    [ ! -f "$JSONL" ]
}

# --- cache_hit_ratio formula correctness ---

@test "(budget) cache_hit_ratio: light input + heavy cache_read -> high ratio" {
    # input=17, cache_creation=63422, cache_read=810778, output=4415
    # Ratio = 810778 / (17 + 63422 + 810778) = 810778 / 874217
    # = 0.92744 -> "%.4f" rounds to 0.9274
    custom_stub 17 63422 810778 4415
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"cache_hit_ratio":0.9274' "$JSONL"
}

@test "(budget) cache_hit_ratio: heavy fresh input drops ratio (the tweak)" {
    # input=100000 (e.g. error log paste), cache_creation=63422,
    # cache_read=810778, output=4415
    # Naive formula (cache_read / (cache_read + cache_creation)) would
    # give 0.9274 - the same as the previous test. The corrected
    # formula uses input_tokens in the denominator:
    # 810778 / (100000 + 63422 + 810778) = 810778 / 974200
    # = 0.83225 -> "%.4f" rounds to 0.8323
    custom_stub 100000 63422 810778 4415
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"cache_hit_ratio":0.8323' "$JSONL"
    # Sanity: NOT the value the naive formula would produce.
    ! grep -q '"cache_hit_ratio":0.9274' "$JSONL"
}

@test "(budget) cache_hit_ratio: all-zero denominator -> 0" {
    # No tokens at all -> ratio defined as 0 (not NaN).
    # But a write happens only if RAW_TOTAL > 0, so this is the
    # edge case where output exists but no input/cache fields.
    custom_stub 0 0 0 50
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"cache_hit_ratio":0' "$JSONL"
}

# --- Budget enforcement on quota_tokens ---

@test "(budget) under quota cap -> tick proceeds normally" {
    SIMPLELOOP_DAILY_TOKEN_BUDGET=1000 run "$ORCHESTRATOR"
    # Default stub: quota_tokens = 650, under 1000.
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    ! grep -q "Daily token budget exceeded" "$LOG"
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
}

@test "(budget) over quota cap -> NEEDS_HUMAN + halt summary" {
    # Seed yesterday's-equivalent in today's log: quota_tokens=600,000
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    echo '{"ts":"prev","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":300000,"cache_creation_input_tokens":250000,"cache_read_input_tokens":0,"output_tokens":50000,"quota_tokens":600000,"cache_hit_ratio":0,"total_cost_usd":0.5,"is_regrounding":0,"exit_code":0}' > "$JSONL"
    SIMPLELOOP_DAILY_TOKEN_BUDGET=500000 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "Daily token budget exceeded" "$TESTDIR/HANDOFF.md"
    grep -q "Today's quota_tokens" "$TESTDIR/HANDOFF.md"
    # cache_read tokens explanation should be present
    grep -q "cache_read tokens are" "$TESTDIR/HANDOFF.md"
    # Claude should NOT have been invoked
    [ ! -f "$CLAUDE_LOG" ]
}

@test "(budget) budget sums quota_tokens only, ignores cache_read" {
    # Seed a log with huge cache_read but low quota_tokens
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    echo '{"ts":"prev","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":17,"cache_creation_input_tokens":1000,"cache_read_input_tokens":900000,"output_tokens":100,"quota_tokens":1117,"cache_hit_ratio":0.9988,"total_cost_usd":0.25,"is_regrounding":0,"exit_code":0}' > "$JSONL"
    # Budget = 5000, cumulative quota = 1117 (well under).
    # If parser were summing cache_read, total would be 901,117 - over.
    SIMPLELOOP_DAILY_TOKEN_BUDGET=5000 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
    LOG=$(current_log)
    grep -q "Today's quota_tokens so far: 1117" "$LOG"
}

# --- Defaults + disabling ---

@test "(budget) default budget is 500000 (5x lower than old 1M default)" {
    # Seed log at 510000 quota_tokens - over new default 500k, under old 1M.
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    echo '{"ts":"prev","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":260000,"cache_creation_input_tokens":200000,"cache_read_input_tokens":0,"output_tokens":50000,"quota_tokens":510000,"cache_hit_ratio":0,"total_cost_usd":0.4,"is_regrounding":0,"exit_code":0}' > "$JSONL"
    # No env override - should use default 500k and halt.
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
}

@test "(budget) SIMPLELOOP_DAILY_TOKEN_BUDGET=0 disables enforcement" {
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    echo '{"ts":"prev","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":900000,"cache_creation_input_tokens":900000,"cache_read_input_tokens":0,"output_tokens":900000,"quota_tokens":2700000,"cache_hit_ratio":0,"total_cost_usd":5,"is_regrounding":0,"exit_code":0}' > "$JSONL"
    SIMPLELOOP_DAILY_TOKEN_BUDGET=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
    # New record was still written
    [ "$(wc -l < "$JSONL")" = "2" ]
}

# --- Output format flag still emitted ---

@test "(budget) claude invoked with --output-format json" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: --output-format" "$CLAUDE_LOG"
    grep -q "arg: json" "$CLAUDE_LOG"
}

# --- model_family derivation ---

@test "(budget) model_family: opus model -> opus" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"   # supervisor → Opus
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"model_family":"opus"' "$JSONL"
}

@test "(budget) model_family: haiku model -> haiku" {
    SIMPLELOOP_MODEL_CODER=claude-haiku-4-5-20251001 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"model_family":"haiku"' "$JSONL"
}
