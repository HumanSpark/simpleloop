#!/usr/bin/env bash
# File: tools/provider_contract_preflight.sh
# Purpose: Prove the dispatch proposal protocol works through REAL Claude Code,
#          not through synthetic stubs.
# Project: simpleloop | Date: 2026-09-07
#
# Overview:
#   THIS IS A DIFFERENT LAYER OF EVIDENCE FROM `bats tests/`.
#
#   The bats suite proves the RUNNER's logic given an agent that behaves a
#   certain way. It cannot prove that a real agent, through the real provider,
#   behaves that way at all - its stubs are written by the same person who
#   wrote the assumption being tested. Three production defects in one day came
#   from exactly that gap:
#
#     the permission environment was not the assumed environment;
#     the JSON envelope was not the assumed envelope;
#     `--print` returns only the final assistant message, so structured lines
#     stated before a tool call did not exist as far as the runner was
#     concerned.
#
#   Every one of those passed a green suite. So this script invokes real claude,
#   through the production invocation path, on a disposable fixture, and asserts
#   the runner CONSUMED the result - not that the agent said the right words.
#
#   It costs real tokens. Run it before an experiment, after touching dispatch
#   or the prompts, and after any Claude Code upgrade.
#
# Usage: tools/provider_contract_preflight.sh [--keep]

set -uo pipefail
SL="$(cd "$(dirname "$(readlink -f "$0")")/.." && pwd)"
KEEP=0
[ "${1:-}" = "--keep" ] && KEEP=1

PASS=0; FAIL=0
_ok()   { printf '  \033[32mPASS\033[0m  %s\n' "$1"; PASS=$((PASS+1)); }
_bad()  { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; FAIL=$((FAIL+1)); }

WORK=$(mktemp -d "${TMPDIR:-/tmp}/simpleloop-preflight.XXXXXX")
WSROOT=$(mktemp -d "${TMPDIR:-/tmp}/simpleloop-preflight-ws.XXXXXX")
cleanup() {
    if [ "$KEEP" -eq 1 ]; then
        echo "kept: $WORK  $WSROOT"
    else
        chmod -R u+w "$WSROOT" 2>/dev/null || true
        rm -rf "$WORK" "$WSROOT"
    fi
}
trap cleanup EXIT

# --- A disposable, harmless fixture -----------------------------------------
# One trivial C file and a gate that always passes. Nothing here can affect any
# real project, and no test asks the agent to do anything but look and report.
P="$WORK/project"
mkdir -p "$P/prompts" "$P/.claude"
for f in coding-agent supervisor verifier; do
    cp "$SL/templates/prompts/$f.md" "$P/prompts/"
done
cp "$SL/templates/.simpleloop-candidate-policy" "$P/"
cat > "$P/WORKPLAN.md" <<'EOF'
# Preflight fixture

- [ ] Task 1: Confirm main.c exists and returns 0. Done when: the file is present and the gate passes.
EOF
printf 'Preflight fixture. Nothing here is real work.\n' > "$P/context.md"
printf 'int main(void) { return 0; }\n' > "$P/main.c"
printf '.simpleloop/\nusage/\n.claude/\nprompts/\n' > "$P/.gitignore"
printf '#!/bin/sh\necho "1 passed, 0 failed"\nexit 0\n' > "$P/checks.sh"
chmod +x "$P/checks.sh"
cat > "$P/.claude/settings.json" <<'EOF'
{"permissions":{"allow":["Edit(HANDOFF.md)","Edit(context.md)","Bash(./checks.sh)","Bash(./checks.sh:*)"],"deny":[]}}
EOF
git -C "$P" init -q
git -C "$P" config user.email preflight@local
git -C "$P" config user.name preflight
git -C "$P" add -A
git -C "$P" commit -qm "preflight base" --no-verify

export SIMPLELOOP_PROJECT="$P"
export SIMPLELOOP_USAGE_DIR="$WORK/usage"
export SIMPLELOOP_WORKSPACE_ROOT="$WSROOT"
export SIMPLELOOP_GATE_REQUIREMENT=required
export SIMPLELOOP_OVERSEER_EVERY=0          # auditing the supervisor is not what this proves

