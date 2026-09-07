#!/usr/bin/env bats
# File: tests/reviewed_sha.bats
# Purpose: the reviewed-SHA invariant - an approval is valid ONLY for the
#          exact candidate tree it reviewed, and any semantic edit after
#          the verdict forces fresh verification.
# Project: simpleloop | Date: 2026-09-07
#
# Overview:
#   Origin - docs/execution-engine-background.md, VERIFIED CURRENT GAP:
#   "a verifier found five things; those five things were fixed; but the
#   verifier did not subsequently inspect the final tree." Nothing in the
#   loop made that impossible, because a verdict recorded no identity for
#   the tree it judged.
#
#   The invariant, structural rather than prompt-only:
#     1. a supervisor APPROVE records the candidate identity it reviewed;
#     2. that approval is valid only while current candidate == reviewed;
#     3. any semantic source/test/config/doc edit invalidates it;
#     4. an agent cannot reach COMPLETE without a valid review;
#     5. both identities are exposed for morning review.
#
#   CANDIDATE IDENTITY is not bare `git rev-parse HEAD`, because the
#   uncommitted working tree is what actually gets reviewed. It is a
#   digest over HEAD plus the content of every tracked and untracked-not-
#   ignored file, MINUS a documented exclusion set. The exclusions are the
#   loop's own operational surfaces (.simpleloop/, HANDOFF.md, context.md)
#   and WORKPLAN checkbox STATE - without them the loop invalidates its own
#   verdict on every tick by writing its own bookkeeping, and can never
#   legally complete. That deadlock is the failure mode this file's
#   "sanctioned operations" tests exist to prevent.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    printf -- '- [ ] Task 1: do the thing. Done when: x.\n' > "$TESTDIR/WORKPLAN.md"
    printf 'notes\n' > "$TESTDIR/context.md"
    printf 'int main(void) { return 0; }\n' > "$TESTDIR/main.c"

    # A real git repo: the candidate identity is anchored on HEAD, and
    # "not a repo" is a DISTINCT outcome tested separately below.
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

_handoff() { printf 'STATUS: %s\n\n# HANDOFF\n' "$1" > "$TESTDIR/HANDOFF.md"; }

# stub claude: runs $1 against the project, prints $2 as its text output.
# PADDED past the Overseer's rationale floor (605 chars) on purpose, and
# carrying the quantitative evidence an APPROVE must cite (exit 0 / N
# passed), and deliberately citing NO commit hash. A real supervisor decision is
# KB-sized; a thin stub trips rationale-collapse, and a stub citing a
# made-up hash trips the confabulation check. Either makes the Overseer
# halt the tick NEEDS_HUMAN, and every assertion in this file would then
# pass or fail for a reason that has nothing to do with the reviewed-SHA
# invariant - which is exactly how a negative test comes to pass for the
# wrong reason. Leaving the Overseer ARMED rather than disabling it also
# proves the two guards coexist.
_stub() {
    cat > "$STUBDIR/claude" <<EOF
#!/usr/bin/env bash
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
_reviewed() { grep -m1 '^REVIEWED_SHA=' "$STATE" 2>/dev/null | cut -d= -f2; }

# --- 1. a verdict records the tree it reviewed, and holds on that tree ---

@test "APPROVE records the reviewed candidate SHA" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ -f "$STATE" ]
    grep -q '^VERDICT=APPROVE$' "$STATE"
    [ -n "$(_reviewed)" ]
}

@test "review SHA A passes while the candidate is still A -> COMPLETE stands" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"                       # review A
    a="$(_reviewed)"
    [ -n "$a" ]

    # No semantic edit between the review and the completion claim.
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(_status)" = COMPLETE ]               # allowed: candidate == reviewed
    [ "$(_reviewed)" = "$a" ]
}

# --- 2. moving the candidate invalidates the verdict ---

@test "changing the candidate to B invalidates A's verdict" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a="$(_reviewed)"

    # A semantic source edit, i.e. the candidate is now B.
    printf 'int extra(void) { return 1; }\n' >> "$TESTDIR/main.c"

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "no verdict here"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(_status)" = NEEDS_HUMAN ]            # NOT COMPLETE
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
    [ "$(_reviewed)" = "$a" ]                 # the stale record is kept, not forged
}

@test "a semantic edit to a TEST file also invalidates" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    mkdir -p "$TESTDIR/t"
    printf 'assert(1)\n' > "$TESTDIR/t/test_new.py"     # untracked-but-real
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"   # halted for THIS reason
}

