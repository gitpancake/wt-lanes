#!/usr/bin/env python3
"""Conservative cleanup of completed Codex worktrees for wt-gc."""
import datetime
import functools
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import time

SCRATCH = {"agent-state", "codex-lane", "parent-cwd", "tmux-window", "tmux-paint"}
CACHE = re.compile(r"node_modules/(?:\.vitest-cache/(?:[0-9a-f]{40}|CACHEDIR\.TAG|"
                   r"_metadata\.json|_manifest-[\w.-]+-[0-9a-f]{8}\.json)|\.vite/vitest/"
                   r"(?:CACHEDIR\.TAG|[0-9a-f]{40}/results\.json))|tsconfig\.tsbuildinfo")


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL,
                                   text=True, timeout=20).rstrip("\n")


def git(path, *args):
    return run("git", "-C", path, *args)


@functools.lru_cache(maxsize=None)
def merged(repo):
    # Match commits locally so private ticket/branch names never reach GitHub.
    try:
        data = run("gh", "pr", "list", "--repo", "github.com/" + repo,
                   "--state", "merged", "--limit", "100", "--json",
                   "headRefOid,mergedAt,baseRefName,isCrossRepository")
    except (OSError, subprocess.SubprocessError):
        return {}
    return {row["headRefOid"]: datetime.datetime.fromisoformat(
                row["mergedAt"].replace("Z", "+00:00")).timestamp()
            for row in json.loads(data) if row["isCrossRepository"] is False
            and row["baseRefName"] in ("main", "master")}


def snapshot(lane):
    meta = lane / ".claude"
    state = meta / "agent-state"
    marker = meta / "codex-lane"
    repo = lane.parents[2]
    if (lane.resolve() != lane or meta.is_symlink() or not marker.is_file()
            or marker.is_symlink() or state.is_symlink() or state.read_text().strip() != "DONE"
            or os.path.lexists(meta / "agent-pid") or not (lane / ".git").is_file()):
        return None
    private = Path(git(lane, "rev-parse", "--absolute-git-dir"))
    if (private.parent != repo / ".git/worktrees" or private.resolve() != private
            or git(lane, "rev-parse", "--show-toplevel") != str(lane)
            or any((private / f).exists() for f in ("locked", "MERGE_HEAD", "rebase-merge",
                                                   "rebase-apply", "CHERRY_PICK_HEAD", "BISECT_START"))):
        return None
    branch = git(lane, "branch", "--show-current")
    binding = (private / "wt-codex/thread").read_text().splitlines()
    if (not branch or len(binding) != 2 or not re.fullmatch(r"[0-9a-f-]{36}", binding[0])
            or not re.fullmatch(re.escape(f"{lane} {branch} ") + r"[A-Z]+-[0-9]+", binding[1])):
        return None
    remote = repository(repo)
    if remote:
        return (remote, git(lane, "rev-parse", "HEAD"), branch, marker.stat().st_mtime,
                binding[1].rsplit(" ", 1)[1])


def repository(repo):
    origin = git(repo, "remote", "get-url", "origin").removesuffix(".git")
    match = re.fullmatch(r"(?:https://github.com/|git@github.com:|ssh://git@github.com/)"
                         r"([a-zA-Z0-9_-]+/[a-zA-Z0-9_.-]+)", origin)
    if not match:
        return None
    return match[1]


def record_path(lane, remote, branch, ticket):
    folder = lane.parents[2] / ".git/wt-codex-merged"
    if folder.resolve() != folder:
        raise ValueError("Linked record directory")
    identity = json.dumps([remote, lane.name, branch, ticket]).encode()
    return folder / hashlib.sha256(identity).hexdigest()


def resolution_pin(lane, branch, ticket):
    if os.path.lexists(lane):
        pin = snapshot(lane)
        if pin and pin[2] == branch and pin[4] == ticket and clean(lane):
            return pin
        return None
    repo = lane.parents[2]
    remote = repository(repo)
    if not remote:
        return None
    record = record_path(lane, remote, branch, ticket)
    if record.is_symlink() or not record.is_file():
        return None
    head, created = record.read_text().split()
    ref = "refs/heads/" + branch
    if (not re.fullmatch("[0-9a-f]{40}", head) or not created.isdecimal()
            or git(repo, "show-ref", "--verify", "--hash", ref) != head
            or git(repo, "for-each-ref", "--format=%(worktreepath)", ref)):
        return None
    return remote, head, branch, int(created), ticket


def clean(lane):
    if git(lane, "status", "--porcelain", "-uno", "--ignore-submodules=none"):
        return False
    # Include ignored files. A private .env or an unknown note is still user data.
    if any(entry and not entry.startswith("H ") for entry in
           git(lane, "ls-files", "-v", "-z").split("\0")):
        return False
    scratch = {".claude/" + f for f in SCRATCH}
    for name in git(lane, "ls-files", "--others", "-z").split("\0"):
        if not name:
            continue
        path = lane / name
        if path.is_symlink() or not path.is_file():
            return False
        if name not in scratch and not CACHE.fullmatch(name):
            return False
    return True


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


def collect(lane, preview, age):
    state = lane / ".claude/agent-state"
    if time.time() - state.stat().st_mtime < age:
        return "young"
    pin = snapshot(lane)
    if not pin or not clean(lane):
        return "protected"
    repo, head, branch, created, ticket = pin
    timestamp = merged(repo).get(head)
    if timestamp is None or timestamp < int(created):
        return "no matching merge"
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
            git(lane.parents[2], "-c", "core.excludesFile=" + excludes.name,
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
    removed = 0
    for path in dict.fromkeys(sys.argv[5:]):
        try:
            result = collect(Path(path), preview, 0 if immediate else seconds)
        except (OSError, ValueError, TypeError, KeyError, subprocess.SubprocessError):
            result = "skipped (verification unavailable)"
        removed += result == "removed"
        if not quiet:
            print(f"Codex {Path(path).name}: {result}")
    if quiet and removed:
        print(f"Codex worktrees removed: {removed}")
