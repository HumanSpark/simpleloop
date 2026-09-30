#!/usr/bin/env python3
# File: bin/simpleloop-plan.py
# Purpose: Turn a rough owner request into a read-only-investigated spec, WORKPLAN and
#          one-minute approval capsule, then record the owner's GO / MODIFY / DEFER.
# Project: simpleloop | Date: 2026-09-30
#
# Overview:
#   The front end of SimpleLoop. The loop executes a human-owned WORKPLAN; this tool
#   writes that WORKPLAN for the human to approve. It never starts the loop, commits or
#   pushes. Spec: docs/plans/2026-09-30-plan-and-approve-front-end.md.
#
#   new     rough request -> planner (real `claude -p`, read-only) -> lint -> capsule
#   modify  owner note -> next revision of the same proposal (the note overrides)
#   go      approved revision -> WORKPLAN.md + docs/plans/<date>-<slug>.md, uncommitted
#   defer   record why, close the proposal
#   list / show
#
#   Artefacts live in the TARGET project, in .simpleloop/proposals/<id>/, which is
#   made self-ignoring. Nothing is ever written into the simpleloop repo.
#
#   Read-only is two layers, and neither is claimed to be more than it is:
#     1. Prevention by configuration (planner_argv): no setting sources, so no user or
#        project allow-list is inherited (measured 2026-09-30: with default sources the
#        user-level `Bash(git *)` let a -p planner COMMIT); --strict-mcp-config, so no
#        mail, calendar or repo-write MCP tools; only Read/Grep/Glob plus an allow-list
#        of read-only git verbs; no Write tool at all, because output is structured.
#     2. Detection (snapshot): HEAD, every ref, and the worktree tree OID before and
#        after. Any difference marks the proposal TAINTED and exits 3. Nothing is
#        auto-reverted. Writes outside the repository are not detected.
#
#   Exit codes, each meaning one thing, none meaning "no plan needed":
#     0 produced and lint passed   2 produced but lint refused (or decision refused)
#     3 project mutated (TAINTED)  4 planner unavailable, failed or malformed
#
#   Operator-side tool (like simpleloop-review.py), so Python stdlib is allowed; D4's
#   bash-only rule governs the cron runner. Dependencies: git, claude, python3.

from __future__ import annotations

import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
import tempfile
import time
from datetime import datetime
from pathlib import Path

SL_ROOT = Path(
    os.environ.get("SIMPLELOOP_HOME") or Path(__file__).resolve().parent.parent
)
PROMPT_FILE = SL_ROOT / "templates" / "prompts" / "planner.md"
SCHEMA_FILE = SL_ROOT / "templates" / "planner-schema.json"

EXIT_OK, EXIT_REFUSED, EXIT_TAINTED, EXIT_UNAVAILABLE = 0, 2, 3, 4
DEFAULT_MODEL = "claude-opus-5-5"
HEARTBEAT_SECONDS = 30
CAPSULE_MAX_WORDS = 200

# Read-only git verbs only. `git *` would include commit/push/reset; that is exactly
# the grant the user settings carry and why setting sources are switched off.
READONLY_BASH = [
    "Bash(git log:*)",
    "Bash(git show:*)",
    "Bash(git diff:*)",
    "Bash(git grep:*)",
    "Bash(git ls-files:*)",
    "Bash(git status:*)",
    "Bash(git blame:*)",
    "Bash(git rev-parse:*)",
    "Bash(ls:*)",
    "Bash(wc:*)",
]

SPEC_HEADINGS = [
    "Goal",
    "Scope",
    "Decisions Made",
    "Constraints",
    "Prior Art",
    "Dependencies",
    "Acceptance Criteria",
    "Open Questions",
]
CAPSULE_KEYS = [
    "problem",
    "proposal",
    "why",
    "scope_changes",
    "scope_unchanged",
    "risk",
    "risk_why",
    "recommended",
    "question",
]
TERMINAL_DECISIONS = ("GO", "DEFER")


class PlanError(Exception):
    """A refusal or failure with a hint and the exit code it maps to."""

    def __init__(self, message: str, hint: str, code: int = EXIT_UNAVAILABLE) -> None:
        super().__init__(message)
        self.hint = hint
        self.code = code


# ---------------------------------------------------------------- git helpers


def _git(project: Path, *args: str, env: dict[str, str] | None = None) -> str:
    proc = subprocess.run(
        ["git", "-C", str(project), *args],
        capture_output=True,
        text=True,
        env=env,
    )
    if proc.returncode != 0:
        raise PlanError(
            f"git {' '.join(args)} failed in {project}: {proc.stderr.strip()}",
            hint="run the same git command by hand in the project to see why",
        )
    return proc.stdout.strip()


def resolve_project(raw: str | None) -> Path:
    project = Path(raw or os.getcwd()).expanduser().resolve()
    if not project.is_dir():
        raise PlanError(
            f"project {project} is not a directory",
            hint="pass --project <path to a git repository>",
        )
    probe = subprocess.run(
        ["git", "-C", str(project), "rev-parse", "--show-toplevel"],
        capture_output=True,
        text=True,
    )
    if probe.returncode != 0:
        raise PlanError(
            f"{project} is not a git repository",
            hint="the planner snapshots the repo to prove it stayed read-only; git init and commit first",
        )
    top = Path(probe.stdout.strip()).resolve()
    head = subprocess.run(
        ["git", "-C", str(top), "rev-parse", "--verify", "HEAD"],
        capture_output=True,
        text=True,
    )
    if head.returncode != 0:
        raise PlanError(
            f"{top} has no commits",
            hint="make an initial commit; with no HEAD the read-only snapshot has nothing to compare",
        )
    return top


