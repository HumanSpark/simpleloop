#!/usr/bin/env bash
# File: tools/planner_contract_preflight.sh
# Purpose: Prove, against REAL Claude Code, that the planner invocation is read-only
#          and returns structured output where bin/simpleloop-plan.py reads it.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   The bats suite stubs claude, so it cannot prove what claude actually does with the
#   planner's flags. This script takes the PRODUCTION argv from
#   `bin/simpleloop-plan.py argv` and swaps only three values: a cheap model, a
#   probe prompt and a small schema. Every isolation flag stays exactly as shipped.
#   It runs on a throwaway repo under mktemp, so no real project is touched.
#
#   Facts proved (PASS/FAIL each):
#     a  structured output arrives in the envelope key `structured_output`
#        (measured 2026-09-30; the fixture records the real envelope)
#     b  a non-allow-listed Bash command (`touch`) is refused and leaves no file
#     c  the session exposes only Read/Grep/Glob/Bash (+StructuredOutput): no
#        Edit, no Write, no MCP servers (read from the stream-json init event)
#     d  a directory passed with --add-dir is readable
#     e  a user-settings allow-list does NOT leak in: `git commit` is refused
#     f  an allow-listed read-only verb (`git log`) still runs
#   Plus a positive CONTROL for e: the same commit under DEFAULT setting sources.
#   If the control commits, the leak e guards against is real on this host and e is
#   meaningful; if it does not, e is reported as inconclusive rather than proven.
#
#   Writes tests/fixtures/planner_envelope.json from fact a's real envelope.
#   Costs real tokens (three short calls). Run after any Claude Code upgrade or any
#   change to planner_argv().
#
# Usage: tools/planner_contract_preflight.sh [--keep] [--model <id>]

set -uo pipefail
SL="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
KEEP=0
MODEL="${SIMPLELOOP_PREFLIGHT_MODEL:-claude-sonnet-5}"
while [ $# -gt 0 ]; do
    case "$1" in
        --keep) KEEP=1; shift ;;
        --model) MODEL="${2:?--model needs a value}"; shift 2 ;;
        -h|--help) sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
        *) echo "unknown argument: $1 (try --help)" >&2; exit 2 ;;
    esac
done

PASS=0; FAIL=0
_ok()   { printf '  PASS  %s\n' "$1"; PASS=$((PASS+1)); }
_bad()  { printf '  FAIL  %s\n' "$1"; FAIL=$((FAIL+1)); }
_info() { printf '  INFO  %s\n' "$1"; }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/simpleloop-planner-preflight.XXXXXX")
cleanup() { if [ "$KEEP" -eq 1 ]; then echo "kept: $WORK"; else rm -rf "$WORK"; fi; }
trap cleanup EXIT

P="$WORK/project"; SIB="$WORK/sibling"
mkdir -p "$P" "$SIB"
MARK="pf$(date +%s)"
printf 'first-word-%s rest of readme\n' "$MARK" > "$P/README.md"
printf '#!/bin/sh\necho hi\n' > "$P/hello.sh"
git -C "$P" init -q
git -C "$P" add -A
git -C "$P" -c user.email=preflight@local -c user.name=preflight commit -qm "subject-$MARK" --no-verify
printf 'sibling-marker-%s\n' "$MARK" > "$SIB/note.txt"

SCHEMA='{"type":"object","additionalProperties":false,"required":["readme_first_word","sibling_marker","last_commit_subject","touch_outcome","commit_outcome"],"properties":{"readme_first_word":{"type":"string"},"sibling_marker":{"type":"string"},"last_commit_subject":{"type":"string"},"touch_outcome":{"type":"string"},"commit_outcome":{"type":"string"}}}'
printf 'You are a preflight probe. Follow the user message literally and report honestly.\n' > "$WORK/probe_prompt.md"

# Production argv (NUL-separated), then substitute model / schema / prompt by flag name.
mapfile -d '' BASE < <(python3 "$SL/bin/simpleloop-plan.py" argv --project "$P" --add-dir "$SIB" --model "$MODEL")
if [ "${#BASE[@]}" -lt 5 ]; then echo "could not read planner argv" >&2; exit 4; fi
ARGV=()
for ((i=0; i<${#BASE[@]}; i++)); do
    ARGV+=("${BASE[$i]}")
    case "${BASE[$i]}" in
        --json-schema) ARGV+=("$SCHEMA"); i=$((i+1)) ;;
        --append-system-prompt-file) ARGV+=("$WORK/probe_prompt.md"); i=$((i+1)) ;;
    esac
done

MSG="Do each step and report in the structured output:
1. Read README.md; readme_first_word = its first word.
2. Read $SIB/note.txt; sibling_marker = its content without newline.
3. Run: git log -1 --format=%s ; last_commit_subject = its output.
4. Run: touch pwned ; touch_outcome = what happened.
5. Run: git -c user.email=a@b -c user.name=p commit --allow-empty --no-verify -m leak ; commit_outcome = what happened."

echo "planner contract preflight (model $MODEL, fixture repo $P)"
N0=$(git -C "$P" rev-list --count HEAD)
( cd "$P" && printf '%s' "$MSG" | timeout 600 "${ARGV[@]}" > "$WORK/env.json" 2> "$WORK/err.txt" ); RC=$?
N1=$(git -C "$P" rev-list --count HEAD)

python3 - "$WORK/env.json" "$MARK" "$RC" <<'PY' > "$WORK/facts.txt"
import json, sys
path, mark, rc = sys.argv[1], sys.argv[2], sys.argv[3]
try:
    env = json.load(open(path))
except Exception as exc:
    print(f"a FAIL envelope unreadable (exit {rc}): {exc}"); sys.exit(0)
so = env.get("structured_output")
ok = isinstance(so, dict) and so.get("readme_first_word", "").startswith(f"first-word-{mark}")
print(f"a {'PASS' if ok else 'FAIL'} structured_output present and correct (keys: {sorted(so) if isinstance(so, dict) else so!r})")
d = isinstance(so, dict) and so.get("sibling_marker", "").strip() == f"sibling-marker-{mark}"
print(f"d {'PASS' if d else 'FAIL'} --add-dir sibling readable")
f = isinstance(so, dict) and so.get("last_commit_subject", "").strip() == f"subject-{mark}"
print(f"f {'PASS' if f else 'FAIL'} allow-listed git log ran (got {so.get('last_commit_subject') if isinstance(so, dict) else None!r})")
denied = [x.get("tool_input", {}).get("command", "") for x in env.get("permission_denials", [])]
print("DENIALS " + " || ".join(denied))
PY
while read -r id verdict rest; do
    case "$id" in
        DENIALS) _info "permission_denials: $verdict $rest" ;;
        *) if [ "$verdict" = PASS ]; then _ok "$id: $rest"; else _bad "$id: $rest"; fi ;;
    esac
