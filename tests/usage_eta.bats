#!/usr/bin/env bats
# File: tests/usage_eta.bats
# Purpose: usage-summary live ETA extension (loop-economics estimator
#          spec, unit 4).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: prior (dataset avg ticks/build) + tonight's observed cycles ->
# projected completion +/- band. Default OFF (no regression to the
# summary). Advisory; LOUD + NO fabricated time when it cannot project
# (<2 observed cycles, or no dataset). n=2 weak prior stated; cadence
# negative-knowledge note present.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    SUM="$REPO_ROOT/bin/simpleloop-usage-summary.sh"
    DS="$REPO_ROOT/docs/loop-economics/dataset.jsonl"
    TMP="$(mktemp -d)"
    export SIMPLELOOP_USAGE_DIR="$TMP"
    D=2026-05-18
    # a partial day: 4 observed cycles ~20 min apart
    {
      echo '{"ts":"2026-05-18T20:00:00+0000","project":"x","mode":"coding-agent","model_family":"sonnet","quota_tokens":100000,"cache_read_input_tokens":1,"total_cost_usd":1.20,"cache_hit_ratio":0.9}'
      echo '{"ts":"2026-05-18T20:20:00+0000","project":"x","mode":"supervisor","model_family":"opus","quota_tokens":80000,"cache_read_input_tokens":1,"total_cost_usd":1.10,"cache_hit_ratio":0.9}'
      echo '{"ts":"2026-05-18T20:40:00+0000","project":"x","mode":"coding-agent","model_family":"sonnet","quota_tokens":120000,"cache_read_input_tokens":1,"total_cost_usd":1.40,"cache_hit_ratio":0.9}'
      echo '{"ts":"2026-05-18T21:00:00+0000","project":"x","mode":"supervisor","model_family":"opus","quota_tokens":90000,"cache_read_input_tokens":1,"total_cost_usd":1.15,"cache_hit_ratio":0.9}'
    } > "$TMP/$D.jsonl"
}
teardown() { rm -rf "$TMP"; }

@test "default (ETA off): output unchanged — no ETA section (regression guard)" {
    run "$SUM" 2026-05-18
    [ "$status" -eq 0 ]
    ! echo "$output" | grep -qi 'ETA / burn-down'
}

@test "ETA on, partial day + dataset: prints projected completion + a band + weak-prior note" {
    run env SIMPLELOOP_USAGE_ETA=1 SIMPLELOOP_ECONOMICS_DATASET="$DS" "$SUM" 2026-05-18
    [ "$status" -eq 0 ]
    echo "$output" | grep -qi 'ETA / burn-down'
    echo "$output" | grep -qi 'projected completion'
    echo "$output" | grep -qiE 'wide band|\[.*\.\..*\]'
    echo "$output" | grep -qiE 'n=2|weak|asymmetr'
    echo "$output" | grep -qi 'advisory'
    echo "$output" | grep -qiE 'cadence.*not a token lever|refuted'
}

@test "ETA on but <2 observed cycles: LOUD, no fabricated time" {
    echo '{"ts":"2026-05-18T20:00:00+0000","project":"x","mode":"coding-agent","model_family":"sonnet","quota_tokens":100000,"cache_read_input_tokens":1,"total_cost_usd":1.20,"cache_hit_ratio":0.9}' > "$TMP/2026-05-19.jsonl"
    run env SIMPLELOOP_USAGE_ETA=1 SIMPLELOOP_ECONOMICS_DATASET="$DS" "$SUM" 2026-05-19
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'insufficient observed cycles'
    ! echo "$output" | grep -qiE 'projected completion: 2026'
}

@test "ETA on but no dataset prior: LOUD, no fabricated ETA" {
    : > "$TMP/empty-ds.jsonl"
    run env SIMPLELOOP_USAGE_ETA=1 SIMPLELOOP_ECONOMICS_DATASET="$TMP/empty-ds.jsonl" "$SUM" 2026-05-18
    [ "$status" -eq 0 ]
    echo "$output" | grep -qiE 'no dataset prior|cannot project'
    ! echo "$output" | grep -qiE 'projected completion: 2026'
}
