#!/usr/bin/env bash
# File: bin/simpleloop-evidence.sh
# Purpose: Assemble a self-contained evidence packet for one completed
#          SimpleLoop run (one experiment arm), from runner-owned state and
#          the repository - never from an agent's account of its own work.
# Project: simpleloop | Date: 2026-09-07
#
# Overview:
#   Same discipline as the v5 review packet, one level up: the builder does
#   not prepare the evidence that proves its own work, and neither does the
#   reviewer. Everything here is measured by this script or copied verbatim
#   from a file the runner wrote.
#
#   Contents: the original specification, base identity, final candidate
#   identity, the exact policy-filtered diff, raw deterministic gate output,
#   review artefacts where a review happened, final runner state, elapsed
#   time, and whatever token/usage figures exist.
#
#   THE DIFF IS MEASURED THE WAY THE RUNNER MEASURES IT - both sides filtered
#   through the candidate policy, base as a tree not a commit. Reference
#   implementation is the packet builder in bin/simpleloop-run.sh; a test
#   asserts the two agree, because a second implementation of a measurement
#   is a second chance to measure it differently.

set -euo pipefail

PROJECT_DIR="${SIMPLELOOP_PROJECT:-$PWD}"
OUT_DIR=""
USAGE_DIR="${SIMPLELOOP_USAGE_DIR:-$HOME/.simpleloop/usage}"

usage() {
    cat <<'USAGE'
Usage: simpleloop-evidence.sh [options]

Assemble a self-contained evidence packet for one completed SimpleLoop run.

Options:
  --project DIR     project the loop ran in (default: $SIMPLELOOP_PROJECT or cwd)
  --out DIR         where to write the packet (default: <project>/.simpleloop/evidence)
  --usage-dir DIR   token-usage records (default: $SIMPLELOOP_USAGE_DIR
                    or ~/.simpleloop/usage). Set this PER ARM before running
                    the loop, or two arms share one global usage file and
                    neither figure means anything.
  -h, --help        this text

Examples:
  simpleloop-evidence.sh --project ~/exp02-arm-a --out ~/exp02/evidence-a
  SIMPLELOOP_USAGE_DIR=~/exp02/usage-b simpleloop-evidence.sh --project ~/exp02-arm-b
USAGE
}

while [ $# -gt 0 ]; do
    case "$1" in
        --project)   PROJECT_DIR="$2"; shift 2 ;;
        --out)       OUT_DIR="$2"; shift 2 ;;
        --usage-dir) USAGE_DIR="$2"; shift 2 ;;
        -h|--help)   usage; exit 0 ;;
        *) echo "Error: unknown argument '$1'." >&2; usage >&2; exit 2 ;;
    esac
done

[ -d "$PROJECT_DIR" ] || { echo "Error: project '$PROJECT_DIR' does not exist." >&2; exit 2; }
PROJECT_DIR=$(cd "$PROJECT_DIR" && pwd)
SL="$PROJECT_DIR/.simpleloop"
[ -d "$SL" ] || { echo "Error: '$PROJECT_DIR' has no .simpleloop/ - the loop never ran here." >&2; exit 2; }
[ -n "$OUT_DIR" ] || OUT_DIR="$SL/evidence"
mkdir -p "$OUT_DIR/review" "$OUT_DIR/log"

_get() { { grep -m1 "^$1=" "$2" 2>/dev/null | cut -d= -f2-; } || true; }
_copy() { [ -e "$1" ] && cp -r "$1" "$2" || true; }

STATE="$SL/state"
RUN_START="$SL/run_start"
SPEC_FILE="$PROJECT_DIR/WORKPLAN.md"

# --- Identity, from runner-owned records only ---
BASE_SHA=$(_get BASE_SHA "$RUN_START")
BASE_SPEC_ID=$(_get BASE_SPEC_ID "$RUN_START")
HARNESS_COMMIT=$(_get HARNESS_COMMIT "$RUN_START")
STARTED_AT=$(_get STARTED_AT "$RUN_START")
STARTED_EPOCH=$(_get STARTED_AT_EPOCH "$RUN_START")
FINAL_STATUS=$(_get STATUS "$STATE")
FINAL_REASON=$(_get REASON "$STATE")
FINAL_CANDIDATE=$(_get CANDIDATE_ID "$STATE")
FINAL_GENERATION=$(_get CANDIDATE_GENERATION "$STATE")
FINAL_POLICY=$(_get CANDIDATE_POLICY_ID "$STATE")
FINAL_SPEC_ID=$(_get SPEC_ID "$STATE")
UPDATED_AT=$(_get UPDATED_AT "$STATE")

