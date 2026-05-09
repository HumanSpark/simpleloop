#!/usr/bin/env bats
# File: tests/migrate.bats
# Purpose: Verify simpleloop-setup.sh --migrate flag (spec v1.5 backlog).
# Project: simpleloop | Date: 2026-05-09
#
# --migrate is opt-in invariant repair for projects that already have
# their own HANDOFF.md / WORKPLAN.md (authored before SimpleLoop). It
# never overwrites content; it prepends a missing STATUS line and
# warns on WORKPLAN drift.
#
# Six tests:
#   (a) HANDOFF without STATUS line -> 'STATUS: READY' prepended,
#       original content preserved
#   (b) HANDOFF already has STATUS line -> file untouched (idempotent)
#   (c) WORKPLAN with open '- [ ]' tasks -> no warning printed
#   (d) WORKPLAN with zero open tasks -> warning printed to stderr
#   (e) HANDOFF '## Current task' references Task N not open in
#       WORKPLAN -> warning printed to stderr
#   (f) without --migrate flag, none of the migrate output appears
#
# Uses the same fake-$HOME + stub-crontab pattern as settings_merge.bats.

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    INSTALLER="$REPO_ROOT/bin/simpleloop-setup.sh"

    FAKE_HOME="$(mktemp -d)"
    export HOME="$FAKE_HOME"

    STUBDIR="$(mktemp -d)"
    export CRONTAB_FILE="$STUBDIR/crontab-state"
    cat > "$STUBDIR/crontab" <<'EOF'
#!/usr/bin/env bash
F="${CRONTAB_FILE:?CRONTAB_FILE must be set}"
case "$1" in
    -l) [ -s "$F" ] && cat "$F" || exit 1 ;;
    -)  cat > "$F" ;;
    *)  [ -f "$1" ] && cp "$1" "$F" || exit 1 ;;
esac
EOF
    chmod +x "$STUBDIR/crontab"
    export PATH="$STUBDIR:$PATH"
}

teardown() {
    rm -rf "$FAKE_HOME" "$STUBDIR"
}

@test "(--migrate) HANDOFF without STATUS gets STATUS: READY prepended" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    cat > "$PROJECT/HANDOFF.md" <<'EOF'
# Project handoff (pre-existing, author has not added STATUS)

## Current task
Implement Task 1.
EOF
    # WORKPLAN with one open task so the cross-ref check stays quiet.
    cat > "$PROJECT/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: do the thing. Done when: it is done.
EOF

    run "$INSTALLER" --migrate "$PROJECT" 60
    [ "$status" -eq 0 ]
    head -1 "$PROJECT/HANDOFF.md" | grep -qx 'STATUS: READY'
    grep -q 'pre-existing, author has not added STATUS' "$PROJECT/HANDOFF.md"
}

@test "(--migrate) HANDOFF with existing STATUS is idempotent" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    cat > "$PROJECT/HANDOFF.md" <<'EOF'
STATUS: BLOCKED

# Project handoff
## Current task
Task 2: ongoing work.
EOF
    cat > "$PROJECT/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 2: do another thing. Done when: it is done.
EOF

    BEFORE=$(sha256sum "$PROJECT/HANDOFF.md" | awk '{print $1}')
    run "$INSTALLER" --migrate "$PROJECT" 60
    [ "$status" -eq 0 ]
    AFTER=$(sha256sum "$PROJECT/HANDOFF.md" | awk '{print $1}')
    [ "$BEFORE" = "$AFTER" ]
}

@test "(--migrate) WORKPLAN with open tasks: no warnings" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    cat > "$PROJECT/HANDOFF.md" <<'EOF'
STATUS: READY
## Current task
Task 1.
EOF
    cat > "$PROJECT/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: a real task. Done when: green.
- [ ] Task 2: another real task. Done when: green.
EOF
    run "$INSTALLER" --migrate "$PROJECT" 60
    [ "$status" -eq 0 ]
    [[ "$output" != *"WARNING"* ]]
    [[ "$output" == *"WORKPLAN.md has 2 open task(s)."* ]]
}

@test "(--migrate) WORKPLAN with zero open tasks: warning printed" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    cat > "$PROJECT/HANDOFF.md" <<'EOF'
STATUS: READY
## Current task
Nothing.
EOF
    cat > "$PROJECT/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [x] Task 1: shipped. Done when: shipped.
EOF
    run "$INSTALLER" --migrate "$PROJECT" 60
    [ "$status" -eq 0 ]
    [[ "$output" == *"WARNING: WORKPLAN.md has no open"* ]]
}

@test "(--migrate) HANDOFF references Task N not in WORKPLAN: warning printed" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    cat > "$PROJECT/HANDOFF.md" <<'EOF'
STATUS: READY

## Current task
Task 99: this task does not exist in WORKPLAN.
EOF
    cat > "$PROJECT/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [ ] Task 1: a real task. Done when: green.
EOF
    run "$INSTALLER" --migrate "$PROJECT" 60
    [ "$status" -eq 0 ]
    [[ "$output" == *"references task(s) not open"* ]]
    [[ "$output" == *"Task 99"* ]]
}

@test "without --migrate: migrate-mode block does not run" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    cat > "$PROJECT/HANDOFF.md" <<'EOF'
# No STATUS line here on purpose
## Current task
Task 99: also not in workplan.
EOF
    cat > "$PROJECT/WORKPLAN.md" <<'EOF'
# WORKPLAN

- [x] Task 1: already shipped. Done when: green.
EOF
    run "$INSTALLER" "$PROJECT" 60
    [ "$status" -eq 0 ]
    [[ "$output" != *"Migrate mode"* ]]
    [[ "$output" != *"WARNING: WORKPLAN.md has no open"* ]]
    [[ "$output" != *"references task(s) not open"* ]]
    # Pre-existing HANDOFF should be left exactly as-is (no STATUS prepend).
    ! head -1 "$PROJECT/HANDOFF.md" | grep -q '^STATUS:'
}