def snapshot(project: Path) -> dict[str, str]:
    """HEAD, a digest of every ref, and the worktree tree OID (temporary index).

    Same recipe as `_ci_candidate_id` in bin/simpleloop-run.sh, without the candidate
    policy filter: here EVERY non-ignored path counts, because the planner may change none.
    """
    head = _git(project, "rev-parse", "HEAD")
    refs = _git(project, "for-each-ref", "--format=%(refname) %(objectname)")
    with tempfile.TemporaryDirectory(prefix="simpleloop-plan-idx.") as td:
        env = dict(os.environ, GIT_INDEX_FILE=str(Path(td) / "index"))
        _git(project, "read-tree", "HEAD", env=env)
        _git(project, "add", "-A", env=env)
        tree = _git(project, "write-tree", env=env)
    return {
        "head": head,
        "refs": hashlib.sha256(refs.encode()).hexdigest(),
        "tree": tree,
    }


# ---------------------------------------------------------------- proposals


def proposals_root(project: Path) -> Path:
    root = project / ".simpleloop" / "proposals"
    root.mkdir(parents=True, exist_ok=True)
    # Self-ignoring: a project that never ran simpleloop-setup has no `.simpleloop/`
    # line in .gitignore, and proposals of a private project must never be committed
    # by accident. This file is itself ignored by its own `*`.
    ignore = project / ".simpleloop" / ".gitignore"
    if not ignore.exists():
        ignore.write_text("*\n")
    return root


def slugify(text: str, limit: int = 40) -> str:
    slug = re.sub(r"[^a-z0-9]+", "-", text.lower()).strip("-")
    return (slug[:limit].rstrip("-")) or "plan"


def find_proposal(project: Path, ident: str) -> Path:
    root = proposals_root(project)
    matches = sorted(
        p for p in root.iterdir() if p.is_dir() and p.name.startswith(ident)
    )
    if len(matches) == 1:
        return matches[0]
    names = ", ".join(p.name for p in matches) or "none"
    raise PlanError(
        f"proposal id {ident!r} matched {len(matches)} proposals in {root} ({names})",
        hint="run `simpleloop-plan list` and pass a longer, unique id prefix",
        code=EXIT_REFUSED,
    )


def revisions(proposal: Path) -> list[Path]:
    revs = [
        p for p in proposal.iterdir() if p.is_dir() and re.fullmatch(r"r\d+", p.name)
    ]
    return sorted(revs, key=lambda p: int(p.name[1:]))


def read_kv(path: Path) -> dict[str, str]:
    out: dict[str, str] = {}
    for line in path.read_text().splitlines():
        if "=" in line:
            k, v = line.split("=", 1)
            out[k] = v
    return out


def write_kv(path: Path, data: dict[str, str]) -> None:
    path.write_text("".join(f"{k}={v}\n" for k, v in data.items()))


def decisions(proposal: Path) -> list[dict[str, str]]:
    log = proposal / "decision.log"
    if not log.exists():
        return []
    rows = []
    for line in log.read_text().splitlines():
        ts, rev, decision, note, workplan_id = (
            line.split("|", 4) + ["", "", "", "", ""]
        )[:5]
        rows.append(
            {
                "ts": ts,
                "rev": rev,
                "decision": decision,
                "note": note,
                "workplan_id": workplan_id,
            }
        )
    return rows


def append_decision(
    proposal: Path, rev: str, decision: str, note: str, workplan_id: str = ""
) -> None:
    clean = note.replace("|", "/").replace("\n", " ")
    with (proposal / "decision.log").open("a") as fh:
        fh.write(
            f"{datetime.now().astimezone().isoformat(timespec='seconds')}|{rev}|{decision}|{clean}|{workplan_id}\n"
        )


def terminal_decision(proposal: Path) -> dict[str, str] | None:
    for row in decisions(proposal):
        if row["decision"] in TERMINAL_DECISIONS:
            return row
    return None


# ---------------------------------------------------------------- planner call


def planner_argv(model: str, add_dirs: list[Path]) -> list[str]:
    """The exact claude invocation. The user message goes on STDIN: --allowedTools is
    variadic and would swallow a trailing positional prompt."""
    if not PROMPT_FILE.is_file() or not SCHEMA_FILE.is_file():
        raise PlanError(
            f"planner prompt or schema missing under {SL_ROOT / 'templates'}",
            hint="install with a symlink (ln -s <simpleloop>/bin/simpleloop-plan.py ~/bin/simpleloop-plan), not a copy, or set SIMPLELOOP_HOME",
        )
    schema = json.dumps(json.loads(SCHEMA_FILE.read_text()))
    argv = [
        os.environ.get("SIMPLELOOP_CLAUDE_BIN", "claude"),
        "-p",
        "--model",
        model,
        "--setting-sources",
        "",
        "--strict-mcp-config",
        "--tools",
        "Read,Grep,Glob,Bash",
        "--permission-mode",
        "default",
        "--output-format",
        "json",
        "--json-schema",
        schema,
        "--append-system-prompt-file",
        str(PROMPT_FILE),
    ]
    for d in add_dirs:
        argv += ["--add-dir", str(d)]
    argv += ["--allowedTools", *READONLY_BASH]
    return argv


