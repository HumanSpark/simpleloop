#!/usr/bin/env bats
# File: tests/context_truncation.bats
# Purpose: Verify size-triggered context.md truncation (spec 2026-05-11 §1).
# Project: simpleloop | Date: 2026-05-11
#
# Six tests covering:
#   (a) context.md absent     -> no-op, no archive dir created
#   (b) context.md below cap  -> no-op, no archive created
#   (c) context.md above cap  -> archive created, context.md gets pointer line
#   (d) SIMPLELOOP_CONTEXT_MAX_CHARS=0 -> truncation disabled
#   (e) bullet snap: split lands on a bullet boundary, not mid-entry
#   (f) idempotency: second tick on the now-truncated file is a no-op

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    FIXTURES="$REPO_ROOT/tests/fixtures"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    : > "$TESTDIR/WORKPLAN.md"
    cp "$FIXTURES/handoff_ready.md" "$TESTDIR/HANDOFF.md"

    STUBDIR="$(mktemp -d)"
    cat > "$STUBDIR/claude" <<'EOF'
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
exit 0
EOF
    chmod +x "$STUBDIR/claude"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

current_log() {
    ls "$TESTDIR/.simpleloop/log/"*.log | head -1
}

# Helper: generate context.md with N bullet entries of given size each.
# Each bullet is "- entry NNN: <padding>" followed by a newline.
make_bulleted_context() {
    local count="$1"
    local pad_size="${2:-200}"
    local pad
    pad=$(printf '%*s' "$pad_size" '' | tr ' ' x)
    {
        echo "# Context"
        echo ""
        echo "## Decisions made during the loop"
        echo ""
        for i in $(seq 1 "$count"); do
            echo "- entry $i: $pad"
        done
    } > "$TESTDIR/context.md"
}

@test "(truncate) context.md absent -> no archive dir, no truncation log line" {
    [ ! -f "$TESTDIR/context.md" ]
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -d "$TESTDIR/.simpleloop/context-archive" ]
    LOG=$(current_log)
    ! grep -q "Context truncated" "$LOG"
}

@test "(truncate) context.md below threshold -> no archive created" {
    make_bulleted_context 10 100   # ~10 * 120 = ~1200 bytes, well under default 40000
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -d "$TESTDIR/.simpleloop/context-archive" ]
    LOG=$(current_log)
    ! grep -q "Context truncated" "$LOG"
    grep -q "^- entry 1:" "$TESTDIR/context.md"
}

@test "(truncate) context.md above threshold -> archive + pointer + smaller file" {
    # 200 entries x ~220 bytes each = ~44000 bytes, just over default 40000.
    make_bulleted_context 200 200
    PRE_SIZE=$(stat -c%s "$TESTDIR/context.md")
    [ "$PRE_SIZE" -gt 40000 ]
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -d "$TESTDIR/.simpleloop/context-archive" ]
    ARCHIVE=$(ls "$TESTDIR/.simpleloop/context-archive/"*.md | head -1)
    [ -f "$ARCHIVE" ]
    POST_SIZE=$(stat -c%s "$TESTDIR/context.md")
    [ "$POST_SIZE" -lt "$PRE_SIZE" ]
    head -1 "$TESTDIR/context.md" | grep -q "Earlier context archived"
    LOG=$(current_log)
    grep -q "Context truncated" "$LOG"
}

@test "(truncate) SIMPLELOOP_CONTEXT_MAX_CHARS=0 disables truncation" {
    make_bulleted_context 200 200   # well over default
    SIMPLELOOP_CONTEXT_MAX_CHARS=0 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -d "$TESTDIR/.simpleloop/context-archive" ]
    LOG=$(current_log)
    ! grep -q "Context truncated" "$LOG"
}

@test "(truncate) split boundary lands on a bullet, not mid-entry" {
    make_bulleted_context 200 200
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # After the one-line pointer + blank line, the first non-blank
    # line of context.md should be a bullet entry (begins with '- ').
    NON_BLANK=$(sed -n '3p' "$TESTDIR/context.md")
    [[ "$NON_BLANK" =~ ^-\  ]]
}

@test "(truncate) idempotent: second tick on truncated file is a no-op" {
    make_bulleted_context 200 200
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    # Snapshot post-truncation state
    POST_SIZE=$(stat -c%s "$TESTDIR/context.md")
    ARCHIVE_COUNT=$(ls "$TESTDIR/.simpleloop/context-archive" | wc -l)
    # Run again
    SIMPLELOOP_FORCE_SWEEP=1 run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    POST_SIZE_2=$(stat -c%s "$TESTDIR/context.md")
    ARCHIVE_COUNT_2=$(ls "$TESTDIR/.simpleloop/context-archive" | wc -l)
    [ "$POST_SIZE" = "$POST_SIZE_2" ]
    [ "$ARCHIVE_COUNT" = "$ARCHIVE_COUNT_2" ]
}
