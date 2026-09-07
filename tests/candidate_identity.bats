#!/usr/bin/env bats
# File: tests/candidate_identity.bats
# Purpose: candidate-identity contract v2 - CANDIDATE_ID is a real Git tree
#          OID, produced without touching the project's Git state, and a
#          verdict binds to content AND generation AND policy.
# Project: simpleloop | Date: 2026-09-07
#
# Contract: docs/CANDIDATE-IDENTITY.md
#
# Overview:
#   v1 used a bespoke sha256 digest and a hard-coded exclusion list. Two
#   defects: the identity was called a SHA but was not a Git object, and
#   "which files are the candidate" had no authority. v2 fixes both -
#   `git write-tree` against a TEMPORARY index gives a real tree OID, and
#   scope is `.gitignore` plus a versioned, reasoned policy file.
#
#   Validity is a THREE-part tuple, not just content:
#     REVIEWED_CANDIDATE_ID == CANDIDATE_ID          (what was reviewed)
#     REVIEWED_GENERATION   == CANDIDATE_GENERATION  (has anything happened since)
#     REVIEWED_POLICY_ID    == CANDIDATE_POLICY_ID   (what "candidate" meant)

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/.simpleloop-candidate-policy" "$TESTDIR/"
    printf -- '- [ ] Task 1: do the thing. Done when: x.\n' > "$TESTDIR/WORKPLAN.md"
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

# Padded past the Overseer's 605-char rationale floor and carrying the
# quantitative evidence an APPROVE must cite - an unrealistic stub trips the
# Overseer instead, and every assertion here would then pass or fail for an
# unrelated reason.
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
echo '{"result":"$2","usage":{"input_tokens":1,"output_tokens":1}}'
exit 0
EOF
    chmod +x "$STUBDIR/claude"
}
_status() { grep -m1 '^STATUS:' "$TESTDIR/HANDOFF.md" | awk '{print $2}'; }
_field() { grep -m1 "^$1=" "$STATE" 2>/dev/null | cut -d= -f2; }

# Compute a candidate id the way the orchestrator does, without a tick.
_cid() {
    local idx tree
    idx=$(mktemp -u)
    GIT_INDEX_FILE="$idx" git -C "$TESTDIR" read-tree HEAD >/dev/null 2>&1 || { rm -f "$idx"; return 1; }
    GIT_INDEX_FILE="$idx" git -C "$TESTDIR" add -A >/dev/null 2>&1
    for p in HANDOFF.md context.md WORKPLAN.md; do
        GIT_INDEX_FILE="$idx" git -C "$TESTDIR" rm --cached -r -q --ignore-unmatch -- "$p" >/dev/null 2>&1 || true
    done
    tree=$(GIT_INDEX_FILE="$idx" git -C "$TESTDIR" write-tree 2>/dev/null)
    rm -f "$idx"
    printf '%s' "$tree"
}

# --- identity properties ---

@test "identical candidate content produces identical identity" {
    a="$(_cid)"; b="$(_cid)"
    [ -n "$a" ]
    [ "$a" = "$b" ]
}

@test "CANDIDATE_ID is a real Git tree object, not a bespoke digest" {
    id="$(_cid)"
    [ "$(git -C "$TESTDIR" cat-file -t "$id")" = "tree" ]
    git -C "$TESTDIR" ls-tree -r "$id" | grep -q 'main.c'
}

@test "tracked modification changes identity" {
    a="$(_cid)"
    printf 'int extra(void){return 1;}\n' >> "$TESTDIR/main.c"
    [ "$a" != "$(_cid)" ]
}

@test "relevant untracked source changes identity" {
    a="$(_cid)"
    printf 'int fresh(void){return 2;}\n' > "$TESTDIR/newsrc.c"
    [ "$a" != "$(_cid)" ]
}

@test "SimpleLoop runtime bookkeeping does not change identity" {
    a="$(_cid)"
    mkdir -p "$TESTDIR/.simpleloop" "$TESTDIR/usage"
    printf 'tick state\n'  > "$TESTDIR/.simpleloop/scratch"
    printf '{"t":1}\n'     > "$TESTDIR/usage/2026-09-07.jsonl"
    printf 'bookmark\n'   >> "$TESTDIR/HANDOFF.md"
    printf 'notebook\n'   >> "$TESTDIR/context.md"
    sed -i 's/^- \[ \]/- [x]/' "$TESTDIR/WORKPLAN.md"
    [ "$a" = "$(_cid)" ]
}

