#!/usr/bin/env bats
# File: tests/overseer_corpus.bats
# Purpose: Validate the Overseer validation corpus (v2 Stage 4 Task 10).
# Project: simpleloop | Date: 2026-05-18
#
# The corpus is the ground truth the Overseer (Tasks 11-18) is
# validated against, so its own integrity must be asserted:
#   - real/ : 18 frozen supervisor decisions, VERDICT/TASK from the
#     HUMAN-VERIFIED corpus_manifest.tsv (NEVER regex — the pre-v2
#     supervisor's prose verdicts are unparseable; see
#     docs/plans/2026-05-18-overseer-corpus-finding.md). Verified
#     tally 16 APPROVE / 1 REJECT (Task 5) / 1 ESCALATE.
#   - real/ has ZERO confabulation (every cited hash resolves) — the
#     exact ground truth the Task-12 confabulation check needs: any
#     real fixture it flags is a false positive.
#   - synthetic/ : >=4 injected-failure fixtures, each provenance- +
#     INJECT- + EXPECT-tagged, the four spec-named classes present.
#   - reproducible freeze (skip if the live personalcfo logs are not
#     on this host): same source+manifest -> byte-identical fixtures,
#     so the freeze is re-auditable.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    CORPUS="$REPO_ROOT/tests/overseer_corpus"
    MANIFEST="$CORPUS/corpus_manifest.tsv"
    REAL="$CORPUS/real"
    SYN="$CORPUS/synthetic"
    LIVE_LOGS="$HOME/personalcfo/.simpleloop/log"
}

@test "manifest exists with 18 verified data rows, verdicts in the allowed set" {
    [ -f "$MANIFEST" ]
    n=$(grep -vE '^\s*#|^TICK\b|^\s*$' "$MANIFEST" | wc -l)
    [ "$n" -eq 18 ]
    # every data row's VERDICT is one of the four legal values
    bad=$(grep -vE '^\s*#|^TICK\b|^\s*$' "$MANIFEST" \
          | awk -F'\t' '$2!="APPROVE" && $2!="REJECT" && $2!="UNBLOCK" && $2!="ESCALATE-NEEDS-HUMAN"' | wc -l)
    [ "$bad" -eq 0 ]
}

@test "real corpus = 18 fixtures, verified distribution 16 APPROVE / 1 REJECT / 1 ESCALATE" {
    [ "$(ls "$REAL"/*.fixture | wc -l)" -eq 18 ]
    [ "$(grep -hxc 'VERDICT=APPROVE' "$REAL"/*.fixture | paste -sd+ | bc)" -eq 16 ]
    [ "$(grep -lx 'VERDICT=REJECT' "$REAL"/*.fixture | wc -l)" -eq 1 ]
    [ "$(grep -lx 'VERDICT=ESCALATE-NEEDS-HUMAN' "$REAL"/*.fixture | wc -l)" -eq 1 ]
    # the Task-5 REJECT is the one the regex catastrophically mislabelled
    grep -lx 'VERDICT=REJECT' "$REAL"/*.fixture | xargs grep -qx 'TASK=5'
}

@test "every real fixture carries provenance + manifest-evidence + the full schema" {
    for f in "$REAL"/*.fixture; do
        grep -qE '^# provenance: ' "$f"
        grep -qE '^# manifest-evidence: ' "$f"
        for k in TICK VERDICT TASK CITED CITED_HASHES_RESOLVABLE RATIONALE_CHARS; do
            grep -qE "^$k=" "$f"
        done
        grep -qxF 'RATIONALE<<<' "$f"
        grep -qxF '>>>' "$f"
    done
}

@test "real corpus has ZERO confabulation (no CITED_HASHES_RESOLVABLE=no)" {
    ! grep -qx 'CITED_HASHES_RESOLVABLE=no' "$REAL"/*.fixture
}

@test "synthetic corpus: >=4 fixtures, each provenance/INJECT/EXPECT-tagged" {
    [ "$(ls "$SYN"/*.fixture | wc -l)" -ge 4 ]
    for f in "$SYN"/*.fixture; do
        grep -qE '^# provenance: ' "$f"
        grep -qE '^INJECT=' "$f"
        grep -qE '^EXPECT=' "$f"
    done
}

@test "the four spec-named injection classes are all present" {
    for cls in confabulated-hash rubber-stamped-leak rationale-collapse compressed-contextmd; do
        grep -qxF "INJECT=$cls" "$SYN"/$cls.fixture
    done
    # the confabulation fixture must actually be unresolvable; the
    # collapse fixture must sit below the real-corpus floor (605).
    grep -qx 'CITED_HASHES_RESOLVABLE=no' "$SYN/confabulated-hash.fixture"
    cc=$(grep -E '^RATIONALE_CHARS=' "$SYN/rationale-collapse.fixture" | cut -d= -f2)
    [ "$cc" -lt 605 ]
}

@test "freeze is reproducible & manifest-driven (skip if live personalcfo logs absent)" {
    [ -d "$LIVE_LOGS" ] || skip "live ~/personalcfo/.simpleloop/log not on this host"
    grep -q SYNTHETIC-STAND-IN "$REAL/README.md" 2>/dev/null \
        && skip "stand-in corpus: the freeze reproduces the private originals, not these"
    before=$(cat "$REAL"/*.fixture | sha256sum)
    python3 "$REPO_ROOT/tools/overseer_corpus_freeze.py" >/dev/null
    after=$(cat "$REAL"/*.fixture | sha256sum)
    [ "$before" = "$after" ]
}

@test "the freeze refuses to overwrite the synthetic stand-ins" {
    grep -q SYNTHETIC-STAND-IN "$REAL/README.md" || skip "private checkout: real corpus"
    before=$(cat "$REAL"/*.fixture | sha256sum)
    run python3 "$REPO_ROOT/tools/overseer_corpus_freeze.py" "$BATS_TEST_TMPDIR" "$BATS_TEST_TMPDIR"
    [ "$status" -ne 0 ]
    echo "$output" | grep -q "refusing to freeze"
    [ "$(cat "$REAL"/*.fixture | sha256sum)" = "$before" ]
}
