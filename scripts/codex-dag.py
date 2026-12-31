#!/usr/bin/env python3
"""Launch one supervised batch. No retries, ticket updates or merge inference."""
from concurrent.futures import ThreadPoolExecutor
import fcntl
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys
import time

import lane_evidence as evidence
import work_admission as admission


def git(*args):
    return subprocess.check_output(["git", *args], text=True).strip()


def passed(checks):
    # Reject an empty or potentially truncated rollup.
    if not isinstance(checks, list) or not 0 < len(checks) < 100:
        return False
    results = [c["state"] if "state" in c else
               c["conclusion"] if c["status"] == "COMPLETED" else None
               for c in checks]
    return "SUCCESS" in results and all(r in ("SUCCESS", "SKIPPED") for r in results)


def resolution_hold(lane, branch, ticket, base, merges):
    """Return a hold reason, or None when this prerequisite can release its paths."""
    try:
        pin = evidence.resolution_pin(lane, branch, ticket)
        if not pin:
            return "missing or changed lane identity"
        reason = "no matching same-repository merge for lane head and base"
        for pr in merges.matching(pin):
            if pr.get("headRefName") != branch:
                reason = "PR branch mismatch"
            elif "reviewDecision" not in pr:
                reason = "review evidence unavailable"
            elif pr["reviewDecision"] not in ("", None, "APPROVED"):
                reason = "review approval missing"
            elif not passed(pr.get("statusCheckRollup")):
                reason = "checks failed or incomplete"
            elif not evidence.integrated(lane.parents[2], pr, base):
                reason = "merge not proven in selected base"
            elif evidence.resolution_pin(lane, branch, ticket) != pin:
                return "lane identity changed during verification"
            else:
                return None
        return reason
    except evidence.LookupUnavailable:
        return "merge lookup unavailable"
    except (OSError, ValueError, TypeError, KeyError, IndexError, subprocess.SubprocessError):
        return "lane or merge evidence unavailable"


def select(plan, rows, briefs, repo, prefix, mode, base, grants):
    # classify mutates its inputs. Keep tracker facts separate from local reservations.
    rows = {number: dict(row) for number, row in rows.items()}
    merges = evidence.Merges(details=True)
    holds = {}
    overrides = {}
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
        if row["status"] == "completed" and mode == "resolve":
            reason = resolution_hold(lanes / path.stem, branch, row["id"], base, merges)
            if reason:
                holds[number] = reason
                overrides[number] = "active"
        elif (os.path.lexists(lanes / path.stem) or "refs/heads/" + branch in branches
                or "refs/remotes/origin/" + branch in branches):
            # A checkout or reserved branch still owns its paths, even after DONE.
            overrides[number] = "active"
        elif row["status"] == "unstarted":
            if grants.get(row["id"]) != (path, True):
                overrides[number] = "blocked"
                holds[number] = "missing or stale implementation grant"
            elif row["needs"] and mode == "dag":
                # Status alone is insufficient evidence of an integrated prerequisite.
                overrides[number] = "blocked"
                holds[number] = "merge-unverified"
        row["touches"] = [p.casefold() for p in row["touches"]]

    # A completed intermediate child cannot bypass a paused ancestor.
    if mode == "resolve":
        changed = True
        while changed:
            changed = False
            for number, row in rows.items():
                if number not in overrides and row["status"] == "completed" and any(
                        d in overrides or rows.get(d, {}).get("status") != "completed" for d in row["needs"]):
                    overrides[number] = "active"
                    holds[number] = "prerequisite not verified"
                    changed = True
    children, batch = plan["classify"](rows, overrides)
    if any(row["cycle"] or row["missing"] for row in children):
        raise ValueError("Resolve cycles or missing prerequisites before scheduling")
    for row in children:
        if row["number"] not in batch:
            reason = row["status"] if row["state"] == "blocked" else row["state"]
            if row["waiting"]:
                reason = "waiting for " + ", ".join(row["waiting"])
            reason = holds.get(row["number"], reason)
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
    _, launcher, checkout, ticket, filename, mode, base, prefix, running = sys.argv
    repo = Path(checkout)
    root = Path(os.environ["TICKETS_DIR"])
    epic = Path(filename)
    if not root.is_absolute() or epic.is_symlink() or epic.name != "_epic.md":
        raise ValueError("Expected a linked epic under an absolute TICKETS_DIR")
    graph = admission.snapshot(epic, repo)
    if graph[0].get(ticket) != (epic, True):
        raise ValueError("Epic identity or grant mismatch")
    cap = os.environ.get("WT_MAX_LANES") or "10"
    if not re.fullmatch(r"0|[1-9][0-9]*", cap):
        raise ValueError("Invalid lane cap")
    plan = runpy.run_path(str(Path.home() / ".claude/scripts/epic-plan.py"))
    briefs = {}
    _, rows = plan["load"](ticket, root, briefs)
    if admission.snapshot(epic, repo) != graph or any(
            path.parent != epic.parent for path, _ in briefs.values()):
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
        batch = select(plan, rows, briefs, repo, prefix, mode, base, graph[0])
        if int(cap):
            slots = max(0, int(cap) - int(running))
            for n in batch[slots:]:
                print(f"wt: defer {rows[n]['id']} (lane cap)")
            batch = batch[:slots]
        commands = []
        for n in batch:
            path, _ = briefs[n]
            ident = rows[n]["id"]
            pin = admission.binding(graph, ident, path, prefix + "/" + ident.lower(), base)
            child_env = dict(env, WT_BATCH_PIN=pin)
            cmd = [launcher, "--implement", "--base", base, "--type", prefix, ident]
            commands.append((cmd, path, child_env))

        # Only read-only previews run concurrently. Keep output ordered and
        # wait for every preview before creating any worktree or pane.
        def preview(entry):
            cmd, _, child_env = entry
            return subprocess.check_output(cmd, env=dict(child_env, WT_DRY_RUN="1"), text=True)

        with ThreadPoolExecutor(max_workers=4) as pool:
            for output in pool.map(preview, commands):
                print(output, end="", flush=True)

        # Recheck tracker state once per real batch. Each supervisor also
        # verifies the local graph and grant immediately before dispatch.
        if commands and not dry and (plan["load"](ticket, root, {})[1] != rows or
                                     admission.snapshot(epic, repo) != graph):
            raise ValueError("Batch changed after preflight")
        for cmd, path, child_env in commands:
            if dry:
                print("wt: would launch", cmd[-1])
            else:
                print("wt: launching", cmd[-1], flush=True)
                processes.append(launch(cmd, repo / ".claude/worktrees" / path.stem, child_env))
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