@test "a semantic edit to a DOC file also invalidates" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    printf 'new docs\n' > "$TESTDIR/README.md"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"   # halted for THIS reason
}

# --- 3. repair cannot reuse the old PASS ---

@test "repairing a reviewer finding cannot reuse the old PASS" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a="$(_reviewed)"

    # The coder repairs something the reviewer flagged, then claims done
    # in the SAME tick. The old PASS must not carry over to the new tree.
    _handoff READY
    _stub "printf 'int repaired(void) { return 2; }\n' >> '$TESTDIR/main.c'; sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "repaired"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
    [ "$(_reviewed)" = "$a" ]
}

# --- 4. a fresh review of B restores eligibility ---

@test "a fresh review of B restores eligibility for completion" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a="$(_reviewed)"

    printf 'int b(void) { return 3; }\n' >> "$TESTDIR/main.c"   # candidate -> B

    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"                                          # fresh review of B
    b="$(_reviewed)"
    [ -n "$b" ]
    [ "$a" != "$b" ]                                             # identity really moved

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}

# --- 5. an undeterminable candidate is NOT a pass ---

@test "failure to determine the candidate SHA cannot read as verified" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ -n "$(_reviewed)" ]

    # Destroy the repo identity: HEAD is now undeterminable.
    rm -rf "$TESTDIR/.git"

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(_status)" = NEEDS_HUMAN ]            # unknown != verified
    grep -qi 'STALE REVIEW\|candidate' "$TESTDIR/HANDOFF.md"
}

@test "no review at all cannot reach COMPLETE" {
    _handoff READY
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "done"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"   # halted for THIS reason
}

@test "a REJECT verdict does not create completion eligibility" {
    _handoff BLOCKED
    _stub "true" "VERDICT: REJECT"
    run "$ORCHESTRATOR"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"   # halted for THIS reason
}

# --- sanctioned operations: the guard must not deadlock the loop ---
# A structural guard that forbids the protected system's own legal writes
# brings the thing it protects to a halt. These pin the exclusions.

@test "the loop's own HANDOFF and context.md writes do NOT invalidate" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    a="$(_reviewed)"

    printf 'supervisor notes appended\n' >> "$TESTDIR/context.md"
    printf 'bookmark churn\n' >> "$TESTDIR/HANDOFF.md"

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]               # would deadlock if these counted
    [ "$(_reviewed)" = "$a" ]
}

@test "a sanctioned WORKPLAN checkbox tick does NOT invalidate" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"

    sed -i 's/^- \[ \]/- [x]/' "$TESTDIR/WORKPLAN.md"   # the APPROVE edit

    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}

@test "a NON-checkbox WORKPLAN edit DOES invalidate" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    printf -- '- [ ] Task 2: newly added by a human. Done when: z.\n' >> "$TESTDIR/WORKPLAN.md"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    [ "$(_status)" = NEEDS_HUMAN ]
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"   # halted for THIS reason
}

@test "loop state under .simpleloop/ does NOT invalidate" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    printf 'churn\n' > "$TESTDIR/.simpleloop/scratch_state"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}

# --- 5 (exposure): morning review can see what was verified ---

@test "HANDOFF exposes both the reviewed and the current candidate SHA" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    grep -q 'REVIEWED_SHA' "$TESTDIR/HANDOFF.md"
    grep -q 'CANDIDATE_SHA' "$TESTDIR/HANDOFF.md"
}

@test "the stale-review halt names both SHAs so the divergence is visible" {
    _handoff BLOCKED
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    printf 'int c(void) { return 4; }\n' >> "$TESTDIR/main.c"
    _handoff BLOCKED
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "x"
    run "$ORCHESTRATOR"
    grep -qi 'STALE REVIEW' "$TESTDIR/HANDOFF.md"
    grep -q 'reviewed:' "$TESTDIR/HANDOFF.md"
    grep -q 'current:' "$TESTDIR/HANDOFF.md"
}

@test "the guard is disableable for topologies that require no review" {
    export SIMPLELOOP_REQUIRE_REVIEW=0
    _handoff READY
    _stub "sed -i 's/^STATUS:.*/STATUS: COMPLETE/' '$TESTDIR/HANDOFF.md'" "done"
    run "$ORCHESTRATOR"
    [ "$(_status)" = COMPLETE ]
}
