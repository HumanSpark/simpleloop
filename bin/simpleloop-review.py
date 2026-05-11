#!/usr/bin/env python3
# File: bin/simpleloop-review.py
# Purpose: Render a SimpleLoop tick's full session as readable markdown,
#          including the model's thinking blocks, tool calls, and results.
# Project: simpleloop | Date: 2026-05-10
#
# Overview: SimpleLoop's per-tick logs at .simpleloop/log/*.log capture
# only the orchestrator header + the model's final message. The full
# trajectory (thinking, tool_use, tool_result interleaved with assistant
# text) is recorded by Claude Code itself as JSONL at
# ~/.claude/projects/{encoded-path}/{uuid}.jsonl. This script bridges the
# two: given a tick log timestamp, finds the JSONL whose mtime falls in
# the tick's window and renders it as markdown.
#
# Usage:
#   simpleloop-review                      # render latest tick in cwd
#   simpleloop-review list                 # list available ticks
#   simpleloop-review 1715                 # today's 17:15 tick
#   simpleloop-review 20260510-171501      # specific tick log
#   simpleloop-review --project /path/to/proj 1715
#   simpleloop-review --full 1715          # don't truncate tool results
#   simpleloop-review --no-thinking 1715   # skip thinking blocks

from __future__ import annotations

import argparse
import json
import sys
from datetime import datetime
from pathlib import Path

# Truncate tool results longer than this many lines (use --full to disable).
DEFAULT_TOOL_RESULT_PREVIEW_LINES = 30

# Window (seconds) after tick start in which to look for the matching JSONL.
TICK_TO_SESSION_WINDOW_SECONDS = 600


def encode_project_path(project_dir: Path) -> str:
    """Encode a filesystem path the way Claude Code names project session dirs.

    `/home/user/voxmachina` -> `-home-user-voxmachina`.
    """
    return "-" + str(project_dir.resolve()).strip("/").replace("/", "-")


def find_session_dir(project_dir: Path) -> Path:
    """Resolve the Claude Code projects/{encoded} directory for this project."""
    encoded = encode_project_path(project_dir)
    candidate = Path.home() / ".claude" / "projects" / encoded
    if not candidate.is_dir():
        raise FileNotFoundError(
            f"No Claude Code session directory at {candidate}. "
            f"Hint: has Claude been invoked from {project_dir} yet?"
        )
    return candidate


def list_ticks(project_dir: Path) -> list[Path]:
    """Return tick logs (newest first) under .simpleloop/log/."""
    log_dir = project_dir / ".simpleloop" / "log"
    if not log_dir.is_dir():
        return []
    return sorted(log_dir.glob("*.log"), key=lambda p: p.stat().st_mtime, reverse=True)


def parse_tick_log_header(log_path: Path) -> dict:
    """Pull tick start, project, model, status, mode, exit code from a log."""
    info = {"path": log_path, "ts": None, "status": None, "mode": None, "exit": None}
    try:
        text = log_path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return info
    for line in text.splitlines():
        if line.startswith("[") and "SimpleLoop tick start" in line:
            ts_str = line[1:].split("]", 1)[0]
            try:
                info["ts"] = datetime.strptime(ts_str, "%a %d %b %H:%M:%S %Z %Y")
            except ValueError:
                pass
        elif line.strip().startswith("STATUS="):
            info["status"] = line.split("=", 1)[1].strip()
        elif line.startswith("Running mode:"):
            info["mode"] = line.split(":", 1)[1].strip()
        elif line.startswith("Mode ") and "exited with code" in line:
            try:
                info["exit"] = int(line.rsplit(" ", 1)[1])
            except ValueError:
                pass
    return info


def find_session_for_tick(session_dir: Path, tick_start: datetime) -> Path | None:
    """Return the JSONL whose mtime falls in [tick_start, +window]."""
    if tick_start is None:
        return None
    tick_epoch = tick_start.timestamp()
    candidates: list[tuple[float, Path]] = []
    for jsonl in session_dir.glob("*.jsonl"):
        mtime = jsonl.stat().st_mtime
        if tick_epoch <= mtime <= tick_epoch + TICK_TO_SESSION_WINDOW_SECONDS:
            candidates.append((mtime, jsonl))
    if not candidates:
        return None
    # Prefer the one whose mtime is closest to (but after) tick_start
    candidates.sort(key=lambda x: x[0])
    return candidates[0][1]


def resolve_tick(arg: str | None, project_dir: Path) -> Path | None:
    """Resolve user input to a tick log path."""
    ticks = list_ticks(project_dir)
    if not ticks:
        return None
    if arg is None or arg == "":
        return ticks[0]
    # Full filename stem like "20260510-171501"
    for t in ticks:
        if t.stem == arg or t.name == arg:
            return t
    # HHMM shortcut for today's date
    if len(arg) == 4 and arg.isdigit():
        today = datetime.now().strftime("%Y%m%d")
        for t in ticks:
            if t.stem.startswith(f"{today}-{arg}"):
                return t
    # Substring match (e.g. "171501" matches "20260510-171501")
    for t in ticks:
        if arg in t.stem:
            return t
    return None