_status() { { grep -m1 '^STATUS=' "$P/.simpleloop/state" | cut -d= -f2; } || true; }
_reason() { { grep -m1 '^REASON=' "$P/.simpleloop/state" | cut -d= -f2; } || true; }
_lastlog() { ls -t "$P"/.simpleloop/log/*.log 2>/dev/null | head -1; }
_set_status() { "$SL/bin/simpleloop-control.sh" set --project "$P" --status "$1" --reason preflight >/dev/null 2>&1 || true; }

echo ""
echo "############################################################"
echo "# PROVIDER CONTRACT PREFLIGHT — real Claude Code, real path #"
echo "############################################################"
echo "fixture: $P"
echo ""

# =============================================================================
echo "1. coding-agent: tool call, then a review-request proposal"
# =============================================================================
printf 'STATUS: READY\n\n# HANDOFF\n\n## Current task\n\nTask 1.\n' > "$P/HANDOFF.md"
if ! "$SL/bin/simpleloop-run.sh" > "$WORK/tick1.out" 2>&1; then
    _bad "the coding-agent tick exited non-zero"
fi
L=$(_lastlog)
if grep -q 'proposal accepted: role=coding-agent' "$L" 2>/dev/null; then
    _ok "runner accepted a coding-agent proposal from real claude"
else
    _bad "no accepted coding-agent proposal — $( { grep -m1 'PROPOSAL REFUSED' "$L"; } || echo 'no refusal logged either')"
fi
if grep -qx 'KIND=review' "$P/.simpleloop/review/request" 2>/dev/null; then
    _ok "the review-request routing signal was recorded from the proposal"
else
    _bad "no KIND=review recorded (the coder proposed $( { grep -m1 'proposal accepted' "$L" | sed 's/.*type=//;s/ .*//'; } || echo unknown))"
fi

# =============================================================================
echo ""
echo "2. verifier: an approval proposal from the isolated workspace"
# =============================================================================
if [ "$(_status)" != "BLOCKED" ]; then _set_status BLOCKED; fi
if ! "$SL/bin/simpleloop-run.sh" > "$WORK/tick2.out" 2>&1; then
    _bad "the verifier tick exited non-zero"
fi
L=$(_lastlog)
if grep -q 'Running mode: verifier' "$L" 2>/dev/null; then
    _ok "the verifier was dispatched"
else
    _bad "the verifier was not dispatched (mode was $( { grep -m1 'Running mode' "$L" | sed 's/Running mode: //'; } || echo unknown))"
fi
if grep -q 'proposal accepted: role=verifier' "$L" 2>/dev/null; then
    _ok "runner accepted a verifier proposal written inside the isolated workspace"
else
    _bad "no accepted verifier proposal — $( { grep -m1 'PROPOSAL REFUSED' "$L"; } || echo 'no refusal logged either')"
fi

# =============================================================================
echo ""
echo "3. supervisor: MULTIPLE tool calls, then a verdict + completion proposal"
# =============================================================================
# The defect this exists to catch: a supervisor that reads several files and
# then summarises. Its structured lines were previously lost entirely.
export SIMPLELOOP_VERIFIER=0
_set_status BLOCKED
printf 'STATUS: BLOCKED\n\n# HANDOFF\n\n## Blocker\n\nTask 1 complete. main.c present, gate green. Please review.\n' > "$P/HANDOFF.md"
if ! "$SL/bin/simpleloop-run.sh" > "$WORK/tick3.out" 2>&1; then
    _bad "the supervisor tick exited non-zero"
fi
L=$(_lastlog)
if grep -q 'Running mode: supervisor' "$L" 2>/dev/null; then
    _ok "the supervisor was dispatched"
else
    _bad "the supervisor was not dispatched"
fi
if grep -q 'proposal accepted: role=supervisor' "$L" 2>/dev/null; then
    _ok "runner accepted a supervisor proposal after its tool calls"
else
    _bad "no accepted supervisor proposal — $( { grep -m1 'PROPOSAL REFUSED' "$L"; } || echo 'no refusal logged either')"
fi
if grep -qE 'proposal accepted: role=supervisor .*verdict=' "$L" 2>/dev/null; then
    _ok "the supervisor's VERDICT survived the round trip"
else
    _bad "the supervisor proposed no verdict — THE run-2 DEFECT IS NOT FIXED"
fi

# =============================================================================
echo ""
echo "4. the runner CONSUMED it: a task actually closed"
# =============================================================================
# The end-to-end claim. Everything above can pass while nothing is recorded, and
# that is precisely what happened in Experiment 02 run 2.
if grep -q '^DONE=' "$P/.simpleloop/progress" 2>/dev/null; then
    _ok "a DONE= closure was recorded in runner-owned progress"
else
    if grep -q 'completed_task=yes' "$L" 2>/dev/null; then
        _bad "the supervisor proposed a closure but the runner did not record it"
    else
        _bad "no closure proposed and none recorded (supervisor may legitimately have rejected)"
    fi
fi

echo ""
echo "############################################################"
printf '# provider contract preflight: %d passed, %d failed\n' "$PASS" "$FAIL"
echo "############################################################"
echo ""
echo "What this layer proves: real Claude Code, invoked the way production"
echo "invokes it, can deliver a proposal the runner accepts and acts on, for"
echo "all three roles including one that makes several tool calls first."
echo "What it does NOT prove: any judgement quality. It is a contract check."
echo ""
[ "$FAIL" -eq 0 ]