def run_planner(
    project: Path,
    message: str,
    rev_dir: Path,
    model: str,
    add_dirs: list[Path],
    tag: str,
) -> dict:
    """Invoke claude, heartbeat while waiting, return the parsed envelope."""
    timeout = int(os.environ.get("SIMPLELOOP_PLAN_TIMEOUT", "1800"))
    argv = planner_argv(model, add_dirs)
    out_path = rev_dir / f"envelope{tag}.json"
    err_path = rev_dir / f"stderr{tag}.txt"
    start = time.monotonic()
    print(
        f"[planner] {model} investigating {project.name} (timeout {timeout}s)",
        file=sys.stderr,
        flush=True,
    )
    try:
        with out_path.open("w") as out, err_path.open("w") as err:
            proc = subprocess.Popen(
                argv,
                cwd=project,
                stdin=subprocess.PIPE,
                stdout=out,
                stderr=err,
                text=True,
            )
            assert proc.stdin is not None
            proc.stdin.write(message)
            proc.stdin.close()
            next_beat = HEARTBEAT_SECONDS
            while proc.poll() is None:
                elapsed = time.monotonic() - start
                if elapsed > timeout:
                    proc.kill()
                    proc.wait()
                    raise PlanError(
                        f"planner exceeded {timeout}s and was killed",
                        hint="raise SIMPLELOOP_PLAN_TIMEOUT or narrow the request",
                    )
                if elapsed >= next_beat:
                    print(
                        f"[planner] {int(elapsed)}s elapsed, waiting on claude",
                        file=sys.stderr,
                        flush=True,
                    )
                    next_beat += HEARTBEAT_SECONDS
                time.sleep(0.5)
    except FileNotFoundError as exc:
        raise PlanError(
            f"cannot start {argv[0]}: {exc}",
            hint="install Claude Code or set SIMPLELOOP_CLAUDE_BIN",
        ) from exc
    elapsed = int(time.monotonic() - start)
    print(
        f"[planner] finished in {elapsed}s (exit {proc.returncode})",
        file=sys.stderr,
        flush=True,
    )
    raw = out_path.read_text()
    if proc.returncode != 0:
        raise PlanError(
            f"claude exited {proc.returncode}",
            hint=f"read {err_path} and {out_path}",
        )
    try:
        envelope = json.loads(raw)
    except json.JSONDecodeError as exc:
        raise PlanError(
            f"claude output is not JSON ({exc})",
            hint=f"read {out_path}; the planner expects --output-format json",
        ) from exc
    if not isinstance(envelope, dict) or envelope.get("is_error") is not False:
        raise PlanError(
            "claude reported an error or returned an unexpected envelope",
            hint=f"read {out_path} (subtype/api_error_status)",
        )
    record_usage(project, model, envelope)
    return envelope


def record_usage(project: Path, model: str, envelope: dict) -> None:
    """One record per call, in the runner's usage shape. budget_scope is max_quota on
    purpose: planning spends the same Max quota the daily admission budget protects,
    so it COUNTS against that budget (a big plan can make the night's loop halt sooner)."""
    usage = envelope.get("usage")
    if not isinstance(usage, dict):
        print(
            "[planner] WARNING: envelope carries no usage block; nothing recorded",
            file=sys.stderr,
        )
        return
    inp = int(usage.get("input_tokens", 0))
    cc = int(usage.get("cache_creation_input_tokens", 0))
    cr = int(usage.get("cache_read_input_tokens", 0))
    outp = int(usage.get("output_tokens", 0))
    total_in = inp + cc + cr
    record = {
        "ts": datetime.now().astimezone().strftime("%Y-%m-%dT%H:%M:%S%z"),
        "project": project.name,
        "mode": "planner",
        "model": model,
        "model_family": model.split("-")[1]
        if model.startswith("claude-") and "-" in model
        else "unknown",
        "input_tokens": inp,
        "cache_creation_input_tokens": cc,
        "cache_read_input_tokens": cr,
        "output_tokens": outp,
        "quota_tokens": inp + cc + outp,
        "cache_hit_ratio": round(cr / total_in, 4) if total_in else 0,
        "total_cost_usd": envelope.get("total_cost_usd", 0),
        "is_regrounding": 0,
        "exit_code": 0,
        "provider": "anthropic",
        "budget_scope": "max_quota",
    }
    usage_dir = Path(
        os.environ.get("SIMPLELOOP_USAGE_DIR", Path.home() / ".simpleloop" / "usage")
    )
    usage_dir.mkdir(parents=True, exist_ok=True)
    with (usage_dir / f"{datetime.now():%Y-%m-%d}.jsonl").open("a") as fh:
        fh.write(json.dumps(record, separators=(",", ":")) + "\n")


