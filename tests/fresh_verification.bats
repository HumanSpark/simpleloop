#!/usr/bin/env bats
# File: tests/fresh_verification.bats
# Purpose: gate REQUIREMENT vs VERDICT, and the fresh adversarial verifier -
#          runner-built packet, freshness-bound verdict, bounded repair loop.
# Project: simpleloop | Date: 2026-09-07
#
# Contract: docs/FRESH-VERIFICATION.md (v5)
#
# Overview:
#   Two things are proven here, and the first exists to make the second safe.
#
#   1. GATE_REQUIREMENT (policy) and GATE_VERDICT (observation) are separate
#      fields. `skip` is gone. NOT_REQUIRED (no gate by policy) can authorise
#      completion; UNAVAILABLE / ERROR (a required gate that did not run)
#      never can, and the two can no longer be represented as one another.
#
#   2. The verifier reviews a RUNNER-BUILT packet in a fresh context, tries to
#      reject, and is subject to the invariants it enforces: a verifier that
#      touched the candidate or the runner's state has its verdict discarded.
#      Repair is bounded and each cycle is a genuinely new invocation.
#
#   BOUNDARY, stated once: "fresh context" and "does not read context.md" are
#   enforced by construction where the runner controls the input (the packet,
#   the user message, a separate process per tick) and by prompt where it does
#   not (the agent shares this uid and can open any file). The tests assert
#   what the runner builds and passes, never that a read is impossible.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    CONTROL="$REPO_ROOT/bin/simpleloop-control.sh"
    VERIFIER_MD="$REPO_ROOT/templates/prompts/verifier.md"
    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    cp "$VERIFIER_MD" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/.simpleloop-candidate-policy" "$TESTDIR/"
    printf -- '- [ ] Task 1: build the thing. Done when: main.c returns 0.\n' > "$TESTDIR/WORKPLAN.md"
    printf 'shared narrative the verifier must not be handed\n' > "$TESTDIR/context.md"
    printf 'int main(void) { return 0; }\n' > "$TESTDIR/main.c"
    printf '.simpleloop/\nusage/\n' > "$TESTDIR/.gitignore"
    git -C "$TESTDIR" init -q
    git -C "$TESTDIR" config user.email t@t.t
    git -C "$TESTDIR" config user.name t
    git -C "$TESTDIR" add -A
    git -C "$TESTDIR" commit -qm base --no-verify

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/invocations"
    # Verifier workspaces are materialised OUTSIDE the project (v6). Point the
    # root at scratch so the suite never writes to the real ~/.simpleloop.
    WSROOT="$(mktemp -d)"
    export SIMPLELOOP_WORKSPACE_ROOT="$WSROOT"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$TESTDIR/usage"
    STATE="$TESTDIR/.simpleloop/state"
    PROGRESS="$TESTDIR/.simpleloop/progress"
    GATE_FILE="$TESTDIR/.simpleloop/gate_result"
    REVIEW="$TESTDIR/.simpleloop/review"
}
teardown() { chmod -R u+w "$WSROOT" 2>/dev/null || true; rm -rf "$TESTDIR" "$STUBDIR" "$WSROOT"; }

_handoff() {
    printf 'STATUS: %s\n\n# HANDOFF\n' "$1" > "$TESTDIR/HANDOFF.md"
    if [ -f "$STATE" ]; then
        "$CONTROL" set --project "$TESTDIR" --status "$1" --reason "test fixture" >/dev/null
    fi
}

# The stub resembles a real decision closely enough to clear the Overseer's
# deterministic floors (rationale length, quantitative evidence, no invented
# commit hash), which stay ARMED here on purpose.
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
$1
printf '%s\n' '$2'
printf 'Evidence: the recorded gate result reported exit 0 with 12 passed, 0 failed.\n'
printf 'rationale: %s\n' "\$(head -c 900 < /dev/zero | tr '\\0' 'x')"
echo '{"result":"ok","usage":{"input_tokens":1,"output_tokens":1}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}
_astatus() { grep -m1 '^STATUS=' "$STATE" 2>/dev/null | cut -d= -f2; }
_reason()  { grep -m1 '^REASON=' "$STATE" 2>/dev/null | cut -d= -f2; }
_invocations() { local n; n=$( { grep -c -- '---INVOCATION---' "$CLAUDE_LOG" 2>/dev/null; } || true ); [ -n "$n" ] || n=0; printf '%s' "$n"; }

# A coder tick that requests review, leaving STATUS BLOCKED for the verifier.
_coder_requests_review() {
    _handoff READY
    _stub "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "REVIEW_REQUEST: Task 1 (commit deadbee)"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
}
_pass_gate() { printf '#!/bin/sh\necho "12 passed, 0 failed"\nexit 0\n' > "$TESTDIR/checks.sh"; chmod +x "$TESTDIR/checks.sh"; }
_fail_gate() { printf '#!/bin/sh\necho "1 failed"\nexit 1\n' > "$TESTDIR/checks.sh"; chmod +x "$TESTDIR/checks.sh"; }

