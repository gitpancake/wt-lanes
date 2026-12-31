#!/usr/bin/env python3
"""Conservative cleanup of completed Codex worktrees for wt-gc."""
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import time

from lane_evidence import SCRATCH, LookupUnavailable, Merges, clean, record_path, run, snapshot


def retained_panes(lane):
    # Also protect shells outside tmux when lsof is installed.
    if shutil.which("lsof"):
        paths = run("lsof", "-nP", "-a", "-u", str(os.getuid()), "-d", "cwd", "-Fn")
        for path in paths.splitlines():
            if path == "n" + str(lane) or path.startswith("n" + str(lane) + "/"):
                return None
    panes = []
    rows = run("tmux", "list-panes", "-a", "-F",
               "#{pane_id}|#{pane_dead}|#{window_panes}|#{@wt_codex_lane}|#{pane_current_path}")
    for row in rows.splitlines():
        pane, dead, count, owner, cwd = row.split("|", 4)
        if dead == "0" and (owner == str(lane) or cwd == str(lane) or cwd.startswith(str(lane) + "/")):
            return None
        if dead == "1" and count == "1" and owner == str(lane):
            panes.append(pane)
    return panes


def collect(lane, preview, age, merges):
    state = lane / ".claude/agent-state"
    if time.time() - state.stat().st_mtime < age:
        return "young"
    pin = snapshot(lane)
    if not pin or not clean(lane):
        return "protected"
    repo, head, branch, created, ticket = pin
    try:
        if next(merges.matching(pin), None) is None:
            return "no matching merge"
    except LookupUnavailable:
        return "merge lookup unavailable"
    lock = Path.home() / ".claude/wt-codex-start"
    if not preview:
        lock.mkdir()
    try:
        panes = retained_panes(lane)
        if panes is None or snapshot(lane) != pin or not clean(lane):
            return "busy or changed"
        if preview:
            return "would remove"
        record = record_path(lane, repo, branch, ticket)
        record.parent.mkdir(mode=0o700, exist_ok=True)
        # Keep Git's own dirty-tree and lock checks, never pass --force.
        with tempfile.NamedTemporaryFile(mode="w") as excludes:
            for name in SCRATCH:
                print("/.claude/" + name, file=excludes)
            excludes.flush()
            run("git", "-C", lane.parents[2], "-c", "core.excludesFile=" + excludes.name,
                "worktree", "remove", lane)
        # Publish only after successful removal. Interrupted writes fail closed.
        with tempfile.NamedTemporaryFile(mode="w", dir=record.parent, delete=False) as tmp:
            print(head, int(created), file=tmp)
        os.replace(tmp.name, record)
    finally:
        if not preview:
            lock.rmdir()
    for pane in panes:
        try:
            run("tmux", "if-shell", "-t", pane, "-F",
                "#{&&:#{pane_dead},#{==:#{window_panes},1}}", "kill-pane -t " + pane)
        except subprocess.SubprocessError:
            pass
    return "removed"


if __name__ == "__main__":
    preview, quiet, immediate, seconds = map(int, sys.argv[1:5])
    merges = Merges()
    removed = 0
    for path in dict.fromkeys(sys.argv[5:]):
        try:
            result = collect(Path(path), preview, 0 if immediate else seconds, merges)
        except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
            result = "skipped (verification unavailable)"
        removed += result == "removed"
        if not quiet:
            print(f"Codex {Path(path).name}: {result}")
    if quiet and removed:
        print(f"Codex worktrees removed: {removed}")
