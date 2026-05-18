#!/usr/bin/env bash
# File: bin/simpleloop-usage-summary.sh
# Purpose: Per-mode breakdown of SimpleLoop token usage for a given day.
# Project: simpleloop | Date: 2026-05-11
#
# Reads ~/.simpleloop/usage/<DATE>.jsonl (or $SIMPLELOOP_USAGE_DIR/<DATE>.jsonl)
# and prints a table segmented by (mode, model_family) plus an overall
# total. Useful for:
#   - Spotting cache_hit_ratio drops (prefix drift)
#   - Comparing coder vs supervisor spend
#   - Seeing how much of today's budget is consumed
#
# Pure bash + awk per D4/D15 (no jq at runtime). Parses the JSONL one
# line at a time; tolerant of missing fields (treats them as 0).
#
# Usage:
#   bin/simpleloop-usage-summary.sh           # today
#   bin/simpleloop-usage-summary.sh 2026-05-10
#   SIMPLELOOP_USAGE_DIR=/tmp/x bin/simpleloop-usage-summary.sh

set -euo pipefail

USAGE_DIR="${SIMPLELOOP_USAGE_DIR:-$HOME/.simpleloop/usage}"
DATE="${1:-$(date +%Y-%m-%d)}"
LOG="$USAGE_DIR/$DATE.jsonl"

if [ ! -f "$LOG" ]; then
    echo "No usage log for $DATE at $LOG" >&2
    echo "  hint: pass a date as the first arg, or set SIMPLELOOP_USAGE_DIR" >&2
    exit 1
fi

# awk parses one JSON line at a time. Extracts fields via regex match
# on each key. Robust to field reordering and missing optional fields
# (cache_hit_ratio = 0 when no inputs at all). Aggregates by
# (mode, model_family) into associative arrays, then prints a table.
awk -v date="$DATE" '
function getnum(line, key,    re, m, val) {
    re = "\"" key "\":[[:space:]]*[-0-9.]+"
    if (match(line, re)) {
        m = substr(line, RSTART, RLENGTH)
        sub(".*:[[:space:]]*", "", m)
        return m + 0
    }
    return 0
}
function getstr(line, key,    re, m, val) {
    re = "\"" key "\":\"[^\"]*\""
    if (match(line, re)) {
        m = substr(line, RSTART, RLENGTH)
        sub(".*:\"", "", m)
        sub("\"$", "", m)
        return m
    }
    return ""
}
{
    mode = getstr($0, "mode")
    family = getstr($0, "model_family")
    if (mode == "" || family == "") next
    key = mode "|" family

    ticks[key]++
    quota[key] += getnum($0, "quota_tokens")
    cache_read[key] += getnum($0, "cache_read_input_tokens")
    cost[key] += getnum($0, "total_cost_usd")
    ratio_sum[key] += getnum($0, "cache_hit_ratio")

    total_ticks++
    total_quota += getnum($0, "quota_tokens")
    total_cache_read += getnum($0, "cache_read_input_tokens")
    total_cost += getnum($0, "total_cost_usd")
    total_ratio_sum += getnum($0, "cache_hit_ratio")
}
END {
    printf "SimpleLoop usage summary for %s\n", date
    printf "================================\n\n"
    printf "%-15s %-10s %6s %14s %14s %10s %10s\n", "mode", "family", "ticks", "quota_tokens", "cache_read", "avg_ratio", "cost_usd"
    printf "%-15s %-10s %6s %14s %14s %10s %10s\n", "----", "------", "-----", "------------", "----------", "---------", "--------"
    n = 0
    for (key in ticks) {
        n++
        split(key, parts, "|")
        avg_ratio = (ticks[key] > 0) ? ratio_sum[key] / ticks[key] : 0
        printf "%-15s %-10s %6d %14d %14d %10.4f %10.4f\n", parts[1], parts[2], ticks[key], quota[key], cache_read[key], avg_ratio, cost[key]
    }
    if (n == 0) {
        printf "(no parseable usage records)\n"
        exit
    }
    printf "%-15s %-10s %6s %14s %14s %10s %10s\n", "----", "------", "-----", "------------", "----------", "---------", "--------"
    avg_ratio_total = (total_ticks > 0) ? total_ratio_sum / total_ticks : 0
    printf "%-15s %-10s %6d %14d %14d %10.4f %10.4f\n", "TOTAL", "", total_ticks, total_quota, total_cache_read, avg_ratio_total, total_cost
}
' "$LOG"

