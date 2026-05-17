#!/usr/bin/env bats
# File: tests/permission_gap_tax.bats
# Purpose: Verify bin/simpleloop-permission-gap-tax.sh aggregation + closed-loop.
# Project: simpleloop | Date: 2026-05-17

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    TOOL="$REPO_ROOT/bin/simpleloop-permission-gap-tax.sh"
    LOG_DIR="$(mktemp -d)"
    export SIMPLELOOP_LOG_DIR="$LOG_DIR"
    DATE="2026-05-17"
}

teardown() {
    rm -rf "$LOG_DIR"
}

# A tick log: orchestrator plaintext lines + the raw claude
# --output-format json blob appended (cat "$CLAUDE_OUT" >> LOG_FILE).
# $1 = log filename, $2 = num_turns, $3 = permission_denials array body.
write_tick() {
    local name="$1" turns="$2" denials="$3"
    {
        echo "[$(date)] SimpleLoop tick start"
        echo "  PROJECT_DIR=/tmp/x"
        echo "Running mode: coding-agent"
        echo "model=claude-sonnet-4-6"
        printf '%s\n' "{\"type\":\"result\",\"subtype\":\"success\",\"is_error\":false,\"num_turns\":${turns},\"result\":\"done\",\"session_id\":\"s\",\"total_cost_usd\":1.0,\"usage\":{\"input_tokens\":50,\"cache_creation_input_tokens\":12000,\"cache_read_input_tokens\":800000,\"output_tokens\":4000},\"permission_denials\":[${denials}]}"
        echo "Mode coding-agent exited with code 0"
    } > "$LOG_DIR/$name"
}

RUFF_DENIAL='{"tool_name":"Bash","tool_use_id":"toolu_1","tool_input":{"command":"./venv/bin/ruff check .","description":"lint"}}'

@test "(gaptax) missing log dir -> exit 1 with hint" {
    rm -rf "$LOG_DIR"
    run "$TOOL" "$DATE"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q "No tick logs"
    echo "$output" | grep -q "hint:"
}

@test "(gaptax) logs exist but zero denials -> no output, exit 0" {
    write_tick "20260517-100000.log" 8 ""
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    [ -z "$output" ]
}

@test "(gaptax) denials present -> aggregated count + estimated waste" {
    # Same ruff pattern denied 3x in one tick (cosmetic retries).
    write_tick "20260517-100000.log" 9 \
        "${RUFF_DENIAL},${RUFF_DENIAL},${RUFF_DENIAL}"
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    # tool + first 40 chars of command, aggregated count of 3, status open
    echo "$output" | grep -qE "open[[:space:]]+Bash[[:space:]]+\./venv/bin/ruff check \.[[:space:]]+3[[:space:]]+[0-9]+"
    # ACTIVE TAX line present and non-zero
    echo "$output" | grep -qE "ACTIVE TAX.*3[[:space:]]+[0-9]+"
    # avg-turn-cost basis is stated (derived from logs, not silent default)
    echo "$output" | grep -q "avg turn cost basis: derived"
}

@test "(gaptax) closed-loop pattern excluded from active tax" {
    # Earlier tick: git push denied. Later tick: no denials (rule added).
    write_tick "20260517-100000.log" 5 \
        '{"tool_name":"Bash","tool_use_id":"t","tool_input":{"command":"git push origin main"}}'
    write_tick "20260517-110000.log" 6 ""
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    # git push shown as closed/resolved, not counted in active tax
    echo "$output" | grep -qE "closed[[:space:]]+Bash[[:space:]]+git push origin main"
    echo "$output" | grep -q "(resolved)"
    # ACTIVE TAX has zero open denials
    echo "$output" | grep -qE "ACTIVE TAX.*[[:space:]]0[[:space:]]+0$"
}

@test "(gaptax) defaults to today when no date arg passed" {
    TODAY_ND=$(date +%Y%m%d)
    write_tick "${TODAY_ND}-120000.log" 7 "$RUFF_DENIAL"
    run "$TOOL"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q "SimpleLoop permission-gap tax for $(date +%Y-%m-%d)"
}

@test "(gaptax) non-Bash denial with no command degrades gracefully" {
    write_tick "20260517-100000.log" 4 \
        '{"tool_name":"WebFetch","tool_use_id":"w","tool_input":{"url":"https://x"}}'
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qE "open[[:space:]]+WebFetch[[:space:]]+\(no command\)[[:space:]]+1"
}
