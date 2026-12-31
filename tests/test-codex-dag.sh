#!/usr/bin/env bash
set -eo pipefail
source "$(dirname "$0")/harness.sh"
unset TMUX TMUX_PANE WT_DAG WT_BASE WT_TYPE WT_AGENT_CMD WT_CODEX_FOREGROUND WT_DRY_RUN
installed="$HOME/.claude/scripts"
export HOME="$TEST_TMP/home" TICKETS_DIR="$TEST_TMP/tickets" WT_ROOTS="$(cd "$TEST_TMP" && pwd -P)"
export WT_AGENT=codex PATH="$TEST_TMP/bin:$PATH" WT_MAX_LANES=2
scripts="$HOME/.claude/scripts"
export AGENT_TICKETS_ROOT="$TICKETS_DIR" AGENT_CONFIG_ROOT="$HOME/.claude"
unset AGENT_STATE_ROOT WT_BATCH_PIN
epic="$TICKETS_DIR/Example/area/epic"
wt="$REPO_DIR/bin/wt"
mkdir -p "$scripts" "$epic" "$TEST_TMP/bin"
cp "$REPO_DIR/share/"{agent-select,lane-dirs}.sh "$HOME/.claude/"
cp "$REPO_DIR/scripts/"{lane-codex.sh,epic-plan.py,codex-dag.py,lane_evidence.py,work_admission.py} "$scripts/"
mkdir -p "$HOME/.claude/share"
cp "$REPO_DIR/share/lane-state.sh" "$HOME/.claude/share/"
ln -s "$WT_ROOTS" "$TEST_TMP/alias"
export WT_ROOTS="$WT_ROOTS:$TEST_TMP/alias"
git init -q -b main "$TEST_TMP/repo"
cd "$TEST_TMP/repo"
echo '{}' > package.json
git add package.json
git -c user.name=t -c user.email=t@t commit -qm base
if [[ "${1:-}" == bridge ]]; then
  cp "$installed/"{linear-brief.py,work_item.py,agent_paths.py,private_settings.py} "$scripts/"
else
  # Standalone CI has no tracker installation. Exercise scheduling with a test reader.
  cat > "$scripts/linear-brief.py" <<'PY'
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
PY
fi
cat >> "$scripts/linear-brief.py" <<'PY'
import os
def graphql(query, variables):
    assert query.lstrip().startswith("query") and variables["id"] == "TEAM-10"
    page = dict(hasNextPage=False)
    nodes = []
    for i in range(11,16 if os.getenv("EXTRA") else 15):
        edges = ["TEAM-11"] if i == 13 else []
        if os.getenv("CYCLE") and i == 11:
            edges = ["TEAM-13"]
        state = "completed" if os.getenv("COMPLETE") and (i == 11 or (i == 12 and os.getenv("BOTH"))) else "unstarted"
        nodes.append(dict(identifier=f"TEAM-{i}", state=dict(type=state),
            inverseRelations=dict(nodes=[dict(type="blocks", issue=dict(identifier=d)) for d in edges],pageInfo=page)))
    return dict(issue=dict(identifier="TEAM-10", state=dict(type="started"), children=dict(nodes=nodes,pageInfo=page)))
PY
brief() {
  local file="$epic/$3.md" grant=""
  if [[ ! -f "$scripts/work_item.py" ]]; then grant=$'implementation-grant: fixture\n'; fi
  printf -- '---\nlinear: TEAM-%s\nstatus: approved\n%stouches: [%s]\n---\n# Example\n\n**Repository** `repo` · **Pilot step** 7 (R2)\n' "$1" "$grant" "$2" > "$file"
  if [[ -f "$scripts/work_item.py" ]]; then
    python3 -B "$scripts/linear-brief.py" approve "$file"
  fi
}
brief 10 '' _epic
brief 11 src/a 01-first
brief 12 src/b 02-second
brief 13 src/c 03-dependent
brief 14 src/a/file 04-conflict
cat > "$TEST_TMP/bin/codex" <<'CLIENT'
#!/usr/bin/env bash
if [[ "$*" == *--help ]]; then echo '--json SESSION_ID --sandbox workspace-write'; exit 0; fi
[[ "$*" == 'exec --sandbox workspace-write --json -' && -d node_modules/.vite-temp ]] || exit 9
cat >/dev/null
echo "${PWD##*/}" >> "$HOME/starts"
for ((i=0; i<150; i++)); do
  [[ $(wc -l < "$HOME/starts") -ge 2 ]] && break
  sleep .05
