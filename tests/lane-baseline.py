"""Offline paired measurements. Run from a trusted checkout with Python 3.9+."""
import argparse
from collections import defaultdict
import math
import os
from pathlib import Path
import shutil
import shlex
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
WT = ROOT / "bin/wt"
BOARD = ROOT / "tmux/agent-board.py"


def fixture(base):
    repo = base / "repo"
    tools = base / "bin"
    config = base / ".claude"
    scripts = config / "scripts"
    scripts.mkdir(parents=True)
    (config / "share").mkdir()
    shutil.copy(ROOT / "share/lane-state.sh", config / "share")
    tools.mkdir()
    repo.mkdir()
    for name in ("agent-select.sh", "lane-dirs.sh", "state-codes.sh"):
        shutil.copy(ROOT / "share" / name, config)
    for p in (ROOT / "scripts").glob("*"):
        if p.is_file():
            shutil.copy(p, scripts)
    (scripts / "linear-brief.py").write_text(r"""
from pathlib import Path
import os, types
TICKETS_ROOT = Path(os.environ["TICKETS_DIR"]).resolve()
def project_and_area(path):
    return "Example", "area"
def split_frontmatter(text):
    header, body = text[4:].split("\n---\n", 1)
    return header.splitlines(), body
def split_body(body):
    return "Example", body, ""
def project_item(project, lines, title, description):
    return dict(version=1, tracker_id=lines[0].split()[1], repository="repo",
                implementation_approved="implementation-grant: fixture" in lines)
work_item = types.SimpleNamespace(project_item=project_item)
def graphql(query, variables):
    assert query.strip().startswith("query")
    with open(os.environ["LOG"], "a") as out:
        print("remote", file=out)
    page = dict(hasNextPage=False)
    parent = variables["id"]
    nodes = [dict(identifier=parent[:-1]+str(n), state=dict(type="unstarted"),
                  inverseRelations=dict(nodes=[], pageInfo=page)) for n in range(1,5)]
    return dict(issue=dict(identifier=parent, state=dict(type="started"),
                           children=dict(nodes=nodes, pageInfo=page)))
""")
    stubs = {"tmux": "exit 1", "gh": "echo remote >> \"$LOG\"; exit 1",
             "codex": """
case "$*" in *--help*) echo '--sandbox workspace-write --json SESSION_ID'; exit 0;; esac
wc -c >> "$LOG"
echo '{"type":"thread.started","thread_id":"00000000-0000-0000-0000-000000000001"}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"WT_DONE"}}'
echo '{"type":"turn.completed"}'
"""}
    for name in "bash git python3 jq grep find sed awk ps tmux gh codex".split():
        path = tools / name
        body = stubs.get(name) or 'exec ' + shlex.quote(shutil.which(name)) + ' "$@"'
        path.write_text('#!/bin/sh\necho process >> "$LOG"\n' + body + '\n')
        path.chmod(0o700)
    log = base / "counts"
    env = dict(PATH=str(tools)+":"+os.environ["PATH"], HOME=str(base), LOG=str(log),
               WT_AGENT="codex", WT_ROOTS=str(base), WT_NO_FETCH="1", WT_SKIP_GC="1",
               GIT_CONFIG_NOSYSTEM="1", PYTHONDONTWRITEBYTECODE="1")

    def run(*args, **extra):
        subprocess.run(args, env={**env, **extra}, cwd=repo, stdout=subprocess.DEVNULL,
                       check=True, timeout=60)

    run("git", "init", "-q", "-b", "main")
    run("git", "-c", "user.name=test", "-c", "user.email=t@t", "commit",
        "-qm", "base", "--allow-empty")
    return run, env, log


def measure(base, results):
    run, env, log = fixture(base)
    for phase, prefix in (("cold", "1"), ("warm", "2")):
        tickets = base / prefix
        tickets.mkdir()
        env["TICKETS_DIR"] = str(tickets)
        for n in range(5):
            stem = f"{n:02}-child{prefix}" if n else "_epic"
            (tickets / (stem+".md")).write_text(
                f"---\nlinear: TEAM-{prefix}{n}\nstatus: approved\nimplementation-grant: fixture\ntouches: [src/{n}]\n"
                "---\n**Repository** repo\n")
        child = "TEAM-"+prefix+"1"
        for op, args in (
            ("preview", [WT, "--implement", "--base", "main", child]),
            ("batch", [WT, "--implement", "--dag", "--base", "main", "TEAM-"+prefix+"0"]),
            ("resume", [WT, "--implement", "--resume", child]),
            ("board", ["python3", BOARD]),
        ):
            log.write_text("")
            start = time.perf_counter()
            run(*args, WT_DRY_RUN="1" if op == "preview" else "0")
            elapsed = round(1000*(time.perf_counter()-start), 1)
            lines = log.read_text().splitlines()
            prompts = [int(x) for x in lines if x.strip().isdigit()]
            if len(prompts) != {"batch": 4, "resume": 1}.get(op, 0):
                raise RuntimeError("unexpected turn count for "+op)
            results[op, phase].append((elapsed, lines.count("process"),
                                       lines.count("remote"), sum(prompts)))
        # Keep the second pass at the same board size, with warmed repository metadata.
        for n in range(1,5):
            run("git", "worktree", "remove", "--force", f".claude/worktrees/{n:02}-child{prefix}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=int, default=10)
    args = parser.parse_args()
    results = defaultdict(list)
    for _ in range(args.samples):
        with tempfile.TemporaryDirectory() as tmp:
            measure(Path(tmp).resolve(), results)
    print("operation phase n ms50 ms95 processes50 processes95 remote50 remote95 bytes50 bytes95")
    for key, rows in results.items():
        print(*key, len(rows), *(sorted(column)[math.ceil(q*len(rows))-1]
                                 for column in zip(*rows) for q in (.5, .95)))
