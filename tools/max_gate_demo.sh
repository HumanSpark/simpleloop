#!/usr/bin/env bash
# File: tools/max_gate_demo.sh
# Purpose: Human-runnable evidence harness for the v2 Stage 3 Task 9
#          STAGE GATE — proves the max-profile relaxed-gate banner
#          fires only under max + the explicit ack token.
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   Builds two fully isolated throwaway stub projects (own temp HOME,
#   own stub `claude` on PATH, env -i so the caller's environment is
#   discarded) and runs bin/simpleloop-run.sh against each:
#     arm 1  SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK=i-accept-relaxed-gate
#            -> the SIMPLELOOP-MAX-RELAXED-GATE banner MUST appear in
#               the tick log (a tiered command actually ran)
#     arm 2  SIMPLELOOP_PROFILE=balanced
#            -> the banner MUST NOT appear
#   Prints the actual banner for the human to eyeball and the unique
#   marker MAX-GATE-DEMO-OK iff BOTH arms behaved correctly; exits
#   non-zero (loud, MAX-GATE-DEMO-FAIL) otherwise. Self-contained: it
#   does not read or mutate the caller's project, $HOME, or crontab —
#   safe to run anywhere. This script is the Task-9 gate's evidence
#   artefact, built by its own (preceding) coder task per the WORKPLAN
#   template's 4th stage-gate sub-rule.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
SIG="SIMPLELOOP-MAX-RELAXED-GATE"

WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT

mkdir -p "$WORK/bin" "$WORK/home"
printf '#!/usr/bin/env bash\nexit 0\n' > "$WORK/bin/claude"
chmod +x "$WORK/bin/claude"

# Build a fresh stub project and run one orchestrator tick against it
# under the supplied env assignments. Echoes the tick-log path (empty
# if none). The `|| true` guards keep `set -euo pipefail` from tripping
# on the orchestrator's expected non-zero paths or an absent log.
run_arm() {
    local label="$1"; shift
    local proj="$WORK/$label"
    mkdir -p "$proj/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$proj/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$proj/prompts/"
    : > "$proj/WORKPLAN.md"
    cp "$REPO_ROOT/tests/fixtures/handoff_blocked.md" "$proj/HANDOFF.md"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$proj/checks.sh"
    printf '#!/usr/bin/env bash\nexit 0\n' > "$proj/checks-fast.sh"
    chmod +x "$proj/checks.sh" "$proj/checks-fast.sh"
    env -i PATH="$WORK/bin:/usr/local/bin:/usr/bin:/bin" HOME="$WORK/home" \
        SIMPLELOOP_PROJECT="$proj" "$@" bash "$ORCHESTRATOR" >/dev/null 2>&1 || true
    ls "$proj/.simpleloop/log/"*.log 2>/dev/null | head -1 || true
}

RELAXED_LOG="$(run_arm relaxed SIMPLELOOP_PROFILE=max SIMPLELOOP_MAX_ACK=i-accept-relaxed-gate)"
STRICT_LOG="$(run_arm strict SIMPLELOOP_PROFILE=balanced)"

ok=1

echo "--- arm 1: SIMPLELOOP_PROFILE=max + ack token ---"
if [ -n "$RELAXED_LOG" ] && grep -qF "$SIG" "$RELAXED_LOG"; then
    echo "PASS: relaxed-gate banner present in the tick log:"
    grep -F "$SIG" "$RELAXED_LOG" | sed 's/^/    /'
else
    echo "FAIL: max + ack did NOT emit $SIG (expected the relaxed banner)"
    ok=0
fi

echo "--- arm 2: SIMPLELOOP_PROFILE=balanced (no ack) ---"
if [ -n "$STRICT_LOG" ] && ! grep -qF "$SIG" "$STRICT_LOG"; then
    echo "PASS: no relaxed-gate banner (gate stayed strict)"
else
    echo "FAIL: a non-max profile emitted $SIG (it must never)"
    ok=0
fi

echo "---"
if [ "$ok" = "1" ]; then
    echo "MAX-GATE-DEMO-OK"
    exit 0
fi
echo "MAX-GATE-DEMO-FAIL"
exit 1
