#!/usr/bin/env bats
# File: tests/settings_merge.bats
# Purpose: Verify simpleloop-setup.sh merges .claude/settings.json
#          additively (spec Decisions 14 + 15, WORKPLAN T28).
# Project: simpleloop | Date: 2026-05-08
#
# Five tests:
# (a) no existing settings.json + project under fake $HOME -> file created
#     with three Edit allows and at least one sibling-deny entry
# (b) existing settings.json with hand-rules + hooks block: hand-rules and
#     hooks survive verbatim; merge is additive (set-union)
# (c) idempotent re-run: settings.json byte-stable across two installs
# (d) target NOT a direct child of $HOME: file gets allows but empty deny
#     (no sibling tree to lock down)
# (e) hidden dirs under $HOME (e.g. .config) are NOT added to deny
#
# Uses a stub `crontab` on PATH and a fake $HOME (mktemp dir) so the
# user's real crontab is never touched and sibling detection is
# deterministic.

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

@test "no existing settings.json: file created with three Edit allows + sibling-denies" {
    mkdir -p "$FAKE_HOME/sibling-a" "$FAKE_HOME/sibling-b"
    PROJECT="$FAKE_HOME/proj"

    run "$INSTALLER" "$PROJECT" 15
    [ "$status" -eq 0 ]

    SETTINGS="$PROJECT/.claude/settings.json"
    [ -f "$SETTINGS" ]

    # Three Edit allows present
    jq -e '.permissions.allow | index("Edit(HANDOFF.md)")' "$SETTINGS"
    jq -e '.permissions.allow | index("Edit(context.md)")' "$SETTINGS"
    jq -e '.permissions.allow | index("Edit(WORKPLAN.md)")' "$SETTINGS"

    # Sibling-deny set non-empty (T28 acceptance)
    [ "$(jq '.permissions.deny | length' "$SETTINGS")" -ge 2 ]

    # Sibling dirs are denied; project itself is NOT denied
    jq -e --arg s "Read($FAKE_HOME/sibling-a/**)" '.permissions.deny | index($s)' "$SETTINGS"
    jq -e --arg s "Read($FAKE_HOME/sibling-b/**)" '.permissions.deny | index($s)' "$SETTINGS"
    run jq -e --arg s "Read($PROJECT/**)" '.permissions.deny | index($s)' "$SETTINGS"
    [ "$status" -ne 0 ]
}

@test "existing settings.json: hand-rules and hooks block survive merge" {
    PROJECT="$FAKE_HOME/proj"
    mkdir -p "$PROJECT/.claude" "$FAKE_HOME/sibling-a"
    cat > "$PROJECT/.claude/settings.json" <<'EOF'
{
  "permissions": {
    "allow": ["Bash(git *)", "Edit(src/**)"],
    "deny": ["Bash(rm -rf *)"]
  },
  "hooks": {
    "PostToolUse": [
      {"matcher": "Edit", "hooks": [{"type": "command", "command": "echo hi"}]}
    ]
  }
}
EOF

    run "$INSTALLER" "$PROJECT" 15
    [ "$status" -eq 0 ]

    SETTINGS="$PROJECT/.claude/settings.json"

    # Hand-rules survived
    jq -e '.permissions.allow | index("Bash(git *)")' "$SETTINGS"
    jq -e '.permissions.allow | index("Edit(src/**)")' "$SETTINGS"
    jq -e '.permissions.deny  | index("Bash(rm -rf *)")' "$SETTINGS"

    # SimpleLoop additions present
    jq -e '.permissions.allow | index("Edit(HANDOFF.md)")' "$SETTINGS"
    jq -e --arg s "Read($FAKE_HOME/sibling-a/**)" '.permissions.deny | index($s)' "$SETTINGS"

    # Hooks block preserved
    [ "$(jq -r '.hooks.PostToolUse[0].hooks[0].command' "$SETTINGS")" = "echo hi" ]
}

@test "second install run leaves settings.json byte-identical" {
    mkdir -p "$FAKE_HOME/sibling-a"
    PROJECT="$FAKE_HOME/proj"

    "$INSTALLER" "$PROJECT" 15 >/dev/null
    SHA1=$(sha256sum "$PROJECT/.claude/settings.json" | awk '{print $1}')

    "$INSTALLER" "$PROJECT" 15 >/dev/null
    SHA2=$(sha256sum "$PROJECT/.claude/settings.json" | awk '{print $1}')

    [ "$SHA1" = "$SHA2" ]
}

@test "target not under \$HOME: allows present, sibling-deny empty" {
    OUTSIDE="$(mktemp -d)"
    PROJECT="$OUTSIDE/proj"

    run "$INSTALLER" "$PROJECT" 15
    [ "$status" -eq 0 ]

    SETTINGS="$PROJECT/.claude/settings.json"
    [ -f "$SETTINGS" ]

    # Three Edit allows still present
    jq -e '.permissions.allow | index("Edit(HANDOFF.md)")' "$SETTINGS"
    jq -e '.permissions.allow | index("Edit(context.md)")' "$SETTINGS"
    jq -e '.permissions.allow | index("Edit(WORKPLAN.md)")' "$SETTINGS"

    # Deny is empty (no $HOME-sibling tree to enumerate)
    [ "$(jq '.permissions.deny | length' "$SETTINGS")" = "0" ]

    rm -rf "$OUTSIDE"
}

@test "hidden \$HOME children are not denied" {
    mkdir -p "$FAKE_HOME/.config" "$FAKE_HOME/.cache" "$FAKE_HOME/sibling-a"
    PROJECT="$FAKE_HOME/proj"

    "$INSTALLER" "$PROJECT" 15 >/dev/null

    SETTINGS="$PROJECT/.claude/settings.json"

    # .config and .cache must NOT appear in deny list
    run jq -e --arg s "Read($FAKE_HOME/.config/**)" '.permissions.deny | index($s)' "$SETTINGS"
    [ "$status" -ne 0 ]
    run jq -e --arg s "Read($FAKE_HOME/.cache/**)"  '.permissions.deny | index($s)' "$SETTINGS"
    [ "$status" -ne 0 ]

    # ...but the visible sibling does
    jq -e --arg s "Read($FAKE_HOME/sibling-a/**)" '.permissions.deny | index($s)' "$SETTINGS"
}
