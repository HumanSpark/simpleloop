#!/usr/bin/env bash
# File: bin/simpleloop-estimate.sh
# Purpose: Predict a SimpleLoop build's economics from a WORKPLAN,
#          using the loop-economics dataset as a task-type prior
#          (loop-economics estimator spec, unit 3).
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   ADVISORY ONLY — never gates, halts, or writes anything; stdout
#   only; exit 0 on the normal path (the operator decides, consistent
#   with supervisor-cannot-mark-own-homework). Buckets each WORKPLAN
#   task by type keyword, looks up the per-task-verified personalcfo
#   prior from docs/loop-economics/dataset.jsonl (global fallback for
#   unseen buckets), sums to a p50, widens to p90 by a risk multiplier
#   (base widener for the n=2 weak prior + STAGE-GATE + cross-project-
#   Cites flags). Predicts time-to-first-human-gate SEPARATELY from
#   time-to-done (spec Decision 4). Prints an honest sample-size
#   banner: n=2 is a WEAK, ASYMMETRIC prior — bands are wide and said
#   so out loud (false precision is the failure mode the spec names).
#   Cron cadence is reported as wall-clock only, NOT a token lever
#   (Decision 3, refuted hypothesis / negative knowledge). Pure bash
#   + awk per D4 (no external JSON-processor dependency).
#   SIMPLELOOP_ECONOMICS_DATASET overrides the dataset.
#
# Usage: simpleloop-estimate.sh <WORKPLAN.md>
#   exit 0 estimate printed; 2 usage error; 3 no usable dataset.

set -euo pipefail

if [ "$#" -lt 1 ] || [ -z "${1:-}" ]; then
    echo "Error: usage: $(basename "$0") <WORKPLAN.md>" >&2
    exit 2
fi
WP="$1"
if [ ! -f "$WP" ]; then
    echo "Error: WORKPLAN not found: $WP" >&2
    exit 2
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
DATASET="${SIMPLELOOP_ECONOMICS_DATASET:-$REPO_ROOT/docs/loop-economics/dataset.jsonl}"
DEBUG="${SIMPLELOOP_ESTIMATE_DEBUG:-0}"

if [ ! -s "$DATASET" ] || ! grep -q '"quality":"per-task-verified"' "$DATASET" 2>/dev/null; then
    echo "Error: no usable economics dataset (need per-task-verified rows): ${DATASET}" >&2
    echo "hint: seed docs/loop-economics/dataset.jsonl from a dogfood run." >&2
    echo "Refusing to print a fabricated estimate (spec: false precision is the failure mode)." >&2
    exit 3
fi

# bucket a task description by keyword -> a dataset task_type
bucket() {
    local d; d="$(printf '%s' "$1" | tr 'A-Z' 'a-z')"
    case "$d" in
        *"stage gate"*)                       echo gate ;;
        *scaffold*|*skeleton*|*pyproject*|*bootstrap*) echo skeleton ;;
        *dataclass*|*" model"*|*models*|*schema*) echo models ;;
        *loader*|*" load "*|*config*|*fixture*|*parse*) echo loaders ;;
        *adapter*|*client*)                   echo adapter ;;
        *rule*|*gate*)                        echo rules ;;
        *sqlite*|*storage*|*repo*|*" db "*|*database*) echo storage ;;
        *tool*)                               echo tools ;;
        *cli*|*command*|*entrypoint*|*argparse*) echo cli ;;
        *smoke*)                              echo smoke ;;
        *)                                    echo other ;;
    esac
}

# Build the task list: TYPE<TAB>IS_GATE, in WORKPLAN order.
TASKLIST="$(mktemp)"; trap 'rm -f "$TASKLIST"' EXIT
have_cites=0
grep -qE '^[[:space:]]*Cites:' "$WP" 2>/dev/null && have_cites=1

# 3rd spec risk heuristic: a co-located .claude/settings.json missing
# a Write/Edit allow grant predicts the bootstrapping-tax gauntlet
# (personalcfo Task 1: 8 ticks / $9.65 purely from Write not
# pre-approved). Absent settings.json -> UNKNOWN, never a fabricated
# bump (no false precision). Heuristic grep; pure bash, D4.
SETTINGS="$(dirname "$WP")/.claude/settings.json"
boot_risk=unknown
if [ -f "$SETTINGS" ]; then
    if grep -q '"Write' "$SETTINGS" && grep -q '"Edit' "$SETTINGS"; then
        boot_risk=ok
    else
        boot_risk=incomplete
    fi
fi
while IFS= read -r line; do
    case "$line" in
        "- ["*"] Task "*)
            desc="${line#*: }"
            t="$(bucket "$line")"
            g=0; printf '%s' "$line" | grep -qi 'stage gate' && g=1
            printf '%s\t%s\n' "$t" "$g" >> "$TASKLIST"
            ;;
    esac
done < "$WP"

if [ ! -s "$TASKLIST" ]; then
    echo "Error: no '- [ ] Task N:' lines found in $WP" >&2
    exit 2
fi

