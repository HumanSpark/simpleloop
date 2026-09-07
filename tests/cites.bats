#!/usr/bin/env bats
# File: tests/cites.bats
# Purpose: Verify cross-tracker citation rot detection (spec Decision 20).
# Project: simpleloop | Date: 2026-05-10
#
# Eight tests:
#   (a) WORKPLAN with no Cites: lines -> silent skip, marker created
#   (b) Cites: missing-file -> rot detected, STATUS=NEEDS_HUMAN
#   (c) Cites: file-archived (^> **ARCHIVED YYYY-MM-DD in first 20 lines)
#       -> rot detected
#   (d) Cites: task-id-missing -> rot detected
#   (e) Cites: task-already-closed (line matches ^- \[x\].*\b<tid>\b)
#       -> rot detected
#   (f) Cites: live tracker, live [ ] task with task-id present -> no rot
#   (g) marker behaviour: written once, skipped on tick 2,
#       SIMPLELOOP_FORCE_CITES=1 re-runs
#   (h) periodic cadence: SIMPLELOOP_CITES_EVERY=N fires every Nth tick
#       post-marker; SIMPLELOOP_CITES_EVERY=0 disables periodic
#
# Pattern mirrors tests/sweep.bats: stub-claude on PATH so we can verify
# whether dispatch occurred.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/claude-invocations"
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
echo "MOCK-CLAUDE called" >> "$CLAUDE_LOG"
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

current_status() {
    grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'
}

@test "(cites) WORKPLAN with no Cites: lines -> silent skip, marker created" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: do something. Done when: green.
- [ ] Task 2: do another. Done when: green.
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"
}

@test "(cites) Cites: pointing at non-existent file -> missing-file rot" {
    cat > "$TESTDIR/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: /tmp/this-file-definitely-does-not-exist-d20-test
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]
    [ ! -f "$CLAUDE_LOG" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'Task 30' "$TESTDIR/HANDOFF.md"
    grep -qF 'missing-file' "$TESTDIR/HANDOFF.md"
}

@test "(cites) Cites: file with ARCHIVED header -> file-archived rot" {
    ARCHIVED_FILE="$TESTDIR/fake_archived_plan.md"
    cat > "$ARCHIVED_FILE" <<'EOF'
> **ARCHIVED 2026-05-10.** This was WORKPLAN.md at the repo root from
> 2026-04-22 through 2026-05-10. Stage 1 + the first half of Stage 2b
> shipped; remaining work was superseded by downstream pivots.

# WORKPLAN - Fill-blank Component System

- [ ] Task 18i: Refresh the fixture book.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $ARCHIVED_FILE#18i
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'file-archived' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}

@test "(cites) Cites: file live but task-id absent -> task-id-missing rot" {
    LIVE_FILE="$TESTDIR/fake_live_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 5: build the report.
- [ ] Task 6: ship the report.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $LIVE_FILE#999
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'task-id-missing' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}

@test "(cites) Cites: task already [x] -> task-already-closed rot" {
    LIVE_FILE="$TESTDIR/fake_closed_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [x] Task 19: FillBlankGate. Shipped 2026-04-30.
- [ ] Task 20: next thing.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $LIVE_FILE#19
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'task-already-closed' "$TESTDIR/HANDOFF.md"
    [ ! -f "$CLAUDE_LOG" ]
}

@test "(cites) Cites: live tracker, live [ ] task with id present -> no rot" {
    LIVE_FILE="$TESTDIR/fake_healthy_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 19: FillBlankGate.
  Done when: gate fires.
- [ ] Task 20: next thing.
EOF

    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Done when: ticks 1+2 healthy.
  Cites: $LIVE_FILE#19
EOF
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "READY" ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]
    [ -f "$CLAUDE_LOG" ]
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"
}