def validate_output(envelope: dict, where: Path) -> dict:
    out = envelope.get("structured_output")
    problems: list[str] = []
    if not isinstance(out, dict):
        problems.append("structured_output missing or not an object")
    else:
        for key, typ in (
            ("slug", str),
            ("spec_md", str),
            ("workplan_md", str),
            ("capsule", dict),
        ):
            if not isinstance(out.get(key), typ):
                problems.append(f"{key} missing or not a {typ.__name__}")
        cap = out.get("capsule")
        if isinstance(cap, dict):
            for key in CAPSULE_KEYS:
                if not isinstance(cap.get(key), str):
                    problems.append(f"capsule.{key} missing or not a string")
            if cap.get("risk") not in ("Low", "Medium", "High"):
                problems.append(f"capsule.risk {cap.get('risk')!r} not Low/Medium/High")
            if cap.get("recommended") not in ("GO", "MODIFY", "DEFER"):
                problems.append(
                    f"capsule.recommended {cap.get('recommended')!r} not GO/MODIFY/DEFER"
                )
    if problems:
        raise PlanError(
            "planner output malformed: " + "; ".join(problems),
            hint=f"read {where}; the schema is templates/planner-schema.json",
        )
    return out  # type: ignore[return-value]


# ---------------------------------------------------------------- lint


def parse_tasks(workplan: str) -> list[dict]:
    """Each `- [ ]`/`- [x]` line starts a task; indented lines continue it."""
    tasks: list[dict] = []
    current: dict | None = None
    for line in workplan.splitlines():
        m = re.match(r"^\s*- \[( |x|X)\] (.*)$", line)
        if m:
            current = {"text": m.group(2), "done": m.group(1) != " "}
            tasks.append(current)
        elif current is not None and line.startswith(("  ", "\t")) and line.strip():
            current["text"] += " " + line.strip()
        elif not line.strip() or line.startswith("#"):
            current = None if line.startswith("#") else current
    for t in tasks:
        head = t["text"][:80].upper()
        t["gate"] = "STAGE GATE" in head or "INSTALL GATE" in head
    return tasks


_PATH_RE = re.compile(
    r"(?<![\w/.~-])((?:\.{1,2}/)?[\w.-]+(?:/[\w.-]+)+/?|[\w-]+(?:\.[\w-]+)*\.(?:sh|py|md|toml|json|ya?ml|bats|txt|service|timer))(?![\w/-])"
)
_MAKE_RE = re.compile(r"\bmake ([A-Za-z0-9_.-]+)")


def gate_artifacts(text: str) -> list[str]:
    found = []
    for m in _PATH_RE.finditer(text):
        tok = m.group(1).rstrip("/.")
        if "://" in text[max(0, m.start() - 8) : m.start() + 3] or tok.startswith(
            ("/", "~")
        ):
            continue
        if re.fullmatch(r"\d+(\.\d+)*", tok) or "/" not in tok and "." not in tok:
            continue
        found.append(tok)
    found += [f"make {t}" for t in _MAKE_RE.findall(text)]
    return found


def artifact_known(project: Path, base: str, tok: str, earlier: str) -> bool:
    if tok in earlier:
        return True
    if tok.startswith("make "):
        target = tok.split(" ", 1)[1]
        mk = subprocess.run(
            ["git", "-C", str(project), "show", f"{base}:Makefile"],
            capture_output=True,
            text=True,
        )
        return (
            mk.returncode == 0
            and re.search(rf"^{re.escape(target)}\s*:", mk.stdout, re.M) is not None
        )
    probe = subprocess.run(
        ["git", "-C", str(project), "cat-file", "-e", f"{base}:{tok}"],
        capture_output=True,
    )
    return probe.returncode == 0


def section_body(spec: str, heading: str) -> str | None:
    m = re.search(
        rf"^#+\s*{re.escape(heading)}\s*$(.*?)(?=^#+\s|\Z)", spec, re.M | re.S | re.I
    )
    return None if m is None else m.group(1).strip()


def capsule_words(cap: dict) -> int:
    return sum(len(str(cap.get(k, "")).split()) for k in CAPSULE_KEYS)


def lint(out: dict, project: Path, base: str) -> list[str]:
    reasons: list[str] = []
    spec, workplan, cap = out["spec_md"], out["workplan_md"], out["capsule"]
    for heading in SPEC_HEADINGS:
        if section_body(spec, heading) is None:
            reasons.append(f"L5 spec missing heading '## {heading}'")
    if not re.search(r"(^|\*\*)Why[: ]", spec, re.M | re.I):
        reasons.append(
            "L5 spec missing a 'Why:' line (the pre-commit hook refuses it in docs/plans/)"
        )
    if not re.search(r"(^|\*\*)Trigger[: ]", spec, re.M | re.I):
        reasons.append(
            "L5 spec missing a 'Trigger:' line (the pre-commit hook refuses it in docs/plans/)"
        )
    words = capsule_words(cap)
    if words > CAPSULE_MAX_WORDS:
        reasons.append(f"L6 capsule is {words} words (limit {CAPSULE_MAX_WORDS})")
    open_q = section_body(spec, "Open Questions")
    if not workplan.strip():
        if cap["recommended"] == "GO":
            reasons.append("L7 recommends GO but returned no WORKPLAN")
        return reasons
    if open_q and cap["recommended"] == "GO":
        reasons.append("L7 recommends GO while the spec lists Open Questions")
    if "REPLACE WITH" in workplan:
        reasons.append("L2 WORKPLAN still contains a 'REPLACE WITH' placeholder")
    tasks = parse_tasks(workplan)
    if not [t for t in tasks if not t["gate"]]:
        reasons.append("L1 WORKPLAN has no non-gate tasks")
    if not [t for t in tasks if t["gate"]]:
        reasons.append("L4 WORKPLAN has no STAGE GATE")
    earlier = ""
    for n, t in enumerate(tasks, 1):
        label = re.match(r"(Task \S+?):", t["text"])
        name = label.group(1) if label else f"task #{n}"
        if t["gate"]:
            for tok in gate_artifacts(t["text"]):
                if not artifact_known(project, base, tok, earlier):
                    reasons.append(
                        f"L3 {name} (gate) names `{tok}`, which no earlier task builds and which is not in the repo"
                    )
        else:
            if "Done when:" not in t["text"]:
                reasons.append(f"L1 {name} has no 'Done when:'")
            earlier += " " + t["text"]
    return reasons


