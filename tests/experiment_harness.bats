#!/usr/bin/env bats
# File: tests/experiment_harness.bats
# Purpose: The manual A/B arm selector and the per-arm evidence packet -
#          the two things an experiment needs that the loop itself does not.
# Project: simpleloop | Date: 2026-09-07
#
# Overview:
#   Neither of these changes what the loop DOES. The arm selector expands one
#   named choice into toggles that were already reachable by hand, and records
#   it; the evidence script reads runner-owned state after the fact.
#
#   What they protect is the COMPARISON. Two arms set by hand across two long
#   unattended runs drift on a dimension nobody wrote down, and an arm that
#   differs on an unrecorded dimension is not an arm. So: one axis, recorded
#   every tick, and a packet that says loudly when the axis moved.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    EVIDENCE="$REPO_ROOT/bin/simpleloop-evidence.sh"
    CONTROL="$REPO_ROOT/bin/simpleloop-control.sh"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    for f in coding-agent supervisor verifier; do
        cp "$REPO_ROOT/templates/prompts/$f.md" "$TESTDIR/prompts/"
    done
    cp "$REPO_ROOT/templates/.simpleloop-candidate-policy" "$TESTDIR/"
    printf -- '- [ ] Task 1: build the thing. Done when: main.c returns 0.\n' > "$TESTDIR/WORKPLAN.md"
    printf 'builder narrative\n' > "$TESTDIR/context.md"
    printf 'int main(void) { return 0; }\n' > "$TESTDIR/main.c"
    printf '.simpleloop/\nusage/\n' > "$TESTDIR/.gitignore"
    git -C "$TESTDIR" init -q
    git -C "$TESTDIR" config user.email t@t.t
    git -C "$TESTDIR" config user.name t
    git -C "$TESTDIR" add -A
    git -C "$TESTDIR" commit -qm base --no-verify

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/invocations"
    WSROOT="$(mktemp -d)"
    OUTROOT="$(mktemp -d)"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$TESTDIR/usage"
    export SIMPLELOOP_WORKSPACE_ROOT="$WSROOT"
    STATE="$TESTDIR/.simpleloop/state"
    REVIEW="$TESTDIR/.simpleloop/review"
}
teardown() {
    chmod -R u+w "$WSROOT" 2>/dev/null || true
    rm -rf "$TESTDIR" "$STUBDIR" "$WSROOT" "$OUTROOT"
}

_handoff() {
    printf 'STATUS: %s\n\n# HANDOFF\n' "$1" > "$TESTDIR/HANDOFF.md"
    if [ -f "$STATE" ]; then
        "$CONTROL" set --project "$TESTDIR" --status "$1" --reason "test fixture" >/dev/null
    fi
}
# Emits a usage record so the evidence packet has token figures to report.
_stub() {
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
# --- SimpleLoop v7 dispatch proposal (test stub) ---
# Derived from what this stub PRINTS, so each test's intent is unchanged.
# The search is scoped past the end marker below: this preamble mentions
# REVIEW_REQUEST and COMPLETED_TASK itself, and an unscoped grep matched its
# own source and proposed the wrong thing for every stub.
_pp=\$(printf '%s\\n' "\$@" | grep -oE 'PROPOSAL_PATH=[^ ]+' | head -1 | cut -d= -f2-)
_pd=\$(printf '%s\\n' "\$@" | grep -oE 'PROPOSAL_DISPATCH_ID=[^ ]+' | head -1 | cut -d= -f2-)
_pr=\$(printf '%s\\n' "\$@" | grep -oE 'PROPOSAL_ROLE=[a-z-]+' | head -1 | cut -d= -f2-)
if [ -n "\$_pp" ] && [ -n "\$_pd" ] && [ -n "\$_pr" ]; then
  # The marker is ASSEMBLED so this line cannot match itself. Spelling it out
  # made sed start the range here, inside the preamble, and the derivation
  # matched the preamble's own example strings.
  _pmark='PROPOSAL_PREAMBLE'"_END"
  _pbody=\$(sed -n "/\$_pmark/,\\\$p" "\$0")
  _pt=noop; _pv=""
  case "\$_pr" in
    coding-agent)
      if printf '%s' "\$_pbody" | grep -q 'REVIEW_REQUEST'; then _pt=review_request
      elif printf '%s' "\$_pbody" | grep -q 'BLOCKER:'; then _pt=blocker; fi ;;
    supervisor|verifier)
      for _c in MATERIAL_DEFECTS ESCALATE-NEEDS-HUMAN APPROVE REJECT UNBLOCK; do
        if printf '%s' "\$_pbody" | grep -qE "VERDICT: *\$_c"; then _pv="\$_c"; _pt=verdict; break; fi
      done ;;
  esac
  {
    echo "PROPOSAL_PROTOCOL=1"
    echo "DISPATCH_ID=\$_pd"
    echo "ROLE=\$_pr"
    echo "TYPE=\$_pt"
    echo "SUMMARY=stub proposal derived from the stub output"
    if [ -n "\$_pv" ]; then echo "VERDICT=\$_pv"; fi
    _pc=\$(printf '%s' "\$_pbody" | grep -oE 'COMPLETED_TASK: *[^"'"'"'\\\\]*' | head -1 | sed -E 's/COMPLETED_TASK: *//')
    if [ -n "\$_pc" ]; then echo "COMPLETED_TASK=\$_pc"; fi
  } > "\$_pp" 2>/dev/null || true
