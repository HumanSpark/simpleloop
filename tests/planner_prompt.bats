#!/usr/bin/env bats
# File: tests/planner_prompt.bats
# Purpose: The planner prompt and schema carry what bin/simpleloop-plan.py relies on,
#          and the real-claude tools stay syntactically runnable.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   Tasks 1, 2 and 5. The prompt is prose; its real proof is tools/planner_smoke.sh
#   against real claude. These checks only stop an edit from silently dropping an anchor
#   the capsule or the lint depends on. The two tools cost tokens, so here they get only
#   `bash -n` and --help.

setup() { REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"; }

@test "schema: valid JSON with the required keys and enums" {
    run python3 - "$REPO_ROOT/templates/planner-schema.json" <<'PY'
import json, sys
s = json.load(open(sys.argv[1]))
assert set(s["required"]) == {"slug", "spec_md", "workplan_md", "capsule"}
c = s["properties"]["capsule"]
assert set(c["required"]) == {"problem", "proposal", "why", "scope_changes", "scope_unchanged", "risk", "risk_why", "recommended", "question"}
assert c["properties"]["risk"]["enum"] == ["Low", "Medium", "High"]
assert c["properties"]["recommended"]["enum"] == ["GO", "MODIFY", "DEFER"]
PY
    [ "$status" -eq 0 ]
}

@test "prompt: carries the read-only, skill, one-question and Step 0 anchors" {
    p="$REPO_ROOT/templates/prompts/planner.md"
    for anchor in "read-only" "workplan-generation/SKILL.md" "ONE question" "Step 0" "Why:" "Trigger:" "200 words"; do
        grep -qF "$anchor" "$p"
    done
}

@test "tools: preflight and smoke parse and print help" {
    for t in planner_contract_preflight.sh planner_smoke.sh; do
        bash -n "$REPO_ROOT/tools/$t"
        run "$REPO_ROOT/tools/$t" --help
        [ "$status" -eq 0 ]
    done
}

@test "fixture: the captured envelope is real-shaped" {
    run python3 -c "import json,sys; e=json.load(open(sys.argv[1])); assert 'structured_output' in e and 'usage' in e and e['is_error'] is False" "$REPO_ROOT/tests/fixtures/planner_envelope.json"
    [ "$status" -eq 0 ]
}