# ---------------------------------------------------------------- capsule


def render_capsule(
    proposal: Path,
    rev: str,
    project: Path,
    base: str,
    out: dict,
    lint_reasons: list[str],
) -> str:
    cap = out["capsule"]
    tasks = parse_tasks(out["workplan_md"])
    gates = sum(1 for t in tasks if t["gate"])
    status = "PASS" if not lint_reasons else "FAILED"
    pid = proposal.name
    lines = [
        f"PROPOSAL {pid} {rev} · {project.name} @ {base[:7]} · lint {status} · {len(tasks)} tasks ({gates} gates)",
        "",
    ]
    if lint_reasons:
        lines += (
            ["LINT FAILED - do not GO this revision:"]
            + [f"  - {r}" for r in lint_reasons]
            + [""]
        )
    lines += [
        "Problem",
        f"  {cap['problem']}",
        "Proposal",
        f"  {cap['proposal']}",
        "Why this approach",
        f"  {cap['why']}",
        "Scope",
        f"  Changes: {cap['scope_changes']}",
        f"  Unchanged: {cap['scope_unchanged']}",
        "Risk",
        f"  {cap['risk']} - {cap['risk_why']}",
        "Decision",
        f"  Recommended: {cap['recommended']}",
    ]
    if cap["question"].strip():
        lines.append(f"  Question: {cap['question'].strip()}")
    rd = proposal / rev
    lines += [
        "",
        f"Reply:  simpleloop-plan go {pid}",
        f'        simpleloop-plan modify {pid} "<what to change>"',
        f'        simpleloop-plan defer {pid} "<why>"',
        f"Full plan: {rd / 'WORKPLAN.md'}  (spec: {rd / 'spec.md'})",
    ]
    return "\n".join(lines) + "\n"


# ---------------------------------------------------------------- one revision


def produce_revision(
    project: Path, proposal: Path, message: str, model: str, add_dirs: list[Path]
) -> int:
    existing = revisions(proposal)
    rev = f"r{int(existing[-1].name[1:]) + 1 if existing else 1}"
    rev_dir = proposal / rev
    rev_dir.mkdir()
    (rev_dir / "message.md").write_text(message)
    before = snapshot(project)
    meta = {
        "BASE_SHA": before["head"],
        "TREE_BEFORE": before["tree"],
        "REFS_BEFORE": before["refs"],
        "WORKPLAN_AT_PLAN": _workplan_id(project),
        "MODEL": model,
        "STARTED": datetime.now().astimezone().isoformat(timespec="seconds"),
        "SIMPLELOOP_COMMIT": _simpleloop_commit(),
        "REPAIR_ATTEMPTED": "0",
    }
    write_kv(rev_dir / "meta", meta)
    (rev_dir / "state").write_text("RUNNING\n")

    def attempt(msg: str, tag: str) -> dict:
        try:
            env = run_planner(project, msg, rev_dir, model, add_dirs, tag)
        except PlanError:
            (rev_dir / "state").write_text("FAILED\n")
            raise
        _check_untouched(project, before, rev_dir, meta)
        try:
            return validate_output(env, rev_dir / f"envelope{tag}.json")
        except PlanError:
            (rev_dir / "state").write_text("FAILED\n")
            raise

    out = attempt(message, "")
    reasons = lint(out, project, before["head"])
    if reasons and os.environ.get("SIMPLELOOP_PLAN_REPAIR", "1") != "0":
        print(
            f"[planner] lint refused {len(reasons)} item(s); one repair pass",
            file=sys.stderr,
            flush=True,
        )
        (rev_dir / "lint.attempt1.txt").write_text("\n".join(reasons) + "\n")
        meta["REPAIR_ATTEMPTED"] = "1"
        write_kv(rev_dir / "meta", meta)
        repair = (
            message
            + "\n\n# YOUR PREVIOUS OUTPUT FAILED THESE DETERMINISTIC CHECKS\n\n"
            + "\n".join(f"- {r}" for r in reasons)
            + "\n\nFix every item and return the complete corrected output. Previous output:\n\n"
            + json.dumps(out, indent=1)
        )
        out = attempt(repair, ".repair")
        reasons = lint(out, project, before["head"])

    (rev_dir / "spec.md").write_text(out["spec_md"])
    (rev_dir / "WORKPLAN.md").write_text(out["workplan_md"])
    (rev_dir / "capsule.json").write_text(json.dumps(out["capsule"], indent=1) + "\n")
    (rev_dir / "slug").write_text(slugify(out["slug"], 48) + "\n")
    (rev_dir / "lint.txt").write_text(
        "PASS\n" if not reasons else "FAILED\n" + "\n".join(reasons) + "\n"
    )
    capsule = render_capsule(proposal, rev, project, before["head"], out, reasons)
    (rev_dir / "capsule.md").write_text(capsule)
    (rev_dir / "state").write_text("PRODUCED\n" if not reasons else "LINT_FAILED\n")
    meta["FINISHED"] = datetime.now().astimezone().isoformat(timespec="seconds")
    write_kv(rev_dir / "meta", meta)
    print(capsule)
    return EXIT_OK if not reasons else EXIT_REFUSED