[ "$DEBUG" = "1" ] && { echo "[debug] task buckets:"; cut -f1 "$TASKLIST" | sort | uniq -c; }

awk -v dataset="$DATASET" -v have_cites="$have_cites" -v boot_risk="$boot_risk" '
function getnum(s,k,  re,m){re="\""k"\":-?[0-9.]+";if(match(s,re)){m=substr(s,RSTART,RLENGTH);sub(".*:","",m);return m+0}return ""}
function getstr(s,k,  re,m){re="\""k"\":\"[^\"]*\"";if(match(s,re)){m=substr(s,RSTART,RLENGTH);sub(".*:\"","",m);sub("\"$","",m);return m}return ""}
function ceil(x){ return (x==int(x))?x:int(x)+1 }
BEGIN{
  while((getline l < dataset)>0){
    if(l !~ /"quality":"per-task-verified"/) continue
    if(getstr(l,"kind")!="task") continue
    tt=getstr(l,"task_type"); if(tt=="") continue
    c=getnum(l,"cost_usd"); q=getnum(l,"quota_tokens"); w=getnum(l,"wall_clock_min"); k=getnum(l,"ticks")
    if(c==""||q==""){continue}
    n[tt]++; C[tt]+=c; Q[tt]+=q; W[tt]+=w; K[tt]+=k
    gn++; gC+=c; gQ+=q; gW+=w; gK+=k
  }
  if(gn==0){print "Error: dataset had no usable per-task-verified rows" > "/dev/stderr"; exit 3}
  gAC=gC/gn; gAQ=gQ/gn; gAW=gW/gn; gAK=gK/gn
}
{
  tt=$1; isg=$2; ntask++
  if(isg==1){gates++; if(firstgate==0)firstgate=ntask; next}  # gates: human-wait, not token work
  if(tt in n && n[tt]>0){ ec=C[tt]/n[tt]; eq=Q[tt]/n[tt]; ew=W[tt]/n[tt] }
  else { ec=gAC; eq=gAQ; ew=gAW; usedfallback++ }
  sumC+=ec; sumQ+=eq; sumW+=ew
  if(firstgate==0){ pgC+=ec; pgQ+=eq; pgW+=ew }   # accumulate until the first gate
}
END{
  # risk multiplier: base widener for the n=2 weak prior, + flags
  rm=1.6; risk="n=2 weak prior (base 1.6x)"
  if(gates>0){ rm+=0.2; risk=risk "; +0.2 STAGE-GATE human-wait x" gates }
  if(have_cites=="1"){ rm+=0.3; risk=risk "; +0.3 cross-project Cites escalation" }
  if(usedfallback>0){ rm+=0.2; risk=risk "; +0.2 " usedfallback " task(s) used the global fallback (unseen bucket)" }
  if(boot_risk=="incomplete"){ rm+=0.5; risk=risk "; +0.5 .claude/settings.json missing Write/Edit grant -> bootstrapping-tax likely (personalcfo Task 1: 8 ticks/$9.65 from exactly this)" }
  else if(boot_risk=="unknown"){ risk=risk "; settings.json not found -> bootstrapping risk UNKNOWN, not estimated (pre-approve Write/Edit before kickoff)" }
  nightmin=480
  ndone=ceil(sumW/nightmin); if(ndone<1)ndone=1
  ngate=ceil(pgW/nightmin); if(ngate<1 && firstgate>0)ngate=1
  printf "SimpleLoop economics estimate (ADVISORY ONLY — operator decides)\n"
  printf "================================================================\n"
  printf "WORKPLAN tasks: %d  (token-work: %d, STAGE GATEs: %d)\n", ntask, ntask-gates, gates
  printf "\n  metric            p50            p90 (x%.2f risk)\n", rm
  printf "  ----------------  -------------  --------------------\n"
  printf "  quota_tokens      %-13.0f  %.0f\n", sumQ, sumQ*rm
  printf "  cost_usd          $%-12.2f  $%.2f\n", sumC, sumC*rm
  printf "  nights (to done)  %-13d  %d\n", ndone, ceil(ndone*rm)
  if(firstgate>0)
    printf "  nights to first human gate: ~%d (p50)  [Decision 4: when it needs you != when it is done]\n", ngate
  else
    printf "  (no STAGE GATE in this WORKPLAN -> no human-gate stall predicted)\n"
  printf "\n  dominant risk: %s\n", risk
  printf "\nCONFIDENCE: n=2 builds inform this prior, and ASYMMETRIC —\n"
  printf "  personalcfo (per-task-verified) carries the per-task buckets;\n"
  printf "  voxmachina is run-level only (pre-v1.7 token logging absent).\n"
  printf "  This is a WEAK prior: treat p50 as a midpoint, not a promise;\n"
  printf "  the p90 band is wide on purpose. ADVISORY — it never gates.\n"
  printf "  Cron cadence is a wall-clock/latency lever ONLY, NOT a token\n"
  printf "  lever (refuted hypothesis; do not tighten cadence for tokens).\n"
}
' "$TASKLIST"
