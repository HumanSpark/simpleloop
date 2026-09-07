#!/usr/bin/env bats
# File: tests/agent_text_envelope.bats
# Purpose: The agent's TEXT is read from the JSON envelope, not the envelope.
# Project: simpleloop | Date: 2026-09-07
#
# Overview:
#   Found in production on 2026-09-07, invisible to 389 passing tests.
#
#   `claude --output-format json` returns ONE line. The agent's whole reply is
#   inside "result":"...", with newlines as the two characters \ and n. Every
#   extractor anchored on ^ therefore matched in the test stubs - which printed
#   real lines before a small JSON blob - and could NEVER match in production:
#
#     ^REVIEW_REQUEST:  -> the verifier was never dispatched; arm B of an A/B
#                          experiment silently ran arm A's topology
#     ^COMPLETED_TASK:  -> no task could ever be closed
#     ^BLOCKER:         -> blocker routing never fired
#
#   And the envelope carries "session_id" and "uuid", whose hex matched the
#   Overseer's commit-hash pattern, so every supervisor tick was a confabulation
#   false positive and halted the loop as `severe`.
#
#   THE FIXTURE WAS NOT THE ARTEFACT. That is the whole lesson, so the stub
#   here is shaped like the real thing: one line, escaped newlines, a session_id
#   and a uuid. Anything asserting on agent output must use THIS shape.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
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
    WSROOT="$(mktemp -d)"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$TESTDIR/usage"
    export SIMPLELOOP_WORKSPACE_ROOT="$WSROOT"
    STATE="$TESTDIR/.simpleloop/state"
    REVIEW="$TESTDIR/.simpleloop/review"
    printf '#!/bin/sh\necho "12 passed, 0 failed"\nexit 0\n' > "$TESTDIR/checks.sh"
    chmod +x "$TESTDIR/checks.sh"
}
teardown() {
    chmod -R u+w "$WSROOT" 2>/dev/null || true
    rm -rf "$TESTDIR" "$STUBDIR" "$WSROOT"
}

_handoff() {
    printf 'STATUS: %s\n\n# HANDOFF\n' "$1" > "$TESTDIR/HANDOFF.md"
    [ -f "$STATE" ] && "$CONTROL" set --project "$TESTDIR" --status "$1" --reason fixture >/dev/null || true
}

# A stub shaped like real `claude --output-format json`: ONE line, the reply
# inside "result" with \n escapes, plus the session_id and uuid whose hex broke
# the Overseer. $1 = side effect, $2 = the agent's reply text.
_stub_real() {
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
$1
printf '{"session_id":"c929fbca-ab25-449d-82ab-df76795220be","result":"%s","usage":{"input_tokens":10,"cache_creation_input_tokens":65715,"cache_read_input_tokens":328274,"output_tokens":2484},"total_cost_usd":0.88,"permission_denials":[],"uuid":"c59ad8b9-61d7-46ca-956d-b0f3e5745cc9","type":"result"}\n' '$2'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}
_astatus() { grep -m1 '^STATUS=' "$STATE" 2>/dev/null | cut -d= -f2; }
_reason()  { grep -m1 '^REASON=' "$STATE" 2>/dev/null | cut -d= -f2; }

# The reply text as one JSON string value: real newlines are \n, and the
# rationale is long enough to clear the Overseer's byte floor.
_reply() { printf '%s\\n\\nEvidence: the recorded gate result reported exit 0 with 12 passed, 0 failed.\\nrationale: %s' "$1" "$(head -c 900 < /dev/zero | tr '\0' 'x')"; }

@test "REVIEW_REQUEST inside the JSON envelope routes to the VERIFIER" {
    _handoff READY
    _stub_real "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "$(_reply 'REVIEW_REQUEST: Task 1 (commit deadbee)')"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'KIND=review' "$REVIEW/request"

    _stub_real "true" "$(_reply 'VERDICT: APPROVE')"
    run "$ORCHESTRATOR"
    grep -qi 'Running mode: verifier' "$TESTDIR"/.simpleloop/log/*.log
}

@test "BLOCKER inside the JSON envelope routes to the SUPERVISOR" {
    _handoff READY
    _stub_real "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "$(_reply 'BLOCKER: which option?')"
    run "$ORCHESTRATOR"
    grep -qx 'KIND=blocker' "$REVIEW/request"
}

@test "COMPLETED_TASK inside the JSON envelope closes the task" {
    _handoff READY
    _stub_real "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "$(_reply 'REVIEW_REQUEST: Task 1 (commit deadbee)')"
    run "$ORCHESTRATOR"
    _stub_real "true" "$(_reply 'VERDICT: APPROVE')"
    run "$ORCHESTRATOR"
    _handoff BLOCKED
    _stub_real "true" "$(_reply 'VERDICT: APPROVE\nCOMPLETED_TASK: Task 1: build the thing. Done when: main.c returns 0.')"
    run "$ORCHESTRATOR"
    grep -q '^DONE=' "$TESTDIR/.simpleloop/progress"
}

@test "envelope session_id and uuid are NOT read as cited commit hashes" {
    # The exact production failure: five hex tokens in the envelope, none in the
    # agent's text, every supervisor tick halted as a confabulation.
    _handoff READY
    _stub_real "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "$(_reply 'BLOCKER: need a decision')"
    run "$ORCHESTRATOR"
    _stub_real "true" "$(_reply 'VERDICT: APPROVE — gate exit 0, 12 passed')"
    run "$ORCHESTRATOR"
    AUDIT="$TESTDIR/.simpleloop/overseer/audit.log"
    [ -f "$AUDIT" ]
    ! grep -q 'FLAG=confabulation' "$AUDIT"
    ! grep -qx 'CITED_HASHES_RESOLVABLE=no' "$AUDIT"
    [ "$(_astatus)" != NEEDS_HUMAN ] || [ "$(_reason)" != overseer_severe ]
}

@test "the Overseer measures the agent's rationale, not the envelope" {
    # OV_OUT_BYTES must not be inflated by ~2KB of JSON transport, or the
    # rationale-collapse floor stops meaning anything.
    _handoff READY
    _stub_real "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "$(_reply 'BLOCKER: x')"
    run "$ORCHESTRATOR"
    _stub_real "true" "$(_reply 'VERDICT: APPROVE — gate exit 0, 12 passed')"
    run "$ORCHESTRATOR"
    BYTES=$(grep -m1 '^SUP_OUTPUT_BYTES=' "$TESTDIR/.simpleloop/overseer/audit.log" | cut -d= -f2)
    RAW=$(grep -c . "$TESTDIR"/.simpleloop/log/*.log | tail -1)
    [ "$BYTES" -lt 1400 ]      # the reply is ~1000 chars; the envelope adds ~600
    [ "$BYTES" -gt 900 ]
}

@test "a plain-text response still works (no envelope, legacy and stubs)" {
    # The fallback must be verbatim, or every existing test and any non-JSON
    # mode breaks. This is the regression guard on the guard.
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
printf 'STATUS: BLOCKED\n\n# HANDOFF\n' > $TESTDIR/HANDOFF.md
printf 'REVIEW_REQUEST: Task 1 (commit deadbee)\n'
printf 'rationale: %s\n' "\$(head -c 900 < /dev/zero | tr '\\0' 'x')"
echo '{"result":"ok","usage":{"input_tokens":1,"output_tokens":1}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    _handoff READY
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    grep -qx 'KIND=review' "$REVIEW/request"
}
