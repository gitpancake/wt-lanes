#!/usr/bin/env python3
"""Read a numbered epic or a Linear parent without entering the launcher."""
import argparse
import json
import os
from pathlib import Path, PurePosixPath
import re
import runpy
import sys

ISSUE = re.compile(r"[A-Za-z]+-[0-9]+")
STATES = {
    "open": "ready", "approved": "ready", "unstarted": "ready",
    "started": "active", "in-progress": "active", "in-review": "active",
    "done": "completed", "completed": "completed",
    "canceled": "cancelled", "cancelled": "cancelled", "duplicate": "cancelled",
}


def fields(path):
    text = path.read_text()
    if not text.startswith("---\n"):
        return {}
    header, end, _ = text[4:].partition("\n---\n")
    if not end:
        raise ValueError("Unclosed brief header")
    data = {}
    for line in header.splitlines():
        key, sep, value = line.partition(":")
        if sep and key in ("linear", "status", "needs", "touches"):
            if key in data or (not value.strip() and key in ("needs", "touches")):
                raise ValueError("Duplicate or empty brief field")
            data[key] = value.strip().upper() if key == "linear" else value.strip()
    return data


def items(value):
    if value.startswith("[") and value.endswith("]"):
        value = value[1:-1]
    return [x.strip() for x in value.split(",") if x.strip()]


def local_rows(epic, briefs=None):
    edges = {}
    for line in re.split(r"^[ \t]*##[ \t]+Local notes\b", epic.read_text(), 1, flags=re.I | re.M)[0].splitlines():
        story = re.match(r"\s*\d+[.)]\s+(\d+)-", line)
        if story:
            for deps in re.findall(r"\[depends:\s*([^\]]+)\]", line):
                edges.setdefault(story[1], set()).update(items(deps))
    rows = {}
    for path in sorted(epic.parent.glob("*.md")):
        match = re.fullmatch(r"(\d+)-.+", path.stem)
        if not match:
            continue
        number = match[1]
        if number in rows or path.is_symlink():
            raise ValueError("Duplicate number or linked child")
        data = fields(path)
        if briefs is not None:
            briefs[number] = (path, data)
        touches = items(data.get("touches", ""))
        if any(p.startswith("/") or ".." in p.split("/") or re.search(r"[*?\[\]]", p)
               for p in touches):
            raise ValueError("Use literal repository-relative touches paths")
        rows[number] = dict(number=number, id=data.get("linear", path.stem),
                            status=data.get("status", "unknown"), touches=sorted(set(touches)),
                            needs=sorted(set(items(data.get("needs", ""))) | edges.get(number, set())))
    if edges.keys() - rows.keys():
        raise ValueError("Dependency declaration for missing child")
    return rows


def linear_rows(key, scheduling=False):
    bridge = Path.home() / ".claude/scripts/linear-brief.py"
    query = """query Plan($id:String!, $cursor:String) {
      issue(id:$id) { identifier state { type } children(first:100, after:$cursor) {
        pageInfo { hasNextPage endCursor }
        nodes { identifier state { type } inverseRelations(first:100) {
          nodes { type issue { identifier } } pageInfo { hasNextPage }
        } }
      } }
    }"""
    rows = {}
    seen = set()
    cursor = None
    try:
        graphql = runpy.run_path(str(bridge))["graphql"]
        while True:
            parent = graphql(query, {"id": key, "cursor": cursor})["issue"]
            if parent["identifier"] != key:
                raise ValueError()
            if scheduling and parent["state"]["type"] not in ("unstarted", "started"):
                raise ValueError()
            page = parent["children"]
            for child in page["nodes"]:
                ident = child["identifier"]
                relations = child["inverseRelations"]
                if ident in rows or relations["pageInfo"]["hasNextPage"]:
                    raise ValueError()
                rows[ident] = dict(number=ident, id=ident, status=child["state"]["type"],
                                   touches=[], needs=[r["issue"]["identifier"]
                                   for r in relations["nodes"] if r["type"] == "blocks"])
            if not page["pageInfo"]["hasNextPage"]:
                return rows
            cursor = page["pageInfo"]["endCursor"]
            if not cursor or cursor in seen:
                raise ValueError()
            seen.add(cursor)
    except (Exception, SystemExit):
        raise ValueError("Linear lookup incomplete. Check the bridge, access and relation limits.") from None


