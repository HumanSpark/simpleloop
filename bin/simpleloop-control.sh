#!/usr/bin/env bash
# File: bin/simpleloop-control.sh
# Purpose: the OPERATOR authority path into SimpleLoop's runner-owned state.
# Project: simpleloop | Date: 2026-09-07
#
# Overview:
#   Since contract v4 the runner owns execution state and HANDOFF.md is
#   narrative. Hand-editing `STATUS:` in HANDOFF no longer transitions
#   anything - it is re-rendered from `.simpleloop/state` on the next tick.
#   This script is the supported way a human exercises authority, and every
#   use leaves an audit record in `.simpleloop/control.log`.
#
#   THREE SEMANTICALLY DISTINCT OPERATIONS, deliberately not collapsed into
#   one vague "override" - the audit log is worth little if it cannot say
#   WHICH kind of decision was made:
#
#     resume   a halt is cleared and the loop returns to work. Asserts the
#              underlying condition was ADDRESSED.
#     accept   an unresolved condition is knowingly accepted and the status
#              is forced anyway. Asserts the condition still STANDS and the
#              operator is taking responsibility for it.
#     set      a plain status correction with no claim about any condition.
#
#   AUTHORITY BOUNDARY - read this before trusting it:
#   The boundary is LOGICAL, not structural. An agent running with shell
#   authority under the same OS identity could invoke this script directly.
#   Nothing here prevents that. What this layer establishes is that no
#   ordinary runner transition and no agent proposal is ever INTERPRETED as
#   an operator action, and that every operator action is audited. Real
#   prevention needs execution containment / identity separation, which is
#   later work.

set -euo pipefail

VALID_STATUSES="READY BLOCKED NEEDS_HUMAN FATAL COMPLETE"

usage() {
    cat <<'EOF'
Usage: simpleloop-control.sh <operation> [options]

Operations:
  resume  --reason "<why>" [--status READY]
          Clear a halt after ADDRESSING the condition that caused it.

  accept  --status <STATUS> --reason "<why>"
          Knowingly accept an UNRESOLVED condition and force the status.
          Use when the condition still stands and you take responsibility.

  set     --status <STATUS> --reason "<why>"
          Plain status correction, asserting nothing about any condition.

  show    Print the authoritative state and recent operator actions.

Options:
  --project <dir>   Project directory (default: $SIMPLELOOP_PROJECT or cwd)
  --reason "<why>"  REQUIRED for resume/accept/set. Recorded in the audit log.

Statuses: READY BLOCKED NEEDS_HUMAN FATAL COMPLETE

Examples:
  simpleloop-control.sh resume --reason "rebased onto the reviewed tree"
  simpleloop-control.sh accept --status COMPLETE \
      --reason "owner accepts the unverified deploy step"
EOF
}

die() { echo "simpleloop-control: $1" >&2; exit 2; }

OP="${1:-}"; shift || true
[ -n "$OP" ] || { usage; exit 2; }
case "$OP" in -h|--help|help) usage; exit 0 ;; esac

PROJECT_DIR="${SIMPLELOOP_PROJECT:-$PWD}"
REASON=""
NEW_STATUS=""
while [ $# -gt 0 ]; do
    case "$1" in
        --project) PROJECT_DIR="${2:-}"; shift 2 ;;
        --reason)  REASON="${2:-}";      shift 2 ;;
        --status)  NEW_STATUS="${2:-}";  shift 2 ;;
        *) die "unknown option '$1' (see --help)" ;;
    esac
done

STATE_FILE="$PROJECT_DIR/.simpleloop/state"
CONTROL_LOG="$PROJECT_DIR/.simpleloop/control.log"
HANDOFF="$PROJECT_DIR/HANDOFF.md"

state_get() { { grep -m1 "^$1=" "$STATE_FILE" 2>/dev/null | cut -d= -f2-; } || true; }