# --- Live ETA / burn-down (loop-economics estimator spec, unit 4) ---
# Default OFF (SIMPLELOOP_USAGE_ETA=1 to enable) so existing summary
# output is unchanged. prior (dataset avg total ticks/build) +
# tonight's observed cycles -> projected completion +/- a WIDE band.
# Advisory only; LOUD + no fake time when it cannot project. Cron
# cadence is wall-clock only, NOT a token lever (negative knowledge).
if [ "${SIMPLELOOP_USAGE_ETA:-0}" = "1" ]; then
    DATASET="${SIMPLELOOP_ECONOMICS_DATASET:-$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/docs/loop-economics/dataset.jsonl}"
    echo
    echo "ETA / burn-down (ADVISORY — never gates)"
    echo "----------------------------------------"
    obs="$(grep -c '"ts":"' "$LOG" 2>/dev/null || echo 0)"
    if [ "$obs" -lt 2 ]; then
        echo "Insufficient observed cycles ($obs) for an ETA — need >=2. No projection (refusing a fabricated time)."
    elif [ ! -s "$DATASET" ] || ! grep -q '"build":' "$DATASET" 2>/dev/null; then
        echo "No dataset prior at $DATASET — cannot project remaining work. No fabricated ETA."
    else
        first_ts="$(grep -oE '"ts":"[^"]+"' "$LOG" | head -1 | sed 's/.*:"//;s/"//')"
        last_ts="$(grep -oE '"ts":"[^"]+"' "$LOG" | tail -1 | sed 's/.*:"//;s/"//')"
        f_ep="$(date -d "$first_ts" +%s 2>/dev/null || echo 0)"
        l_ep="$(date -d "$last_ts" +%s 2>/dev/null || echo 0)"
        span=$(( l_ep - f_ep )); [ "$span" -lt 1 ] && span=1
        # prior: avg total ticks per distinct build in the dataset
        prior_total="$(awk '
            function gv(s,k,re,m){re="\""k"\":-?[0-9.]+";if(match(s,re)){m=substr(s,RSTART,RLENGTH);sub(".*:","",m);return m+0}return 0}
            function gs(s,k,re,m){re="\""k"\":\"[^\"]*\"";if(match(s,re)){m=substr(s,RSTART,RLENGTH);sub(".*:\"","",m);sub("\"$","",m);return m}return ""}
            {b=gs($0,"build"); if(b==""){next} t[b]+=gv($0,"ticks")}
            END{n=0;s=0;for(b in t){n++;s+=t[b]} if(n>0)printf "%d", s/n; else print 0}' "$DATASET")"
        rate=$(awk -v sp="$span" -v o="$obs" 'BEGIN{printf "%.1f", sp/o}')   # sec per observed tick
        remaining=$(awk -v p="$prior_total" -v o="$obs" 'BEGIN{r=p-o; if(r<0)r=0; print r}')
        eta_sec=$(awk -v r="$remaining" -v rate="$rate" 'BEGIN{printf "%d", r*rate}')
        now_ep="$(date +%s)"
        p50_ep=$(( now_ep + eta_sec ))
        early_ep=$(( now_ep + eta_sec*100/160 ))   # /1.6 widener
        late_ep=$(( now_ep + eta_sec*160/100 ))     # *1.6 widener
        echo "observed: $obs cycles over $((span/60))m  (rate ~$(awk -v r=$rate 'BEGIN{printf "%.1f", r/60}') min/cycle)"
        echo "prior: avg ~$prior_total ticks/build over n=2 builds — WEAK, ASYMMETRIC (personalcfo per-task; voxmachina run-level). Remaining ~$remaining cycles."
        echo "projected completion (p50): $(date -d "@$p50_ep" '+%Y-%m-%d %H:%M' 2>/dev/null || echo '?')"
        echo "  wide band: [$(date -d "@$early_ep" '+%H:%M' 2>/dev/null || echo '?') .. $(date -d "@$late_ep" '+%H:%M' 2>/dev/null || echo '?')]  (n=2 weak prior; band is wide on purpose)"
        echo "note: cadence is a wall-clock lever ONLY — tightening cron does NOT cut tokens (refuted)."
    fi
fi
