#!/usr/bin/env bats
# File: tests/loop_economics_dataset.bats
# Purpose: integrity guard for docs/loop-economics/dataset.jsonl
#          (loop-economics estimator spec, unit 2).
# Project: simpleloop | Date: 2026-05-18
#
# The dataset is the estimator's prior source; its own integrity must
# be asserted (anti-rot). Acceptance: valid JSONL, >=2 builds' rows,
# required keys present, quality flag from the honest enum.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    DS="$REPO_ROOT/docs/loop-economics/dataset.jsonl"
}

@test "dataset.jsonl exists and every line is valid JSON" {
    [ -f "$DS" ]
    python3 -c 'import json,sys
n=0
for l in open(sys.argv[1]):
    if l.strip():
        json.loads(l); n+=1
assert n>=10, n' "$DS"
}

@test "covers >=2 distinct builds (the estimator needs >=2 for a prior)" {
    n=$(grep -oE '"build":"[^"]+"' "$DS" | sort -u | wc -l)
    [ "$n" -ge 2 ]
    grep -q '"build":"personalcfo"' "$DS"
    grep -q '"build":"voxmachina"' "$DS"
}

@test "every record carries the required keys" {
    python3 -c 'import json,sys
req={"build","kind","task_type","quality","quota_tokens","cost_usd","ticks","notes"}
for l in open(sys.argv[1]):
    if not l.strip(): continue
    d=json.loads(l)
    missing=req-set(d)
    assert not missing, (missing,d.get("task_ref"))' "$DS"
}

@test "quality flag is from the honest enum (no silent fabrication)" {
    python3 -c 'import json,sys
ok={"per-task-verified","run-level-narrative","inferred","unrecoverable-pre-v1.7"}
for l in open(sys.argv[1]):
    if not l.strip(): continue
    q=json.loads(l)["quality"]
    assert q in ok, q' "$DS"
}

@test "unrecoverable rows do NOT carry a fabricated cost/quota number" {
    # the spec anti-pattern is false precision — unrecoverable-pre-v1.7
    # rows must have null cost_usd & quota_tokens, not a guessed figure.
    python3 -c 'import json,sys
for l in open(sys.argv[1]):
    if not l.strip(): continue
    d=json.loads(l)
    if d["quality"]=="unrecoverable-pre-v1.7":
        assert d["cost_usd"] is None and d["quota_tokens"] is None, d.get("task_ref")' "$DS"
}

@test "has the per-task-verified personalcfo steady-state rows the estimator keys on" {
    # tasks 6-10 (storage/rules/tools/cli) — the clean marginal prior.
    for t in storage rules cli; do
        grep -q "\"build\":\"personalcfo\".*\"task_type\":\"$t\".*\"quality\":\"per-task-verified\"" "$DS"
    done
}
