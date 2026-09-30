#!/usr/bin/env bats
# File: tests/plan_lint.bats
# Purpose: The deterministic plan lint refuses what the workplan-generation skill refuses.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   Tasks 4 and 8. One failing case per rule, a passing control, and the single
#   automatic repair pass (bad -> good recovers; bad twice or repair disabled -> exit 2).
#   Repair is disabled for the per-rule cases so each proves the rule, not the repair.

load plan_helpers

setup() { plan_setup; export SIMPLELOOP_PLAN_REPAIR=0; }
teardown() { plan_teardown; }

lint_case() {  # <workplan fixture> [spec fixture] [recommended] [pad]
    make_output "$STUB_OUT_DIR/out.json" "$@"
    run python3 "$PLAN" new --project "$PROJ" "lint case"
}

@test "lint: the good fixture passes (control)" {
    lint_case "$FIX/good_workplan.md"
    [ "$status" -eq 0 ]
    [ "$(head -1 "$(proposal_dir)/r1/lint.txt")" = PASS ]
}

@test "lint L1: a task without 'Done when:' is refused" {
    lint_case "$FIX/no_done_when.md"
    [ "$status" -eq 2 ]
    grep -q "L1 Task 1 has no 'Done when:'" "$(proposal_dir)/r1/lint.txt"
    [ "$(cat "$(proposal_dir)/r1/state")" = LINT_FAILED ]
    [[ "$output" == *"LINT FAILED"* ]]
}

@test "lint L2: a REPLACE placeholder is refused" {
    lint_case "$FIX/placeholder.md"
    [ "$status" -eq 2 ]
    grep -q "L2" "$(proposal_dir)/r1/lint.txt"
}

@test "lint L3: a gate naming an artefact nobody builds is refused" {
    lint_case "$FIX/gate_impure.md"
    [ "$status" -eq 2 ]
    grep -q 'L3 Task 2 (gate) names `tools/acceptance.sh`' "$(proposal_dir)/r1/lint.txt"
}

@test "lint L4: a WORKPLAN with no STAGE GATE is refused" {
    lint_case "$FIX/no_gate.md"
    [ "$status" -eq 2 ]
    grep -q "L4" "$(proposal_dir)/r1/lint.txt"
}

@test "lint L5: a spec missing a required heading is refused" {
    lint_case "$FIX/good_workplan.md" "$FIX/spec_missing_section.md"
    [ "$status" -eq 2 ]
    grep -q "L5 spec missing heading '## Constraints'" "$(proposal_dir)/r1/lint.txt"
}

@test "lint L6: an over-length capsule is refused" {
    lint_case "$FIX/good_workplan.md" "$FIX/good_spec.md" GO 250
    [ "$status" -eq 2 ]
    grep -q "L6 capsule is" "$(proposal_dir)/r1/lint.txt"
}

@test "lint L7: GO with open questions is refused" {
    lint_case "$FIX/good_workplan.md" "$FIX/spec_open_question.md" GO
    [ "$status" -eq 2 ]
    grep -q "L7" "$(proposal_dir)/r1/lint.txt"
}

@test "lint: an empty WORKPLAN with MODIFY and a question passes" {
    lint_case - "$FIX/spec_open_question.md" MODIFY
    [ "$status" -eq 0 ]
}

@test "repair: bad then good recovers with exit 0 and records the repair" {
    unset SIMPLELOOP_PLAN_REPAIR
    make_output "$STUB_OUT_DIR/out.1.json" "$FIX/no_done_when.md"
    make_output "$STUB_OUT_DIR/out.2.json" "$FIX/good_workplan.md"
    run python3 "$PLAN" new --project "$PROJ" "repair case"
    [ "$status" -eq 0 ]
    [ "$(cat "$STUB_STATE/calls")" -eq 2 ]
    grep -q "REPAIR_ATTEMPTED=1" "$(proposal_dir)/r1/meta"
    grep -q "L1 Task 1 has no 'Done when:'" "$STUB_STATE/stdin.2"
}

@test "repair: bad twice is exit 2 after exactly two calls" {
    unset SIMPLELOOP_PLAN_REPAIR
    make_output "$STUB_OUT_DIR/out.json" "$FIX/no_done_when.md"
    run python3 "$PLAN" new --project "$PROJ" "repair case"
    [ "$status" -eq 2 ]
    [ "$(cat "$STUB_STATE/calls")" -eq 2 ]
}

@test "repair: SIMPLELOOP_PLAN_REPAIR=0 makes exactly one call" {
    make_output "$STUB_OUT_DIR/out.json" "$FIX/no_done_when.md"
    run python3 "$PLAN" new --project "$PROJ" "repair case"
    [ "$status" -eq 2 ]
    [ "$(cat "$STUB_STATE/calls")" -eq 1 ]
}
