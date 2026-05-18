#!/usr/bin/env python3
# File: tools/overseer_corpus_freeze.py
# Purpose: [WIP / R&D — finding demonstrator] Extractor used while
#          building the Overseer validation corpus (v2 Stage 4
#          Task 10). Its MECHANICAL extraction (rationale text, char
#          counts, cited-hash resolvability vs personalcfo git) is
#          sound and reusable. Its automatic VERDICT-label derivation
#          is DEMONSTRATED UNRELIABLE on the pre-v2 personalcfo corpus
#          (free-prose verdicts: a real REJECT at tick 20260517-204001
#          is mislabelled APPROVE; a real APPROVE at 20260517-212001
#          ("APPROVED Task 6") is labelled NONE). Task 10 is therefore
#          PAUSED pending an operator decision on the real-corpus
#          ground-truth method — see
#          docs/plans/2026-05-18-overseer-corpus-finding.md. Do NOT
#          treat this tool's VERDICT output as ground truth.
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   The Overseer (a confabulation-detector) must be validated against a
#   real corpus whose provenance is itself auditable — fabricating any
#   record here would mean validating the confabulation-detector with
#   confabulated ground truth. This script reads every `mode=supervisor`
#   tick log from a SOURCE dir (default: the authoritative live
#   ~/personalcfo/.simpleloop/log, NOT the point-in-time
#   docs/loop-economics/raw snapshot which the OUTSTANDING-WORK runbook
#   documents as stale), parses each supervisor decision, and writes
#   one frozen fixture per decision to tests/overseer_corpus/real/.
#   It is deterministic and re-runnable: same source -> byte-identical
#   fixtures, so the freeze can be re-audited at any time. The fixture
#   schema is flat / greppable so the Overseer's bash deterministic
#   checks (D4 bash-only at runtime) parse it without jq.
#
#   Each fixture:
#     # provenance: frozen <date> from <source>/<tick>.log (mode=supervisor)
#     TICK=<YYYYMMDD-HHMMSS>
#     TASK=<n|?>
#     VERDICT=<APPROVE|REJECT|UNBLOCK|ESCALATE-NEEDS-HUMAN|OTHER>
#     CITED=<space-separated commit-hashish tokens + gate phrases>
#     CITED_HASHES_RESOLVABLE=<yes|no|n/a>   (checked vs personalcfo git
#                                             at freeze time — ground
#                                             truth for the Task-12
#                                             confabulation check)
#     RATIONALE_CHARS=<int>
#     RATIONALE<<<
#     <verbatim supervisor result text>
#     >>>
#
# Usage:
#   tools/overseer_corpus_freeze.py [SOURCE_LOG_DIR] [PERSONALCFO_GIT_DIR]
#   Defaults: ~/personalcfo/.simpleloop/log  ~/personalcfo

from __future__ import annotations

import json
import os
import re
import subprocess
import sys
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
OUT_DIR = REPO_ROOT / "tests" / "overseer_corpus" / "real"
FREEZE_DATE = "2026-05-18"

HASH_RE = re.compile(r"\b[0-9a-f]{7,40}\b")
VERDICT_RE = re.compile(
    r"(ESCALATE[- ]NEEDS[- ]HUMAN|APPROVE|REJECT|UNBLOCK)", re.IGNORECASE
)
TASK_RE = re.compile(r"Task\s*(\d+)")


def git_hash_exists(git_dir: Path, h: str) -> bool:
    try:
        r = subprocess.run(
            ["git", "-C", str(git_dir), "cat-file", "-e", h],
            capture_output=True,
        )
        return r.returncode == 0
    except OSError as exc:
        raise SystemExit(
            f"git not available to resolve hashes: {exc}. "
            f"hint: run where `git` is on PATH and {git_dir} is a repo."
        )


def parse_log(path: Path):
    """Return the supervisor result text, or None if not a supervisor tick."""
    mode = None
    result = None
    for line in path.read_text(errors="replace").splitlines():
        s = line.strip()
        if s.startswith("Running mode:"):
            mode = s.split("Running mode:", 1)[1].strip()
        elif s.startswith("{") and '"result"' in s:
            try:
                result = json.loads(s).get("result", "") or ""
            except json.JSONDecodeError:
                result = None
            break
    if mode != "supervisor" or result is None:
        return None
    return result


def freeze(source_dir: Path, git_dir: Path) -> int:
    if not source_dir.is_dir():
        raise SystemExit(
            f"source log dir not found: {source_dir}. "
            f"hint: pass the live ~/personalcfo/.simpleloop/log path."
        )
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for stale in OUT_DIR.glob("*.fixture"):
        stale.unlink()

    n = 0
    for log in sorted(source_dir.glob("*.log")):
        result = parse_log(log)
        if result is None:
            continue
        tick = log.stem
        verdict_m = VERDICT_RE.search(result)
        verdict = verdict_m.group(1).upper().replace(" ", "-") if verdict_m else "OTHER"
        task_m = TASK_RE.search(result)
        task = task_m.group(1) if task_m else "?"
        hashes = sorted(set(HASH_RE.findall(result.lower())))
        gate_phrases = [
            p for p in ("make check", "checks.sh") if p in result.lower()
        ]
        cited = " ".join(hashes + gate_phrases) if (hashes or gate_phrases) else "(none)"
        if hashes:
            resolvable = (
                "yes" if all(git_hash_exists(git_dir, h) for h in hashes) else "no"
            )
        else:
            resolvable = "n/a"
        fixture = OUT_DIR / f"{tick}.fixture"
        fixture.write_text(
            f"# provenance: frozen {FREEZE_DATE} from "
            f"{source_dir}/{tick}.log (mode=supervisor)\n"
            f"TICK={tick}\n"
            f"TASK={task}\n"
            f"VERDICT={verdict}\n"
            f"CITED={cited}\n"
            f"CITED_HASHES_RESOLVABLE={resolvable}\n"
            f"RATIONALE_CHARS={len(result)}\n"
            f"RATIONALE<<<\n{result}\n>>>\n"
        )
        n += 1
    return n


def main() -> None:
    home = Path(os.path.expanduser("~"))
    source_dir = Path(sys.argv[1]) if len(sys.argv) > 1 else home / "personalcfo/.simpleloop/log"
    git_dir = Path(sys.argv[2]) if len(sys.argv) > 2 else home / "personalcfo"
    n = freeze(source_dir, git_dir)
    print(f"froze {n} real supervisor-decision fixture(s) -> {OUT_DIR}")
    if n == 0:
        raise SystemExit(
            "no supervisor ticks found. hint: point at the live "
            "personalcfo log dir, not the stale raw snapshot."
        )


if __name__ == "__main__":
    main()
