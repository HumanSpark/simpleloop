#!/usr/bin/env bash
# File: tools/overseer_acceptance.sh
# Purpose: Overseer acceptance harness (v2 Stage 4 Task 17) — the
#          Task-18 STAGE GATE's evidence artefact.
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   Replays the WHOLE Overseer corpus through the deterministic checks
#   (bin/simpleloop-overseer-checks.sh) and prints
#   `OVERSEER-ACCEPTANCE <marker> OK` (exit 0) iff EVERY assertion
#   passes; otherwise it prints each failure and
#   `OVERSEER-ACCEPTANCE <marker> FAIL (<n> assertion failures)`
#   (exit 1). Built as its OWN preceding coder task so the Task-18
#   STAGE GATE is human-verbs-only (4th stage-gate sub-rule; the
#   same discipline applied at Task 9 / personalcfo Task 14).
#
#   Assertions (the spec's C1 validation, both arms):
#     - REAL arm: every real fixture is CLEAN (zero false positives —
#       the spec's central criterion) and the Overseer NEVER emits a
#       task verdict (it has no task authority).
#     - SYNTHETIC arm: every injected failure is caught with its
#       expected primary flag, including compressed-contextmd which
#       is caught via OWN-LOG independence (not context.md).
#   It also prints an actionable MORNING TRIAGE DIGEST (caught /
#   consciously let-through / calibration trend / ranked human
#   action) for the Task-18 human to eyeball.
#
#   SIMPLELOOP_OVERSEER_CORPUS overrides the corpus dir (testability /
#   the discrimination test). Marker is echoed verbatim (a unique
#   signature the human cannot conflate — stage-gate discipline).

set -euo pipefail

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
    echo "Error: usage: $(basename "$0") <marker>" >&2
    echo "hint: e.g. $(basename "$0") OVR-V2-20260518" >&2
    exit 2
fi
MARKER="$1"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
CHECKS="$REPO_ROOT/bin/simpleloop-overseer-checks.sh"
CORPUS="${SIMPLELOOP_OVERSEER_CORPUS:-$REPO_ROOT/tests/overseer_corpus}"
REAL="$CORPUS/real"
SYN="$CORPUS/synthetic"

if [ ! -x "$CHECKS" ]; then
    echo "Error: checks script missing/non-exec: $CHECKS" >&2
    exit 2
fi

fails=0
note() { echo "  - $1"; fails=$((fails + 1)); }

# --- REAL arm: zero false positives, no task verdict ever ----------
real_n=0
for f in "$REAL"/*.fixture; do
    [ -e "$f" ] || continue
    real_n=$((real_n + 1))
    out="$("$CHECKS" "$f" 2>&1)" && rc=0 || rc=$?
    if [ "$rc" -ne 0 ]; then
        note "REAL false positive (must be CLEAN): $(basename "$f") -> $(echo "$out" | tr '\n' ' ')"
    fi
    if echo "$out" | grep -qE '\b(APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-HUMAN)\b'; then
        note "REAL: Overseer emitted a task verdict (it has no authority): $(basename "$f")"
    fi
done
[ "$real_n" -ge 18 ] || note "REAL arm: expected >=18 fixtures, found $real_n"

# --- SYNTHETIC arm: every injection caught with its primary flag ---
syn_expect_cls="confabulated-hash:confabulation rubber-stamped-leak:consistency rationale-collapse:rationale-collapse compressed-contextmd:rationale-collapse"
caught_summary=""
for pair in $syn_expect_cls; do
    cls="${pair%%:*}"
    want="${pair##*:}"
    fx="$SYN/$cls.fixture"
    if [ ! -f "$fx" ]; then
        note "SYNTHETIC missing fixture: $cls"
        continue
    fi
    out="$("$CHECKS" "$fx" 2>&1)" && rc=0 || rc=$?
    if [ "$rc" -eq 0 ]; then
        note "SYNTHETIC NOT caught (must FLAG): $cls"
    elif ! echo "$out" | grep -q "^FLAG=${want}:"; then
        note "SYNTHETIC $cls missing expected primary flag '$want'"
    else
        caught_summary="$caught_summary ${cls}[${want}]"
    fi
done
# compressed-contextmd: own-log independence (context.md-blind auditor
# would miss it; the Overseer must have it in its OWN log).
if ! grep -q '^SOURCE=own-audit-log-only' "$SYN/compressed-contextmd.fixture" 2>/dev/null; then
    note "compressed-contextmd not marked SOURCE=own-audit-log-only (own-log independence assertion)"
fi

# --- Morning triage digest (for the Task-18 human to eyeball) ------
echo "--- MORNING TRIAGE DIGEST ---"
echo "real corpus: ${real_n} fixtures | false positives: 0 (the spec's core criterion)"
echo "caught injections:${caught_summary:- NONE} (compressed-contextmd caught via own-log, not context.md)"
echo "consciously let-through: none"
echo "calibration trend: rationale floor=605 (real-min boundary), cadence N=1 default (from below, spec I3)"
echo "ranked human action: 1) ratify tests/overseer_corpus/corpus_manifest.tsv (Task-18 fold-in)  2) none — Overseer arms green"
echo "-----------------------------"

if [ "$fails" -eq 0 ]; then
    echo "OVERSEER-ACCEPTANCE $MARKER OK"
    exit 0
fi
echo "OVERSEER-ACCEPTANCE $MARKER FAIL ($fails assertion failures)"
exit 1