done
[[ $(wc -l < "$HOME/starts") -ge 2 ]] || exit 8
slug=${PWD##*/}
echo '{"type":"thread.started","thread_id":"00000000-0000-0000-0000-0000000000'${slug:0:2}'"}'
echo '{"type":"item.completed","item":{"type":"agent_message","text":"WT_DONE"}}'
echo '{"type":"turn.completed"}'
CLIENT
chmod +x "$TEST_TMP/bin/codex"
dag() { "$wt" --implement --dag --base main TEAM-10; }
if [[ "${1:-}" == bridge ]]; then
  bridge_checks
  finish
  exit
fi
if "$wt" --dag TEAM-10; then exit 1; fi
if WT_DAG=1 "$wt" --implement TEAM-10; then exit 1; fi
if CYCLE=1 dag; then exit 1; fi
sed '/^implementation-grant:/d' "$epic/02-second.md" > "$epic/tmp"
mv "$epic/tmp" "$epic/02-second.md"
out=$(WT_DRY_RUN=1 dag)
assert_not_contains 'unapproved local child' "$out" 'would launch TEAM-12'
brief 12 src/b 02-second
out=$(WT_MAX_LANES=1 WT_DRY_RUN=1 dag)
assert_contains 'first child selected' "$out" 'would launch TEAM-11'
assert_not_contains 'cap applied' "$out" 'would launch TEAM-12'
out=$(WT_DRY_RUN=1 dag)
assert_contains 'independent second child' "$out" 'would launch TEAM-12'
assert_not_contains 'dependency deferred' "$out" 'would launch TEAM-13'
assert_not_contains 'path collision deferred' "$out" 'would launch TEAM-14'
test ! -e .claude && test ! -e "$HOME/starts" || exit 1
if [[ "${1:-}" == tmux ]]; then
  socket="$TEST_TMP/socket"
  tmux -S "$socket" -f /dev/null new-session -d -s scheduler 'sleep 120'
  trap 'tmux -S "$socket" kill-server 2>/dev/null; rm -rf "$TEST_TMP"' EXIT
  export TMUX="$socket,$(tmux -S "$socket" display-message -p '#{pid}'),0"
  export TMUX_PANE=$(tmux display-message -t scheduler: -p '#{pane_id}')
fi
dag
if [[ "${1:-}" == tmux ]]; then
  dag
  for ((i=0;i<150;i++)); do
    [[ $(tmux list-panes -a -F '#{pane_dead}' | grep -c '^1$') == 2 ]] && break
    sleep .05
  done
  assert_eq 'exactly two new panes' "$(tmux list-panes -a -F '#{pane_id}' | wc -l | tr -d ' ')" 3
fi
for child in 01-first 02-second; do
  assert_eq "$child complete" "$(cat .claude/worktrees/$child/.claude/agent-state)" DONE
done
dag
assert_eq 'repeat does not duplicate' "$(sort "$HOME/starts")" "$(printf '01-first\n02-second')"
out=$(COMPLETE=1 WT_DRY_RUN=1 dag)
assert_not_contains 'completion alone cannot unlock dependency' "$out" 'would launch TEAM-13'
resolve() { COMPLETE=1 "$wt" --implement --resolve --base main TEAM-10; }
if "$wt" --resolve TEAM-10; then exit 1; fi
lane=.claude/worktrees/01-first
git remote add origin https://github.com/example/demo.git
git -C "$lane" -c user.name=t -c user.email=t@t commit --allow-empty -qm change
export HEAD_OID=$(git -C "$lane" rev-parse HEAD)
cat > "$TEST_TMP/bin/gh" <<'GH'
#!/usr/bin/env python3
import json,os,sys
assert sys.argv[1:5] == ["pr","list","--repo","github.com/example/demo"]
assert "team-11" not in " ".join(sys.argv).lower()
assert sys.argv[5:9] == ["--state", "merged", "--limit", "100"]
with open(os.path.join(os.environ["HOME"], "lookups"), "a") as log:
    print("lookup", file=log)
if os.getenv("LOOKUP_FAIL"):
    sys.exit(1)
head=os.environ["HEAD_OID"]
pr=dict(headRefOid=head,headRefName=os.getenv("PR_BRANCH","feature/team-11"),baseRefName=os.getenv("TARGET","main"),
    isCrossRepository=bool(os.getenv("FORK_PR")),mergedAt="2099-01-01T00:00:00Z",mergeCommit=dict(oid=os.environ["MERGE_OID"]),
    reviewDecision=os.getenv("REVIEW","APPROVED"),
    statusCheckRollup=[dict(status="COMPLETED",conclusion=os.getenv("CHECK","SUCCESS"))])
if os.getenv("OMIT_REVIEW"):
    del pr["reviewDecision"]
print(json.dumps([pr]))
GH
chmod +x "$TEST_TMP/bin/gh"
export MERGE_OID="$HEAD_OID"
held() {
  out=$(WT_DRY_RUN=1 resolve)
  assert_not_contains "$1" "$out" 'would launch TEAM-13'
}
held 'stale base'
assert_contains 'base hold reason' "$out" 'merge not proven in selected base'
: > "$HOME/lookups"
BOTH=1 LOOKUP_FAIL=1 held 'lookup failure'
assert_contains 'first lookup hold' "$out" 'TEAM-11 (merge lookup unavailable)'
assert_contains 'second lookup hold' "$out" 'TEAM-12 (merge lookup unavailable)'
assert_eq 'one failed lookup per repository' "$(cat "$HOME/lookups")" lookup
: > "$HOME/lookups"
BOTH=1 held 'two completed lanes'
assert_eq 'one successful lookup per repository' "$(cat "$HOME/lookups")" lookup
git merge --ff-only "$HEAD_OID"
CHECK=FAILURE held 'failed CI'
assert_contains 'check hold reason' "$out" 'checks failed or incomplete'
out=$(REVIEW='' WT_DRY_RUN=1 resolve)
assert_contains 'no review requirement' "$out" 'would launch TEAM-13'
OMIT_REVIEW=1 held 'missing review field'
assert_contains 'missing field reason' "$out" 'review evidence unavailable'
REVIEW=REVIEW_REQUIRED held 'required review'
assert_contains 'review hold reason' "$out" 'review approval missing'
PR_BRANCH=feature/other held 'different branch'
assert_contains 'branch hold reason' "$out" 'PR branch mismatch'
TARGET=dev held 'different target'
FORK_PR=1 held 'fork PR'
brief 15 docs 05-independent
out=$(EXTRA=1 CHECK=FAILURE WT_DRY_RUN=1 resolve)
assert_contains 'failed chain permits independent work' "$out" 'would launch TEAM-15'
assert_not_contains 'failed chain retains ownership' "$out" 'would launch TEAM-14'
mv "$epic/05-independent.md" "$TEST_TMP/deferred.md"
COMPLETE=1 CHECK=FAILURE python3 -B - "$scripts" <<'PYTHON'
from copy import deepcopy
from pathlib import Path
import os, runpy, sys
sys.path.insert(0, sys.argv[1])
plan = runpy.run_path(sys.argv[1] + "/epic-plan.py")
dag = runpy.run_path(sys.argv[1] + "/codex-dag.py")
briefs = {}
_, rows = plan["load"]("TEAM-10", Path(os.environ["TICKETS_DIR"]), briefs)
original = deepcopy(rows)
dag["select"](plan, rows, briefs, Path.cwd(), "feature", "resolve", "main", {})
assert rows == original, "scheduling changed tracker data"
PYTHON
REVIEW=CHANGES_REQUESTED held 'review pending'
HEAD_OID=$(git rev-parse HEAD^) held 'different head'
for reason in input review verify; do
  echo "WAITING:$reason:paused" > "$lane/.claude/agent-state"
  held "paused $reason"
done
echo DONE > "$lane/.claude/agent-state"
out=$(WT_DRY_RUN=1 resolve)
assert_contains 'verified dependency' "$out" 'would launch TEAM-13'
assert_contains 'released ownership' "$out" 'would launch TEAM-14'
resolve
resolve
for ((i=0;i<150;i++)); do
  [[ $(wc -l < "$HOME/starts") -eq 4 ]] && break
  sleep .05
done
assert_eq 'restart runs each child once' "$(sort "$HOME/starts")" "$(printf '01-first\n02-second\n03-dependent\n04-conflict')"
finish
if [[ -z "${1:-}" ]]; then
  bash "$REPO_DIR/tests/test-codex-dag.sh" tmux
fi
