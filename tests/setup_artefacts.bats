#!/usr/bin/env bats
# File: tests/setup_artefacts.bats
# Purpose: Verify install-time artefacts that the README §8 audit
#          (2026-05-09) flagged as previously unenforced.
# Project: simpleloop | Date: 2026-05-09
#
# Three tests:
#   (a) INTERVAL default = 15 when 2nd positional arg is omitted
#       (README §8 idiom S3)
#   (b) `.gitignore` ends up containing `.simpleloop/`, idempotent
#       on re-run (README §8 idiom S+3)
#   (c) Runner script `.simpleloop/run.sh` exists, is executable,
#       and contains the correct `SIMPLELOOP_PROJECT="$PROJECT_DIR"`
#       export (README §8 idiom S7)
#
# Same fake-$HOME + stub-crontab pattern as settings_merge.bats and
# migrate.bats so the user's real crontab is never touched.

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

@test "INTERVAL defaults to 15 when 2nd positional arg is omitted" {
    PROJECT="$FAKE_HOME/proj"
    run "$INSTALLER" "$PROJECT"
    [ "$status" -eq 0 ]
    # Cron line should begin with */15 — verify by grepping the stub state.
    grep -qE '^\*/15 \* \* \* \* ' "$CRONTAB_FILE"
}

@test ".gitignore is created/updated with .simpleloop/ and idempotent on re-run" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT"
    # Pre-existing .gitignore with one unrelated entry.
    echo "*.pyc" > "$PROJECT/.gitignore"

    run "$INSTALLER" "$PROJECT" 30
    [ "$status" -eq 0 ]
    grep -qxF '*.pyc' "$PROJECT/.gitignore"
    grep -qxF '.simpleloop/' "$PROJECT/.gitignore"

    # Re-run: line not duplicated.
    BEFORE=$(sha256sum "$PROJECT/.gitignore" | awk '{print $1}')
    run "$INSTALLER" "$PROJECT" 30
    [ "$status" -eq 0 ]
    AFTER=$(sha256sum "$PROJECT/.gitignore" | awk '{print $1}')
    [ "$BEFORE" = "$AFTER" ]
    [ "$(grep -cxF '.simpleloop/' "$PROJECT/.gitignore")" -eq 1 ]
}

@test "runner script .simpleloop/run.sh exists, is executable, exports project path" {
    PROJECT="$FAKE_HOME/proj"
    run "$INSTALLER" "$PROJECT" 30
    [ "$status" -eq 0 ]

    RUN_SCRIPT="$PROJECT/.simpleloop/run.sh"
    [ -f "$RUN_SCRIPT" ]
    [ -x "$RUN_SCRIPT" ]
    grep -qF "SIMPLELOOP_PROJECT=\"$PROJECT\"" "$RUN_SCRIPT"
    grep -qF 'exec "$HOME/bin/simpleloop-run.sh"' "$RUN_SCRIPT"
}

# v2 Stage 1 Task 2: the installer must surface the v1-equivalent-rigor
# escape hatch (safe-defaults.md: the conservative path must be
# discoverable in the install output, not buried in docs only).
@test "installer output names the SIMPLELOOP_PROFILE=thorough v1-rigor escape hatch" {
    PROJECT="$FAKE_HOME/proj"
    run "$INSTALLER" "$PROJECT" 30
    [ "$status" -eq 0 ]
    echo "$output" | grep -qF 'SIMPLELOOP_PROFILE=thorough'
    echo "$output" | grep -qiE 'profile|rigor|v1'
}