@test "(cites) marker prevents re-run on tick 2; SIMPLELOOP_FORCE_CITES=1 re-runs" {
    LIVE_FILE="$TESTDIR/fake_healthy_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 19: FillBlankGate.
EOF
    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Cites: $LIVE_FILE#19
EOF
    SIMPLELOOP_CITES_EVERY=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$TESTDIR/.simpleloop/cites_checked_once" ]

    # Tick 2: archive the cited file. Without force, the cites check must NOT
    # fire (marker present, periodic disabled), so STATUS stays READY.
    cat > "$LIVE_FILE" <<'EOF'
> **ARCHIVED 2026-05-15.** Whole file is now archived.

# WORKPLAN

- [ ] Task 19: FillBlankGate.
EOF
    rm -f "$CLAUDE_LOG"
    SIMPLELOOP_CITES_EVERY=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "READY" ]
    [ -f "$CLAUDE_LOG" ]
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"

    # Tick 3: same archived state, but SIMPLELOOP_FORCE_CITES=1 -> rot detected.
    rm -f "$CLAUDE_LOG"
    SIMPLELOOP_CITES_EVERY=0 SIMPLELOOP_FORCE_CITES=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    [ ! -f "$CLAUDE_LOG" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    grep -qF 'file-archived' "$TESTDIR/HANDOFF.md"
}

@test "(cites) periodic: SIMPLELOOP_CITES_EVERY=N fires every Nth post-marker; N=0 disables" {
    LIVE_FILE="$TESTDIR/fake_healthy_plan.md"
    cat > "$LIVE_FILE" <<'EOF'
# WORKPLAN

- [ ] Task 19: FillBlankGate.
EOF
    cat > "$TESTDIR/WORKPLAN.md" <<EOF
# WORKPLAN

- [ ] Task 30: re-deploy on sparkforge.
  Cites: $LIVE_FILE#19
EOF
    mkdir -p "$TESTDIR/.simpleloop"
    touch "$TESTDIR/.simpleloop/cites_checked_once"

    # Archive the cited file so the firing tick will detect rot.
    cat > "$LIVE_FILE" <<'EOF'
> **ARCHIVED 2026-05-15.** Archived for the test.

# WORKPLAN
EOF

    # Tick 1 (counter goes 0 -> 1, no fire).
    SIMPLELOOP_CITES_EVERY=3 run "$ORCHESTRATOR"
    [ "$(current_status)" = "READY" ]
    [ "$(cat "$TESTDIR/.simpleloop/cites_check_count")" = "1" ]

    # Tick 2 (counter 1 -> 2, no fire).
    SIMPLELOOP_CITES_EVERY=3 run "$ORCHESTRATOR"
    [ "$(current_status)" = "READY" ]
    [ "$(cat "$TESTDIR/.simpleloop/cites_check_count")" = "2" ]

    # Tick 3 (counter 2 -> 3, fires + resets to 0).
    SIMPLELOOP_CITES_EVERY=3 run "$ORCHESTRATOR"
    [ "$(current_status)" = "NEEDS_HUMAN" ]
    grep -q '## Cross-tracker citation rot detected' "$TESTDIR/HANDOFF.md"
    [ "$(cat "$TESTDIR/.simpleloop/cites_check_count")" = "0" ]

    # Reset for next sub-scenario: human resets STATUS, removes drift section.
    cp "$REPO_ROOT/tests/fixtures/handoff_ready.md" "$TESTDIR/HANDOFF.md"
    # Contract v4: HANDOFF is narrative. Clearing authoritative state lets the
    # runner re-seed from this fixture, which is how a test changes status.
    rm -f "$TESTDIR/.simpleloop/state"

    # SIMPLELOOP_CITES_EVERY=0 disables periodic; 5 ticks, no fire.
    rm -f "$TESTDIR/.simpleloop/cites_check_count"
    for i in $(seq 1 5); do
        SIMPLELOOP_CITES_EVERY=0 run "$ORCHESTRATOR"
        [ "$(current_status)" = "READY" ]
    done
    ! grep -q '## Cross-tracker citation rot' "$TESTDIR/HANDOFF.md"
    [ ! -f "$TESTDIR/.simpleloop/cites_check_count" ]
}