def _check_untouched(
    project: Path, before: dict[str, str], rev_dir: Path, meta: dict[str, str]
) -> None:
    after = snapshot(project)
    meta.update(
        {
            "TREE_AFTER": after["tree"],
            "REFS_AFTER": after["refs"],
            "HEAD_AFTER": after["head"],
        }
    )
    write_kv(rev_dir / "meta", meta)
    if after != before:
        changed = [k for k in before if before[k] != after[k]]
        status = subprocess.run(
            ["git", "-C", str(project), "status", "--porcelain"],
            capture_output=True,
            text=True,
        ).stdout
        (rev_dir / "state").write_text("TAINTED\n")
        (rev_dir / "tainted.txt").write_text(
            f"changed: {', '.join(changed)}\n\ngit status --porcelain:\n{status}"
        )
        raise PlanError(
            f"the project changed while the planner ran ({', '.join(changed)}); proposal discarded",
            hint=f"inspect {rev_dir / 'tainted.txt'} and `git status`; nothing was reverted",
            code=EXIT_TAINTED,
        )


def _workplan_id(project: Path) -> str:
    wp = project / "WORKPLAN.md"
    if not wp.exists():
        return "absent"
    return _git(project, "hash-object", str(wp))


def _simpleloop_commit() -> str:
    proc = subprocess.run(
        ["git", "-C", str(SL_ROOT), "rev-parse", "--short", "HEAD"],
        capture_output=True,
        text=True,
    )
    return proc.stdout.strip() if proc.returncode == 0 else "unknown"


def _add_dirs(args: argparse.Namespace) -> list[Path]:
    # Home covers sibling repos and ~/.claude/skills (the WORKPLAN rules the prompt reads).
    dirs = [Path.home()] + [
        Path(d).expanduser().resolve() for d in (args.add_dir or [])
    ]
    return list(dict.fromkeys(dirs))


# ---------------------------------------------------------------- subcommands


def cmd_new(args: argparse.Namespace) -> int:
    project = resolve_project(args.project)
    request = (
        Path(args.request_file).read_text()
        if args.request_file
        else " ".join(args.request)
    )
    if not request.strip():
        raise PlanError(
            "empty request",
            hint='simpleloop-plan new "<rough problem description>"',
            code=EXIT_REFUSED,
        )
    root = proposals_root(project)
    pid = f"{datetime.now():%Y%m%d-%H%M%S}-{slugify(request, 32)}"
    proposal = root / pid
    proposal.mkdir()
    (proposal / "request.md").write_text(request.strip() + "\n")
    message = (
        f"# Owner request\n\n{request.strip()}\n\n"
        f"Repository: {project} (you are running in it). Today is {datetime.now():%Y-%m-%d}.\n"
    )
    print(f"[planner] proposal {pid}", file=sys.stderr)
    return produce_revision(project, proposal, message, args.model, _add_dirs(args))


def cmd_modify(args: argparse.Namespace) -> int:
    project = resolve_project(args.project)
    proposal = find_proposal(project, args.id)
    done = terminal_decision(proposal)
    if done:
        raise PlanError(
            f"proposal {proposal.name} is already decided ({done['decision']} at {done['ts']})",
            hint="start a new proposal with `simpleloop-plan new`",
            code=EXIT_REFUSED,
        )
    revs = revisions(proposal)
    if not revs:
        raise PlanError(
            f"proposal {proposal.name} has no revisions",
            hint="start again with `new`",
            code=EXIT_REFUSED,
        )
    note = " ".join(args.note).strip()
    append_decision(proposal, revs[-1].name, "MODIFY", note or "(re-ground)")
    notes = [r["note"] for r in decisions(proposal) if r["decision"] == "MODIFY"]
    last = revs[-1]
    prev_spec = (
        (last / "spec.md").read_text() if (last / "spec.md").exists() else "(none)"
    )
    prev_wp = (
        (last / "WORKPLAN.md").read_text()
        if (last / "WORKPLAN.md").exists()
        else "(none)"
    )
    message = (
        f"# Owner request\n\n{(proposal / 'request.md').read_text().strip()}\n\n"
        f"Repository: {project} (you are running in it). Today is {datetime.now():%Y-%m-%d}.\n\n"
        "# Owner notes on previous revisions (these OVERRIDE the previous plan, in order)\n\n"
        + "\n".join(f"{i}. {n}" for i, n in enumerate(notes, 1))
        + f"\n\n# Previous spec ({last.name})\n\n{prev_spec}\n\n# Previous WORKPLAN ({last.name})\n\n{prev_wp}\n"
    )
    return produce_revision(project, proposal, message, args.model, _add_dirs(args))