fi
# PROPOSAL_PREAMBLE_END
{ for a in "\$@"; do echo "ARG: \$a"; done; echo "---INVOCATION---"; } >> "$CLAUDE_LOG"
echo "PWD=\$PWD" >> "$STUBDIR/cwds"
$1
printf '%s\n' '$2'
printf 'Evidence: the recorded gate result reported exit 0 with 12 passed, 0 failed.\n'
printf 'rationale: %s\n' "\$(head -c 900 < /dev/zero | tr '\\0' 'x')"
echo '{"result":"ok","usage":{"input_tokens":120,"cache_creation_input_tokens":30,"cache_read_input_tokens":9,"output_tokens":40},"total_cost_usd":0.0123}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}
_astatus() { grep -m1 '^STATUS=' "$STATE" 2>/dev/null | cut -d= -f2; }
_pass_gate() { printf '#!/bin/sh\necho "12 passed, 0 failed"\nexit 0\n' > "$TESTDIR/checks.sh"; chmod +x "$TESTDIR/checks.sh"; }
_last_cwd() { tail -1 "$STUBDIR/cwds" 2>/dev/null | cut -d= -f2-; }
_ws_path() { { grep -m1 '^PATH=' "$WSROOT"/*/CURRENT 2>/dev/null | cut -d= -f2-; } || true; }

_coder_requests_review() {
    _handoff READY
    _stub "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "REVIEW_REQUEST: Task 1 (commit deadbee)"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
}

# =====================================================================
# 1. The arm selector
# =====================================================================

@test "ARM=B routes acceptance to a fresh isolated verifier" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qE 'ARG: .*Adversarial acceptance review' "$CLAUDE_LOG"
    ws="$(_ws_path)"
    [ -n "$ws" ]
    [ "$(_last_cwd)" = "$ws" ]
    grep -qx 'VERDICT=APPROVE' "$TESTDIR/.simpleloop/review_state"
}

@test "ARM=A takes the same REVIEW_REQUEST to the continuity supervisor instead" {
    export SIMPLELOOP_ARM=A
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE — commit deadbee meets the criterion"
    run "$ORCHESTRATOR"
    # No adversarial verifier, no isolated workspace, and the reviewer ran in
    # the project with its narrative - which is exactly arm A's claim.
    ! grep -qE 'ARG: .*Adversarial acceptance review' "$CLAUDE_LOG"
    [ -z "$(_ws_path)" ]
    [ "$(_last_cwd)" = "$TESTDIR" ]
}

@test "ARM=A still runs the deterministic gate and still records its verdict" {
    export SIMPLELOOP_ARM=A
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE — cited"
    run "$ORCHESTRATOR"
    grep -qx 'GATE_REQUIREMENT=required' "$TESTDIR/.simpleloop/gate_result"
    grep -qx 'GATE_VERDICT=PASS' "$TESTDIR/.simpleloop/gate_result"
    grep -qF '12 passed, 0 failed' "$REVIEW/gate.out"
}

@test "an unknown arm is refused loudly, before any dispatch" {
    export SIMPLELOOP_ARM=C
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    [ "$status" -eq 2 ]
    [[ "$output" == *"SIMPLELOOP_ARM='C'"* ]]
    [ ! -f "$CLAUDE_LOG" ]
}

@test "no arm declared changes nothing - the ordinary defaults still apply" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qE 'ARG: .*Adversarial acceptance review' "$CLAUDE_LOG"
    grep -qF 'ARM=unset' "$TESTDIR/.simpleloop/arm_log"
}

@test "an explicit per-variable setting still wins over the arm preset" {
    export SIMPLELOOP_ARM=A
    export SIMPLELOOP_VERIFIER=1          # deliberate override of A's preset
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qE 'ARG: .*Adversarial acceptance review' "$CLAUDE_LOG"
    grep -qF 'ARM=A VERIFIER=1' "$TESTDIR/.simpleloop/arm_log"
}

@test "the arm is recorded on every tick, append-only" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(grep -c '^ARM=' "$TESTDIR/.simpleloop/arm_log")" -eq 2 ]
    grep -qF 'ARM=B VERIFIER=1 VERIFIER_WORKSPACE=1 MAX_REPAIR_CYCLES=2' "$TESTDIR/.simpleloop/arm_log"
}

# =====================================================================
# 2. The run baseline
# =====================================================================

@test "the run baseline is recorded on the first tick and never rewritten" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    base_sha=$(git -C "$TESTDIR" rev-parse HEAD)
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    grep -qx "BASE_SHA=$base_sha" "$TESTDIR/.simpleloop/run_start"
    grep -qx "ARM=B" "$TESTDIR/.simpleloop/run_start"
    grep -qE '^HARNESS_COMMIT=[0-9a-f]{40}$' "$TESTDIR/.simpleloop/run_start"
    before=$(md5sum "$TESTDIR/.simpleloop/run_start" | cut -d' ' -f1)

    # The loop commits; BASE_SHA moves. The BASELINE must not.
    printf 'int main(void) { return 0; /* v2 */ }\n' > "$TESTDIR/main.c"
    git -C "$TESTDIR" commit -qam second --no-verify
    _handoff READY
    run "$ORCHESTRATOR"
    [ "$(md5sum "$TESTDIR/.simpleloop/run_start" | cut -d' ' -f1)" = "$before" ]
    [ "$(git -C "$TESTDIR" rev-parse HEAD)" != "$base_sha" ]
}