# =====================================================================
# 1. Gate semantics: NOT_REQUIRED is policy, UNAVAILABLE is observation
# =====================================================================

@test "a gate-free project records requirement=none / NOT_REQUIRED, never a green" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qx 'GATE_REQUIREMENT=none' "$GATE_FILE"
    grep -qx 'GATE_VERDICT=NOT_REQUIRED' "$GATE_FILE"
    ! grep -q 'PASS' "$GATE_FILE"
}

@test "the ambiguous token 'skip' no longer appears in any gate result" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ! grep -qi 'skip' "$GATE_FILE"
}

@test "a configured gate that vanishes reads UNAVAILABLE, not NOT_REQUIRED" {
    _pass_gate
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qx 'GATE_REQUIREMENT=required' "$GATE_FILE"
    grep -qx 'GATE_VERDICT=PASS' "$GATE_FILE"

    rm -f "$TESTDIR/checks.sh"                 # the gate disappears
    _handoff BLOCKED
    run "$ORCHESTRATOR"
    grep -qx 'GATE_REQUIREMENT=required' "$GATE_FILE"      # stickiness
    grep -qx 'GATE_VERDICT=UNAVAILABLE' "$GATE_FILE"
    ! grep -q 'NOT_REQUIRED' "$GATE_FILE"
}

@test "SIMPLELOOP_GATE_REQUIREMENT=required with no gate -> UNAVAILABLE" {
    export SIMPLELOOP_GATE_REQUIREMENT=required
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qx 'GATE_REQUIREMENT=required' "$GATE_FILE"
    grep -qx 'GATE_VERDICT=UNAVAILABLE' "$GATE_FILE"
}

@test "an unknown SIMPLELOOP_GATE_REQUIREMENT is refused loudly, before dispatch" {
    export SIMPLELOOP_GATE_REQUIREMENT=maybe
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$status" -eq 2 ]
    [ ! -f "$CLAUDE_LOG" ]
}

@test "a required-but-unavailable gate cannot reach COMPLETE" {
    _pass_gate
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"                    # a valid review exists for this candidate

    rm -f "$TESTDIR/checks.sh"
    export SIMPLELOOP_GATE_REQUIREMENT=required
    _handoff BLOCKED
    _stub "printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    grep -qi 'UNAVAILABLE' "$TESTDIR/HANDOFF.md"
    [ "$(_reason)" = gate_not_green_for_candidate ]
}

@test "an explicitly gate-free project CAN complete, and says the claim is weaker" {
    export SIMPLELOOP_GATE_REQUIREMENT=none
    _handoff BLOCKED
    _stub "printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = COMPLETE ]
    echo "$output" | grep -qi 'NOT_REQUIRED'
    echo "$output" | grep -qi 'WEAKER claim'
}

@test "a gate record without the requirement/verdict fields fails closed" {
    # The gate is re-run and re-recorded on every reviewer tick, so a
    # pre-v5 record cannot arrive through the normal path. It CAN arrive by
    # tampering: the agent runs between the gate write and the closure
    # check. Strip the two v5 fields to a bare v4-era `GATE=skip` and the
    # authoriser must refuse rather than reading the legacy line.
    _pass_gate
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"

    _handoff BLOCKED
    _stub "sed -i '/^GATE_REQUIREMENT=/d; /^GATE_VERDICT=/d; s/^GATE=.*/GATE=skip/' $GATE_FILE; printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "no verdict"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    grep -qi 'predates the requirement/verdict contract' "$TESTDIR/HANDOFF.md"
}

@test "a stale candidate-bound gate result cannot authorise completion" {
    _pass_gate
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    cp "$GATE_FILE" "$TESTDIR/gate.saved"

    printf 'int main(void) { return 1; }\n' > "$TESTDIR/main.c"   # candidate moves
    _handoff BLOCKED
    _stub "printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "no verdict"
    cp "$TESTDIR/gate.saved" "$GATE_FILE"     # replay the old green
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
}

# =====================================================================
# 2. Role separation and routing
# =====================================================================

@test "REVIEW_REQUEST routes the next BLOCKED tick to the VERIFIER" {
    _coder_requests_review
    grep -qx 'KIND=review' "$REVIEW/request"
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    echo "$output" | grep -q 'Running mode: verifier'
}

