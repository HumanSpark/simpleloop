#!/usr/bin/env bats
# File: tests/plan_new.bats
# Purpose: `simpleloop-plan new` produces a proposal and never leaves the project changed.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   Spec docs/plans/2026-09-30-plan-and-approve-front-end.md, Task 3. Exit codes are
#   the contract: 0 produced, 3 project mutated (TAINTED), 4 planner failed/malformed.

load plan_helpers

setup() { plan_setup; }
teardown() { plan_teardown; }

@test "new: happy path writes the proposal and leaves the project byte-identical" {
    before_status="$(git -C "$PROJ" status --porcelain)"
    before_head="$(git -C "$PROJ" rev-parse HEAD)"
    run python3 "$PLAN" new --project "$PROJ" "add a smoke script"
    [ "$status" -eq 0 ]
    d="$(proposal_dir)"
    for f in request.md r1/spec.md r1/WORKPLAN.md r1/capsule.md r1/meta r1/lint.txt r1/envelope.json; do
        [ -f "$d/$f" ]
    done
    [ "$(cat "$d/r1/state")" = PRODUCED ]
    [ "$(git -C "$PROJ" status --porcelain)" = "$before_status" ]
    [ "$(git -C "$PROJ" rev-parse HEAD)" = "$before_head" ]
    grep -q "^BASE_SHA=$before_head" "$d/r1/meta"
    [[ "$output" == *"Problem"* && "$output" == *"Decision"* && "$output" == *"Recommended: GO"* ]]
}

@test "new: the request travels on stdin and the argv carries the isolation flags" {
    run python3 "$PLAN" new --project "$PROJ" "add a smoke script"
    [ "$status" -eq 0 ]
    grep -q "add a smoke script" "$STUB_STATE/stdin.1"
    argv="$(tr '\0' '\n' < "$STUB_STATE/argv.1")"
    [[ "$argv" == *"--strict-mcp-config"* ]]
    [[ "$argv" == *"--setting-sources"* ]]
    [[ "$argv" == *"Read,Grep,Glob,Bash"* ]]
    [[ "$argv" != *"add a smoke script"* ]]
}

@test "new: claude exiting non-zero is exit 4 and state FAILED" {
    export STUB_EXIT=1
    run python3 "$PLAN" new --project "$PROJ" "anything"
    [ "$status" -eq 4 ]
    [ "$(cat "$(proposal_dir)/r1/state")" = FAILED ]
    [[ "$output" == *"hint:"* ]]
}

@test "new: malformed JSON is exit 4" {
    export STUB_RAW='not json at all'
    run python3 "$PLAN" new --project "$PROJ" "anything"
    [ "$status" -eq 4 ]
    [[ "$output" == *"not JSON"* ]]
}

@test "new: a planner that writes into the project is exit 3 and TAINTED" {
    export STUB_TOUCH=evil.txt
    run python3 "$PLAN" new --project "$PROJ" "anything"
    [ "$status" -eq 3 ]
    d="$(proposal_dir)"
    [ "$(cat "$d/r1/state")" = TAINTED ]
    grep -q "evil.txt" "$d/r1/tainted.txt"
    [ -f "$PROJ/evil.txt" ]   # detected, deliberately NOT reverted
}

@test "new: a non-git directory is refused with exit 4" {
    nogit="$(mktemp -d)"
    run python3 "$PLAN" new --project "$nogit" "anything"
    [ "$status" -eq 4 ]
    [[ "$output" == *"not a git repository"* ]]
    rm -rf "$nogit"
}

@test "new: proposals stay invisible to git status even without simpleloop-setup" {
    run python3 "$PLAN" new --project "$PROJ" "anything"
    [ "$status" -eq 0 ]
    [ -z "$(git -C "$PROJ" status --porcelain)" ]
    [ -f "$PROJ/.simpleloop/.gitignore" ]
}

@test "new: records one planner usage line counted against the Max quota" {
    run python3 "$PLAN" new --project "$PROJ" "anything"
    [ "$status" -eq 0 ]
    f="$(ls "$SIMPLELOOP_USAGE_DIR"/*.jsonl)"
    [ "$(grep -c '"mode":"planner"' "$f")" -eq 1 ]
    grep -q '"budget_scope":"max_quota"' "$f"
}