if [ "$OP" = "show" ]; then
    [ -f "$STATE_FILE" ] || die "no authoritative state at $STATE_FILE (has the loop run?)"
    echo "--- authoritative state ($STATE_FILE) ---"
    cat "$STATE_FILE"
    if [ -f "$CONTROL_LOG" ]; then
        echo ""
        echo "--- recent operator actions ---"
        tail -20 "$CONTROL_LOG"
    else
        echo ""
        echo "(no operator actions recorded)"
    fi
    exit 0
fi

case "$OP" in resume|accept|set) : ;; *) die "unknown operation '$OP' (see --help)" ;; esac

[ -f "$STATE_FILE" ] || die "no authoritative state at $STATE_FILE — run the loop once, or check --project"
[ -n "$REASON" ] || die "--reason is REQUIRED: an unexplained override is exactly what this audit log exists to prevent"

# `resume` defaults to READY; the others must be explicit, because forcing a
# status is precisely the decision that should not have a silent default.
if [ "$OP" = "resume" ] && [ -z "$NEW_STATUS" ]; then NEW_STATUS="READY"; fi
[ -n "$NEW_STATUS" ] || die "--status is REQUIRED for '$OP' (one of: $VALID_STATUSES)"

_ok=0
for _s in $VALID_STATUSES; do [ "$_s" = "$NEW_STATUS" ] && _ok=1; done
[ "$_ok" -eq 1 ] || die "invalid status '$NEW_STATUS' (one of: $VALID_STATUSES)"

PREV_STATUS="$(state_get STATUS)"

case "$OP" in
    resume) OP_KIND="operator_resume";  CLAIM="the condition that caused the halt was ADDRESSED" ;;
    accept) OP_KIND="operator_accept";  CLAIM="an UNRESOLVED condition is knowingly accepted" ;;
    set)    OP_KIND="operator_set";     CLAIM="a plain status correction, asserting nothing about any condition" ;;
esac

TS="$(date '+%Y-%m-%dT%H:%M:%S%z')"

# Preserve the identity fields; only authority-related fields change.
TMP="$(mktemp)"
{
    echo "STATUS=$NEW_STATUS"
    echo "PHASE=operator"
    echo "REASON=$OP_KIND"
    grep -E '^(TASK_KEY|SPEC_ID|SPEC_GENERATION|CANDIDATE_ID|CANDIDATE_GENERATION|CANDIDATE_POLICY_ID)=' "$STATE_FILE" 2>/dev/null || true
    echo "PREVIOUS_STATUS=$PREV_STATUS"
    echo "UPDATED_AT=$TS"
    echo "UPDATED_BY=operator"
    echo "OVERRIDE_REASON=$REASON"
} > "$TMP"
mv "$TMP" "$STATE_FILE"

{
    echo "TS=$TS"
    echo "OPERATION=$OP_KIND"
    echo "CLAIM=$CLAIM"
    echo "PREVIOUS_STATUS=$PREV_STATUS"
    echo "REQUESTED_STATUS=$NEW_STATUS"
    echo "REASON=$REASON"
    echo "---"
} >> "$CONTROL_LOG"

# Keep the narrative honest about who moved it.
if [ -f "$HANDOFF" ]; then
    if grep -q '^STATUS:' "$HANDOFF" 2>/dev/null; then
        sed -i "s/^STATUS:.*/STATUS: $NEW_STATUS/" "$HANDOFF"
    fi
    {
        echo ""
        echo "## OPERATOR ACTION ($TS)"
        echo ""
        echo "    operation: $OP_KIND"
        echo "    claim:     $CLAIM"
        echo "    $PREV_STATUS -> $NEW_STATUS"
        echo "    reason:    $REASON"
    } >> "$HANDOFF"
fi

echo "$OP_KIND: $PREV_STATUS -> $NEW_STATUS"
echo "reason: $REASON"
echo "audit:  $CONTROL_LOG"
