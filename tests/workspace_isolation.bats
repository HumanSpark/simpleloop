#!/usr/bin/env bats
# File: tests/workspace_isolation.bats
# Purpose: The verifier reviews in its OWN filesystem - a fresh directory
#          materialised from the exact CANDIDATE_ID, with no builder narrative
#          and no runner state in it.
# Project: simpleloop | Date: 2026-09-07
#
# Contract: docs/WORKSPACE-ISOLATION.md (v6)
#
# Overview:
#   Contract v5 shipped with one honest gap: "the verifier does not read
#   context.md" was enforced by PROMPT, because a narrative read and a source
#   read are the same syscall by the same uid and there is nothing to detect.
#   v6 answers it by containment - there is no context.md in front of the
#   verifier to read.
#
#   THREE CLAIMS, KEPT SEPARATE THROUGHOUT, because collapsing them is how a
#   containment story becomes a security claim it cannot support:
#
#     1. FILESYSTEM CONTENT ISOLATION - achieved. The workspace is exactly
#        CANDIDATE_ID plus the runner's packet. Proven by re-measuring the
#        materialised directory and by canary absence.
#     2. MUTATION DETECTION - achieved. A verifier that edits its own copy has
#        its verdict discarded, APPROVE included.
#     3. MUTATION PREVENTION - NOT achieved. Same uid, so `chmod u+w` undoes
#        the read-only bits. The hostile control below does exactly that, on
#        purpose: it demonstrates the missing third claim rather than hiding it.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    ORCHESTRATOR="$REPO_ROOT/bin/simpleloop-run.sh"
    CONTROL="$REPO_ROOT/bin/simpleloop-control.sh"

    TESTDIR="$(mktemp -d)"
    mkdir -p "$TESTDIR/prompts"
    cp "$REPO_ROOT/templates/prompts/coding-agent.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/supervisor.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/prompts/verifier.md" "$TESTDIR/prompts/"
    cp "$REPO_ROOT/templates/.simpleloop-candidate-policy" "$TESTDIR/"
    printf -- '- [ ] Task 1: build the thing. Done when: main.c returns 0.\n' > "$TESTDIR/WORKPLAN.md"
    # The canary. It is builder-only narrative by policy, and every assertion
    # about "the verifier cannot see the builder's reasoning" reduces to this
    # string being absent from the verifier's filesystem.
    printf 'CANARY-BUILDER-NARRATIVE-7f3a: I chose this because the tests were annoying.\n' > "$TESTDIR/context.md"
    printf 'int main(void) { return 0; }\n' > "$TESTDIR/main.c"
    printf '.simpleloop/\nusage/\n' > "$TESTDIR/.gitignore"
    mkdir -p "$TESTDIR/.claude"
    printf '{"permissions":{"allow":["Bash(git log:*)"]}}\n' > "$TESTDIR/.claude/settings.json"
    git -C "$TESTDIR" init -q
    git -C "$TESTDIR" config user.email t@t.t
    git -C "$TESTDIR" config user.name t
    git -C "$TESTDIR" add -A
    git -C "$TESTDIR" commit -qm base --no-verify

    STUBDIR="$(mktemp -d)"
    CLAUDE_LOG="$STUBDIR/invocations"
    WSLOG="$STUBDIR/agent-cwd"
    WSROOT="$(mktemp -d)"
    export PATH="$STUBDIR:$PATH"
    export SIMPLELOOP_PROJECT="$TESTDIR"
    export SIMPLELOOP_USAGE_DIR="$TESTDIR/usage"
    export SIMPLELOOP_WORKSPACE_ROOT="$WSROOT"
    STATE="$TESTDIR/.simpleloop/state"
    REVIEW="$TESTDIR/.simpleloop/review"
}
teardown() {
    chmod -R u+w "$WSROOT" 2>/dev/null || true
    rm -rf "$TESTDIR" "$STUBDIR" "$WSROOT"
}

_handoff() {
    printf 'STATUS: %s\n\n# HANDOFF\n' "$1" > "$TESTDIR/HANDOFF.md"
    if [ -f "$STATE" ]; then
        "$CONTROL" set --project "$TESTDIR" --status "$1" --reason "test fixture" >/dev/null
    fi
}

# The stub records WHERE it was run and WHAT it could see, which is the whole
# measurement: isolation is a claim about the agent's filesystem, so the agent
# has to be the one reporting it.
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
{ echo "CWD=\$PWD"; find . -maxdepth 3 2>/dev/null | sed 's|^|SAW: |'; echo "---SEEN---"; } >> "$WSLOG"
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
_pass_gate() { printf '#!/bin/sh\necho "12 passed, 0 failed"\nexit 0\n' > "$TESTDIR/checks.sh"; chmod +x "$TESTDIR/checks.sh"; }

