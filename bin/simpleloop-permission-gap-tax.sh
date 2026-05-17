#!/usr/bin/env bash
# File: bin/simpleloop-permission-gap-tax.sh
# Purpose: Aggregate Claude Code permission denials across a day's tick
#          logs and report the "permission-gap tax" per pattern.
# Project: simpleloop | Date: 2026-05-17
#
# Permission gaps don't surface as failures: when the permission engine
# denies a Bash call, the coder iterates around it (each retry a full
# agent turn, ~50-100k quota_tokens) and the tick still exits 0. The
# waste is silent. This tool gives the operator the missing visibility
# surface: which tool+command patterns were denied, how many times, and
# a rough token-cost estimate, so a `.claude/settings.json` allow rule
# can be added deliberately.
#
# Data source: per-project tick logs at
#   $SIMPLELOOP_LOG_DIR (default ./.simpleloop/log) / <YYYYMMDD>-*.log
# Each tick log is orchestrator plaintext interleaved with one raw
# `claude --output-format json` blob; `permission_denials` is a nested
# JSON array inside that blob. Parsed with a string/bracket-aware awk
# scanner (pure bash + awk, no jq at runtime per D4/D15) - line regex
# is insufficient for a nested array.
#
# Closed-loop detection: the json result records denials only, never
# successful tool calls, so "ruff succeeded after a rule was added" is
# not directly observable. A pattern denied in earlier logs but ABSENT
# from the day's latest log is inferred resolved ("closed") and excluded
# from the ACTIVE TAX total - it is still listed for visibility.
#
# Safe-default review (CLAUDE.md rule - new env default):
#   Default: SIMPLELOOP_AVG_TURN_TOKENS=75000, used ONLY as the
#   per-turn cost when the day's logs yield no parseable usage to
#   derive the real average. Worst silent failure: a waste estimate
#   off by ~2x. Acceptable: advisory tool only (no money, no loop
#   control); every run prints `avg turn cost basis: derived|fallback`
#   so the assumption is loud, not silent. Escape hatch: the env var
#   plus the basis line. Disposition: worst case is a rougher estimate
#   that does not change the operator's remediation - default stands.
#
# Usage:
#   bin/simpleloop-permission-gap-tax.sh              # today, ./.simpleloop/log
#   bin/simpleloop-permission-gap-tax.sh 2026-05-11
#   SIMPLELOOP_LOG_DIR=/path/to/.simpleloop/log bin/simpleloop-permission-gap-tax.sh 2026-05-11

set -euo pipefail
shopt -s nullglob

LOG_DIR="${SIMPLELOOP_LOG_DIR:-./.simpleloop/log}"
DATE="${1:-$(date +%Y-%m-%d)}"
AVG_FALLBACK="${SIMPLELOOP_AVG_TURN_TOKENS:-75000}"

