"""Read-only lane identity, merged PR facts and local ancestry for one invocation."""
from datetime import datetime
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
from typing import NamedTuple


class Pin(NamedTuple):
    remote: str
    head: str
    branch: str
    created: float
    ticket: str


class LookupUnavailable(Exception):
    pass


class Merges:
    """Cache successes and failures for one batch, never across invocations."""

    def __init__(self, *, details=False):
        self.rows = {}
        self.fields = "headRefOid,mergedAt,baseRefName,isCrossRepository"
        if details:
            self.fields += ",headRefName,mergeCommit,reviewDecision,statusCheckRollup"

    def matching(self, pin):
        # Compare private branch and ticket information locally.
        if pin.remote not in self.rows:
            self.rows[pin.remote] = None
            try:
                rows = json.loads(run("gh", "pr", "list", "--repo", "github.com/" + pin.remote,
                                      "--state", "merged", "--limit", "100", "--json", self.fields))
                if isinstance(rows, list) and len(rows) <= 100 and all(isinstance(r, dict) for r in rows):
                    self.rows[pin.remote] = rows
            except (OSError, ValueError, subprocess.SubprocessError):
                pass
        rows = self.rows[pin.remote]
        if rows is None:
            raise LookupUnavailable
        for row in rows:
            if (row.get("headRefOid") != pin.head or row.get("isCrossRepository") is not False
                    or row.get("baseRefName") not in ("main", "master")):
                continue
            timestamp = row.get("mergedAt")
            if not isinstance(timestamp, str):
                continue
            try:
                merged = datetime.fromisoformat(timestamp.replace("Z", "+00:00"))
            except ValueError:
                continue
            if merged.tzinfo and merged.timestamp() >= int(pin.created):
                yield row


def integrated(repo, pr, base):
    merge = pr.get("mergeCommit")
    oid = merge.get("oid") if isinstance(merge, dict) else None
    if not isinstance(oid, str) or not re.fullmatch("[0-9a-f]{40}", oid):
        return False
    try:
        git(repo, "merge-base", "--is-ancestor", oid, base)
    except subprocess.CalledProcessError:
        return False
    return True


SCRATCH = {"agent-state", "codex-lane", "parent-cwd", "tmux-window", "tmux-paint"}
CACHE = re.compile(r"node_modules/(?:\.vitest-cache/(?:[0-9a-f]{40}|CACHEDIR\.TAG|"
                   r"_metadata\.json|_manifest-[\w.-]+-[0-9a-f]{8}\.json)|\.vite/vitest/"
                   r"(?:CACHEDIR\.TAG|[0-9a-f]{40}/results\.json))|tsconfig\.tsbuildinfo")


def run(*args):
    return subprocess.check_output(args, stderr=subprocess.DEVNULL,
                                   text=True, timeout=20).rstrip("\n")


def git(path, *args):
    return run("git", "--no-optional-locks", "-C", path, *args)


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
        return Pin(remote, git(lane, "rev-parse", "HEAD"), branch, marker.stat().st_mtime,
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
        if pin and pin.branch == branch and pin.ticket == ticket and clean(lane):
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
    return Pin(remote, head, branch, int(created), ticket)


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
