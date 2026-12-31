"""Read-only checks shared by batch planning and the Codex launcher."""
import hashlib
import json
import os
from pathlib import Path
import re
import runpy
import subprocess
import sys

NUMBERED = re.compile(r"[0-9]+-[A-Za-z0-9._-]+")
LINEAR = re.compile(r"\s*linear\s*:\s*([A-Za-z]+-[0-9]+)\s*", re.I)


def checkout(repo):
    roots = os.environ["WT_ROOTS"]
    if not roots:
        raise ValueError("Missing lane roots")
    for root in roots.split(":"):
        other = Path(root) / repo.name
        if root and (other / ".git").exists() and not repo.samefile(other):
            raise ValueError("Ambiguous checkout name across lane roots")
    common = subprocess.check_output(
        ["git", "-C", repo, "rev-parse", "--git-common-dir"], text=True).strip()
    git_dir = (repo / common).resolve()
    if git_dir != repo / ".git" or not git_dir.is_dir():
        raise ValueError("Batch requires the primary checkout")
    info = git_dir.stat()
    return [str(repo), info.st_dev, info.st_ino]


def snapshot(epic, repo):
    """Bind the entire local graph, including reservations and the parent."""
    bridge = runpy.run_path(str(Path.home() / ".claude/scripts/linear-brief.py"))
    root = bridge["TICKETS_ROOT"]
    selected = Path(os.environ["TICKETS_DIR"]).resolve()
    if not selected.is_relative_to(root) or not epic.resolve().is_relative_to(selected):
        raise ValueError("Brief outside the selected ticket root")
    project, _ = bridge["project_and_area"](epic)
    identity = checkout(repo)
    items = {}
    files = {}
    for path in sorted(epic.parent.glob("*.md")):
        if path != epic and not re.match(r"^\d+-", path.stem):
            continue
        if path.is_symlink() or (path != epic and not NUMBERED.fullmatch(path.stem)):
            raise ValueError("Unsafe brief path")
        raw = path.read_bytes()
        lines, body = bridge["split_frontmatter"](raw.decode().replace("\r\n", "\n"))
        title, description, _ = bridge["split_body"](body)
        item = bridge["work_item"].project_item(project, lines, title, description)
        if item["version"] != 1 or item["repository"] != repo.name:
            raise ValueError("Work item version or repository mismatch")
        ident = item["tracker_id"]
        if ident in items:
            raise ValueError("Duplicate tracker ID")
        items[ident] = (path, item["implementation_approved"])
        files[str(path.resolve())] = hashlib.sha256(raw).hexdigest()
    # Look beyond the selected project, including case variants and duplicate fields.
    seen = set()
    for path in root.rglob("*.md"):
        with path.open(errors="ignore") as source:
            if source.readline() != "---\n":
                continue
            for line in source:
                if line == "---\n":
                    break
                match = LINEAR.fullmatch(line)
                if match and match[1].upper() in items:
                    ident = match[1].upper()
                    if ident in seen or path.resolve() != items[ident][0].resolve():
                        raise ValueError("Ambiguous tracker ID across cached briefs")
                    seen.add(ident)
    if seen != items.keys() or (epic, True) not in items.values():
        raise ValueError("Missing identity or missing or stale epic grant")
    return items, identity, files


def binding(graph, ticket, path, branch, base):
    if graph[0].get(ticket) != (path, True):
        raise ValueError("Missing or stale child grant")
    data = [graph[1], graph[2], ticket, str(path.resolve()), branch, base]
    return hashlib.sha256(json.dumps(data, sort_keys=True).encode()).hexdigest()


if __name__ == "__main__":
    try:
        _, checkout_path, ticket, filename, slug, branch, base = sys.argv
        path = Path(filename)
        graph = snapshot(path.parent / "_epic.md", Path(checkout_path))
        if (not NUMBERED.fullmatch(slug) or slug != path.stem or
                binding(graph, ticket, path, branch, base) != os.environ["WT_BATCH_PIN"]):
            raise ValueError("Batch inputs changed")
    except (KeyError, OSError, ValueError, subprocess.SubprocessError):
        sys.exit("wt: batch identity or grant verification failed")
