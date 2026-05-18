#!/usr/bin/env bats
# File: tests/usage_project_tag.bats
# Purpose: usage records carry a `project` field; absent → "unknown"
#          back-compat (loop-economics estimator spec, Decision 5
#          safe-default review).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-loop-economics-estimator.md — "a
# `project` tag added to ~/.simpleloop/usage/*.jsonl records (removes
# the global-log attribution-by-inference caveat)". Safe-default: a
# usage record with no `project` maps to "unknown" and is EXCLUDED
# from per-project priors, never inferred (worst silent failure of
# the alternative: one project's spend poisons another's priors for
# years). The voxmachina economics back-capture independently re-hit
# exactly this attribution-by-inference caveat.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)/proj-alpha"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    # Emit a claude-json with usage so RAW_TOTAL>0 and the record
    # write-branch fires.
    cat > "$STUBDIR/claude" <<'EOF'
#!/usr/bin/env bash
echo '{"result":"done","usage":{"input_tokens":10,"output_tokens":20,"cache_creation_input_tokens":5,"cache_read_input_tokens":3}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$(mktemp -d)/usage"
}

teardown() { rm -rf "$TESTDIR" "$STUBDIR" "$SIMPLELOOP_USAGE_DIR"; }

# canonical consumer-side extraction (mirrors usage-summary getstr +
# the spec's absent→unknown default). Consumers MUST read it this way.
proj_of() {
    awk -v line="$1" 'BEGIN{
        re="\"project\":\"[^\"]*\"";
        if (match(line,re)){m=substr(line,RSTART,RLENGTH);sub(".*:\"","",m);sub("\"$","",m);print m}
        else print "unknown"
    }'
}

@test "a fresh usage record carries project = basename(PROJECT_DIR)" {
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    rec="$(cat "$SIMPLELOOP_USAGE_DIR"/*.jsonl)"
    [ -n "$rec" ]
    echo "$rec" | grep -qF '"project":"proj-alpha"'
    # still valid one-line JSON
    echo "$rec" | python3 -c 'import json,sys; [json.loads(l) for l in sys.stdin if l.strip()]'
}

@test "back-compat: a legacy record with no project field reads as 'unknown'" {
    legacy='{"ts":"2026-05-11T00:00:00+0000","mode":"supervisor","quota_tokens":123}'
    [ "$(proj_of "$legacy")" = "unknown" ]
}

@test "back-compat: a tagged record reads as its project, not 'unknown'" {
    tagged='{"ts":"2026-05-18T00:00:00+0000","project":"voxmachina","mode":"coder","quota_tokens":99}'
    [ "$(proj_of "$tagged")" = "voxmachina" ]
}