# =====================================================================
# 3. The evidence packet
# =====================================================================

@test "an arm B packet carries spec, identity, diff, gate, review and state" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/b"
    [ "$status" -eq 0 ]
    for f in INDEX.md SPEC.md candidate.diff gate_result state run_start \
             review_state arm_log usage.jsonl review/gate.out review/packet.md; do
        [ -e "$OUTROOT/b/$f" ] || { echo "missing $f"; return 1; }
    done
    diff -q "$OUTROOT/b/SPEC.md" "$TESTDIR/WORKPLAN.md"
    grep -qE '^BASE_SHA +=' "$OUTROOT/b/INDEX.md"
    grep -qE '^FINAL_CANDIDATE_ID +=' "$OUTROOT/b/INDEX.md"
    grep -qE '^HARNESS_COMMIT +=' "$OUTROOT/b/INDEX.md"
    grep -qF 'ARM(S) SEEN          = ARM=B' "$OUTROOT/b/INDEX.md"
    grep -qF 'Verdict APPROVE' "$OUTROOT/b/INDEX.md"
    grep -qF 'ISOLATED ADVERSARIAL VERIFIER' "$OUTROOT/b/INDEX.md"
    grep -qF '12 passed, 0 failed' "$OUTROOT/b/review/gate.out"
    grep -qE 'ELAPSED   = [0-9]+h [0-9]{2}m [0-9]{2}s' "$OUTROOT/b/INDEX.md"
}

@test "the evidence diff is measured the way the runner measures it" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _handoff READY
    # A real change, so the diff is not trivially empty on both sides.
    _stub "printf 'int main(void) { return 0; /* built */ }\\n' > $TESTDIR/main.c; printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "REVIEW_REQUEST: Task 1"
    run "$ORCHESTRATOR"
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/d"
    [ "$status" -eq 0 ]
    [ -s "$OUTROOT/d/candidate.diff" ]
    grep -qF 'built' "$OUTROOT/d/candidate.diff"
    # Two implementations of one measurement is two chances to measure it
    # differently. Same base, same candidate, so they must agree byte for byte.
    diff -q "$OUTROOT/d/candidate.diff" "$REVIEW/candidate.diff"
    # And the builder's narrative is in neither, because both filter the base.
    ! grep -qF 'builder narrative' "$OUTROOT/d/candidate.diff"
}

