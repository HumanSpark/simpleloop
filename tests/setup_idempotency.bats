#!/usr/bin/env bats
# File: tests/setup_idempotency.bats
# Purpose: Verify simpleloop-setup.sh is idempotent (spec AC 2, 3, 6).
# Project: simpleloop | Date: 2026-05-08
#
# Three tests:
# (a) first run creates all five seed files matching templates byte-for-byte
# (b) second run leaves them byte-identical to the first run
# (c) modifying HANDOFF.md between runs preserves the modification
#
# Uses a stub `crontab` on PATH so the real user crontab is never touched.
# Stub state lives in $CRONTAB_FILE and is cleaned up in teardown.

SEED_LIST="HANDOFF.md context.md WORKPLAN.md prompts/supervisor.md prompts/coding-agent.md"

setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    INSTALLER="$REPO_ROOT/bin/simpleloop-setup.sh"
    TEMPLATES="$REPO_ROOT/templates"

    TESTDIR="$(mktemp -d)"

    STUBDIR="$(mktemp -d)"
    export CRONTAB_FILE="$STUBDIR/crontab-state"
    cat > "$STUBDIR/crontab" <<'EOF'
#!/usr/bin/env bash
F="${CRONTAB_FILE:?CRONTAB_FILE must be set}"
case "$1" in
    -l)
        if [ -s "$F" ]; then cat "$F"; exit 0; else exit 1; fi
        ;;
    -)
        cat > "$F"
        ;;
    *)
        if [ -f "$1" ]; then cp "$1" "$F"; else exit 1; fi
        ;;
esac
EOF
    chmod +x "$STUBDIR/crontab"
    export PATH="$STUBDIR:$PATH"
}

teardown() {
    rm -rf "$TESTDIR" "$STUBDIR"
}

@test "first run creates all five seed files matching templates byte-for-byte" {
    run "$INSTALLER" "$TESTDIR"
    [ "$status" -eq 0 ]

    for rel in $SEED_LIST; do
        [ -f "$TESTDIR/$rel" ]
        diff -q "$TEMPLATES/$rel" "$TESTDIR/$rel"
    done

    # Bonus: crontab has exactly one line referencing this project's runner
    [ "$(wc -l < "$CRONTAB_FILE")" = "1" ]
    grep -q "$TESTDIR/.simpleloop/run.sh" "$CRONTAB_FILE"
}

@test "second run leaves all five files byte-identical to first run" {
    "$INSTALLER" "$TESTDIR" >/dev/null

    # Snapshot first-run state
    SNAPSHOT="$(mktemp -d)"
    for rel in $SEED_LIST; do
        mkdir -p "$SNAPSHOT/$(dirname "$rel")"
        cp "$TESTDIR/$rel" "$SNAPSHOT/$rel"
    done

    "$INSTALLER" "$TESTDIR" >/dev/null

    for rel in $SEED_LIST; do
        diff -q "$SNAPSHOT/$rel" "$TESTDIR/$rel"
    done

    # Crontab still has exactly one line (no duplication)
    [ "$(wc -l < "$CRONTAB_FILE")" = "1" ]

    rm -rf "$SNAPSHOT"
}

@test "modifying HANDOFF.md between runs preserves the modification" {
    "$INSTALLER" "$TESTDIR" >/dev/null

    cat > "$TESTDIR/HANDOFF.md" <<'EOF'
STATUS: BLOCKED

# HANDOFF
user-modified content for the idempotency test
EOF

    "$INSTALLER" "$TESTDIR" >/dev/null

    grep -q "user-modified content for the idempotency test" "$TESTDIR/HANDOFF.md"
    [ "$(head -1 "$TESTDIR/HANDOFF.md")" = "STATUS: BLOCKED" ]
}
