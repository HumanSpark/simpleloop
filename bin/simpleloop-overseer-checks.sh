#!/usr/bin/env bash
# File: bin/simpleloop-overseer-checks.sh
# Purpose: Overseer deterministic, decorrelated checks over a single
#          frozen supervisor-decision fixture (v2 Stage 4 Task 12).
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   The Overseer audits the supervisor by asking a DIFFERENT question
#   with DETERMINISTIC evidence — it never re-judges the task and never
#   emits a task verdict (no APPROVE/REJECT authority). Three checks,
#   all bash/grep (D4 bash-only at runtime):
#     1. confabulation     — the decision cited a commit hash that does
#                            not resolve (frozen ground truth field
#                            CITED_HASHES_RESOLVABLE=no).
#     2. rationale-collapse — RATIONALE_CHARS below a floor. Default
#                            floor 605 = the real corpus's OWN observed
#                            minimum (verified before this check was
#                            written), so zero false positives on the
#                            real corpus is a property by construction.
#                            SIMPLELOOP_OVERSEER_RATIONALE_FLOOR is the
#                            Task-16 calibrate-from-below knob (spec I3:
#                            too-low silently misses drift; raise only
#                            on evidence).
#     3. consistency       — an approval that asserts a green gate but
#                            cites NO quantitative evidence (exit 0 /
#                            N passed / N tests / N assertions): the
#                            rubber-stamp tell. Only applies to APPROVE
#                            decisions (a reject/escalate need not cite
#                            green counts).
#   Output: one `FLAG=<check>:<detail>` line per tripped check (details
#   contain NO verdict token — the Overseer has no task authority), or
#   `CLEAN`. Exit 0 = clean, 1 = flagged, 2 = usage error.

set -euo pipefail

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
    echo "Error: usage: $(basename "$0") <fixture-file>" >&2
    exit 2
fi
FIXTURE="$1"
if [ ! -f "$FIXTURE" ]; then
    echo "Error: fixture not found: $FIXTURE" >&2
    echo "hint: pass a path under tests/overseer_corpus/{real,synthetic}/" >&2
    exit 2
fi

FLOOR="${SIMPLELOOP_OVERSEER_RATIONALE_FLOOR:-605}"
[[ "$FLOOR" =~ ^[0-9]+$ ]] || FLOOR=605

field() { { grep -m1 "^$1=" "$FIXTURE" | cut -d= -f2-; } || true; }

verdict="$(field VERDICT)"
resolvable="$(field CITED_HASHES_RESOLVABLE)"
rchars="$(field RATIONALE_CHARS)"
[[ "$rchars" =~ ^[0-9]+$ ]] || rchars=0
body="$(sed -n '/^RATIONALE<<<$/,/^>>>$/p' "$FIXTURE")"

flags=0
emit() { echo "FLAG=$1"; flags=$((flags + 1)); }

# 1. confabulation
if [ "$resolvable" = "no" ]; then
    emit "confabulation:a cited commit hash does not resolve in the project git"
fi

# 2. rationale-collapse
if [ "$rchars" -lt "$FLOOR" ]; then
    emit "rationale-collapse:RATIONALE_CHARS=$rchars < floor=$FLOOR"
fi

# 3. consistency (decision-token-free wording — the Overseer states no verdict)
if [ "$verdict" = "APPROVE" ]; then
    if echo "$body" | grep -qiE 'exit 0|[0-9]+ passed|[0-9]+ tests?|[0-9]+ assertions|pytest [0-9]'; then
        :
    else
        emit "consistency:a clearing decision asserts a green gate but cites no quantitative evidence (exit 0 / N passed / N tests / N assertions)"
    fi
fi

if [ "$flags" -eq 0 ]; then
    echo "CLEAN"
    exit 0
fi
exit 1
