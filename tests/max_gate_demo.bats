#!/usr/bin/env bats
# File: tests/max_gate_demo.bats
# Purpose: Verify tools/max_gate_demo.sh — the human-runnable evidence
#          harness for the Task 9 STAGE GATE (v2 Stage 3).
# Project: simpleloop | Date: 2026-05-18
#
# Why this exists: the WORKPLAN's Task 9 STAGE GATE referenced a
# "Task 7/8 stub" that no preceding task built (Tasks 7-8 ship the
# feature + ephemeral bats fixtures only). Per the WORKPLAN template's
# 4th stage-gate sub-rule (no coder deliverable inside a gate; any
# evidence artefact is its own preceding coder task — personalcfo
# Task 14 origin), the gate's evidence must be a preceding deliverable.
# tools/max_gate_demo.sh IS that deliverable: a self-contained demo a
# human runs once, that proves the relaxed-gate banner fires under
# max+ack and NOT under a non-max profile, printing a unique marker.
#
# Self-contained: builds its own temp stub project + stub claude,
# never touches the user's $HOME, crontab, or any real project.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    DEMO="$REPO_ROOT/tools/max_gate_demo.sh"
}

@test "tools/max_gate_demo.sh exists and is executable" {
    [ -f "$DEMO" ]
    [ -x "$DEMO" ]
}

@test "demo proves banner fires under max+ack and not under non-max, prints unique marker" {
    run "$DEMO"
    [ "$status" -eq 0 ]
    # Unique signature the human confirms by identity, not category
    # (stage-gate discipline: no conflation with unrelated output).
    echo "$output" | grep -qF 'MAX-GATE-DEMO-OK'
    # The demo must actually exercise both arms.
    echo "$output" | grep -qF 'SIMPLELOOP-MAX-RELAXED-GATE'
}

@test "demo is self-contained: does not require or mutate a real project/HOME" {
    # Run with a deliberately bogus SIMPLELOOP_PROJECT / HOME; the demo
    # must build its own sandbox and still succeed (proves it does not
    # depend on the caller's environment state).
    SIMPLELOOP_PROJECT=/nonexistent/nope HOME=/nonexistent/nope run "$DEMO"
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF 'MAX-GATE-DEMO-OK'
}
