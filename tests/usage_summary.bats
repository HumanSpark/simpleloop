#!/usr/bin/env bats
# File: tests/usage_summary.bats
# Purpose: Verify bin/simpleloop-usage-summary.sh per-mode breakdown.
# Project: simpleloop | Date: 2026-05-11

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    TOOL="$REPO_ROOT/bin/simpleloop-usage-summary.sh"
    USAGE_DIR="$(mktemp -d)"
    export SIMPLELOOP_USAGE_DIR="$USAGE_DIR"
    DATE="2026-05-11"
    LOG="$USAGE_DIR/$DATE.jsonl"
}

teardown() {
    rm -rf "$USAGE_DIR"
}

# Three records: coder(sonnet) twice, supervisor(opus) once.
seed_log() {
    cat > "$LOG" <<EOF
{"ts":"2026-05-11T11:25:00+0100","mode":"supervisor","model":"claude-opus-4-7","model_family":"opus","input_tokens":31,"cache_creation_input_tokens":12000,"cache_read_input_tokens":80000,"output_tokens":13393,"quota_tokens":25424,"cache_hit_ratio":0.8693,"total_cost_usd":1.20,"is_regrounding":0,"exit_code":0}
{"ts":"2026-05-11T11:30:00+0100","mode":"coding-agent","model":"claude-sonnet-4-6","model_family":"sonnet","input_tokens":17,"cache_creation_input_tokens":63422,"cache_read_input_tokens":810778,"output_tokens":4415,"quota_tokens":67854,"cache_hit_ratio":0.9274,"total_cost_usd":0.5478,"is_regrounding":0,"exit_code":0}
{"ts":"2026-05-11T11:40:00+0100","mode":"coding-agent","model":"claude-sonnet-4-6","model_family":"sonnet","input_tokens":20,"cache_creation_input_tokens":5000,"cache_read_input_tokens":900000,"output_tokens":3000,"quota_tokens":8020,"cache_hit_ratio":0.9944,"total_cost_usd":0.30,"is_regrounding":0,"exit_code":0}
EOF
}

@test "(summary) missing log -> exit 1 with hint" {
    run "$TOOL" "$DATE"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q "No usage log for $DATE"
    echo "$output" | grep -q "hint:"
}

@test "(summary) aggregates per (mode, family); coder ticks summed together" {
    seed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    # supervisor/opus: 1 tick, quota 25424
    echo "$output" | grep -qE "supervisor[[:space:]]+opus[[:space:]]+max_quota[[:space:]]+1[[:space:]]+25424"
    # coding-agent/sonnet: 2 ticks, quota 67854+8020=75874
    echo "$output" | grep -qE "coding-agent[[:space:]]+sonnet[[:space:]]+max_quota[[:space:]]+2[[:space:]]+75874"
}

@test "(summary) TOTAL row sums all rows" {
    seed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    # 3 ticks, quota total = 25424 + 67854 + 8020 = 101298
    echo "$output" | grep -qE "TOTAL[[:space:]]+max_quota[[:space:]]+3[[:space:]]+101298"
}

@test "(summary) avg cache_hit_ratio reflects per-mode averaging" {
    seed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    # coding-agent/sonnet avg = (0.9274 + 0.9944) / 2 = 0.9609
    echo "$output" | grep -qE "coding-agent[[:space:]]+sonnet.*0\.9609"
    # supervisor/opus avg = 0.8693
    echo "$output" | grep -qE "supervisor[[:space:]]+opus.*0\.8693"
}

# ============================================================
# budget_scope segmentation (multi-provider routing, 2026-08-07)
#
# quota_tokens under `max_quota` consume the Anthropic Max allowance that
# SIMPLELOOP_DAILY_TOKEN_BUDGET bounds; quota_tokens under `external_usd` bill
# USD at a third-party provider and are excluded from that budget by the
# orchestrator. Summing them into one TOTAL reports a Max-quota figure that is
# not one - the same metric/constraint mismatch the budget rule exists to
# prevent (Principle 31), one layer up in the human-facing report.
# ============================================================