# The workspace the runner most recently built, from its own pointer file.
_last_seen() { awk '/^CWD=/{buf=""} {buf=buf $0 "\n"} END{printf "%s", buf}' "$WSLOG"; }
_last_cwd()  { _last_seen | grep -m1 '^CWD=' | cut -d= -f2-; }

_ws_path() { { grep -m1 '^PATH=' "$WSROOT"/*/CURRENT 2>/dev/null | cut -d= -f2-; } || true; }
_ws_all()  { find "$WSROOT" -maxdepth 2 -type d -name 'v*' 2>/dev/null | sort; }

# Re-measure a materialised workspace the SAME way CANDIDATE_ID was measured:
# read-tree the candidate into a temp index, add -A over the directory, write.
# Starting from an empty index would drop tracked-but-ignored files and
# manufacture a difference that lives in the ruler, not the data.
_measure() {
    local _dir="$1" _cand="$2" _idx _tree
    _idx="$(mktemp -u)"
    GIT_INDEX_FILE="$_idx" git -C "$TESTDIR" read-tree "$_cand" >/dev/null 2>&1 || return 1
    ( cd "$_dir" && GIT_INDEX_FILE="$_idx" GIT_DIR="$TESTDIR/.git" GIT_WORK_TREE="$_dir" git add -A ) >/dev/null 2>&1 || return 1
    _tree=$(GIT_INDEX_FILE="$_idx" git -C "$TESTDIR" write-tree 2>/dev/null)
    rm -f "$_idx"
    printf '%s' "$_tree"
}

_coder_requests_review() {
    _handoff READY
    _stub "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "REVIEW_REQUEST: Task 1 (commit deadbee)"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
}

# =====================================================================
# 1. The workspace IS the candidate
# =====================================================================

@test "the verifier workspace is materialised from the reviewed CANDIDATE_ID" {
    _pass_gate
    _coder_requests_review
    cand=$(grep -m1 '^CANDIDATE_ID=' "$STATE" | cut -d= -f2)
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    [ -n "$ws" ]
    [ -d "$ws/candidate" ]
    # Content correspondence, measured rather than asserted from the name.
    [ "$(_measure "$ws/candidate" "$cand")" = "$cand" ]
    grep -qx "CANDIDATE_ID=$cand" "$ws/WORKSPACE.md"
}

@test "the workspace is materialised git-natively and leaves the project untouched" {
    _pass_gate
    _coder_requests_review
    head_before=$(git -C "$TESTDIR" rev-parse HEAD)
    idx_before=$(md5sum "$TESTDIR/.git/index" | cut -d' ' -f1)
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(git -C "$TESTDIR" rev-parse HEAD)" = "$head_before" ]
    [ "$(md5sum "$TESTDIR/.git/index" | cut -d' ' -f1)" = "$idx_before" ]
    # No stray worktree registration either.
    [ -z "$(git -C "$TESTDIR" worktree list --porcelain | grep -c 'worktree' | grep -v '^1$' || true)" ]
}

@test "the verifier runs in the workspace, not the builder checkout" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    [ "$(_last_cwd)" = "$ws" ]
    [ "$(_last_cwd)" != "$TESTDIR" ]
}

@test "the workspace root is outside the project, so it never becomes the next candidate" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    case "$ws" in "$TESTDIR"/*) return 1 ;; esac
    [ -z "$(git -C "$TESTDIR" status --porcelain --ignored=no | grep -F "$(basename "$WSROOT")" || true)" ]
}

# =====================================================================
# 2. What the verifier can and cannot see
# =====================================================================

@test "HOSTILE: the builder-only canary in context.md is absent from the workspace" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    # Present in the builder's checkout...
    grep -qF 'CANARY-BUILDER-NARRATIVE-7f3a' "$TESTDIR/context.md"
    # ...and nowhere in the verifier's filesystem, packet included.
    ! grep -rqF 'CANARY-BUILDER-NARRATIVE-7f3a' "$ws"
    [ ! -e "$ws/candidate/context.md" ]
}

@test "HANDOFF narrative and runner state are absent from the workspace" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    [ ! -e "$ws/candidate/HANDOFF.md" ]
    [ ! -e "$ws/HANDOFF.md" ]
    [ ! -e "$ws/candidate/.simpleloop" ]
    [ ! -e "$ws/.simpleloop" ]
    [ ! -e "$ws/candidate/WORKPLAN.md" ]
    # And the agent's own listing agrees - the measurement is what it SAW.
    # NB the pattern must not match .simpleloop-candidate-policy, which IS
    # part of the candidate by design - it defines what the candidate is.
    ! _last_seen | grep -qE '^SAW: .*(HANDOFF\.md|context\.md|\.simpleloop/|\.simpleloop$)' 
}

@test "the specification and the runner-built packet ARE present" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    [ -s "$ws/review/packet.md" ]
    [ -s "$ws/review/candidate.diff" ]
    [ -f "$ws/review/gate.out" ]
    diff -q "$ws/review/SPEC.md" "$TESTDIR/WORKPLAN.md"
    grep -qF '12 passed, 0 failed' "$ws/review/gate.out"
}

@test "the project's permission grants travel to the workspace (D14)" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    diff -q "$ws/.claude/settings.json" "$TESTDIR/.claude/settings.json"
}

@test "the candidate and the packet are read-only to the verifier where the OS allows" {
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    # Friction, not prevention: same uid can chmod this back, and the hostile
    # control below does exactly that. Detection is the binding guarantee.
    [ ! -w "$ws/candidate/main.c" ]
    [ ! -w "$ws/review/packet.md" ]
}

# =====================================================================
# 3. The workspace is bound to the candidate, not to the clock
# =====================================================================

@test "HOSTILE: a builder mutation after capture is NOT what the verifier receives" {
    _pass_gate
    _coder_requests_review
    cand=$(grep -m1 '^CANDIDATE_ID=' "$STATE" | cut -d= -f2)
    # The builder's checkout moves on AFTER the candidate was captured. The
    # stub mutates the project mid-dispatch, which is the realistic shape:
    # the runner captured the tree, then the world changed underneath it.
    _stub "printf 'int main(void) { return 42; /* LATER-MUTATION */ }\\n' > $TESTDIR/main.c" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    # The workspace holds the CAPTURED candidate, not the later edit.
    ! grep -qF 'LATER-MUTATION' "$ws/candidate/main.c"
    [ "$(_measure "$ws/candidate" "$cand")" = "$cand" ]
    # And the verdict is refused anyway, because the thing reviewed moved.
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = verifier_mutated_candidate ]
}