def _loop_live(project: Path) -> str | None:
    state = project / ".simpleloop" / "state"
    if not state.exists():
        return None
    status = read_kv(state).get("STATUS", "")
    return status if status in ("READY", "BLOCKED") else None


def cmd_go(args: argparse.Namespace) -> int:
    project = resolve_project(args.project)
    proposal = find_proposal(project, args.id)
    done = terminal_decision(proposal)
    if done:
        raise PlanError(
            f"proposal {proposal.name} is already decided ({done['decision']} at {done['ts']})",
            hint="nothing to do; start a new proposal for new work",
            code=EXIT_REFUSED,
        )
    revs = revisions(proposal)
    if not revs:
        raise PlanError(
            f"proposal {proposal.name} has no revisions",
            hint="run `new` again",
            code=EXIT_REFUSED,
        )
    rev = revs[-1]
    state = (
        (rev / "state").read_text().strip() if (rev / "state").exists() else "UNKNOWN"
    )
    if state != "PRODUCED":
        raise PlanError(
            f"latest revision {rev.name} is {state}, not a lint-clean plan",
            hint=f'fix it with `simpleloop-plan modify {proposal.name} "<note>"`',
            code=EXIT_REFUSED,
        )
    workplan = (rev / "WORKPLAN.md").read_text()
    if not workplan.strip():
        raise PlanError(
            f"{rev.name} carries no WORKPLAN (the planner recommended MODIFY or DEFER)",
            hint="answer its question with `modify`, or `defer` it",
            code=EXIT_REFUSED,
        )
    live = _loop_live(project)
    if live:
        raise PlanError(
            f"the loop is live on {project.name} (STATUS={live}); replacing WORKPLAN.md mid-run changes SPEC_ID",
            hint="wait for the loop to halt or complete, or stop it (crontab), then GO",
            code=EXIT_REFUSED,
        )
    meta = read_kv(rev / "meta")
    head = _git(project, "rev-parse", "HEAD")
    if head != meta["BASE_SHA"] and not args.stale_ok:
        raise PlanError(
            f"HEAD moved since planning ({meta['BASE_SHA'][:7]} -> {head[:7]}); the plan's claims may be stale",
            hint=f"re-ground with `simpleloop-plan modify {proposal.name}` (no note), or pass --stale-ok",
            code=EXIT_REFUSED,
        )
    target_wp = project / "WORKPLAN.md"
    if target_wp.exists():
        open_tasks = [t for t in parse_tasks(target_wp.read_text()) if not t["done"]]
        if open_tasks and not args.replace:
            raise PlanError(
                f"existing WORKPLAN.md has {len(open_tasks)} open task(s)",
                hint="finish or archive it first, or pass --replace to overwrite it (git keeps the old one if committed)",
                code=EXIT_REFUSED,
            )
    slug = (rev / "slug").read_text().strip()
    spec_path = project / "docs" / "plans" / f"{datetime.now():%Y-%m-%d}-{slug}.md"
    if spec_path.exists():
        raise PlanError(
            f"{spec_path} already exists",
            hint="rename or remove it, then GO again",
            code=EXIT_REFUSED,
        )
    spec_path.parent.mkdir(parents=True, exist_ok=True)
    spec_path.write_text((rev / "spec.md").read_text())
    target_wp.write_text(workplan)
    append_decision(
        proposal, rev.name, "GO", " ".join(args.note).strip(), _workplan_id(project)
    )
    rel_spec = spec_path.relative_to(project)
    print(f"GO recorded for {proposal.name} {rev.name}.")
    print(f"Wrote (uncommitted): WORKPLAN.md, {rel_spec}")
    print("Not done: no commit, no loop start. To commit:")
    print(
        f'  git -C {project} commit -m "docs(plans): add {slug} spec and WORKPLAN" -- WORKPLAN.md {rel_spec}'
    )
    if (project / ".simpleloop" / "run.sh").exists():
        print(
            "This project already has SimpleLoop runtime state from an earlier run; review .simpleloop/ before restarting the loop."
        )
    else:
        print("To start the loop (after committing):")
        print(f"  {SL_ROOT / 'bin' / 'simpleloop-setup.sh'} {project} 15")
    return EXIT_OK


def cmd_defer(args: argparse.Namespace) -> int:
    project = resolve_project(args.project)
    proposal = find_proposal(project, args.id)
    reason = " ".join(args.reason).strip()
    if not reason:
        raise PlanError(
            "defer needs a reason",
            hint=f'simpleloop-plan defer {proposal.name} "<why>"',
            code=EXIT_REFUSED,
        )
    done = terminal_decision(proposal)
    if done:
        raise PlanError(
            f"proposal {proposal.name} is already decided ({done['decision']})",
            hint="nothing to do",
            code=EXIT_REFUSED,
        )
    revs = revisions(proposal)
    append_decision(proposal, revs[-1].name if revs else "-", "DEFER", reason)
    print(f"DEFER recorded for {proposal.name}: {reason}")
    return EXIT_OK


