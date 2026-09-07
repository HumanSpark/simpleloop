#!/usr/bin/env bats
# File: tests/spec_authority.bats
# Purpose: WORKPLAN.md is the SPECIFICATION (SPEC_ID), agents never write it,
#          and execution progress lives in runner-owned state.
# Project: simpleloop | Date: 2026-09-07
#
# Contract: docs/SPEC-AUTHORITY.md
#
# Overview:
#   Contract v2 excluded WORKPLAN from CANDIDATE_ID to avoid the supervisor's
#   checkbox tick invalidating its own verdict, and shipped with a test that
#   asserted the resulting GAP: a human editing acceptance criteria did not
#   invalidate a standing review. This closes that gap by giving the
#   specification its own identity instead of folding it into the candidate.
#
#     WORKPLAN.md    -> SPEC_ID          (what success means)
#     implementation -> CANDIDATE_ID     (what was built)
#     progress       -> .simpleloop/progress (runner-owned)
#
#   The migration order matters and is tested: progress moved to runner state
#   and the supervisor completion path was rewired BEFORE WORKPLAN became
#   byte-immutable. Reversing that would leave the supervisor unable to
#   perform its sanctioned action - a guard bricking the thing it protects.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/.simpleloop-candidate-policy" "$TESTDIR/"
    # A historical WORKPLAN: one task already ticked by a PAST supervisor.
    {
        printf -- '- [x] Task 1: historical, already done. Done when: a.\n'
        printf -- '- [ ] Task 2: still open. Done when: b.\n'
    } > "$TESTDIR/WORKPLAN.md"
    printf 'notes\n' > "$TESTDIR/context.md"
    printf 'int main(void) { return 0; }\n' > "$TESTDIR/main.c"
    printf '.simpleloop/\nusage/\n' > "$TESTDIR/.gitignore"

    git -C "$TESTDIR" init -q
    git -C "$TESTDIR" config user.email t@t.t
    git -C "$TESTDIR" config user.name t
    git -C "$TESTDIR" add -A
    git -C "$TESTDIR" commit -qm base --no-verify

    STUBDIR="$(mktemp -d)"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$TESTDIR/usage"
    STATE="$TESTDIR/.simpleloop/review_state"
    PROGRESS="$TESTDIR/.simpleloop/progress"
    WP="$TESTDIR/WORKPLAN.md"
}
teardown() { rm -rf "$TESTDIR" "$STUBDIR"; }

_handoff() {
    printf 'STATUS: %s\n\n# HANDOFF\n' "$1" > "$TESTDIR/HANDOFF.md"
    # HANDOFF is narrative since contract v4, so writing it no longer drives
    # the loop. Tests drive status through the SUPPORTED operator path - which
    # also means every test here exercises it.
    if [ -f "$TESTDIR/.simpleloop/state" ]; then
        "$REPO_ROOT/bin/simpleloop-control.sh" set --project "$TESTDIR" \
            --status "$1" --reason "test fixture" >/dev/null
    fi
}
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
$1
printf '%s\n' '$2'
printf 'Evidence: the recorded gate result reported exit 0 with 12 passed, 0 failed.\n'
printf 'rationale: %s\n' "\$(head -c 900 < /dev/zero | tr '\\0' 'x')"
echo '{"result":"ok","usage":{"input_tokens":1,"output_tokens":1}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}
_status() { grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'; }
_field() { grep -m1 "^$1=" "$STATE" 2>/dev/null | cut -d= -f2; }
_specid() { git -C "$TESTDIR" hash-object "$WP"; }
_done_count() { local n; n=$( { grep -c '^DONE=' "$PROGRESS" 2>/dev/null; } || true ); [ -n "$n" ] || n=0; printf '%s' "$n"; }

# --- specification identity ---

@test "SPEC_ID is the blob OID of the exact WORKPLAN bytes" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_field REVIEWED_SPEC_ID)" = "$(_specid)" ]
    [ "$(git -C "$TESTDIR" cat-file -t "$(_specid)")" = "blob" ]
}

