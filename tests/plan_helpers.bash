# File: tests/plan_helpers.bash
# Purpose: Shared setup for the simpleloop-plan bats files - a throwaway target repo
#          and a `claude` stub that replays the REAL captured envelope.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   The stub wraps tests/fixtures/planner_envelope.json (captured from real claude by
#   tools/planner_contract_preflight.sh) and swaps only `structured_output`, because a
#   hand-written envelope is how the 2026-09-07 defect hid (tests/agent_text_envelope.bats).
#   Per call N it records argv.N (NUL-separated) and stdin.N under $STUB_STATE, and
#   emits $STUB_OUT_DIR/out.N.json if present, else $STUB_OUT_DIR/out.json.
#   Knobs: STUB_EXIT (exit non-zero), STUB_RAW (print raw text), STUB_TOUCH (write a
#   file into the project, i.e. a planner that is not read-only).

plan_setup() {
    REPO_ROOT="$(cd "$(dirname "$BATS_TEST_FILENAME")/.." && pwd)"
    PLAN="$REPO_ROOT/bin/simpleloop-plan.py"
    FIX="$REPO_ROOT/tests/fixtures/plan"
    export FIXTURE="$REPO_ROOT/tests/fixtures/planner_envelope.json"

    PROJ="$(mktemp -d)"
    printf 'hello readme\n' > "$PROJ/README.md"
    git -C "$PROJ" init -q
    git -C "$PROJ" config user.email t@t.t
    git -C "$PROJ" config user.name t
    git -C "$PROJ" add -A
    git -C "$PROJ" commit -qm base --no-verify

    STUBDIR="$(mktemp -d)"
    export STUB_STATE="$(mktemp -d)"
    export STUB_OUT_DIR="$(mktemp -d)"
    export SIMPLELOOP_USAGE_DIR="$(mktemp -d)"
    export PATH="$STUBDIR:$PATH"
    unset STUB_EXIT STUB_RAW STUB_TOUCH SIMPLELOOP_PLAN_REPAIR
    cat > "$STUBDIR/claude" <<'STUB'
#!/usr/bin/env bash
n=$(( $(cat "$STUB_STATE/calls" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$STUB_STATE/calls"
printf '%s\0' "$@" > "$STUB_STATE/argv.$n"
cat > "$STUB_STATE/stdin.$n"
if [ -n "${STUB_TOUCH:-}" ]; then echo tampered > "$PWD/$STUB_TOUCH"; fi
if [ -n "${STUB_EXIT:-}" ]; then echo "stub failure" >&2; exit "$STUB_EXIT"; fi
if [ -n "${STUB_RAW:-}" ]; then printf '%s' "$STUB_RAW"; exit 0; fi
out="$STUB_OUT_DIR/out.$n.json"; [ -f "$out" ] || out="$STUB_OUT_DIR/out.json"
python3 - "$FIXTURE" "$out" <<'PY'
import json, sys
env = json.load(open(sys.argv[1]))
env["structured_output"] = json.load(open(sys.argv[2]))
print(json.dumps(env))
PY
STUB
    chmod +x "$STUBDIR/claude"
    make_output "$STUB_OUT_DIR/out.json"
}

plan_teardown() {
    rm -rf "$PROJ" "$STUBDIR" "$STUB_STATE" "$STUB_OUT_DIR" "$SIMPLELOOP_USAGE_DIR"
}

# make_output <dest> [workplan fixture] [spec fixture] [recommended] [extra capsule words]
make_output() {
    python3 - "$1" "${2:-$FIX/good_workplan.md}" "${3:-$FIX/good_spec.md}" "${4:-GO}" "${5:-0}" <<'PY'
import json, sys
dest, wp, spec, rec, pad = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5])
out = {
    "slug": "add-smoke-script",
    "spec_md": open(spec).read(),
    "workplan_md": open(wp).read() if wp != "-" else "",
    "capsule": {
        "problem": "Nothing proves the wiring.",
        "proposal": "Add a smoke script." + " word" * pad,
        "why": "Smallest proof.",
        "scope_changes": "tools/smoke.sh",
        "scope_unchanged": "The runner.",
        "risk": "Low",
        "risk_why": "One new script.",
        "recommended": rec,
        "question": "",
    },
}
json.dump(out, open(dest, "w"))
PY
}

proposal_dir() {
    ls -d "$PROJ"/.simpleloop/proposals/*/ | head -1 | sed 's:/$::'
}
