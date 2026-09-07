#!/usr/bin/env bats
# File: tests/overseer_dispatch.bats
# Purpose: Overseer dispatch + own append-only audit log
#          (v2 Stage 4 Task 11).
# Project: simpleloop | Date: 2026-05-18
#
# Spec: docs/plans/2026-05-17-simpleloop-v2-overseer-and-profiles.md
#       (Decision 1 — the Overseer writes its OWN append-only,
#       loop-immutable audit log, NOT context.md, which the audited
#       loop self-compresses; fires periodic AND on a tripped anomaly).
#
# Task 11 is the dispatch MECHANISM only. The anomaly predicate here
# is a single coarse bootstrap (supervisor output collapsed below a
# byte floor = "rationale-collapse"); Task 12 replaces it with the
# structured deterministic-check metric set against the corpus, and
# Task 16 calibrates the cadence/threshold from below. Contract:
#   - fires ONLY on supervisor ticks
#   - periodic fire every Nth supervisor tick (SIMPLELOOP_OVERSEER_EVERY)
#   - anomaly fire off-cadence when the metric trips
#   - each fire APPENDS a structured record (never rewrites)
#   - the audit log lives under .simpleloop/overseer/, NEVER context.md

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    printf 'seed context\n' > "$TESTDIR/context.md"

    STUBDIR="$(mktemp -d)"
    # A "normal-sized" supervisor result blob (well above any sane floor).
    BIGFILL=$(printf 'x%.0s' {1..2000})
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
echo '{"type":"result","result":"verdict APPROVE with detailed cited rationale $BIGFILL","usage":{"input_tokens":10,"output_tokens":20}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    # A "collapsed" supervisor result (tiny — trips the anomaly floor).
    cat > "$STUBDIR/claude_tiny" <<'EOF'
#!/usr/bin/env bash
# --- SimpleLoop v7 dispatch proposal (test stub) ---
# Derived from what this stub PRINTS, so each test's intent is unchanged.
# The search is scoped past the end marker below: this preamble mentions
# REVIEW_REQUEST and COMPLETED_TASK itself, and an unscoped grep matched its
# own source and proposed the wrong thing for every stub.
_pp=$(printf '%s\n' "$@" | grep -oE 'PROPOSAL_PATH=[^ ]+' | head -1 | cut -d= -f2-)
_pd=$(printf '%s\n' "$@" | grep -oE 'PROPOSAL_DISPATCH_ID=[^ ]+' | head -1 | cut -d= -f2-)
_pr=$(printf '%s\n' "$@" | grep -oE 'PROPOSAL_ROLE=[a-z-]+' | head -1 | cut -d= -f2-)
if [ -n "$_pp" ] && [ -n "$_pd" ] && [ -n "$_pr" ]; then
  # The marker is ASSEMBLED so this line cannot match itself. Spelling it out
  # made sed start the range here, inside the preamble, and the derivation
  # matched the preamble's own example strings.
  _pmark='PROPOSAL_PREAMBLE'"_END"
  _pbody=$(sed -n "/$_pmark/,\$p" "$0")
  _pt=noop; _pv=""
  case "$_pr" in
    coding-agent)
      if printf '%s' "$_pbody" | grep -q 'REVIEW_REQUEST'; then _pt=review_request
      elif printf '%s' "$_pbody" | grep -q 'BLOCKER:'; then _pt=blocker; fi ;;
    supervisor|verifier)
      for _c in MATERIAL_DEFECTS ESCALATE-NEEDS-HUMAN APPROVE REJECT UNBLOCK; do
        if printf '%s' "$_pbody" | grep -qE "VERDICT: *$_c"; then _pv="$_c"; _pt=verdict; break; fi
      done ;;
  esac
  {
    echo "PROPOSAL_PROTOCOL=1"
    echo "DISPATCH_ID=$_pd"
    echo "ROLE=$_pr"
    echo "TYPE=$_pt"
    echo "SUMMARY=stub proposal derived from the stub output"
    if [ -n "$_pv" ]; then echo "VERDICT=$_pv"; fi
    _pc=$(printf '%s' "$_pbody" | grep -oE 'COMPLETED_TASK: *[^"'"'"'\\]*' | head -1 | sed -E 's/COMPLETED_TASK: *//')
    if [ -n "$_pc" ]; then echo "COMPLETED_TASK=$_pc"; fi
  } > "$_pp" 2>/dev/null || true
fi
# PROPOSAL_PREAMBLE_END
echo '{"result":"ok"}'
exit 0
EOF
    chmod +x "$STUBDIR/claude_tiny"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"

    AUDIT="$TESTDIR/.simpleloop/overseer/audit.log"
}

teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

@test "periodic fire (every-1) appends one structured record to the own audit log" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$AUDIT" ]
    [ "$(grep -c '^TS=' "$AUDIT")" -eq 1 ]
    grep -q 'FIRE=periodic' "$AUDIT"
}

@test "two periodic fires APPEND (never rewrite) — two records" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(grep -c '^TS=' "$AUDIT")" -eq 2 ]
}

@test "anomaly fire OFF-cadence when supervisor output collapses below the floor" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    cp "$STUBDIR/claude_tiny" "$STUBDIR/claude"
    # huge period so periodic cannot fire; anomaly must still fire
    SIMPLELOOP_OVERSEER_EVERY=9999 SIMPLELOOP_OVERSEER_MIN_OUTPUT_BYTES=500 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$AUDIT" ]
    grep -q 'FIRE=anomaly:rationale-collapse' "$AUDIT"
}

@test "no fire when neither periodic nor anomaly trips" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_OVERSEER_EVERY=9999 SIMPLELOOP_OVERSEER_MIN_OUTPUT_BYTES=10 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$AUDIT" ]
}

@test "the audit log is under .simpleloop/overseer/ and is NEVER context.md" {
    cp "$FIXTURES/handoff_blocked.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$AUDIT" = "$TESTDIR/.simpleloop/overseer/audit.log" ]
    [ -f "$AUDIT" ]
    # context.md must be untouched by the Overseer.
    [ "$(cat "$TESTDIR/context.md")" = "seed context" ]
    ! grep -q 'FIRE=' "$TESTDIR/context.md"
}

@test "coder (READY) ticks never fire the Overseer" {
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    SIMPLELOOP_OVERSEER_EVERY=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$AUDIT" ]
}