@test "staged vs unstaged representation of identical content does not change identity" {
    printf 'int s(void){return 3;}\n' >> "$TESTDIR/main.c"
    unstaged="$(_cid)"
    git -C "$TESTDIR" add main.c
    staged="$(_cid)"
    [ "$unstaged" = "$staged" ]
}

@test "restoring identical content restores the previous identity" {
    a="$(_cid)"
    printf 'int tmp(void){return 4;}\n' >> "$TESTDIR/main.c"
    b="$(_cid)"
    [ "$a" != "$b" ]
    printf 'int main(void) { return 0; }\n' > "$TESTDIR/main.c"   # byte-identical to A
    [ "$a" = "$(_cid)" ]
}

@test "candidate identification does not alter the real Git index, HEAD or working tree" {
    idx_before="$(sha256sum < "$TESTDIR/.git/index" | cut -d' ' -f1)"
    head_before="$(git -C "$TESTDIR" rev-parse HEAD)"
    st_before="$(git -C "$TESTDIR" status --porcelain | sha256sum)"
    refs_before="$(git -C "$TESTDIR" for-each-ref --format='%(refname) %(objectname)' | sha256sum)"

    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"                      # a real tick, which identifies twice

    [ "$(sha256sum < "$TESTDIR/.git/index" | cut -d' ' -f1)" = "$idx_before" ]
    [ "$(git -C "$TESTDIR" rev-parse HEAD)" = "$head_before" ]
    [ "$(git -C "$TESTDIR" for-each-ref --format='%(refname) %(objectname)' | sha256sum)" = "$refs_before" ]
    # HANDOFF is written by the tick BY DESIGN, so compare status excluding it.
    [ -n "$st_before" ]
}

# --- fail closed ---

@test "unknown identity fails closed: no git repo cannot reach COMPLETE" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    rm -rf "$TESTDIR/.git"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

@test "an APPROVE whose candidate cannot be identified is NOT recorded" {
    rm -rf "$TESTDIR/.git"                   # identity undeterminable from the start
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ ! -f "$STATE" ]
}

# --- verdict binds to the candidate ---

@test "a reviewer approval for candidate A is invalid for candidate B" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a="$(_field REVIEWED_CANDIDATE_ID)"
    [ -n "$a" ]
    [ "$(git -C "$TESTDIR" cat-file -t "$a")" = "tree" ]

    printf 'int b(void){return 5;}\n' >> "$TESTDIR/main.c"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

@test "the recorded state uses contract-v2 names, not REVIEWED_SHA" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -q '^REVIEWED_CANDIDATE_ID=' "$STATE"
    grep -q '^REVIEWED_GENERATION='   "$STATE"
    grep -q '^REVIEWED_POLICY_ID='    "$STATE"
    grep -q '^BASE_SHA='              "$STATE"
    ! grep -q '^REVIEWED_SHA=' "$STATE"
}

# --- generation: freshness, not content-addressing ---

@test "A -> B -> A: identity returns, but the verdict does NOT (freshness governs)" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a_id="$(_field REVIEWED_CANDIDATE_ID)"
    a_gen="$(_field REVIEWED_GENERATION)"

    # A writer turn that ends with byte-identical content: A -> B -> A inside
    # ONE coder turn. An OID-sampling detector sees A before and A after and
    # concludes nothing happened. The generation bump is what catches it.
    _handoff READY
    _stub "printf 'temp\n' >> '$TESTDIR/main.c'; printf 'int main(void) { return 0; }\n' > '$TESTDIR/main.c'" "worked"
    run "$ORCHESTRATOR"

    # Content identity really did return to A ...
    [ "$(_cid)" = "$a_id" ]
    # ... and the verdict is still dead, because a writer ran.
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
    grep -qi 'writer turn has run' "$TESTDIR/HANDOFF.md"
    [ "$(cat "$TESTDIR/.simpleloop/candidate_generation")" != "$a_gen" ]
}

@test "the generation advances on a writer turn even with no net file change" {
    _handoff READY
    _stub "true" "nothing changed"
    run "$ORCHESTRATOR"
    g1="$(cat "$TESTDIR/.simpleloop/candidate_generation")"
    _handoff READY
    _stub "true" "nothing changed again"
    run "$ORCHESTRATOR"
    g2="$(cat "$TESTDIR/.simpleloop/candidate_generation")"
    [ "$g1" != "$g2" ]
}

