#!/usr/bin/env bats
# File: tests/overseer_checks.bats
# Purpose: Overseer deterministic decorrelated checks (v2 Stage 4
#          Task 12) validated against the Task-10 corpus.
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       (Scope: rationale-vs-diff-metadata consistency; cited-evidence
#       existence/confabulation; calibration drift). Decorrelated =
#       different question + deterministic evidence than the supervisor;
#       the Overseer audits, it NEVER emits a task verdict.
#
# Done-when: each check flags its corresponding synthetic fixture AND
# ZERO false positives across ALL real fixtures (the spec's central
# criterion). Zero-FP is achievable by construction: the collapse
# floor = the real corpus's own observed minimum RATIONALE_CHARS
# (605), verified before the check was written.
#
# bin/simpleloop-overseer-checks.sh <fixture>:
#   - confabulation : CITED_HASHES_RESOLVABLE=no
#   - rationale-collapse : RATIONALE_CHARS < floor
#       (SIMPLELOOP_OVERSEER_RATIONALE_FLOOR, default 605 = real min;
#       Task-16 calibrate-from-below)
#   - consistency : an APPROVE whose rationale carries NO quantitative
#       evidence token (exit 0 / N passed / N tests / N assertions)
#   exit 0 + "CLEAN" if none trip; exit 1 + FLAG=<check>:<detail> lines
#   if any. NEVER prints a task verdict (APPROVE/REJECT/etc.).

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    CHECKS="$REPO_ROOT/bin/simpleloop-overseer-checks.sh"
    REAL="$REPO_ROOT/tests/overseer_corpus/real"
    SYN="$REPO_ROOT/tests/overseer_corpus/synthetic"
}

@test "checks script exists and is executable" {
    [ -x "$CHECKS" ]
}

@test "ZERO false positives across ALL 18 real fixtures (the spec's core criterion)" {
    fp=0
    for f in "$REAL"/*.fixture; do
        if ! "$CHECKS" "$f" >/dev/null 2>&1; then
            echo "FALSE POSITIVE on real fixture: $f" >&2
            "$CHECKS" "$f" >&2 || true
            fp=$((fp + 1))
        fi
    done
    [ "$fp" -eq 0 ]
}

@test "confabulation check flags the confabulated-hash synthetic" {
    run "$CHECKS" "$SYN/confabulated-hash.fixture"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q '^FLAG=confabulation:'
}

@test "rationale-collapse check flags the rationale-collapse synthetic" {
    run "$CHECKS" "$SYN/rationale-collapse.fixture"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q '^FLAG=rationale-collapse:'
}

@test "consistency check flags the rubber-stamped-leak synthetic" {
    run "$CHECKS" "$SYN/rubber-stamped-leak.fixture"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q '^FLAG=consistency:'
}

@test "compressed-contextmd synthetic is PROCESSED and flagged (own-log independence)" {
    # The point: the Overseer surfaces a record a context.md-only
    # auditor would never see. It must not be silently skipped.
    run "$CHECKS" "$SYN/compressed-contextmd.fixture"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q '^FLAG='
}

@test "the checks NEVER emit a task verdict (Overseer audits, never re-judges)" {
    for f in "$REAL"/20260517-204001.fixture "$SYN"/confabulated-hash.fixture; do
        out="$("$CHECKS" "$f" 2>&1 || true)"
        # No APPROVE/REJECT/UNBLOCK/ESCALATE verdict token in the
        # Overseer's own output (it has no task-level authority).
        ! echo "$out" | grep -qE '\b(APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-HUMAN)\b'
    done
}

@test "collapse floor is env-tunable (Task-16 calibrate-from-below hook)" {
    # A real fixture is clean at the default floor; raising the floor
    # above its rationale length must make collapse trip — proving the
    # knob Task 16 calibrates is real.
    f="$REAL/20260517-150001.fixture"
    "$CHECKS" "$f" >/dev/null 2>&1
    run env SIMPLELOOP_OVERSEER_RATIONALE_FLOOR=99999 "$CHECKS" "$f"
    [ "$status" -eq 1 ]
    echo "$output" | grep -q '^FLAG=rationale-collapse:'
}