@test "failure to identify the specification fails closed" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    rm -f "$WP"                               # specification gone
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

# --- THE GAP THAT CONTRACT v2 LEFT OPEN, NOW CLOSED ---

@test "GAP CLOSED: changing only WORKPLAN invalidates the review via SPEC identity" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    spec_before="$(_field REVIEWED_SPEC_ID)"
    cand_before="$(_field REVIEWED_CANDIDATE_ID)"

    # A human changes acceptance criteria. NOTHING else moves.
    printf -- '- [ ] Task 3: acceptance criteria changed by a human. Done when: c.\n' >> "$WP"

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
    grep -qi 'SPECIFICATION has changed' "$TESTDIR/HANDOFF.md"
    # ... and it invalidated through SPEC identity, NOT candidate identity.
    [ "$(_field REVIEWED_SPEC_ID)" = "$spec_before" ]
    [ "$(_field REVIEWED_CANDIDATE_ID)" = "$cand_before" ]
    grep -q "CANDIDATE_ID:           $cand_before" "$TESTDIR/HANDOFF.md"
}

@test "candidate changes do not alter SPEC_ID" {
    s1="$(_specid)"
    printf 'int more(void){return 1;}\n' >> "$TESTDIR/main.c"
    [ "$(_specid)" = "$s1" ]
}

@test "progress changes alter neither SPEC_ID nor CANDIDATE_ID" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    s1="$(_specid)"; c1="$(_field REVIEWED_CANDIDATE_ID)"
    echo "DONE=deadbeefdeadbeefdeadbeefdeadbeefdeadbeef" >> "$PROGRESS"
    [ "$(_specid)" = "$s1" ]
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]               # progress is not part of either identity
    [ "$(_field REVIEWED_CANDIDATE_ID)" = "$c1" ]
}

# --- specification freshness: the A -> B -> A question ---

@test "spec A -> B -> A does not silently revive an old verdict (SPEC_GENERATION)" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a_spec="$(_field REVIEWED_SPEC_ID)"
    cp "$WP" "$TESTDIR/wp.orig"

    # Human edits the spec; the loop OBSERVES it on the next tick.
    printf -- '- [ ] Task 4: transient requirement. Done when: d.\n' >> "$WP"
    _handoff BLOCKED
    _stub "true" "no verdict"
    run "$ORCHESTRATOR"

    # Human restores byte-identical criteria.
    cp "$TESTDIR/wp.orig" "$WP"
    [ "$(_specid)" = "$a_spec" ]              # blob identity really did return

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]            # freshness governs, not blob equality
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

# --- one-time adoption of historical checkbox state ---

@test "historical [x] boxes seed runner progress exactly once" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ -f "$PROGRESS" ]
    grep -q '^SEED_SOURCE=WORKPLAN$' "$PROGRESS"
    grep -q "^SEED_SPEC_ID=$(_specid)$" "$PROGRESS"
    grep -q '^SEED_ADOPTED_AT=' "$PROGRESS"
    [ "$(_done_count)" -eq 1 ]                # Task 1 was [x]; Task 2 was not
}

@test "repeated ticks do not re-seed or overwrite runner progress" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    adopted_at="$(grep '^SEED_ADOPTED_AT=' "$PROGRESS")"
    echo "DONE=aaaabbbbccccddddeeeeffff0000111122223333" >> "$PROGRESS"
    before="$(sha256sum < "$PROGRESS")"

    for _ in 1 2 3; do
        _handoff BLOCKED
        _stub "true" "no verdict"
        run "$ORCHESTRATOR"
    done
    [ "$(sha256sum < "$PROGRESS")" = "$before" ]
    [ "$(grep '^SEED_ADOPTED_AT=' "$PROGRESS")" = "$adopted_at" ]
}

@test "adoption is NOT re-run when progress is lost after adoption - it fails closed" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ -f "$TESTDIR/.simpleloop/progress_adopted" ]
    rm -f "$PROGRESS"                          # data lost, adoption marker survives

    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ ! -f "$PROGRESS" ]                       # must NOT resurrect stale state
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'PROGRESS STATE MISSING' "$TESTDIR/HANDOFF.md"
}

