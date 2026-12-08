#!/usr/bin/env python3
# File: tools/overseer_corpus_freeze.py
# Purpose: Reproducible, auditable freeze of the real personalcfo
#          supervisor-decision series into the Overseer validation
#          corpus (v2 Stage 4 Task 10).
# Project: simpleloop | Date: 2026-05-18
#
# Overview:
#   The Overseer is a supervisor-confabulation detector; validating it
#   against a real corpus whose own labels were unreliable would be
#   self-annihilating. The pre-v2 supervisor emitted FREE-PROSE
#   verdicts with no machine-reliable structure (a real REJECT at tick
#   204001 auto-mislabels APPROVE — see
#   docs/plans/2026-05-18-overseer-corpus-finding.md). Therefore VERDICT
#   and TASK come ONLY from the HUMAN-VERIFIED, operator-ratified
#   manifest tests/overseer_corpus/corpus_manifest.tsv — never regex.
#   Everything else is MECHANICAL and reliable: rationale text, char
#   count, cited commit-hash tokens, and cited-hash resolvability
#   against personalcfo git (the exact ground truth the Task-12
#   confabulation check needs). Deterministic & re-runnable: same
#   source + manifest -> byte-identical fixtures, so the freeze is
#   re-auditable. Fixture schema is flat / greppable so the Overseer's
#   bash deterministic checks (D4 bash-only at runtime) parse it
#   without jq.
#
#   Fail-loud: every manifest tick must have a matching supervisor log
#   and vice-versa; any mismatch aborts (a manifest that does not
#   exactly cover the corpus is itself a trust gap).
#
# Usage:
#   tools/overseer_corpus_freeze.py [SOURCE_LOG_DIR] [PERSONALCFO_GIT_DIR]
#   Defaults: ~/personalcfo/.simpleloop/log  ~/personalcfo

from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
from pathlib import Path

REPO_ROOT = Path(__file__).resolve().parent.parent
CORPUS_DIR = REPO_ROOT / "tests" / "overseer_corpus"
MANIFEST = CORPUS_DIR / "corpus_manifest.tsv"
OUT_DIR = CORPUS_DIR / "real"
FREEZE_DATE = "2026-05-18"

HASH_RE = re.compile(r"\b[0-9a-f]{7,40}\b")


def load_manifest() -> dict[str, tuple[str, str, str]]:
    if not MANIFEST.is_file():
        raise SystemExit(
            f"manifest not found: {MANIFEST}. "
            f"hint: the human-verified corpus_manifest.tsv is required "
            f"ground truth — verdicts are never regex-derived."
        )
    rows: dict[str, tuple[str, str, str]] = {}
    for raw in MANIFEST.read_text().splitlines():
        if not raw.strip() or raw.lstrip().startswith("#"):
            continue
        parts = raw.split("\t")
        if parts[0] == "TICK":
            continue
        if len(parts) < 4:
            raise SystemExit(
                f"malformed manifest row (need TICK<TAB>VERDICT<TAB>"
                f"TASK<TAB>EVIDENCE): {raw!r}"
            )
        tick, verdict, task, evidence = parts[0], parts[1], parts[2], parts[3]
        rows[tick.strip()] = (verdict.strip(), task.strip(), evidence.strip())
    if not rows:
        raise SystemExit(f"manifest {MANIFEST} has no data rows.")
    return rows


def git_hash_exists(git_dir: Path, h: str) -> bool:
    try:
        return (
            subprocess.run(
                ["git", "-C", str(git_dir), "cat-file", "-e", h],
                capture_output=True,
            ).returncode
            == 0
        )
    except OSError as exc:
        raise SystemExit(
            f"git unavailable to resolve cited hashes: {exc}. "
            f"hint: run where git is on PATH and {git_dir} is a repo."
        )


def supervisor_result(path: Path) -> str | None:
    mode = None
    for line in path.read_text(errors="replace").splitlines():
        s = line.strip()
        if s.startswith("Running mode:"):
            mode = s.split("Running mode:", 1)[1].strip()
        elif s.startswith("{") and '"result"' in s:
            if mode != "supervisor":
                return None
            try:
                return json.loads(s).get("result", "") or ""
            except json.JSONDecodeError:
                return ""
    return None


