#!/usr/bin/env python3
"""Launch one supervised batch. No retries, ticket updates or merge inference."""
import fcntl
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def select(plan, rows, briefs, repo, prefix):
    if rows.keys() != briefs.keys():
        raise ValueError("Every child needs a local numbered brief")
    lanes = repo / ".claude/worktrees"
    branches = set(git("for-each-ref", "--format=%(refname)", "refs/heads",
                       "refs/remotes/origin").splitlines())
    known = {p.stem for p, _ in briefs.values()}
    for lane in lanes.glob("*"):
        if lane.name not in known and (lane / ".claude/agent-pid").exists():
            raise ValueError("Another lane has unknown ownership in this checkout")
    for number, row in rows.items():
        path, data = briefs[number]
        branch = prefix + "/" + row["id"].lower()
        if not plan["ISSUE"].fullmatch(row["id"]):
            raise ValueError("Expected linked child tickets")
        if (os.path.lexists(lanes / path.stem) or "refs/heads/" + branch in branches
                or "refs/remotes/origin/" + branch in branches):
            # A checkout or reserved branch still owns its paths, even after DONE.
            row["status"] = "started"
        elif row["status"] == "unstarted":
            if data.get("status") != "approved":
                row["status"] = "unapproved"
            elif row["needs"]:
                # Status alone is insufficient evidence of an integrated prerequisite.
                row["status"] = "merge-unverified"
        row["touches"] = [p.casefold() for p in row["touches"]]

    children, batch = plan["classify"](rows)
    if any(row["cycle"] or row["missing"] for row in children):
        raise ValueError("Resolve cycles or missing prerequisites before scheduling")
    for row in children:
        if row["number"] not in batch:
            reason = row["status"] if row["state"] == "blocked" else row["state"]
            print(f"wt: defer {row['id']} ({reason})", flush=True)
    return batch


def launch(command, lane, env):
    # tmux returns after creating a pane. Wait only for admission, never for
    # model output, so an immediate second invocation sees the reservation.
    process = subprocess.Popen(command, env=env)
    detached = env.get("TMUX") and env.get("WT_CODEX_FOREGROUND") != "1"
    if detached and process.wait():
        raise ValueError("tmux launch failed")
    for _ in range(200):
        if (lane / ".claude/agent-state").is_file():
            return process
        if not detached and process.poll() is not None:
            break
        time.sleep(0.05)
    raise ValueError("Lane admission not confirmed. Inspect existing panes before retrying.")


def main():
    _, launcher, checkout, ticket, filename, base, prefix, running = sys.argv
    repo = Path(checkout)
    root = Path(os.environ["TICKETS_DIR"])
    epic = Path(filename)
    if not root.is_absolute() or epic.is_symlink() or epic.name != "_epic.md":
        raise ValueError("Expected a linked epic under an absolute TICKETS_DIR")
    if re.findall(r"^\*\*Repository\*\* (.+)$", epic.read_text(), re.M) != [repo.name]:
        raise ValueError("Epic repository mismatch")
    cap = os.environ.get("WT_MAX_LANES") or "10"
    if not re.fullmatch(r"0|[1-9][0-9]*", cap):
        raise ValueError("Invalid lane cap")
    plan = runpy.run_path(str(Path.home() / ".claude/scripts/epic-plan.py"))
    if plan["fields"](epic).get("status") not in ("approved", "in-progress"):
        raise ValueError("Epic must be approved or in progress")
    briefs = {}
    _, rows = plan["load"](ticket, root, briefs)
    if any(path.parent != epic.parent or plan["fields"](path) != fields
           for path, fields in briefs.values()):
        raise ValueError("Epic or child briefs changed during planning")
    dry = os.environ.get("WT_DRY_RUN") == "1"
    env = dict(os.environ, WT_DAG="0")
    processes = []
    # Serialize batch admission across schedulers. The normal supervisor
    # additionally rechecks the live cap and branch under its own lock.
    common = Path(git("rev-parse", "--git-common-dir"))
    with open(common / "HEAD", "rb") as lock:
        if not dry:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        batch = select(plan, rows, briefs, repo, prefix)
        if int(cap):
            slots = max(0, int(cap) - int(running))
            for n in batch[slots:]:
                print(f"wt: defer {rows[n]['id']} (lane cap)")
            batch = batch[:slots]
        commands = []
        for n in batch:
            path, _ = briefs[n]
            ident = rows[n]["id"]
            if plan["fields"](path) != briefs[n][1]:
                raise ValueError("Brief changed during admission")
            cmd = [launcher, "--implement", "--base", base, "--type", prefix, ident]
            subprocess.run(cmd, env=dict(env, WT_DRY_RUN="1"), check=True)
            commands.append((cmd, path, path.read_bytes()))
        for cmd, path, snapshot in commands:
            if path.read_bytes() != snapshot:
                raise ValueError("Brief changed after preflight")
            if dry:
                print("wt: would launch", cmd[-1])
            else:
                print("wt: launching", cmd[-1], flush=True)
                processes.append(launch(cmd, repo / ".claude/worktrees" / path.stem, env))
    codes = [p.wait() for p in processes]
    return 1 if any(c not in (0, 2) for c in codes) else 2 if 2 in codes else 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except BlockingIOError:
        sys.exit("wt: another batch is being admitted")
    except (OSError, subprocess.SubprocessError):
        sys.exit("wt: batch preflight or launch failed")
    except ValueError as error:
        sys.exit(f"wt: {error}")