@test "adoption never writes back to WORKPLAN" {
    before="$(sha256sum < "$WP")"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(sha256sum < "$WP")" = "$before" ]
}

# --- the supervisor completion path, rewired ---

@test "migration order does not brick the supervisor completion path" {
    # The sanctioned APPROVE action must still work end to end AFTER
    # WORKPLAN became immutable: closure is recorded in runner state.
    before="$(_done_count)"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE
COMPLETED_TASK: Task 2: still open. Done when: b."
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(_status)" != NEEDS_HUMAN ]
    [ "$(_done_count)" -gt "$before" ]
}

@test "WORKPLAN remains byte-identical during a normal supervisor approval" {
    before="$(sha256sum < "$WP")"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE
COMPLETED_TASK: Task 2: still open. Done when: b."
    run "$ORCHESTRATOR"
    [ "$(sha256sum < "$WP")" = "$before" ]
    ! grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
}

@test "a task closed in runner state still permits reaching COMPLETE" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE
COMPLETED_TASK: Task 2: still open. Done when: b."
    run "$ORCHESTRATOR"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}

@test "a duplicate COMPLETED_TASK does not double-record" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE
COMPLETED_TASK: Task 2: still open. Done when: b."
    run "$ORCHESTRATOR"
    n1="$(_done_count)"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE
COMPLETED_TASK: Task 2: still open. Done when: b."
    run "$ORCHESTRATOR"
    [ "$(_done_count)" -eq "$n1" ]
}

# --- WORKPLAN is now immutable to BOTH agents ---

@test "a SUPERVISOR attempt to tick a checkbox is rejected" {
    before="$(sha256sum < "$WP")"
    _handoff BLOCKED
    _stub "sed -i 's/^- \[ \]/- [x]/' '$WP'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(sha256sum < "$WP")" = "$before" ]     # restored from baseline
    grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
    [ "$(_status)" = NEEDS_HUMAN ]
}

@test "a supervisor WORKPLAN mutation cannot result in a valid APPROVE" {
    _handoff BLOCKED
    _stub "sed -i 's/^- \[ \]/- [x]/' '$WP'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ ! -f "$STATE" ]                          # no verdict recorded at all
}

@test "a CODER attempt to edit WORKPLAN is rejected" {
    before="$(sha256sum < "$WP")"
    _handoff READY
    _stub "printf -- '- [ ] Task 99: snuck in.\n' >> '$WP'" "built"
    run "$ORCHESTRATOR"
    [ "$(sha256sum < "$WP")" = "$before" ]
    grep -qi 'CONTRACT VIOLATION' "$TESTDIR/HANDOFF.md"
}

@test "HANDOFF exposes the specification identity for morning review" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -q 'SPEC_ID:'           "$TESTDIR/HANDOFF.md"
    grep -q 'REVIEWED_SPEC_ID:'  "$TESTDIR/HANDOFF.md"
    grep -q 'SPEC_GENERATION:'   "$TESTDIR/HANDOFF.md"
}

@test "an install upgrading FROM contract v2 still adopts (ran before, never adopted)" {
    # The realistic migration: many prior ticks under v2, so sweep_done and
    # other runtime state exist, but no progress and no adoption marker.
    # Gating adoption on "has the loop run before" would halt every upgrade.
    mkdir -p "$TESTDIR/.simpleloop"
    touch "$TESTDIR/.simpleloop/sweep_done" "$TESTDIR/.simpleloop/cites_checked_once"
    echo 7 > "$TESTDIR/.simpleloop/supervisor_count"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" != NEEDS_HUMAN ]
    [ -f "$PROGRESS" ]
    [ "$(_done_count)" -eq 1 ]                 # the historical [x] was adopted
    grep -q '^SEED_SOURCE=WORKPLAN$' "$PROGRESS"
}