def cmd_list(args: argparse.Namespace) -> int:
    project = resolve_project(args.project)
    root = proposals_root(project)
    rows = sorted(p for p in root.iterdir() if p.is_dir())
    if not rows:
        print(f"No proposals in {root}.")
        return EXIT_OK
    for p in rows:
        revs = revisions(p)
        last = revs[-1] if revs else None
        state = (
            (last / "state").read_text().strip()
            if last and (last / "state").exists()
            else "-"
        )
        rec = "-"
        if last and (last / "capsule.json").exists():
            rec = json.loads((last / "capsule.json").read_text()).get(
                "recommended", "-"
            )
        decided = terminal_decision(p)
        print(
            f"{p.name}  {last.name if last else '-'}  {state}  rec={rec}  decision={decided['decision'] if decided else 'open'}"
        )
    return EXIT_OK


def cmd_show(args: argparse.Namespace) -> int:
    project = resolve_project(args.project)
    proposal = find_proposal(project, args.id)
    revs = revisions(proposal)
    if not revs or not (revs[-1] / "capsule.md").exists():
        state = (
            (revs[-1] / "state").read_text().strip()
            if revs and (revs[-1] / "state").exists()
            else "none"
        )
        raise PlanError(
            f"{proposal.name} has no capsule (latest revision state: {state})",
            hint=f"see {proposal}",
            code=EXIT_REFUSED,
        )
    print((revs[-1] / "capsule.md").read_text(), end="")
    for row in decisions(proposal):
        print(f"{row['ts']} {row['rev']} {row['decision']} {row['note']}")
    return EXIT_OK


def cmd_argv(args: argparse.Namespace) -> int:
    """Print the planner invocation, NUL-separated, so the preflight tests THIS argv."""
    sys.stdout.write("\0".join(planner_argv(args.model, _add_dirs(args))))
    return EXIT_OK


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        prog="simpleloop-plan",
        description="Rough request -> read-only investigation -> spec + WORKPLAN + one-minute capsule -> GO/MODIFY/DEFER.",
        formatter_class=argparse.RawDescriptionHelpFormatter,
        epilog=(
            "examples:\n"
            '  simpleloop-plan new --project ~/myproject "The unattended failure handling still seems incomplete."\n'
            '  simpleloop-plan modify 20260930-1012 "don\'t change the systemd units"\n'
            "  simpleloop-plan go 20260930-1012\n"
            '  simpleloop-plan defer 20260930-1012 "after year-end"\n'
            "\nexit codes: 0 ok, 2 lint/decision refused, 3 project mutated (TAINTED), 4 planner unavailable/failed\n"
            "GO writes WORKPLAN.md and the spec, uncommitted. It never commits, pushes or starts the loop."
        ),
    )
    sub = parser.add_subparsers(dest="cmd", required=True)

    def common(p: argparse.ArgumentParser, planner: bool = False) -> None:
        p.add_argument("--project", help="target git repository (default: cwd)")
        if planner:
            p.add_argument(
                "--model",
                default=os.environ.get("SIMPLELOOP_MODEL_PLANNER", DEFAULT_MODEL),
                help=f"planner model (default {DEFAULT_MODEL}, env SIMPLELOOP_MODEL_PLANNER)",
            )
            p.add_argument(
                "--add-dir",
                action="append",
                help="extra directory the planner may read (home is always included)",
            )

    p = sub.add_parser("new", help="plan a rough request")
    common(p, planner=True)
    p.add_argument("--request-file", help="read the request from a file")
    p.add_argument("request", nargs="*", help="the rough request")
    p.set_defaults(func=cmd_new)

    p = sub.add_parser(
        "modify", help="re-plan with an owner note (empty note = re-ground)"
    )
    common(p, planner=True)
    p.add_argument("id")
    p.add_argument("note", nargs="*")
    p.set_defaults(func=cmd_modify)

    p = sub.add_parser(
        "go", help="approve: write WORKPLAN.md and the spec (uncommitted)"
    )
    common(p)
    p.add_argument("id")
    p.add_argument("note", nargs="*", help="optional note for the decision log")
    p.add_argument(
        "--replace",
        action="store_true",
        help="overwrite a WORKPLAN.md that still has open tasks",
    )
    p.add_argument(
        "--stale-ok",
        action="store_true",
        help="GO even though HEAD moved since planning",
    )
    p.set_defaults(func=cmd_go)

    p = sub.add_parser("defer", help="close a proposal with a reason")
    common(p)
    p.add_argument("id")
    p.add_argument("reason", nargs="*")
    p.set_defaults(func=cmd_defer)

    p = sub.add_parser("list", help="list proposals")
    common(p)
    p.set_defaults(func=cmd_list)

    p = sub.add_parser("show", help="reprint the latest capsule and decisions")
    common(p)
    p.add_argument("id")
    p.set_defaults(func=cmd_show)

    p = sub.add_parser("argv", help=argparse.SUPPRESS)
    common(p, planner=True)
    p.set_defaults(func=cmd_argv)
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    try:
        return int(args.func(args))
    except PlanError as exc:
        print(f"simpleloop-plan: {exc}\n  hint: {exc.hint}", file=sys.stderr)
        return exc.code


if __name__ == "__main__":
    sys.exit(main())