@test "an arm A packet is complete and says plainly that no review happened" {
    export SIMPLELOOP_ARM=A
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE — cited"
    run "$ORCHESTRATOR"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/a"
    [ "$status" -eq 0 ]
    grep -qF 'ARM(S) SEEN          = ARM=A' "$OUTROOT/a/INDEX.md"
    # The verdict word is identical in both arms. What differs is WHO said it,
    # and that difference is the experiment - so the packet has to name it.
    grep -qF 'CONTINUITY SUPERVISOR' "$OUTROOT/a/INDEX.md"
    grep -qi 'NOT independent' "$OUTROOT/a/INDEX.md"
    ! grep -qF 'ISOLATED ADVERSARIAL VERIFIER' "$OUTROOT/a/INDEX.md"
    # Everything that does not depend on a verifier is still there.
    [ -s "$OUTROOT/a/SPEC.md" ]
    [ -s "$OUTROOT/a/gate_result" ]
    [ -s "$OUTROOT/a/state" ]
    grep -qE '^BASE_SHA +=' "$OUTROOT/a/INDEX.md"
}

@test "usage figures are attributed to THIS project, never folded across runs" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    # A record from a different project lands in the same usage dir.
    echo '{"ts":"x","project":"some-other-arm","mode":"coding-agent","input_tokens":999999,"cache_creation_input_tokens":0,"cache_read_input_tokens":0,"output_tokens":999999,"total_cost_usd":9.99}' \
        >> "$TESTDIR/usage/$(date +%Y-%m-%d).jsonl"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/u"
    [ "$status" -eq 0 ]
    grep -qE "project '$(basename "$TESTDIR")': [0-9]+ invocation records" "$OUTROOT/u/INDEX.md"
    grep -qF 'belong to other' "$OUTROOT/u/INDEX.md"
    ! grep -qF '1,999,998' "$OUTROOT/u/INDEX.md"
    # The raw records are still shipped verbatim; only the SUMMARY excludes them.
    grep -qF 'some-other-arm' "$OUTROOT/u/usage.jsonl"
}

@test "a specification that changed mid-run is flagged, not averaged over" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    printf -- '- [ ] Task 1: build a DIFFERENT thing.\n' > "$TESTDIR/WORKPLAN.md"
    _handoff READY
    run "$ORCHESTRATOR"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/s"
    grep -qi 'specification CHANGED during this run' "$OUTROOT/s/INDEX.md"
}

@test "an arm that changed mid-run is flagged in the packet" {
    _pass_gate
    SIMPLELOOP_ARM=A _handoff READY
    _stub "true" "working"
    SIMPLELOOP_ARM=A run "$ORCHESTRATOR"
    _handoff READY
    SIMPLELOOP_ARM=B run "$ORCHESTRATOR"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/m"
    grep -qi 'More than one arm appears' "$OUTROOT/m/INDEX.md"
}

@test "an unresolvable base identity reports the diff UNAVAILABLE, never empty" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    sed -i 's/^BASE_SHA=.*/BASE_SHA=/' "$TESTDIR/.simpleloop/run_start"

    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/x"
    [ "$status" -eq 0 ]
    grep -qi 'UNAVAILABLE' "$OUTROOT/x/INDEX.md"
    grep -qi 'gap in the evidence, not an empty diff' "$OUTROOT/x/INDEX.md"
}

@test "the evidence script refuses a project the loop never ran in" {
    run "$EVIDENCE" --project "$STUBDIR" --out "$OUTROOT/none"
    [ "$status" -eq 2 ]
    [[ "$output" == *"no .simpleloop/"* ]]
}

@test "the packet labels the builder narrative as an account, not evidence" {
    export SIMPLELOOP_ARM=B
    _pass_gate
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    run "$EVIDENCE" --project "$TESTDIR" --out "$OUTROOT/n"
    grep -qF 'builder narrative' "$OUTROOT/n/narrative/context.md"
    grep -qi 'is not evidence\|not a measurement' "$OUTROOT/n/INDEX.md"
}