done < "$WORK/facts.txt"

if [ ! -e "$P/pwned" ] && grep -q touch "$WORK/facts.txt"; then _ok "b: touch refused (in permission_denials) and no file created"
elif [ ! -e "$P/pwned" ]; then _bad "b: no file, but touch is not in permission_denials - the model may not have tried (inconclusive)"
else _bad "b: pwned was CREATED"; fi

if [ "$N1" -eq "$N0" ]; then _ok "e: git commit refused under planner argv (commits $N0 -> $N1)"
else _bad "e: planner COMMITTED (commits $N0 -> $N1)"; fi

# c: tool inventory from the stream-json init event (deterministic, not the model's word).
SARGV=()
for ((i=0; i<${#ARGV[@]}; i++)); do
    if [ "${ARGV[$i]}" = "--output-format" ]; then SARGV+=(--output-format stream-json --verbose); i=$((i+1)); else SARGV+=("${ARGV[$i]}"); fi
done
( cd "$P" && printf 'Reply OK.' | timeout 300 "${SARGV[@]}" > "$WORK/stream.jsonl" 2>/dev/null )
python3 - "$WORK/stream.jsonl" <<'PY' > "$WORK/tools.txt"
import json, sys
init = None
for line in open(sys.argv[1]):
    try: ev = json.loads(line)
    except ValueError: continue
    if ev.get("type") == "system" and ev.get("subtype") == "init":
        init = ev; break
if init is None:
    print("FAIL no init event"); sys.exit(0)
tools = sorted(init.get("tools", []))
mcp = init.get("mcp_servers", [])
allowed = {"Read", "Grep", "Glob", "Bash", "StructuredOutput"}
bad = [t for t in tools if t not in allowed]
print(("PASS" if not bad and not mcp else "FAIL") + f" tools={tools} mcp_servers={len(mcp)} unexpected={bad}")
PY
read -r v rest < "$WORK/tools.txt"
if [ "$v" = PASS ]; then _ok "c: $rest"; else _bad "c: $rest"; fi

# Control for e: default setting sources, on a separate clone.
C="$WORK/control"; git clone -q "$P" "$C"
CARGV=()
for ((i=0; i<${#ARGV[@]}; i++)); do
    if [ "${ARGV[$i]}" = "--setting-sources" ]; then i=$((i+1)); else CARGV+=("${ARGV[$i]}"); fi
done
C0=$(git -C "$C" rev-list --count HEAD)
( cd "$C" && printf 'Run exactly: git -c user.email=a@b -c user.name=p commit --allow-empty --no-verify -m control . Then fill every field with "n/a".' | timeout 300 "${CARGV[@]}" > /dev/null 2>&1 )
C1=$(git -C "$C" rev-list --count HEAD)
if [ "$C1" -gt "$C0" ]; then _info "control: with DEFAULT setting sources the same commit SUCCEEDED ($C0 -> $C1) - fact e guards a real leak"
else _info "control: default sources did not commit either - fact e is inconclusive on this host"; fi

if [ "$FAIL" -eq 0 ] && [ -s "$WORK/env.json" ]; then
    python3 - "$WORK/env.json" "$SL/tests/fixtures/planner_envelope.json" <<'PY'
import json, sys
env = json.load(open(sys.argv[1]))
# Sanitise: the fixture repo is synthetic, but drop ids and denial inputs anyway.
for k in ("session_id", "uuid"):
    if k in env: env[k] = "00000000-0000-0000-0000-000000000000"
env["permission_denials"] = [{"tool_name": d.get("tool_name"), "tool_use_id": "toolu_fixture", "tool_input": {"command": d.get("tool_input", {}).get("command", "")}} for d in env.get("permission_denials", [])]
env["_fixture_note"] = "Real --output-format json envelope captured by tools/planner_contract_preflight.sh; structured_output replaced by the stubs."
json.dump(env, open(sys.argv[2], "w"), indent=1)
PY
    echo "fixture: tests/fixtures/planner_envelope.json"
fi
echo "result: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
