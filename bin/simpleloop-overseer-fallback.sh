#!/usr/bin/env bash
# File: bin/simpleloop-overseer-fallback.sh
# Purpose: Escalate-only residual-judgment fallback contract for the
#          Overseer (v2 Stage 4 Task 14).
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   Spec I1 — the cheap-LLM residual fallback is same-model-family and
#   shares the supervisor's blind spots, so it MAY escalate (toward
#   NEEDS_HUMAN) but MUST NEVER clear or downgrade a deterministic
#   flag: a shared blind spot must fail toward human review, not false
#   assurance. Enforced STRUCTURALLY, not by careful branching:
#       final_severity = max(det_severity,
#                            2 iff signal == "escalate" else 0)
#   so ANY non-"escalate" signal (clear, no-opinion, disabled, empty,
#   adversarial, garbage) contributes 0 and is mathematically incapable
#   of lowering det. The safety property is a property of max() with a
#   one-directional input, not of code that could be miscoded.
#
#   Pure function of (det, signal). The live cheap-LLM call that
#   produces `signal` is gated default-OFF in the orchestrator (Q2);
#   this contract is the always-on, token-free safety core and is
#   fully deterministic / unit-testable without burning tokens.
#
# Usage: simpleloop-overseer-fallback.sh <CLEAN|FLAGGED> <signal>
#   prints FINAL=<CLEAN|FLAGGED|ESCALATE>
#   exit 0=CLEAN 1=FLAGGED 2=ESCALATE (the severity ladder);
#   exit 3 = usage error (loud, hinted).

set -euo pipefail

det="${1-}"
signal="${2-}"

case "$det" in
    CLEAN)   det_sev=0 ;;
    FLAGGED) det_sev=1 ;;
    *)
        echo "Error: <det> must be CLEAN or FLAGGED, got '${det}'." >&2
        echo "hint: pass the Task-12 deterministic check outcome as arg 1." >&2
        exit 3
        ;;
esac

# Escalate-only: ONLY the exact token "escalate" raises severity.
# Everything else contributes 0 and therefore can never pull det
# down (spec I1 — a shared blind spot fails toward review).
if [ "$signal" = "escalate" ]; then
    fb_contrib=2
else
    fb_contrib=0
fi

final_sev=$det_sev
if [ "$fb_contrib" -gt "$final_sev" ]; then
    final_sev=$fb_contrib
fi

case "$final_sev" in
    0) echo "FINAL=CLEAN" ;;
    1) echo "FINAL=FLAGGED" ;;
    2) echo "FINAL=ESCALATE" ;;
esac
exit "$final_sev"
