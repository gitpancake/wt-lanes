#!/usr/bin/env bash
set -eu
source "$(dirname "$0")/harness.sh"
export HOME="$TEST_TMP/home" TICKETS_DIR="$TEST_TMP/tickets"
mkdir -p "$HOME/.claude/scripts" "$TICKETS_DIR/dag/example" "$TEST_TMP/bin"
cp "$REPO_DIR/share/"{agent-select,lane-dirs}.sh "$HOME/.claude/"
if [[ -f "$REPO_DIR/scripts/epic-plan.py" ]]; then
  cp "$REPO_DIR/scripts/epic-plan.py" "$HOME/.claude/scripts/"
fi
cd "$TICKETS_DIR/dag/example"
printf '# Example\n1. 01-first\n2. 02-second [depends: 01]\n' > _epic.md
child() {
  printf -- '---\nstatus: %s\ntouches: [%s]\nneeds: [%s]\n---\n' "$2" "$3" "$4" > "$1.md"
}
child 01-first open src/a ''
child 02-second open src/b ''
child 03-independent open src/c ''
child 04-collision open src/a/file ''
child 05-active in-progress src/d ''
child 06-complete done src/e ''
child 07-blocked open src/d 99
child 08-chain open src/f 09
child 09-cycle open src/g 08
child 10-overlap open src/d ''
cat > "$TEST_TMP/bin/forbidden" <<'STUB'
#!/bin/sh
touch "$HOME/side-effect"
exit 1
STUB
chmod +x "$TEST_TMP/bin/forbidden"
for tool in git tmux codex wt-gc gh; do ln -s forbidden "$TEST_TMP/bin/$tool"; done
export PATH="$TEST_TMP/bin:$PATH" WT_AGENT=codex WT_DAG=1
wt="$REPO_DIR/bin/wt"
plan=$("$wt" --plan example --json)
test "$plan" = "$("$wt" --plan --json example)"
printf '%s' "$plan" | python3 -B -c '
import json,sys
p=json.load(sys.stdin)
r={i["number"]:i for i in p["children"]}
assert p["batch"]==["01","03"],p
assert r["02"]["needs"]==["01"] and r["02"]["state"]=="blocked"
assert r["04"]["conflicts"]==["01"]
assert r["05"]["state"]=="active" and r["06"]["state"]=="completed"
assert r["07"]["missing"]==["99"]
assert r["08"]["cycle"] and r["09"]["cycle"]
assert r["10"]["conflicts"]==["05"]
'
"$wt" --plan example | grep -q 'blocked'
if "$wt" --plan example --dag; then exit 1; fi
if "$wt" --dag example --plan; then exit 1; fi
child 01-duplicate open src/x ''
if "$wt" --plan example; then exit 1; fi
rm 01-duplicate.md
cat > "$HOME/.claude/scripts/linear-brief.py" <<'PY'
def graphql(query, variables):
    assert query.lstrip().startswith("query") and "mutation" not in query
    def child(i, state, deps):
        return dict(identifier="TEAM-"+str(i),state=dict(type=state),inverseRelations=dict(
            nodes=[dict(type="blocks",issue=dict(identifier=d)) for d in deps],
            pageInfo=dict(hasNextPage=False)))
    nodes=[child(3,"unstarted",["TEAM-2"]),child(2,"completed",[]),child(4,"unstarted",["OUT-7"])]
    if variables["id"] == "TEAM-9":
        nodes[0]["inverseRelations"]["pageInfo"]["hasNextPage"]=True
    page=variables["cursor"]
    return dict(issue=dict(identifier=variables["id"], children=dict(
        nodes=nodes[1:] if page else nodes[:1], pageInfo=dict(hasNextPage=not page,endCursor="second"))))
PY
"$wt" --plan TEAM-1 --json | python3 -B -c '
import json,sys
p=json.load(sys.stdin)
assert p["batch"]==["TEAM-3"] and p["children"][-1]["missing"]==["OUT-7"],p
'
if "$wt" --plan TEAM-9; then exit 1; fi
mkdir ../linked
cd ../linked
printf -- '---\nlinear: TEAM-1\n---\n' > _epic.md
child 01-first open src/a ''
child 02-second done src/b ''
sed '2i\
linear: TEAM-2
' 01-first.md > temp && mv temp 01-first.md
sed '2i\
linear: TEAM-3
' 02-second.md > temp && mv temp 02-second.md
"$wt" --plan TEAM-1 --json | python3 -B -c '
import json,sys
p=json.load(sys.stdin)
assert p["batch"]==["02"] and p["children"][1]["needs"]==["01"],p
'
test ! -e "$HOME/side-effect"
test ! -e .claude
test ! -d "$HOME/.claude/scripts/__pycache__"
echo 'Planner checked local and Linear graphs without calling launch or Git tools'