# Two max_quota ticks (25424 + 8020 = 33444) plus one external_usd tick
# (40000) that must never join the max_quota total.
seed_mixed_log() {
    cat > "$LOG" <<EOF
{"ts":"2026-05-11T11:25:00+0100","mode":"supervisor","model":"claude-opus-4-7","model_family":"opus","input_tokens":31,"cache_creation_input_tokens":12000,"cache_read_input_tokens":80000,"output_tokens":13393,"quota_tokens":25424,"cache_hit_ratio":0.8693,"total_cost_usd":1.20,"is_regrounding":0,"exit_code":0,"provider":"anthropic","budget_scope":"max_quota"}
{"ts":"2026-05-11T11:30:00+0100","mode":"coding-agent","model":"claude-sonnet-4-6","model_family":"sonnet","input_tokens":20,"cache_creation_input_tokens":5000,"cache_read_input_tokens":900000,"output_tokens":3000,"quota_tokens":8020,"cache_hit_ratio":0.9944,"total_cost_usd":0.30,"is_regrounding":0,"exit_code":0,"provider":"anthropic","budget_scope":"max_quota"}
{"ts":"2026-05-11T11:40:00+0100","mode":"coding-agent","model":"z-ai/glm-5.2[1m]","model_family":"unknown","input_tokens":10000,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":30000,"quota_tokens":40000,"cache_hit_ratio":0,"total_cost_usd":0.42,"is_regrounding":0,"exit_code":0,"provider":"openrouter","budget_scope":"external_usd"}
EOF
}

@test "(summary) legacy records with no budget_scope read as max_quota" {
    # Back-compat: pre-routing logs carry no budget_scope. They were all
    # Anthropic ticks, so they must not fall into an 'unknown' bucket.
    seed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qE "TOTAL[[:space:]]+max_quota[[:space:]]+3[[:space:]]+101298"
    ! echo "$output" | grep -q "external_usd"
}

@test "(summary) external_usd ticks are NOT summed into the max_quota TOTAL" {
    seed_mixed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    # max_quota total is 25424 + 8020 = 33444, NOT 73444.
    echo "$output" | grep -qE "TOTAL[[:space:]]+max_quota[[:space:]]+2[[:space:]]+33444"
    ! echo "$output" | grep -qE "TOTAL[[:space:]]+max_quota[[:space:]]+3[[:space:]]+73444"
}

@test "(summary) mixed scopes: one TOTAL per scope, no conflated grand total" {
    seed_mixed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qE "TOTAL[[:space:]]+max_quota[[:space:]]+2[[:space:]]+33444"
    echo "$output" | grep -qE "TOTAL[[:space:]]+external_usd[[:space:]]+1[[:space:]]+40000"
    # A grand total across scopes would be 3 ticks / 73444 quota - the exact
    # conflation this segmentation exists to prevent.
    ! echo "$output" | grep -qE "TOTAL[[:space:]]+3[[:space:]]+73444"
}

@test "(summary) mixed scopes: warns the two scopes are not comparable" {
    seed_mixed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi "not comparable"
    echo "$output" | grep -q "SIMPLELOOP_DAILY_TOKEN_BUDGET"
}

@test "(summary) single-scope log prints no cross-scope warning" {
    # Regression guard: the all-Anthropic case (every existing install) must
    # not gain noise it cannot act on.
    seed_log
    run "$TOOL" "$DATE"
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -qi "not comparable"
}

@test "(summary) defaults to today when no arg passed" {
    TODAY=$(date +%Y-%m-%d)
    LOG="$USAGE_DIR/$TODAY.jsonl"
    cat > "$LOG" <<EOF
{"ts":"now","mode":"coding-agent","model":"x","model_family":"sonnet","input_tokens":0,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":50,"quota_tokens":50,"cache_hit_ratio":0,"total_cost_usd":0,"is_regrounding":0,"exit_code":0}
EOF
    run "$TOOL"
    [ "$status" -eq 0 ]
    echo "$output" | grep -q "SimpleLoop usage summary for $TODAY"
}

# Planner records (bin/simpleloop-plan.py) land in the same log and COUNT against the
# Max-quota budget. Drives the real writer through a stubbed claude, then the summary.
load plan_helpers
@test "(summary) planner usage from simpleloop-plan appears as mode planner, max_quota" {
    plan_setup
    run python3 "$PLAN" new --project "$PROJ" "anything"
    [ "$status" -eq 0 ]
    run "$TOOL" "$(date +%Y-%m-%d)"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qE "planner[[:space:]]+[a-z]+[[:space:]]+max_quota[[:space:]]+1[[:space:]]"
    plan_teardown
}