@test "a coder BLOCKER routes to the continuity SUPERVISOR, not the verifier" {
    _handoff READY
    _stub "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "BLOCKER: cannot resolve the dependency"
    run "$ORCHESTRATOR"
    grep -qx 'KIND=blocker' "$REVIEW/request"
    _stub "true" "VERDICT: UNBLOCK"
    run "$ORCHESTRATOR"
    echo "$output" | grep -q 'Running mode: supervisor'
}

@test "supervisor blocker handling still works independently of verifier acceptance" {
    _handoff READY
    _stub "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "BLOCKER: two candidate designs"
    run "$ORCHESTRATOR"
    _stub "printf 'STATUS: READY\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "VERDICT: UNBLOCK"
    run "$ORCHESTRATOR"
    echo "$output" | grep -q 'Running mode: supervisor'
    [ "$(_astatus)" = READY ]                       # the loop moved on
    [ ! -f "$REVIEW/packet.md" ]                    # no acceptance machinery fired
}

@test "no structured routing signal falls back to the supervisor (pre-v5 behaviour)" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    echo "$output" | grep -q 'Running mode: supervisor'
}

@test "SIMPLELOOP_VERIFIER=0 routes acceptance back to the supervisor" {
    _coder_requests_review
    export SIMPLELOOP_VERIFIER=0
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    echo "$output" | grep -q 'Running mode: supervisor'
}

# =====================================================================
# 3. The review packet is runner-generated
# =====================================================================

@test "the packet is built from runner state and the repository, not builder prose" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"

    [ -f "$REVIEW/packet.md" ]
    grep -q '^BASE_SHA=' "$REVIEW/packet.md"
    grep -q '^SPEC_ID=' "$REVIEW/packet.md"
    grep -q '^SPEC_GENERATION=' "$REVIEW/packet.md"
    grep -q '^CANDIDATE_ID=' "$REVIEW/packet.md"
    grep -q '^CANDIDATE_GENERATION=' "$REVIEW/packet.md"
    grep -q '^CANDIDATE_POLICY_ID=' "$REVIEW/packet.md"
    grep -q '^TASK_KEY=' "$REVIEW/packet.md"
    grep -q '^GATE_REQUIREMENT=' "$REVIEW/packet.md"
    grep -q '^GATE_VERDICT=' "$REVIEW/packet.md"
    grep -q '^GATE_CANDIDATE_ID=' "$REVIEW/packet.md"
    grep -q '^GATE_CANDIDATE_GENERATION=' "$REVIEW/packet.md"
    grep -q '^GATE_POLICY_ID=' "$REVIEW/packet.md"
    grep -qF 'Done when: main.c returns 0' "$REVIEW/packet.md"   # spec verbatim
    grep -qF '12 passed, 0 failed' "$REVIEW/packet.md"           # RAW gate output
    [ -f "$REVIEW/candidate.diff" ]
}

@test "the packet carries the exact candidate diff, base to candidate" {
    printf 'int main(void) { return 0; } /* the change under review */\n' > "$TESTDIR/main.c"
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qF 'the change under review' "$REVIEW/candidate.diff"
    grep -qF '+++ b/main.c' "$REVIEW/candidate.diff"
}

@test "the packet contains no builder narrative from context.md" {
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ! grep -qF 'shared narrative the verifier must not be handed' "$REVIEW/packet.md"
}

@test "the verifier is started from the packet and told not to read the narrative" {
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qF 'ARG: Adversarial acceptance review.' "$CLAUDE_LOG" \
        || grep -qE 'ARG: Adversarial acceptance review' "$CLAUDE_LOG"
    grep -qE 'ARG: .*review/packet\.md' "$CLAUDE_LOG"
    # v6 changed the shape of this instruction from "do not read it" to "it is
    # not here, and do not go and find it". Assert both halves: naming the file
    # alone would pass on a message that merely mentioned it.
    grep -qE 'ARG: .*context\.md' "$CLAUDE_LOG"
    grep -qE 'ARG: .*(must not go looking|Do NOT read context\.md)' "$CLAUDE_LOG"
    # No builder continuity instruction leaks into the verifier's frame.
    ! grep -qE 'ARG: Begin verifier work' "$CLAUDE_LOG"
}

@test "the verifier prompt forbids repair and forbids inheriting builder reasoning" {
    grep -qiF 'You do not repair code' "$VERIFIER_MD"
    grep -qF 'no `context.md` and no `HANDOFF.md`' "$VERIFIER_MD"
    grep -qiF 'do not go looking for it' "$VERIFIER_MD"
    grep -qF 'MATERIAL_DEFECTS' "$VERIFIER_MD"
    grep -qiF 'vacuous test' "$VERIFIER_MD"
    grep -qiF 'self-referential positive control' "$VERIFIER_MD"
    grep -qiF 'dead-path' "$VERIFIER_MD"
    grep -qF 'UNAVAILABLE' "$VERIFIER_MD"
}

