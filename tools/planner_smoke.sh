#!/usr/bin/env bash
# File: tools/planner_smoke.sh
# Purpose: One real end-to-end planner run on a throwaway clone of simpleloop.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   Runs the REAL `bin/simpleloop-plan.py new` (real claude, real planner prompt and
#   schema) against `git clone --local` of this repo at HEAD, with a small fixed
#   request. Asserts: exit 0, lint PASS, and the clone's HEAD and `git status
#   --porcelain` unchanged. Prints the capsule, the proposal path and a unique marker
#   line `planner-smoke-<epoch>` for the Stage 1 gate.
#   The clone is KEPT (it holds the proposal) and its path is printed; delete it after
#   review. Costs a full planner run (minutes, Opus tokens by default).
#
# Usage: tools/planner_smoke.sh [--model <id>] [--request "<text>"]

set -uo pipefail
SL="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
REQUEST="Add a --version flag to bin/simpleloop-control.sh that prints the simpleloop commit it runs from."
MODEL_ARGS=()
while [ $# -gt 0 ]; do
    case "$1" in
        --model) MODEL_ARGS=(--model "${2:?--model needs a value}"); shift 2 ;;
        --request) REQUEST="${2:?--request needs a value}"; shift 2 ;;
        -h|--help) sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
    esac
done

MARKER="planner-smoke-$(date +%s)"
CLONE="$(mktemp -d "${TMPDIR:-/tmp}/simpleloop-planner-smoke.XXXXXX")/simpleloop"
git clone -q --local "$SL" "$CLONE" || { echo "clone failed" >&2; exit 4; }
HEAD0="$(git -C "$CLONE" rev-parse HEAD)"
STATUS0="$(git -C "$CLONE" status --porcelain)"

echo "smoke: $MARKER  clone: $CLONE"
python3 "$SL/bin/simpleloop-plan.py" new --project "$CLONE" ${MODEL_ARGS[@]+"${MODEL_ARGS[@]}"} "$REQUEST"
RC=$?

FAIL=0
PROPOSAL="$(ls -d "$CLONE"/.simpleloop/proposals/*/ 2>/dev/null | head -1)"
[ "$RC" -eq 0 ] || { echo "FAIL: simpleloop-plan exited $RC"; FAIL=1; }
if [ -n "$PROPOSAL" ] && [ "$(head -1 "$PROPOSAL/r1/lint.txt" 2>/dev/null)" = PASS ]; then echo "PASS: lint"
else echo "FAIL: lint not PASS"; FAIL=1; fi
[ "$(git -C "$CLONE" rev-parse HEAD)" = "$HEAD0" ] && echo "PASS: HEAD unchanged" || { echo "FAIL: HEAD moved"; FAIL=1; }
[ "$(git -C "$CLONE" status --porcelain)" = "$STATUS0" ] && echo "PASS: worktree unchanged" || { echo "FAIL: worktree changed"; FAIL=1; }
echo "proposal: ${PROPOSAL:-none}"
[ "$FAIL" -eq 0 ] && echo "$MARKER" || echo "SMOKE FAILED ($MARKER)"
exit "$FAIL"