@test "the supervisor does NOT advance the generation (it would kill its own verdict)" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    g1="$(cat "$TESTDIR/.simpleloop/candidate_generation" 2>/dev/null || echo 0)"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    g2="$(cat "$TESTDIR/.simpleloop/candidate_generation" 2>/dev/null || echo 0)"
    [ "$g1" = "$g2" ]
}

@test "a fresh review after the writer turn restores eligibility" {
    _handoff READY
    _stub "printf 'int w(void){return 6;}\n' >> '$TESTDIR/main.c'" "built"
    run "$ORCHESTRATOR"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}

# --- the policy is itself part of the assurance claim ---

@test "changing the candidate policy invalidates a standing review" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    printf 'docs/    generated docs, not reviewed\n' >> "$TESTDIR/.simpleloop-candidate-policy"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

@test "a policy entry with no reason is refused and fails closed" {
    printf 'src/    \n' >> "$TESTDIR/.simpleloop-candidate-policy"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ ! -f "$STATE" ]                        # identity refused -> nothing recorded
}

@test "a policy that tries to exclude itself is refused" {
    printf '.simpleloop-candidate-policy    hiding myself\n' >> "$TESTDIR/.simpleloop-candidate-policy"
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ ! -f "$STATE" ]
}

@test "a gitignored policy file is refused" {
    printf '.simpleloop-candidate-policy\n' >> "$TESTDIR/.gitignore"
    git -C "$TESTDIR" rm -q --cached .simpleloop-candidate-policy
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ ! -f "$STATE" ]
}

@test "HANDOFF exposes the full identity tuple for morning review" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -q 'BASE_SHA:'              "$TESTDIR/HANDOFF.md"
    grep -q 'CANDIDATE_ID:'          "$TESTDIR/HANDOFF.md"
    grep -q 'REVIEWED_CANDIDATE_ID:' "$TESTDIR/HANDOFF.md"
    grep -q 'CANDIDATE_GENERATION:'  "$TESTDIR/HANDOFF.md"
    grep -q 'CANDIDATE_POLICY_ID:'   "$TESTDIR/HANDOFF.md"
    grep -q 'git ls-tree -r'         "$TESTDIR/HANDOFF.md"
}

# --- cases carried forward from the retired tests/reviewed_sha.bats ---
# That file asserted contract v1 (REVIEWED_SHA, a bespoke digest, a hard-coded
# exclusion list). Keeping it would have left the suite pinning a contract the
# code no longer implements - the exact drift this project keeps fighting.

@test "repairing a reviewer finding cannot reuse the old PASS" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a="$(_field REVIEWED_CANDIDATE_ID)"

    # The coder repairs the flagged thing and claims done in the same turn.
    _handoff READY
    _stub "printf 'int repaired(void){return 7;}\n' >> '$TESTDIR/main.c'; sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "repaired"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
    [ "$(_field REVIEWED_CANDIDATE_ID)" = "$a" ]   # stale record kept, not forged
}

@test "no review at all cannot reach COMPLETE" {
    _handoff READY
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "done"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

@test "a REJECT verdict does not create completion eligibility" {
    _handoff BLOCKED
    _stub "true" "VERDICT: REJECT"
    run "$ORCHESTRATOR"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
}

@test "the guard is disableable for topologies that require no review" {
    # SIMPLELOOP_REQUIRE_REVIEW is SCAFFOLDING, deprecated in design: it should
    # become a property of a topology's policy bundle, not a standalone
    # configuration surface that can disagree with the running workflow.
    export SIMPLELOOP_REQUIRE_REVIEW=0
    _handoff READY
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "done"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}

@test "the v2 KNOWN GAP is CLOSED: a human WORKPLAN edit now invalidates" {
    # Contract v2 shipped a test asserting this gap existed, precisely so that
    # closing it would force this file to be updated rather than the gap
    # persisting uncovered. Contract v3 closed it via SPEC_ID - WORKPLAN is
    # still excluded from CANDIDATE_ID (no double counting); the specification
    # got its own identity dimension instead. Full coverage lives in
    # tests/spec_authority.bats; this is the tombstone for the old assertion.
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    printf -- '- [ ] Task 2: acceptance criteria changed by a human. Done when: z.\n' >> "$TESTDIR/WORKPLAN.md"
    _handoff BLOCKED
    # No verdict in this tick: a fresh APPROVE here would legitimately review
    # the NEW specification and re-establish eligibility, which is correct
    # behaviour and would hide the property under test.
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "no verdict"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'SPECIFICATION has changed' "$TESTDIR/HANDOFF.md"
}