@test "HOSTILE: a verifier that mutates its own workspace copy cannot approve" {
    _pass_gate
    _coder_requests_review
    # It has to chmod first - which is the point. Prevention is not claimed;
    # what is claimed is that the verdict does not survive.
    _stub "chmod u+w ./candidate ./candidate/main.c; printf '/* verifier was here */\\n' >> ./candidate/main.c" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = verifier_mutated_candidate ]
    grep -qi 'VERIFIER VERDICT REJECTED' "$TESTDIR/HANDOFF.md"
    grep -qi 'WORKSPACE COPY' "$TESTDIR/HANDOFF.md"
    [ ! -f "$TESTDIR/.simpleloop/review_state" ]
}

# =====================================================================
# 4. Lifecycle: fresh per invocation, never reused
# =====================================================================

@test "HOSTILE: repair builds a NEW workspace that cannot inherit the old one's files" {
    _pass_gate
    _coder_requests_review
    # Review A rejects, and plants a file in its own workspace on the way out.
    _stub "chmod u+w . ; echo 'WORKSPACE-A-ONLY' > ./verifier-scratch.txt" "VERDICT: MATERIAL_DEFECTS — no negative case"
    run "$ORCHESTRATOR"
    ws_a="$(_ws_path)"
    [ -f "$ws_a/verifier-scratch.txt" ]
    [ "$(_astatus)" = READY ]

    # The builder repairs. A writer dispatch bumps the generation and the
    # bytes change, so the next review is a different candidate entirely.
    _stub "printf 'int main(void) { return 0; /* repaired */ }\\n' > $TESTDIR/main.c; printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "REVIEW_REQUEST: Task 1 (commit cafe123)"
    run "$ORCHESTRATOR"

    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws_b="$(_ws_path)"
    cand_b=$(grep -m1 '^CANDIDATE_ID=' "$STATE" | cut -d= -f2)

    [ "$ws_a" != "$ws_b" ]
    [ ! -e "$ws_b/verifier-scratch.txt" ]
    grep -qF 'repaired' "$ws_b/candidate/main.c"
    [ "$(_measure "$ws_b/candidate" "$cand_b")" = "$cand_b" ]
}

@test "HOSTILE: a stale workspace left on disk is never reused for a newer candidate" {
    export SIMPLELOOP_WORKSPACE_KEEP=99      # defeat pruning: prove non-reuse, not cleanup
    _pass_gate
    _coder_requests_review
    cand=$(grep -m1 '^CANDIDATE_ID=' "$STATE" | cut -d= -f2)
    # A leftover from an earlier run, named for THIS candidate and generation,
    # holding content that must never reach a verifier.
    slug_root="$(dirname "$(mktemp -d "$WSROOT/probe.XXXXXX")")"
    stale="$WSROOT/$(basename "$TESTDIR")-stale/v9-${cand:0:12}.STALE1"
    mkdir -p "$stale/candidate" "$stale/review"
    echo 'STALE-WORKSPACE-CONTENT' > "$stale/candidate/main.c"

    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    ws="$(_ws_path)"
    [ "$ws" != "$stale" ]
    ! grep -qF 'STALE-WORKSPACE-CONTENT' "$ws/candidate/main.c"
    [ -d "$stale" ]                          # still there, and still ignored
    [ "$(_measure "$ws/candidate" "$cand")" = "$cand" ]
}