def load(target, root, briefs=None):
    live = bool(ISSUE.fullmatch(target))
    if not live and not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]*", target):
        raise ValueError("Expected an epic folder name or Linear identifier")
    key = target.upper() if live else target
    matches = [p for p in root.rglob("_epic.md")
               if (fields(p).get("linear") == key if live else p.parent.name == key)]
    if len(matches) > 1 or (not live and not matches):
        raise ValueError("Expected one matching epic in TICKETS_DIR")
    rows = local_rows(matches[0], briefs) if matches else {}
    if live:
        remote = linear_rows(key, scheduling=(briefs is not None))
        for row in rows.values():
            if row["id"] not in remote:
                raise ValueError("Local and Linear child lists disagree")
            other = remote.pop(row["id"])
            row["status"] = other["status"]
            row["needs"].extend(other["needs"])
        rows.update(remote)
    if not rows or len({r["id"] for r in rows.values()}) != len(rows):
        raise ValueError("Empty epic or duplicate child identifier")
    aliases = {r["id"]: n for n, r in rows.items()}
    if any(not ISSUE.fullmatch(ident) and not re.fullmatch(r"[0-9]+-[a-zA-Z0-9_.-]+", ident)
           for ident in aliases):
        raise ValueError("Invalid child identifier")
    for row in rows.values():
        row["needs"] = sorted({aliases.get(dep, dep) for dep in row["needs"]})
    return key, rows


def overlaps(left, right):
    # Undeclared ownership cannot demonstrate independence.
    if not left or not right:
        return True
    return any(a == b or a in b.parents or b in a.parents
               for a in map(PurePosixPath, left) for b in map(PurePosixPath, right))


def classify(rows, overrides=None):
    def cyclic(start):
        pending = list(rows[start]["needs"])
        seen = set()
        while pending:
            node = pending.pop()
            if node == start:
                return True
            if node in rows and node not in seen:
                seen.add(node)
                pending.extend(rows[node]["needs"])
        return False

    for n, row in rows.items():
        state = (overrides or {}).get(n, STATES.get(row["status"], "blocked"))
        row.update(state=state, cycle=cyclic(n),
                   missing=sorted(set(row["needs"]) - rows.keys()), conflicts=[])
    ordered = sorted(rows, key=lambda n: (int(n.split("-")[-1]), n))
    reserved = [n for n in ordered if rows[n]["state"] == "active"]
    batch = []
    for n in ordered:
        row = rows[n]
        row["waiting"] = [d for d in row["needs"] if d in rows and
                          (rows[d]["state"] != "completed" or rows[d]["cycle"])]
        if row["state"] != "ready":
            continue
        if row["cycle"] or row["missing"] or row["waiting"]:
            row["state"] = "blocked"
            continue
        row["conflicts"] = [p for p in reserved if overlaps(row["touches"], rows[p]["touches"])]
        if row["conflicts"]:
            row["state"] = "deferred"
        else:
            reserved.append(n)
            batch.append(n)
    return [rows[n] for n in ordered], batch


def main():
    parser = argparse.ArgumentParser(prog="wt --plan", description=__doc__, allow_abbrev=False)
    parser.add_argument("epic")
    parser.add_argument("--json", action="store_true")
    args = parser.parse_args()
    root = Path(os.environ.get("TICKETS_DIR") or Path.home() / ".claude/tickets")
    key, rows = load(args.epic, root)
    children, batch = classify(rows)
    if args.json:
        print(json.dumps(dict(epic=key, source="linear" if ISSUE.fullmatch(key) else "local",
                              children=children, batch=batch), sort_keys=True))
        return
    print(f"{key} — advisory only, merge evidence not checked")
    for row in children:
        reasons = ["cycle"] if row["cycle"] else []
        for field in ("missing", "waiting", "conflicts"):
            if row[field]:
                reasons.append(field + "=" + ",".join(row[field]))
        if not row["touches"] and row["state"] in ("ready", "active", "deferred"):
            reasons.append("ownership unknown")
        if row["state"] == "blocked" and not reasons:
            reasons.append("status=" + row["status"])
        print(row["id"], row["state"], *reasons)
    print("Candidate batch", ", ".join(batch) or "none")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError) as error:
        sys.exit(str(error) if isinstance(error, ValueError) else "Unable to read epic files")
