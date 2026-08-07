#!/usr/bin/env bats
# File: tests/openrouter_fixture.bats
# Purpose: Prove the existing usage parser extracts correctly from a REAL
#          captured OpenRouter `claude --print --output-format json` response
#          (Phase 0a spike, spec 2026-08-07 multi-provider-routing).
# Project: simpleloop | Date: 2026-08-07
#
# This is the empirical core of the multi-provider spec's Phase 0a: the spike
# captured a real OpenRouter (z-ai/glm-5.2[1m]) response and committed it as a
# sanitised fixture. This test feeds that fixture through the orchestrator's
# real parser (via a stub claude that cats the fixture) and asserts the four
# usage fields + cost + derived quota_tokens are extracted correctly.
#
# The finding it pins: OpenRouter's usage JSON uses the SAME field names as
# Anthropic (input_tokens / cache_creation_input_tokens / cache_read_input_tokens
# / output_tokens / total_cost_usd), and the nested modelUsage block uses
# camelCase keys that the underscore-grep parser cannot match. So the parser
# needs NO provider fork for extraction (provider-aware budget SCOPING is a
# separate concern, covered by tests/budget_scope.bats in Phase 2).
#
# quota_tokens for this tick = 50689 + 0 + 79 = 50768.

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
    # Stub claude emits the REAL OpenRouter fixture verbatim. The orchestrator's
    # parser must extract usage from it the same way it does from Anthropic JSON.
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
cat "$FIXTURES/openrouter-print-usage.json"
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

@test "(openrouter fixture) real OpenRouter JSON: parser extracts the 4 usage fields + cost" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    [ -f "$JSONL" ]
    grep -q '"input_tokens":50689' "$JSONL"
    grep -q '"cache_creation_input_tokens":0' "$JSONL"
    grep -q '"cache_read_input_tokens":55680' "$JSONL"
    grep -q '"output_tokens":79' "$JSONL"
    grep -q '"total_cost_usd":0.28325999999999996' "$JSONL"
}

@test "(openrouter fixture) quota_tokens = input + cache_creation + output = 50768" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    grep -q '"quota_tokens":50768' "$JSONL"
}

@test "(openrouter fixture) camelCase modelUsage block does NOT pollute extraction" {
    # modelUsage has inputTokens/outputTokens (camelCase). The underscore-grep
    # parser must not match them, so head -1 still yields the top-level totals.
    # If it matched modelUsage, input_tokens would be double-counted or wrong.
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    # Exactly one input_tokens record (this tick), with the top-level value.
    [ "$(grep -c '"input_tokens":' "$JSONL")" = "1" ]
    grep -q '"input_tokens":50689' "$JSONL"
    ! grep -q '"input_tokens":101378' "$JSONL"   # 2x50689, would happen if summed
}
