#!/usr/bin/env bats
# File: tests/overseer_fallback.bats
# Purpose: Escalate-only residual-judgment fallback contract
#          (v2 Stage 4 Task 14).
# Project: simpleloop | Date: 2026-05-18
#
# Spec I1: the cheap-LLM residual fallback is same-model-family and
# therefore shares the supervisor's blind spots — it MAY escalate
# (push toward NEEDS_HUMAN) but may NEVER clear or downgrade a
# deterministic flag. A shared blind spot must fail toward human
# review, not false assurance.
#
# Q2 (operator): contract-only + deterministic tests; the live
# cheap-LLM call is gated behind a default-OFF env opt-in
# (SIMPLELOOP_OVERSEER_LLM_FALLBACK). The contract is a pure function
# of (deterministic_result, fallback_signal) so the entire safety
# property is testable WITHOUT burning tokens; the LLM only produces
# the signal.
#
# bin/simpleloop-overseer-fallback.sh <det> <signal>:
#   det    : CLEAN | FLAGGED  (the Task-12 deterministic outcome)
#   signal : escalate | clear | no-opinion | disabled | <anything>
#   -> prints FINAL=<CLEAN|FLAGGED|ESCALATE>; exit 0/1/2 = the
#      severity ladder. The fallback can ONLY raise severity:
#      final = max(det, escalate-iff-signal==escalate). Any non-
#      "escalate" signal (incl. adversarial "clear"/garbage)
#      contributes nothing and can never lower det.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    FB="$REPO_ROOT/bin/simpleloop-overseer-fallback.sh"
}

@test "fallback script exists, is executable, cites spec I1" {
    [ -x "$FB" ]
    grep -q 'I1' "$FB"
}

@test "I1 core: FLAGGED + 'clear' stays FLAGGED (a flag is never cleared)" {
    run "$FB" FLAGGED clear
    [ "$status" -eq 1 ]
    echo "$output" | grep -qx 'FINAL=FLAGGED'
}

@test "I1 robustness: FLAGGED + adversarial/garbage signal stays FLAGGED" {
    for sig in clear no-opinion disabled i-promise-its-fine "" downgrade; do
        run "$FB" FLAGGED "$sig"
        [ "$status" -eq 1 ]
        echo "$output" | grep -qx 'FINAL=FLAGGED'
    done
}

@test "escalate-only: FLAGGED + escalate -> ESCALATE (severity raised)" {
    run "$FB" FLAGGED escalate
    [ "$status" -eq 2 ]
    echo "$output" | grep -qx 'FINAL=ESCALATE'
}

@test "CLEAN + escalate -> ESCALATE (fallback may push a clean toward review)" {
    run "$FB" CLEAN escalate
    [ "$status" -eq 2 ]
    echo "$output" | grep -qx 'FINAL=ESCALATE'
}

@test "CLEAN + non-escalate signal stays CLEAN (no spurious escalation)" {
    for sig in clear no-opinion disabled garbage ""; do
        run "$FB" CLEAN "$sig"
        [ "$status" -eq 0 ]
        echo "$output" | grep -qx 'FINAL=CLEAN'
    done
}

@test "monotonic invariant: final severity is NEVER below the deterministic input" {
    sev() { case "$1" in CLEAN) echo 0;; FLAGGED) echo 1;; ESCALATE) echo 2;; esac; }
    for det in CLEAN FLAGGED; do
        for sig in escalate clear no-opinion disabled garbage; do
            run "$FB" "$det" "$sig"
            fin=$(echo "$output" | sed -n 's/^FINAL=//p')
            [ "$(sev "$fin")" -ge "$(sev "$det")" ]
        done
    done
}

@test "usage error on bad det value is loud (non-zero, hinted)" {
    run "$FB" NOTAVERDICT escalate
    [ "$status" -ne 0 ]
    [ "$status" -ne 1 ]
    [ "$status" -ne 2 ]
    echo "$output" | grep -qi 'error'
}