if ! [[ "$DATE" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "Invalid date: '$DATE' (expected YYYY-MM-DD)" >&2
    echo "  hint: pass a date as the first arg, e.g. $(date +%Y-%m-%d)" >&2
    exit 1
fi

DAY_ND="${DATE//-/}"   # tick-log filenames use YYYYMMDD (no dashes)
files=( "$LOG_DIR/${DAY_ND}"-*.log )

if [ ${#files[@]} -eq 0 ]; then
    echo "No tick logs for $DATE in $LOG_DIR" >&2
    echo "  hint: pass a date as the first arg, or set SIMPLELOOP_LOG_DIR" >&2
    exit 1
fi

# Files are glob-sorted lexicographically; since the filename time
# component is zero-padded HHMMSS this is chronological order, so the
# last file is the day's latest tick (used for closed-loop detection).
awk -v day="$DATE" -v avgfallback="$AVG_FALLBACK" '
# --- JSON string value reader: value of "key":"..." inside obj ------
function jval(obj, key,    i, n, c, val) {
    if (match(obj, "\"" key "\":\"") == 0) return ""
    i = RSTART + RLENGTH          # first char after the opening quote
    n = length(obj); val = ""
    while (i <= n) {
        c = substr(obj, i, 1)
        if (c == "\\") { val = val substr(obj, i, 2); i += 2; continue }
        if (c == "\"") break
        val = val c; i++
    }
    return val
}
# --- first integer value of "key": N anywhere in s -----------------
function jnum(s, key,    m) {
    if (match(s, "\"" key "\":[ ]*[0-9]+")) {
        m = substr(s, RSTART, RLENGTH)
        gsub(/[^0-9]/, "", m)
        return m + 0
    }
    return 0
}
# --- one denial object: record tool_name + first 40 of command -----
function handle_object(obj, idx,    t, cmd, k) {
    t = jval(obj, "tool_name"); if (t == "") t = "?"
    cmd = jval(obj, "command")
    if (cmd == "") cmd = "(no command)"; else cmd = substr(cmd, 1, 40)
    k = t "|" cmd
    cnt[k]++
    lastfile[k] = idx
    dtool[k] = t
    dcmd[k]  = cmd
}
# --- split a permission_denials array body into top-level objects --
function each_object(arr, idx,    n, i, c, depth, instr, esc, obj) {
    n = length(arr); depth = 0; instr = 0; esc = 0; obj = ""
    for (i = 1; i <= n; i++) {
        c = substr(arr, i, 1)
        if (depth > 0) obj = obj c
        if (instr) {
            if (esc) esc = 0
            else if (c == "\\") esc = 1
            else if (c == "\"") instr = 0
            continue
        }
        if (c == "\"") { instr = 1; continue }
        if (c == "{") { if (depth == 0) obj = "{"; depth++; continue }
        if (c == "[") { depth++; continue }
        if (c == "}") { depth--; if (depth == 0) { handle_object(obj, idx); obj = "" } continue }
        if (c == "]") { depth--; continue }
    }
}
# --- find every permission_denials array in a file buffer ----------
function process_file(buf, idx,    n, pos, rel, mstart, i, depth, instr, esc, c, arr, MARK) {
    MARK = "\"permission_denials\":["
    n = length(buf); pos = 1
    while (1) {
        rel = index(substr(buf, pos), MARK)
        if (rel == 0) break
        mstart = pos + rel - 1
        i = mstart + length(MARK)        # char just after the [
        depth = 1; instr = 0; esc = 0; arr = ""
        while (i <= n && depth > 0) {
            c = substr(buf, i, 1)
            if (instr) {
                arr = arr c
                if (esc) esc = 0
                else if (c == "\\") esc = 1
                else if (c == "\"") instr = 0
            } else if (c == "\"") { instr = 1; arr = arr c }
            else if (c == "[" || c == "{") { depth++; arr = arr c }
            else if (c == "]" || c == "}") { depth--; if (depth == 0) { i++; break } arr = arr c }
            else arr = arr c
            i++
        }
        each_object(arr, idx)
        pos = i
    }
}
function flush(    ) {
    if (buf == "") return
    fidx++
    process_file(buf, fidx)
    tturns += jnum(buf, "num_turns")
    tquota += jnum(buf, "input_tokens") + jnum(buf, "cache_creation_input_tokens") + jnum(buf, "output_tokens")
    buf = ""
}
FNR == 1 { flush() }
{ buf = buf $0 "\n" }
END {
    flush()

    np = 0
    for (k in cnt) np++
    if (np == 0) exit 0          # no denials anywhere -> no output

    if (tturns > 0) {
        avg = tquota / tturns
        basis = sprintf("derived from %d ticks (avg %d quota_tokens/turn)", fidx, int(avg))
    } else {
        avg = avgfallback + 0
        basis = sprintf("fallback default - no usage in logs (%d quota_tokens/turn)", int(avg))
    }

    printf "SimpleLoop permission-gap tax for %s\n", day
    printf "============================================\n\n"
    printf "avg turn cost basis: %s\n\n", basis
    printf "%-6s %-9s %-40s %8s %18s\n", "status", "tool", "command (first 40 chars)", "denials", "est_waste_tokens"
    printf "%-6s %-9s %-40s %8s %18s\n", "------", "----", "------------------------", "-------", "----------------"

    # selection sort keys by denial count, descending
    m = 0
    for (k in cnt) keys[++m] = k
    for (a = 1; a < m; a++) {
        mx = a
        for (b = a + 1; b <= m; b++)
            if (cnt[keys[b]] > cnt[keys[mx]]) mx = b
        if (mx != a) { tmp = keys[a]; keys[a] = keys[mx]; keys[mx] = tmp }
    }

    active_d = 0; active_w = 0; closed_n = 0
    for (a = 1; a <= m; a++) {
        k = keys[a]
        if (lastfile[k] == fidx) {
            status = "open"
            w = cnt[k] * avg
            active_d += cnt[k]; active_w += w
            est = sprintf("%d", int(w))
        } else {
            status = "closed"
            closed_n++
            est = "(resolved)"
        }
        printf "%-6s %-9s %-40s %8d %18s\n", status, dtool[k], dcmd[k], cnt[k], est
    }

    printf "%-6s %-9s %-40s %8s %18s\n", "------", "----", "------------------------", "-------", "----------------"
    printf "%-6s %-9s %-40s %8d %18d\n", "", "", "ACTIVE TAX (open only)", active_d, int(active_w)
    if (closed_n > 0)
        printf "\n%d closed/resolved pattern(s) excluded from active tax (denied earlier, absent from latest tick).\n", closed_n
}
' "${files[@]}"