@test "old workspaces are pruned to the retention limit, newest kept" {
    export SIMPLELOOP_WORKSPACE_KEEP=1
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: MATERIAL_DEFECTS — first pass"
    run "$ORCHESTRATOR"

    _stub "printf 'int main(void) { return 0; /* r2 */ }\\n' > $TESTDIR/main.c; printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "REVIEW_REQUEST: Task 1 (commit b2)"
    run "$ORCHESTRATOR"
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"

    [ "$(_ws_all | wc -l)" -eq 1 ]
    [ "$(_ws_all)" = "$(_ws_path)" ]
}

# =====================================================================
# 5. Failing closed
# =====================================================================

@test "HOSTILE: an unresolvable candidate identity cannot produce a workspace" {
    _pass_gate
    _coder_requests_review
    before=$(_invocations)
    # No repository -> no tree OID -> nothing to materialise. The review must
    # not happen at all; it must certainly not happen in the builder's tree.
    rm -rf "$TESTDIR/.git"
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$status" -eq 0 ]
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = verifier_workspace_unavailable ]
    [ "$(_invocations)" -eq "$before" ]           # no agent ran
    [ ! -f "$TESTDIR/.simpleloop/review_state" ]
    grep -qi 'VERIFIER WORKSPACE UNAVAILABLE' "$TESTDIR/HANDOFF.md"
}

@test "HOSTILE: an unwritable workspace root fails closed, it does not fall back" {
    _pass_gate
    _coder_requests_review
    before=$(_invocations)
    export SIMPLELOOP_WORKSPACE_ROOT="/proc/simpleloop-cannot-exist"
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_astatus)" = NEEDS_HUMAN ]
    [ "$(_reason)" = verifier_workspace_unavailable ]
    [ "$(_invocations)" -eq "$before" ]
    # The refusal names the weaker claim it declined to make silently.
    grep -qi 'weaker claim' "$TESTDIR/HANDOFF.md"
}

@test "an unknown SIMPLELOOP_VERIFIER_WORKSPACE value is refused before dispatch" {
    export SIMPLELOOP_VERIFIER_WORKSPACE=maybe
    _handoff READY
    _stub "true" "working"
    run "$ORCHESTRATOR"
    [ "$status" -eq 2 ]
    [[ "$output" == *"SIMPLELOOP_VERIFIER_WORKSPACE"* ]]
}

# =====================================================================
# 6. Nothing else moved
# =====================================================================

@test "the builder still runs in its own writable checkout" {
    _pass_gate
    _handoff READY
    _stub "echo 'coder wrote here' > ./coder-artefact.txt" "working"
    run "$ORCHESTRATOR"
    [ "$(_last_cwd)" = "$TESTDIR" ]
    [ -f "$TESTDIR/coder-artefact.txt" ]
    [ -w "$TESTDIR/main.c" ]
}

@test "the continuity supervisor still runs in the project, with its narrative" {
    _pass_gate
    _handoff READY
    _stub "printf 'STATUS: BLOCKED\\n\\n# HANDOFF\\n' > $TESTDIR/HANDOFF.md" "BLOCKER: which option?"
    run "$ORCHESTRATOR"
    _stub "true" "VERDICT: UNBLOCK — option 2"
    run "$ORCHESTRATOR"
    [ "$(_last_cwd)" = "$TESTDIR" ]
    [ -z "$(_ws_path)" ]                     # no workspace built for continuity work
}

@test "the normal B topology still reaches COMPLETE through an isolated review" {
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

@test "SIMPLELOOP_VERIFIER_WORKSPACE=0 restores the pre-v6 in-place review" {
    export SIMPLELOOP_VERIFIER_WORKSPACE=0
    _pass_gate
    _coder_requests_review
    _stub "true" "VERDICT: APPROVE"
    run "$ORCHESTRATOR"
    [ "$(_last_cwd)" = "$TESTDIR" ]
    [ -z "$(_ws_path)" ]
    grep -qx 'VERDICT=APPROVE' "$TESTDIR/.simpleloop/review_state"
    grep -qE 'ARG: .*\.simpleloop/review/packet\.md' "$CLAUDE_LOG"
}
