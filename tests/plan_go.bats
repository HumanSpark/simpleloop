#!/usr/bin/env bats
# File: tests/plan_go.bats
# Purpose: modify / go / defer / list / show - the owner's decisions, and what GO must never do.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   Tasks 7 and 9. GO writes WORKPLAN.md plus the spec and stops: no commit, no crontab,
#   no change to the runner's .simpleloop/state. Every refusal names its override.

load plan_helpers

setup() {
    plan_setup
    cat > "$STUBDIR/crontab" <<'STUB'
#!/usr/bin/env bash
echo "$*" >> "$STUB_STATE/crontab_calls"
STUB
    chmod +x "$STUBDIR/crontab"
    run python3 "$PLAN" new --project "$PROJ" "add a smoke script"
    [ "$status" -eq 0 ]
    PID="$(basename "$(proposal_dir)")"
}
teardown() { plan_teardown; }

@test "modify: creates r2 and the planner receives the note and r1's WORKPLAN" {
    run python3 "$PLAN" modify --project "$PROJ" "$PID" "don't change README.md"
    [ "$status" -eq 0 ]
    [ -f "$(proposal_dir)/r2/capsule.md" ]
    grep -q "don't change README.md" "$STUB_STATE/stdin.2"
    grep -q "# Previous WORKPLAN (r1)" "$STUB_STATE/stdin.2"
    grep -q "Build \`tools/smoke.sh\`" "$STUB_STATE/stdin.2"
}

@test "modify: refused after defer" {
    run python3 "$PLAN" defer --project "$PROJ" "$PID" "not now"
    [ "$status" -eq 0 ]
    run python3 "$PLAN" modify --project "$PROJ" "$PID" "x"
    [ "$status" -eq 2 ]
    [[ "$output" == *"already decided"* ]]
}

@test "go: writes WORKPLAN.md and the spec, no commit, no crontab, state untouched" {
    mkdir -p "$PROJ/.simpleloop"
    printf 'STATUS=COMPLETE\n' > "$PROJ/.simpleloop/state"
    state_before="$(sha256sum < "$PROJ/.simpleloop/state")"
    commits_before="$(git -C "$PROJ" rev-list --count HEAD)"
    run python3 "$PLAN" go --project "$PROJ" "$PID"
    [ "$status" -eq 0 ]
    [ -f "$PROJ/WORKPLAN.md" ]
    ls "$PROJ"/docs/plans/*-add-smoke-script.md
    [ "$(git -C "$PROJ" rev-list --count HEAD)" -eq "$commits_before" ]
    [ ! -f "$STUB_STATE/crontab_calls" ]
    [ "$(sha256sum < "$PROJ/.simpleloop/state")" = "$state_before" ]
    grep -q "|r1|GO|" "$(proposal_dir)/decision.log"
    [[ "$output" == *"no commit, no loop start"* ]]
}

@test "go: refused while the loop is live (READY or BLOCKED)" {
    mkdir -p "$PROJ/.simpleloop"
    for s in READY BLOCKED; do
        printf 'STATUS=%s\n' "$s" > "$PROJ/.simpleloop/state"
        run python3 "$PLAN" go --project "$PROJ" "$PID"
        [ "$status" -eq 2 ]
        [[ "$output" == *"loop is live"* ]]
    done
    [ ! -f "$PROJ/WORKPLAN.md" ]
}

@test "go: refused when HEAD moved, allowed with --stale-ok" {
    git -C "$PROJ" commit -q --allow-empty -m moved --no-verify
    run python3 "$PLAN" go --project "$PROJ" "$PID"
    [ "$status" -eq 2 ]
    [[ "$output" == *"HEAD moved"* ]]
    run python3 "$PLAN" go --project "$PROJ" "$PID" --stale-ok
    [ "$status" -eq 0 ]
}

@test "go: refused over a WORKPLAN.md with open tasks, allowed with --replace" {
    printf -- '- [ ] Task 1: old work. Done when: x.\n' > "$PROJ/WORKPLAN.md"
    git -C "$PROJ" add WORKPLAN.md
    git -C "$PROJ" commit -qm wp --no-verify
    run python3 "$PLAN" go --project "$PROJ" "$PID" --stale-ok
    [ "$status" -eq 2 ]
    [[ "$output" == *"open task"* ]]
    run python3 "$PLAN" go --project "$PROJ" "$PID" --stale-ok --replace
    [ "$status" -eq 0 ]
    grep -q "tools/smoke.sh" "$PROJ/WORKPLAN.md"
}

@test "go: refused on a lint-failed revision" {
    export SIMPLELOOP_PLAN_REPAIR=0
    make_output "$STUB_OUT_DIR/out.json" "$FIX/no_done_when.md"
    run python3 "$PLAN" modify --project "$PROJ" "$PID" "break it"
    [ "$status" -eq 2 ]
    run python3 "$PLAN" go --project "$PROJ" "$PID"
    [ "$status" -eq 2 ]
    [[ "$output" == *"LINT_FAILED"* ]]
}

@test "go: a second decision is refused" {
    run python3 "$PLAN" go --project "$PROJ" "$PID"
    [ "$status" -eq 0 ]
    run python3 "$PLAN" go --project "$PROJ" "$PID" --replace
    [ "$status" -eq 2 ]
    [[ "$output" == *"already decided"* ]]
}

@test "defer: a reason is required" {
    run python3 "$PLAN" defer --project "$PROJ" "$PID"
    [ "$status" -eq 2 ]
    [[ "$output" == *"needs a reason"* ]]
}

@test "list and show: report state, recommendation and decision" {
    run python3 "$PLAN" list --project "$PROJ"
    [ "$status" -eq 0 ]
    [[ "$output" == *"$PID"*"PRODUCED"*"rec=GO"*"decision=open"* ]]
    run python3 "$PLAN" show --project "$PROJ" "${PID:0:15}"
    [ "$status" -eq 0 ]
    [[ "$output" == *"PROPOSAL $PID r1"* ]]
}