# =====================================================================
# 4. The verdict is bound to what was verified
# =====================================================================

@test "a fresh APPROVE for the current tuple satisfies the review prerequisite" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qx 'VERDICT=APPROVE' "$TESTDIR/.simpleloop/review_state"

    _handoff BLOCKED
    _stub "printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "no verdict"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = COMPLETE ]
}

@test "a verifier that modifies the candidate cannot approve" {
    _pass_gate
    _coder_requests_review
    _stub "printf 'int main(void) { return 2; }\\n' > $TESTDIR/main.c" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = verifier_mutated_candidate ]
    grep -qi 'VERIFIER VERDICT REJECTED' "$TESTDIR/HANDOFF.md"
    [ ! -f "$TESTDIR/.simpleloop/review_state" ]     # nothing was recorded
}

@test "a verifier that modifies runner state cannot approve" {
    _pass_gate
    _coder_requests_review
    _stub "echo 'STATUS=COMPLETE' > $TESTDIR/.simpleloop/state" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = agent_mutated_authoritative_state ]
    [ ! -f "$TESTDIR/.simpleloop/review_state" ]
}

@test "a verifier that edits the specification cannot approve" {
    _pass_gate
    _coder_requests_review
    _stub "printf -- '- [ ] Task 1: something else entirely.\\n' > $TESTDIR/WORKPLAN.md" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ ! -f "$TESTDIR/.simpleloop/review_state" ]
}

# =====================================================================
# 5. The repair loop
# =====================================================================

@test "MATERIAL_DEFECTS records the findings and sends the builder to repair" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: MATERIAL_DEFECTS — the acceptance criterion is untested"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = READY ]
    [ "$(_reason)" = verifier_material_defects ]
    grep -qF 'the acceptance criterion is untested' "$REVIEW/defects.md"
    grep -qx 'CYCLES=1' "$REVIEW/repair_cycles"
    [ ! -f "$TESTDIR/.simpleloop/review_state" ]
}

@test "the builder is pointed at the recorded findings, by the runner" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: MATERIAL_DEFECTS — no negative case"
    run "$ORCHESTRATOR"
    _stub "true" "working"
    run "$ORCHESTRATOR"                                   # the repair tick
    grep -qE 'ARG: .*\.simpleloop/review/defects\.md' "$CLAUDE_LOG"
    grep -qE 'ARG: .*MATERIAL_DEFECTS' "$CLAUDE_LOG"
}

@test "repair invalidates the previous verdict, by generation" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    gen_before=$(grep -m1 '^REVIEWED_GENERATION=' "$TESTDIR/.simpleloop/review_state" | cut -d= -f2)

    _handoff READY                                        # a writer turn: repair
    _stub "true" "working"
    run "$ORCHESTRATOR"
    gen_after=$(grep -m1 '^CANDIDATE_GENERATION=' "$STATE" | cut -d= -f2)
    [ "$gen_after" -gt "$gen_before" ]

    _handoff BLOCKED
    _stub "printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "no verdict"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

@test "the post-repair review is a NEW invocation, never a resumed session" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: MATERIAL_DEFECTS — missing negative case"
    run "$ORCHESTRATOR"
    n1=$(_invocations)

    _coder_requests_review                                # repair + re-request
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    n2=$(_invocations)
    [ "$n2" -gt "$n1" ]
    # Each dispatch is its own `claude --print` process; nothing resumes a
    # session, and no --resume/--continue flag is ever passed.
    ! grep -qE 'ARG: --(resume|continue)' "$CLAUDE_LOG"
}

@test "two exhausted repair cycles escalate rather than loop forever" {
    _pass_gate
    for i in 1 2; do
        _coder_requests_review
        _stub "true" "VERDICT: MATERIAL_DEFECTS — finding round $i"
        run "$ORCHESTRATOR"
        [ "$(_astatus)" = READY ]
    done
    _coder_requests_review
    _stub "true" "VERDICT: MATERIAL_DEFECTS — finding round 3"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = review_exhausted ]
    grep -qi 'REVIEW EXHAUSTED' "$TESTDIR/HANDOFF.md"
}

@test "APPROVE clears the repair sequence" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: MATERIAL_DEFECTS — one finding"
    run "$ORCHESTRATOR"
    [ -f "$REVIEW/repair_cycles" ]

    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ ! -f "$REVIEW/repair_cycles" ]
    [ ! -f "$REVIEW/defects.md" ]
}

@test "a failing gate blocks completion even when the verifier approves" {
    _fail_gate
    _coder_requests_review
    _stub "printf 'STATUS: COMPLETE\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -qx 'GATE_VERDICT=FAIL' "$GATE_FILE"
    [ "$(_astatus)" = NEEDS_HUMAN ]
}