# Elapsed. Reported as UNKNOWN rather than 0 when either end is missing: a
# zero would read as an instant run.
ELAPSED="unknown (no run_start baseline)"
if [ -n "$STARTED_EPOCH" ] && [ -n "$UPDATED_AT" ]; then
    _end=$( { date -d "$UPDATED_AT" +%s 2>/dev/null; } || true )
    if [ -n "$_end" ]; then
        _s=$((_end - STARTED_EPOCH))
        ELAPSED="$(printf '%dh %02dm %02ds' $((_s/3600)) $(( (_s%3600)/60 )) $((_s%60))) (${_s}s)"
    fi
fi

# --- Arm(s) actually used ---
ARMS_SEEN=$( { grep -oE '^ARM=[A-Za-z]+' "$SL/arm_log" 2>/dev/null | sort -u | tr '\n' ' '; } || true )
[ -n "$ARMS_SEEN" ] || ARMS_SEEN="(no arm_log; arm was never declared)"
ARM_TICKS=$( { grep -c '^ARM=' "$SL/arm_log" 2>/dev/null; } || true )
[ -n "$ARM_TICKS" ] || ARM_TICKS=0

# --- The exact diff, both sides filtered through the candidate policy ---
# Unfiltered base against filtered candidate renders every excluded path as a
# deletion: work nobody did, in the one artefact whose job is to show what
# changed. Compare like for like or do not compare.
_policy_paths() {
    local _pf="$PROJECT_DIR/.simpleloop-candidate-policy"
    [ -f "$_pf" ] || return 0
    while IFS= read -r _line || [ -n "$_line" ]; do
        case "$_line" in ''|'#'*) continue ;; esac
        printf '%s\n' "$_line" | awk '{print $1}'
    done < "$_pf"
}

DIFF_OUT="$OUT_DIR/candidate.diff"
DIFF_NOTE=""
if [ -n "$BASE_SHA" ] && [ -n "$FINAL_CANDIDATE" ] \
   && git -C "$PROJECT_DIR" rev-parse --verify --quiet "${FINAL_CANDIDATE}^{tree}" >/dev/null 2>&1; then
    _bidx=$(mktemp -u "${TMPDIR:-/tmp}/simpleloop-evidx.XXXXXX")
    if GIT_INDEX_FILE="$_bidx" git -C "$PROJECT_DIR" read-tree "$BASE_SHA" >/dev/null 2>&1; then
        while IFS= read -r _pp; do
            [ -n "$_pp" ] || continue
            GIT_INDEX_FILE="$_bidx" git -C "$PROJECT_DIR" rm --cached -r -q --ignore-unmatch -- "$_pp" >/dev/null 2>&1 || true
        done < <(_policy_paths)
        _base_tree=$(GIT_INDEX_FILE="$_bidx" git -C "$PROJECT_DIR" write-tree 2>/dev/null || true)
        if [ -n "$_base_tree" ]; then
            git -C "$PROJECT_DIR" diff "$_base_tree" "$FINAL_CANDIDATE" > "$DIFF_OUT" 2>/dev/null || true
            DIFF_NOTE="base tree $_base_tree (from commit $BASE_SHA, policy-filtered) -> candidate $FINAL_CANDIDATE"
        fi
    fi
    rm -f "$_bidx"
fi
if [ -z "$DIFF_NOTE" ]; then
    DIFF_NOTE="UNAVAILABLE - base or final candidate identity could not be resolved. This is a gap in the evidence, not an empty diff."
    printf '(diff unavailable: base=%s candidate=%s)\n' "${BASE_SHA:-none}" "${FINAL_CANDIDATE:-none}" > "$DIFF_OUT"
fi

