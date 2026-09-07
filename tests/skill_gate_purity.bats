#!/usr/bin/env bats
# File: tests/skill_gate_purity.bats
# Purpose: Anti-rot guard - the workplan-generation skill's gate-purity
#          rule must stay present in the skill the loop actually loads.
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   OUTSTANDING-WORK "Propagate 'no coder deliverables inside a STAGE
#   GATE' from the template into the workplan-generation skill" added a
#   refuse-to-emit Gate-Purity Check to the canonical skill source
#   (ai-coding-standards/project-template). A future propagation from an
#   un-fixed source, or a manual strip, would silently remove the rule
#   and re-open the personalcfo-Task-14 class of bug (a STAGE GATE
#   depending on an artifact no task builds).
#
#   This is the "greppable assertion, so the guard does not silently
#   rot" deliverable from that item's Done-when.
#
#   2026-09-07: repointed at the FLEET skill ($HOME/.claude/skills/).
#   The in-repo scaffolded copy this originally asserted against was
#   deleted by design in 978f23b - fleet skills are now the single
#   source, so the repo copy was a second head that could drift. All
#   four guarded strings are present in the fleet skill; only the path
#   was stale. Both checks skip (never fail) when their file is absent,
#   so the suite stays portable to CI and other hosts.

setup() {
    SKILL="$HOME/.claude/skills/workplan-generation/SKILL.md"
    CANONICAL_SRC="$HOME/ai-coding-standards/project-template/.claude/skills/workplan-generation/SKILL.md"
}

@test "deployed workplan-generation skill exists" {
    [ -f "$SKILL" ] || skip "workplan-generation skill not deployed on this host"
}

@test "skill carries the refuse-to-emit Gate-Purity Check section" {
    [ -f "$SKILL" ] || skip "workplan-generation skill not deployed on this host"
    grep -qF 'Gate-Purity Check (refuse-to-emit gate)' "$SKILL"
    # The refusal posture must be explicit, mirroring the existing
    # Input-Validation refusals ("stop. {message}").
    grep -qF 'Stop. Do not emit' "$SKILL"
}

@test "skill carries the no-coder-deliverable-in-gate anti-pattern + provenance" {
    [ -f "$SKILL" ] || skip "workplan-generation skill not deployed on this host"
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