def render_user_message(content: list | str, full: bool) -> list[str]:
    """User message can be a list of blocks (with tool_results) or a string."""
    out: list[str] = []
    if isinstance(content, str):
        if content.strip():
            out.append("**User prompt:**\n")
            out.append("```\n" + content.strip() + "\n```\n")
        return out
    for block in content:
        if not isinstance(block, dict):
            continue
        btype = block.get("type")
        if btype == "tool_result":
            tool_use_id = block.get("tool_use_id", "?")
            result_content = block.get("content", "")
            if isinstance(result_content, list):
                # Concatenate text blocks within the result
                texts = [b.get("text", "") for b in result_content if isinstance(b, dict)]
                result_content = "\n".join(t for t in texts if t)
            if not isinstance(result_content, str):
                result_content = json.dumps(result_content)[:500]
            lines = result_content.splitlines()
            preview_n = (
                DEFAULT_TOOL_RESULT_PREVIEW_LINES if not full else len(lines)
            )
            shown = lines[:preview_n]
            truncated = len(lines) - preview_n
            err = " (error)" if block.get("is_error") else ""
            out.append(f"  ← *Tool result{err}* (id `{tool_use_id[-12:]}`)")
            out.append("  ```")
            for ln in shown:
                out.append("  " + ln)
            if truncated > 0:
                out.append(f"  ... ({truncated} more line{'s' if truncated != 1 else ''} truncated; use --full to see)")
            out.append("  ```\n")
        else:
            text = block.get("text") or json.dumps(block)[:200]
            out.append(f"**User prompt:**\n```\n{text.strip()}\n```\n")
    return out


def render_assistant_message(content: list, show_thinking: bool) -> list[str]:
    """Assistant content is a list of thinking / text / tool_use blocks."""
    out: list[str] = []
    for block in content:
        if not isinstance(block, dict):
            continue
        btype = block.get("type")
        if btype == "thinking":
            if not show_thinking:
                continue
            text = block.get("thinking", "").strip()
            if not text:
                # Empty thinking block: the model emitted a signature placeholder
                # without surfaced reasoning content. This happens when claude is
                # invoked without --effort. Skip silently rather than showing an
                # empty header.
                continue
            out.append("> **Thinking:**")
            for ln in text.splitlines():
                out.append("> " + ln)
            out.append("")
        elif btype == "text":
            text = block.get("text", "").strip()
            if text:
                out.append(text)
                out.append("")
        elif btype == "tool_use":
            name = block.get("name", "?")
            tid = block.get("id", "")[-12:]
            inp = block.get("input", {})
            args_summary = summarise_tool_input(name, inp)
            out.append(f"  → *{name}*({args_summary}) `id={tid}`")
            out.append("")
    return out


def summarise_tool_input(name: str, inp: dict) -> str:
    """Compact one-line render of tool args for readability."""
    if not isinstance(inp, dict):
        return repr(inp)[:200]
    # Common tools with a single salient arg
    if name == "Read" and "file_path" in inp:
        offset = inp.get("offset")
        limit = inp.get("limit")
        suffix = ""
        if offset is not None or limit is not None:
            suffix = f", offset={offset}, limit={limit}"
        return f"file_path={inp['file_path']!r}{suffix}"
    if name == "Bash" and "command" in inp:
        cmd = inp["command"]
        if len(cmd) > 200:
            cmd = cmd[:197] + "..."
        return f"command={cmd!r}"
    if name in ("Edit", "Write") and "file_path" in inp:
        return f"file_path={inp['file_path']!r}"
    if name == "Grep" and "pattern" in inp:
        return f"pattern={inp['pattern']!r}, path={inp.get('path','.')!r}"
    if name == "Glob" and "pattern" in inp:
        return f"pattern={inp['pattern']!r}"
    # Fallback: short JSON
    s = json.dumps(inp)
    return s if len(s) <= 200 else s[:197] + "..."


def render_session(jsonl_path: Path, *, show_thinking: bool, full: bool) -> str:
    """Render a Claude Code session JSONL as readable markdown."""
    lines: list[str] = []
    n_user = n_assistant = n_thinking = n_tool_use = n_tool_result = 0
    for raw in jsonl_path.read_text(encoding="utf-8", errors="replace").splitlines():
        if not raw.strip():
            continue
        try:
            d = json.loads(raw)
        except json.JSONDecodeError:
            continue
        if d.get("type") not in ("user", "assistant"):
            continue
        msg = d.get("message", {})
        if not isinstance(msg, dict):
            continue
        content = msg.get("content")
        role = msg.get("role")
        ts = d.get("timestamp", "")
        if role == "user":
            n_user += 1
            block_lines = render_user_message(content, full=full)
            for blk in block_lines:
                if "Tool result" in blk:
                    n_tool_result += 1
            if block_lines:
                lines.append(f"### User turn @ {ts}")
                lines.extend(block_lines)
        elif role == "assistant":
            n_assistant += 1
            stop_reason = msg.get("stop_reason", "?")
            block_lines = render_assistant_message(content or [], show_thinking=show_thinking)
            # Tally for the summary (look at the raw content not the rendered)
            for blk in (content or []):
                if isinstance(blk, dict):
                    if blk.get("type") == "thinking":
                        n_thinking += 1
                    elif blk.get("type") == "tool_use":
                        n_tool_use += 1
            if block_lines:
                lines.append(f"### Assistant turn @ {ts}  *(stop: {stop_reason})*")
                lines.extend(block_lines)
    summary = (
        f"_Counts: {n_user} user turns, {n_assistant} assistant turns, "
        f"{n_thinking} thinking blocks, {n_tool_use} tool calls, "
        f"{n_tool_result} tool results._\n"
    )
    return summary + "\n" + "\n".join(lines)