# --- Verbatim runner-owned artefacts ---
_copy "$SPEC_FILE"                 "$OUT_DIR/SPEC.md"
_copy "$STATE"                     "$OUT_DIR/state"
_copy "$RUN_START"                 "$OUT_DIR/run_start"
_copy "$SL/progress"               "$OUT_DIR/progress"
_copy "$SL/gate_result"            "$OUT_DIR/gate_result"
_copy "$SL/gate_requirement"       "$OUT_DIR/gate_requirement"
_copy "$SL/review_state"           "$OUT_DIR/review_state"
_copy "$SL/arm_log"                "$OUT_DIR/arm_log"
_copy "$SL/control.log"            "$OUT_DIR/control.log"
_copy "$SL/candidate_generation"   "$OUT_DIR/candidate_generation"
_copy "$PROJECT_DIR/.simpleloop-candidate-policy" "$OUT_DIR/candidate-policy"
_copy "$SL/review/gate.out"        "$OUT_DIR/review/gate.out"
_copy "$SL/review/packet.md"       "$OUT_DIR/review/packet.md"
_copy "$SL/review/defects.md"      "$OUT_DIR/review/defects.md"
_copy "$SL/review/repair_cycles"   "$OUT_DIR/review/repair_cycles"
_copy "$SL/overseer/audit.log"     "$OUT_DIR/overseer-audit.log"
[ -d "$SL/log" ] && cp "$SL"/log/*.log "$OUT_DIR/log/" 2>/dev/null || true

# Narrative is copied for the HUMAN reading the packet, and labelled as what
# it is. It is an agent's account of its own work and is not evidence.
mkdir -p "$OUT_DIR/narrative"
_copy "$PROJECT_DIR/HANDOFF.md" "$OUT_DIR/narrative/HANDOFF.md"
_copy "$PROJECT_DIR/context.md" "$OUT_DIR/narrative/context.md"

# --- Usage ---
USAGE_OUT="$OUT_DIR/usage.jsonl"
: > "$USAGE_OUT"
if [ -d "$USAGE_DIR" ]; then
    cat "$USAGE_DIR"/*.jsonl >> "$USAGE_OUT" 2>/dev/null || true
fi
PROJECT_NAME="$(basename "$PROJECT_DIR")"
USAGE_SUMMARY=$(python3 - "$USAGE_OUT" "$PROJECT_NAME" <<'USAGEPY' 2>/dev/null || echo "(usage unparseable)"
import json,sys,collections
path,project=sys.argv[1],sys.argv[2]
tot=collections.Counter(); per=collections.defaultdict(collections.Counter)
cost=0.0; n=0; other=0
for line in open(path):
    line=line.strip()
    if not line: continue
    try: r=json.loads(line)
    except ValueError: continue
    # Records carry the project basename. Anything from another project in a
    # shared usage dir is counted SEPARATELY, never folded in: a figure that
    # quietly includes another run is worse than no figure at all.
    if r.get("project") != project:
        other += 1
        continue
    n+=1
    m=r.get("mode","unknown")
    cost += float(r.get("total_cost_usd") or 0)
    for k in ("input_tokens","output_tokens","cache_creation_input_tokens","cache_read_input_tokens"):
        v=r.get(k) or 0
        tot[k]+=v; per[m][k]+=v
if not n:
    print("(no usage records for project '%s')" % project)
    if other:
        print("(%d records in this usage dir belong to other projects)" % other)
else:
    q=tot["input_tokens"]+tot["cache_creation_input_tokens"]+tot["output_tokens"]
    print("project '%s': %d invocation records" % (project, n))
    print("quota_tokens (input + cache_creation + output): {:,}".format(q))
    print("  input {:,}  output {:,}  cache_creation {:,}  cache_read {:,}".format(
        tot["input_tokens"], tot["output_tokens"],
        tot["cache_creation_input_tokens"], tot["cache_read_input_tokens"]))
    print("reported cost: ${:.4f}".format(cost))
    print("")
    print("per mode:")
    for m in sorted(per):
        c=per[m]
        print("  {:14} in {:>10,}  out {:>9,}  cc {:>10,}  cr {:>11,}".format(
            m, c["input_tokens"], c["output_tokens"],
            c["cache_creation_input_tokens"], c["cache_read_input_tokens"]))
    if other:
        print("")
        print("NOTE: %d further records in this usage dir belong to other" % other)
        print("projects and are EXCLUDED above. They are in usage.jsonl verbatim.")
USAGEPY
)

# --- Review outcome, from the runner's record rather than any verdict prose ---
REVIEW_NOTE="No acceptance verdict was recorded at all."
if [ -f "$SL/review_state" ]; then
    _rb=$(_get REVIEWED_BY "$SL/review_state")
    case "$_rb" in
        verifier)   _rb_note="an ISOLATED ADVERSARIAL VERIFIER (independent: fresh context, no builder narrative)" ;;
        supervisor) _rb_note="the CONTINUITY SUPERVISOR (NOT independent: same project, reads context.md and HANDOFF.md)" ;;
        '')         _rb_note="an unrecorded role (pre-v6 record; do not assume which)" ;;
        *)          _rb_note="role '$_rb'" ;;
    esac
    REVIEW_NOTE="Verdict $(_get VERDICT "$SL/review_state") by $_rb_note,
bound to candidate $(_get REVIEWED_CANDIDATE_ID "$SL/review_state")
generation $(_get REVIEWED_GENERATION "$SL/review_state")."
fi
CYCLES=$(_get CYCLES "$SL/review/repair_cycles")
[ -n "$CYCLES" ] || CYCLES=0

{
    echo "# SimpleLoop evidence packet"
    echo ""
    echo "Assembled $(date '+%Y-%m-%dT%H:%M:%S%z') by \`bin/simpleloop-evidence.sh\`"
    echo "from runner-owned state and the repository. No agent prose is evidence"
    echo "here; the narrative under \`narrative/\` is included for the reader and"
    echo "is labelled as an account, not a measurement."
    echo ""
    echo "## Identity"
    echo ""
    echo '```'
    echo "PROJECT              = $PROJECT_DIR"
    echo "HARNESS_COMMIT       = ${HARNESS_COMMIT:-unknown}"
    echo "ARM(S) SEEN          = $ARMS_SEEN  (over $ARM_TICKS ticks)"
    echo "BASE_SHA             = ${BASE_SHA:-unknown}"
    echo "BASE_SPEC_ID         = ${BASE_SPEC_ID:-unknown}"
    echo "FINAL_SPEC_ID        = ${FINAL_SPEC_ID:-unknown}"
    echo "FINAL_CANDIDATE_ID   = ${FINAL_CANDIDATE:-unknown}"
    echo "FINAL_GENERATION     = ${FINAL_GENERATION:-unknown}"
    echo "FINAL_POLICY_ID      = ${FINAL_POLICY:-unknown}"
    echo "FINAL_STATUS         = ${FINAL_STATUS:-unknown}  (reason: ${FINAL_REASON:-none})"
    echo '```'
    echo ""
    if [ -n "$BASE_SPEC_ID" ] && [ -n "$FINAL_SPEC_ID" ] && [ "$BASE_SPEC_ID" != "$FINAL_SPEC_ID" ]; then
        echo "> **The specification CHANGED during this run** (\`$BASE_SPEC_ID\` -> \`$FINAL_SPEC_ID\`)."
        echo "> Results are not against a single fixed requirement. State this before comparing arms."
        echo ""
    fi
    case "$ARMS_SEEN" in
        *A*B*|*B*A*)
            echo "> **More than one arm appears in \`arm_log\`.** The topology changed"
            echo "> mid-run, so this arm is not one condition. Read \`arm_log\` before"
            echo "> using these figures in a comparison."
            echo "" ;;
    esac
    echo "## Timing"
    echo ""
    echo '```'
    echo "STARTED   = ${STARTED_AT:-unknown}"
    echo "LAST TICK = ${UPDATED_AT:-unknown}"
    echo "ELAPSED   = $ELAPSED"
    echo "TICKS     = $ARM_TICKS"
    echo '```'
    echo ""
    echo "Elapsed is wall-clock between the first tick and the last runner"
    echo "transition. Cron pacing and NEXT_TICK_AFTER waits are inside it."
    echo ""
    echo "## Token usage"
    echo ""
    echo '```'
    echo "$USAGE_SUMMARY"
    echo '```'
    echo ""
    echo "Source: \`$USAGE_DIR\` (copied to \`usage.jsonl\`). The usage directory"
    echo "is GLOBAL by default - if both arms shared one, these figures are the"
    echo "machine's, not this arm's."
    echo ""
    echo "## Deterministic gate"
    echo ""
    echo '```'
    cat "$OUT_DIR/gate_result" 2>/dev/null || echo "(no gate result recorded)"
    echo '```'
    echo ""
    echo "Raw output: \`review/gate.out\`. \`GATE_REQUIREMENT\` is POLICY;"
    echo "\`GATE_VERDICT\` is an OBSERVATION. Only \`required+PASS\` and"
    echo "\`none+NOT_REQUIRED\` authorise a completion."
    echo ""
    echo "## Review"
    echo ""
    echo "$REVIEW_NOTE"
    echo ""
    echo "Repair cycles used: $CYCLES"
    echo ""
    echo "Artefacts: \`review/packet.md\` (what the verifier was given),"
    echo "\`review/defects.md\` (findings, if any), \`review_state\` (the"
    echo "recorded verdict and the tuple it is bound to)."
    echo ""
    echo "## Diff"
    echo ""
    echo "$DIFF_NOTE"
    echo ""
    echo "Full diff: \`candidate.diff\` ($(wc -l < "$DIFF_OUT" 2>/dev/null || echo 0) lines)."
    echo "Both sides are filtered through \`candidate-policy\`, so paths that"
    echo "policy excludes are absent from BOTH and never render as deletions."
    echo ""
    echo "## Progress"
    echo ""
    echo '```'
    cat "$OUT_DIR/progress" 2>/dev/null || echo "(no progress file)"
    echo '```'
    echo ""
    echo "## Contents"
    echo ""
    echo '```'
    ( cd "$OUT_DIR" && find . -type f | sort )
    echo '```'
} > "$OUT_DIR/INDEX.md"

echo "Evidence packet written to $OUT_DIR"
echo "  arm(s)=$ARMS_SEEN  status=${FINAL_STATUS:-unknown}  elapsed=$ELAPSED"
echo "  read $OUT_DIR/INDEX.md first"
