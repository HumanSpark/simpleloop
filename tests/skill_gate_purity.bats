#!/usr/bin/env bats
# File: tests/skill_gate_purity.bats
# Purpose: Anti-rot guard - the workplan-generation skill's gate-purity
#          rule must stay present in the in-repo deployed copy.
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   OUTSTANDING-WORK "Propagate 'no coder deliverables inside a STAGE
#   GATE' from the template into the workplan-generation skill" added a
#   refuse-to-emit Gate-Purity Check to the canonical skill source
#   (ai-coding-standards/project-template) and propagated it here via
#   setup.sh. The deployed copy is template-managed: a future setup.sh
#   run that propagates an un-fixed source, or a manual strip, would
#   silently remove the rule and re-open the personalcfo-Task-14 class
#   of bug (a STAGE GATE depending on an artifact no task builds).
#
#   This is the "greppable assertion, so the guard does not silently
#   rot" deliverable from that item's Done-when. It asserts against the
#   IN-REPO deployed copy (always present, portable - the path the
#   skill actually loads from when run inside simpleloop), and, when the
#   canonical ai-coding-standards source is reachable on this machine,
#   additionally asserts deployed == source (catches propagation
#   divergence). The cross-repo check skips (does not fail) when the
#   source is absent, so the suite stays portable to CI / other hosts.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    SKILL="$REPO_ROOT/.claude/skills/workplan-generation/SKILL.md"
    CANONICAL_SRC="$HOME/ai-coding-standards/project-template/.claude/skills/workplan-generation/SKILL.md"
}

@test "deployed workplan-generation skill exists" {
    [ -f "$SKILL" ]
}

@test "skill carries the refuse-to-emit Gate-Purity Check section" {
    grep -qF 'Gate-Purity Check (refuse-to-emit gate)' "$SKILL"
    # The refusal posture must be explicit, mirroring the existing
    # Input-Validation refusals ("stop. {message}").
    grep -qF 'Stop. Do not emit' "$SKILL"
}

@test "skill carries the no-coder-deliverable-in-gate anti-pattern + provenance" {
    grep -qF 'coder deliverable inside a STAGE GATE' "$SKILL"
    # Provenance must not be silently stripped (traceability to the
    # incident that earned the rule).
    grep -qF 'personalcfo Task 14' "$SKILL"
}

@test "deployed copy matches canonical ai-coding-standards source (skip if source absent)" {
    [ -f "$CANONICAL_SRC" ] || skip "canonical ai-coding-standards source not on this host"
    # Propagation rot detector: if these diverge, setup.sh was run from
    # an un-fixed source, or one side was hand-edited. Either way the
    # rule's protection is no longer guaranteed end-to-end.
    diff -q "$CANONICAL_SRC" "$SKILL"
}