def cmd_list(project_dir: Path) -> int:
    """Print available ticks with one-line summaries."""
    ticks = list_ticks(project_dir)
    if not ticks:
        print(f"No tick logs at {project_dir}/.simpleloop/log/", file=sys.stderr)
        return 1
    print(f"# SimpleLoop ticks under {project_dir}\n")
    print(f"{'Tick':<22} {'Status':<14} {'Mode':<14} {'Exit':<6} Size")
    print("-" * 70)
    for t in ticks[:40]:
        info = parse_tick_log_header(t)
        size = t.stat().st_size
        size_repr = f"{size}b"
        mode = info["mode"] or "(halt)"
        status = info["status"] or "?"
        exit_str = "-" if info["exit"] is None else str(info["exit"])
        print(f"{t.stem:<22} {status:<14} {mode:<14} {exit_str:<6} {size_repr}")
    return 0


def cmd_render(project_dir: Path, tick_arg: str | None, *, show_thinking: bool, full: bool) -> int:
    """Render the requested tick's session JSONL as markdown to stdout."""
    tick_log = resolve_tick(tick_arg, project_dir)
    if tick_log is None:
        print(f"No tick log matched {tick_arg!r}. Try `list`.", file=sys.stderr)
        return 1
    info = parse_tick_log_header(tick_log)
    if info["ts"] is None:
        print(
            f"Could not parse tick start from {tick_log.name}. "
            f"Header may be malformed.",
            file=sys.stderr,
        )
        return 2
    session_dir = find_session_dir(project_dir)
    jsonl = find_session_for_tick(session_dir, info["ts"])
    if jsonl is None:
        print(
            f"No session JSONL found in {session_dir} matching tick "
            f"{info['ts'].isoformat()}. The tick may have been a halt-cycle "
            f"(no claude invocation), or the session window may have been wider "
            f"than {TICK_TO_SESSION_WINDOW_SECONDS}s.",
            file=sys.stderr,
        )
        return 3
    print(f"# SimpleLoop tick {tick_log.stem}\n")
    print(f"- **Project:** `{project_dir}`")
    print(f"- **Tick start:** {info['ts'].isoformat()}")
    print(f"- **Mode:** {info['mode']}  ·  **Status (entry):** {info['status']}  ·  **Exit:** {info['exit']}")
    print(f"- **Session JSONL:** `{jsonl}`")
    print(f"- **Tick log:** `{tick_log}`\n")
    print("---\n")
    print(render_session(jsonl, show_thinking=show_thinking, full=full))
    return 0


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(
        prog="simpleloop-review",
        description=(
            "Render a SimpleLoop tick's full session (thinking + tool calls "
            "+ results + final text) as readable markdown."
        ),
        epilog=(
            "Examples:\n"
            "  simpleloop-review                  # render most recent tick in cwd\n"
            "  simpleloop-review list             # list available ticks\n"
            "  simpleloop-review 1715             # today's 17:15 tick\n"
            "  simpleloop-review 20260510-173001  # specific tick by stem\n"
            "  simpleloop-review --full 1715      # full tool results, no truncation\n"
            "  simpleloop-review --no-thinking 1715  # hide thinking blocks\n"
            "  simpleloop-review --project ~/voxmachina list\n"
        ),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    parser.add_argument(
        "tick",
        nargs="?",
        help="Tick stem (e.g. 20260510-171501), HHMM today (e.g. 1715), 'list', or omit for latest.",
    )
    parser.add_argument(
        "--project",
        type=Path,
        default=Path.cwd(),
        help="Project directory containing .simpleloop/. Default: cwd.",
    )
    parser.add_argument(
        "--full",
        action="store_true",
        help="Don't truncate tool results.",
    )
    parser.add_argument(
        "--no-thinking",
        action="store_true",
        help="Hide thinking blocks.",
    )
    args = parser.parse_args(argv)

    project_dir = args.project.resolve()
    if not project_dir.is_dir():
        print(f"Project dir does not exist: {project_dir}", file=sys.stderr)
        return 2

    if args.tick == "list":
        return cmd_list(project_dir)
    return cmd_render(
        project_dir,
        args.tick,
        show_thinking=not args.no_thinking,
        full=args.full,
    )


if __name__ == "__main__":
    sys.exit(main())