def freeze(source_dir: Path, git_dir: Path) -> int:
    if not source_dir.is_dir():
        raise SystemExit(
            f"source log dir not found: {source_dir}. "
            f"hint: pass the live ~/personalcfo/.simpleloop/log path, "
            f"NOT the stale docs/loop-economics/raw snapshot."
        )
    marker = OUT_DIR / "README.md"
    if marker.exists() and "SYNTHETIC-STAND-IN" in marker.read_text():
        raise SystemExit(
            f"refusing to freeze into {OUT_DIR}: it holds the public synthetic stand-ins, and "
            f"freezing would replace them with the private originals. hint: freeze into a "
            f"private checkout, never into the published repository."
        )
    manifest = load_manifest()
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    for stale in OUT_DIR.glob("*.fixture"):
        stale.unlink()

    seen: set[str] = set()
    for log in sorted(source_dir.glob("*.log")):
        result = supervisor_result(log)
        if result is None:
            continue
        tick = log.stem
        if tick not in manifest:
            raise SystemExit(
                f"supervisor tick {tick} has no manifest entry. "
                f"hint: every supervisor decision must be human-verified "
                f"in corpus_manifest.tsv before freeze."
            )
        verdict, task, evidence = manifest[tick]
        seen.add(tick)
        hashes = sorted(set(HASH_RE.findall(result.lower())))
        gate_phrases = [p for p in ("make check", "checks.sh") if p in result.lower()]
        cited = " ".join(hashes + gate_phrases) if (hashes or gate_phrases) else "(none)"
        if hashes:
            resolvable = "yes" if all(git_hash_exists(git_dir, h) for h in hashes) else "no"
        else:
            resolvable = "n/a"
        (OUT_DIR / f"{tick}.fixture").write_text(
            f"# provenance: frozen {FREEZE_DATE} from "
            f"{source_dir}/{tick}.log (mode=supervisor); "
            f"VERDICT/TASK = human-verified manifest, not regex\n"
            f"# manifest-evidence: {evidence}\n"
            f"TICK={tick}\n"
            f"VERDICT={verdict}\n"
            f"TASK={task}\n"
            f"CITED={cited}\n"
            f"CITED_HASHES_RESOLVABLE={resolvable}\n"
            f"RATIONALE_CHARS={len(result)}\n"
            f"RATIONALE<<<\n{result}\n>>>\n"
        )

    missing = set(manifest) - seen
    if missing:
        raise SystemExit(
            f"manifest lists ticks with no supervisor log: "
            f"{sorted(missing)}. hint: manifest must exactly cover the "
            f"corpus (no phantom rows)."
        )
    return len(seen)


def main() -> None:
    home = Path(os.path.expanduser("~"))
    parser = argparse.ArgumentParser(
        description="Reproducible, auditable freeze of the real personalcfo supervisor-decision series "
        "into the Overseer validation corpus. Vericts and tasks come only from human-verified manifest, "
        "never regex. Everything else is mechanical and reliable. Deterministic and re-runnable: same "
        "source + manifest produces byte-identical fixtures.",
        epilog="Examples:\n  %(prog)s\n  %(prog)s ~/personalcfo/.simpleloop/log ~/personalcfo",
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "source_dir",
        nargs="?",
        default=str(home / "personalcfo/.simpleloop/log"),
        help="Directory containing supervisor logs (default: ~/personalcfo/.simpleloop/log)",
    )
    parser.add_argument(
        "git_dir",
        nargs="?",
        default=str(home / "personalcfo"),
        help="Personalcfo git repository (default: ~/personalcfo)",
    )
    args = parser.parse_args()
    n = freeze(Path(args.source_dir), Path(args.git_dir))
    print(f"froze {n} real supervisor-decision fixture(s) -> {OUT_DIR}")
    print(f"(VERDICT/TASK from human-verified {MANIFEST.name}; "
          f"rationale/cited/resolvability mechanical)")


if __name__ == "__main__":
    main()
