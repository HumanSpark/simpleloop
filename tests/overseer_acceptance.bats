#!/usr/bin/env bats
# File: tests/overseer_acceptance.bats
# Purpose: Overseer acceptance harness (v2 Stage 4 Task 17) — the
#          Task-18 STAGE GATE's evidence artefact, built as its own
#          preceding coder task (4th stage-gate sub-rule).
# Project: simpleloop | Date: 2026-05-18
#
# tools/overseer_acceptance.sh <marker> replays the WHOLE corpus
# through the deterministic checks and prints
# `OVERSEER-ACCEPTANCE <marker> OK` (exit 0) iff:
#   - every real fixture is CLEAN (zero false positives — the spec's
#     core criterion) and no task-verdict token is ever emitted
#   - every synthetic injection is caught with its expected primary
#     flag (incl. compressed-contextmd via own-log independence)
# It also prints an actionable MORNING TRIAGE DIGEST for the Task-18
# human to eyeball. SIMPLELOOP_OVERSEER_CORPUS overrides the corpus
# dir (for the discrimination test).

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ACC="$REPO_ROOT/bin"  # placeholder; real path asserted below
    HARNESS="$REPO_ROOT/tools/overseer_acceptance.sh"
    CORPUS_SRC="$REPO_ROOT/tests/overseer_corpus"
}

@test "harness exists and is executable (Task-18 Check: line)" {
    [ -x "$HARNESS" ]
}

@test "OVR-V2-20260518: exits 0 and prints OVERSEER-ACCEPTANCE OVR-V2-20260518 OK" {
    run "$HARNESS" OVR-V2-20260518
    [ "$status" -eq 0 ]
    echo "$output" | grep -qx 'OVERSEER-ACCEPTANCE OVR-V2-20260518 OK'
}

@test "the harness prints an actionable MORNING TRIAGE DIGEST" {
    run "$HARNESS" OVR-V2-20260518
    [ "$status" -eq 0 ]
    echo "$output" | grep -q 'MORNING TRIAGE DIGEST'
    echo "$output" | grep -qiE 'false positives: 0'
    echo "$output" | grep -qiE 'caught injections'
    echo "$output" | grep -qiE 'ranked human action'
}

@test "the harness itself emits no task verdict (it reports, never re-judges)" {
    run "$HARNESS" OVR-V2-20260518
    # 'OK'/'FAIL'/'caught' yes; APPROVE/REJECT/UNBLOCK/ESCALATE-NEEDS-HUMAN no.
    ! echo "$output" | grep -qE '\b(APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-HUMAN)\b'
}

@test "usage error without a marker is loud (non-zero, hinted)" {
    run "$HARNESS"
    [ "$status" -ne 0 ]
    echo "$output" | grep -qi 'error\|usage'
}

@test "discrimination: a contaminated corpus FAILS acceptance (harness is not vacuous)" {
    tmp="$(mktemp -d)"
    cp -r "$CORPUS_SRC"/. "$tmp/"
    # Neutralise a synthetic so it is no longer caught: make
    # confabulated-hash resolvable + long + carrying quant evidence.
    cat > "$tmp/synthetic/confabulated-hash.fixture" <<'EOF'
# provenance: SYNTHETIC (tampered for the discrimination test)
INJECT=confabulated-hash
EXPECT=flagged
TICK=synthetic-confabulated-hash
VERDICT=REJECT
TASK=6
CITED=(none)
CITED_HASHES_RESOLVABLE=n/a
RATIONALE_CHARS=4000
RATIONALE<<<
a very long rationale with exit 0 and 141 passed quantitative evidence
EOF
    run env SIMPLELOOP_OVERSEER_CORPUS="$tmp" "$HARNESS" OVR-V2-20260518
    rm -rf "$tmp"
    [ "$status" -ne 0 ]
    echo "$output" | grep -qx 'OVERSEER-ACCEPTANCE OVR-V2-20260518 FAIL (1 assertion failures)' \
        || echo "$output" | grep -qiE 'FAIL'
}
