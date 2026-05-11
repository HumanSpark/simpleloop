#!/usr/bin/env bats
# File: tests/token_budget.bats
# Purpose: Verify daily token budget enforcement + usage logging (spec 2026-05-11 §3).
# Project: simpleloop | Date: 2026-05-11
#
# Seven tests covering:
#   (a) JSON-emitting claude -> usage record appended to YYYY-MM-DD.jsonl
#   (b) text-only claude (existing stub style) -> no usage record (graceful)
#   (c) budget under cap -> tick proceeds normally
#   (d) budget over cap -> STATUS=NEEDS_HUMAN + halt summary in HANDOFF
#   (e) SIMPLELOOP_DAILY_TOKEN_BUDGET=0 -> enforcement disabled, logging still runs
#   (f) multiple JSON ticks accumulate correctly in the jsonl
#   (g) --output-format json is passed to claude as an arg
#
# Phase 3 tests use a JSON-emitting stub claude with predictable
# token counts so the parsing path is verified end-to-end.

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
    # Default stub: JSON-emitting with input=100, output=50 (total=150).
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
{
    echo "MOCK-CLAUDE called"
    for arg in "\$@"; do echo "  arg: \$arg"; done
} >> "$CLAUDE_LOG"
echo '{"type":"result","result":"ok","usage":{"input_tokens":100,"output_tokens":50}}'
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

# Stub claude that emits plain text (no usage JSON). Used to verify
# the graceful-degradation path when token parsing finds nothing.
text_only_stub() {
    cat > "$STUBDIR/claude" <<'EOF'
#!/usr/bin/env bash
echo "MOCK-CLAUDE plain text response"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}

@test "(budget) JSON claude -> usage record with input/output/total" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    [ -f "$JSONL" ]
    LINES=$(wc -l < "$JSONL")
    [ "$LINES" = "1" ]
    grep -q '"input_tokens":100' "$JSONL"
    grep -q '"output_tokens":50' "$JSONL"
    grep -q '"total_tokens":150' "$JSONL"
    grep -q '"mode":"coding-agent"' "$JSONL"
    grep -q '"model":"claude-sonnet-4-6"' "$JSONL"
}

@test "(budget) text-only claude -> no usage record (graceful degradation)" {
    text_only_stub
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    [ ! -f "$JSONL" ]
}

@test "(budget) under daily cap -> tick proceeds normally" {
    SIMPLELOOP_DAILY_TOKEN_BUDGET=10000 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    ! grep -q "Daily token budget exceeded" "$LOG"
    # STATUS unchanged
    grep -q "^STATUS: READY$" "$TESTDIR/HANDOFF.md"
}

@test "(budget) over daily cap -> STATUS=NEEDS_HUMAN + halt summary" {
    # Pre-seed usage log with one record showing 500 tokens already spent today.
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    echo '{"ts":"prev","mode":"coding-agent","model":"x","input_tokens":300,"output_tokens":200,"total_tokens":500,"is_regrounding":0,"exit_code":0}' > "$JSONL"
    # Cap at 400 - already exceeded.
    SIMPLELOOP_DAILY_TOKEN_BUDGET=400 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    grep -q "Daily token budget exceeded" "$LOG"
    grep -q "^STATUS: NEEDS_HUMAN$" "$TESTDIR/HANDOFF.md"
    grep -q "Daily token budget exceeded" "$TESTDIR/HANDOFF.md"
    # Claude should NOT have been invoked (halt fires before dispatch)
    [ ! -f "$CLAUDE_LOG" ]
}

@test "(budget) SIMPLELOOP_DAILY_TOKEN_BUDGET=0 disables enforcement but logging runs" {
    JSONL=$(today_jsonl)
    mkdir -p "$USAGE_DIR"
    echo '{"ts":"prev","mode":"coding-agent","model":"x","input_tokens":900000,"output_tokens":900000,"total_tokens":1800000,"is_regrounding":0,"exit_code":0}' > "$JSONL"
    SIMPLELOOP_DAILY_TOKEN_BUDGET=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    LOG=$(current_log)
    ! grep -q "Daily token budget exceeded" "$LOG"
    # New usage line was still appended (because TOTAL_TOKENS > 0 from stub)
    LINES=$(wc -l < "$JSONL")
    [ "$LINES" = "2" ]
}

@test "(budget) multiple JSON ticks accumulate in same-day jsonl" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Second tick - need fresh HANDOFF so STATUS is still READY
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    JSONL=$(today_jsonl)
    LINES=$(wc -l < "$JSONL")
    [ "$LINES" = "2" ]
    # Both records present
    [ "$(grep -c '"total_tokens":150' "$JSONL")" = "2" ]
}

@test "(budget) claude invoked with --output-format json" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -q "arg: --output-format" "$CLAUDE_LOG"
    grep -q "arg: json" "$CLAUDE_LOG"
}
