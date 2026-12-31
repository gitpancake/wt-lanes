#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
export HOME="$TEST_TMP/home" TICKETS_DIR="$TEST_TMP/briefs" WT_ROOTS="$TEST_TMP"
export WT_AGENT=codex PATH="$TEST_TMP/bin:$PATH"
unset WT_MAX_LANES WT_AGENT_CMD WT_DRY_RUN WT_BASE WT_TYPE WT_DAG TMUX
mkdir -p "$HOME/.claude/scripts" "$TICKETS_DIR" "$TEST_TMP/bin"
cp "$REPO_DIR/share/"{agent-select,lane-dirs}.sh "$HOME/.claude/"
mkdir -p "$HOME/.claude/share"
cp "$REPO_DIR/share/lane-state.sh" "$HOME/.claude/share/"
cp "$REPO_DIR/scripts/lane-codex.sh" "$HOME/.claude/scripts/"
wt="$REPO_DIR/bin/wt"
git init -q -b main "$TEST_TMP/repo"
cd "$TEST_TMP/repo" || exit 1
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
for id in 1 2 3; do
  printf -- '---\nlinear: TEAM-%s\nstatus: approved\n---\n**Repository** repo\n' "$id" > "$TICKETS_DIR/$id.md"
done
# Keep another pilot-format brief for the full launch and resume path.
printf -- '---\nlinear: TEAM-1\nstatus: approved\n---\n**Repository** repo · **Pilot step** 7 (R2)\n' > "$TICKETS_DIR/1.md"
printf -- '---\nlinear: TEAM-4\nstatus: in-progress\n---\n**Repository** repo · **Pilot step** 7 (R2)\n' > "$TICKETS_DIR/4.md"
cat > "$TEST_TMP/bin/codex" <<'CLIENT'
#!/usr/bin/env bash
echo called >> "$HOME/calls"
if [[ "$*" == *--help ]]; then
  [[ -z "${OLD:-}" ]] || exit 1
  echo '--json SESSION_ID'
  [[ -n "${NO_WRITE:-}" ]] || echo '--sandbox workspace-write'
  exit 0
fi
id="00000000-0000-0000-0000-00000000000${PWD: -1}"
if [[ "${PWD: -1}" == 5 || "${PWD: -1}" == 6 ]]; then
  [[ "$1 $2 $3" == "exec --sandbox workspace-write" ]] || exit 12
  shift 3
  set -- exec "$@"
  [[ -d node_modules && ! -L node_modules ]] || exit 13
  echo "${PWD: -1}" > node_modules/.vite-temp/proof || exit 14
fi
[[ "$*" == "exec --json -" || "$*" == "exec resume --json $id -" ]] || exit 11
cat >/dev/null
echo '{"type":"thread.started","thread_id":"'$id'"}'
echo 'PRIVATE' >&2
echo '{"type":"item.completed","item":{"type":"agent_message","text":"PRIVATE\nWT_'${RESULT:-DONE}'"}}'
if [[ -n "${HOLD:-}" ]]; then
  touch "$HOME/${PWD##*/}"
  read -r _ < "$HOLD"
fi
echo '{"type":"turn.completed"}'
exit "${RC:-0}"
CLIENT
chmod +x "$TEST_TMP/bin/codex"
WT_DRY_RUN=1 "$wt" TEAM-1 || fail dry resolve
[[ ! -e "$HOME/calls" && ! -e .claude ]] || fail dry mutation
WT_DRY_RUN=1 "$wt" TEAM-4
assert_rc "pilot step metadata" "$?" 0
git worktree add -q -b feature/brief .claude/worktrees/4
out=$(WT_DRY_RUN=1 "$wt" TEAM-4 2>&1)
assert_contains "existing brief checkout blocks Codex" "$out" "worktree already exists"
echo '**Repository** repo' >> "$TICKETS_DIR/4.md"
WT_DRY_RUN=1 "$wt" TEAM-4
assert_rc "ambiguous repository" "$?" 1
OLD=1 "$wt" TEAM-1 && fail missing capability
assert_no_dir "missing capability before checkout" .claude/worktrees/1
git branch feature/team-3
"$wt" TEAM-3 && fail branch collision
mkfifo "$HOME/hold"
HOLD="$HOME/hold" "$wt" TEAM-1 > "$HOME/log" 2>&1 &
runner=$!
lane=.claude/worktrees/1/.claude
for ((i=0;i<100;i++)); do
  [[ -f "$HOME/1" ]] && break
  sleep 0.05
done
assert_eq "ticket branch under brief slug" "$(git -C "$lane" branch --show-current)" feature/team-1
assert_eq "running" "$(cat "$lane/agent-state")" ACTIVE
assert_eq "local adapter" "$(cut -f2 "$lane/agent-owner")" codex
assert_not_contains "native thread stays private" "$(cat "$lane/agent-owner")" "00000000-0000"
ln -s "$TEST_TMP" "$TEST_TMP/root-alias"
export WT_ROOTS="$TEST_TMP:$TEST_TMP/root-alias"
# Other clients must respect both the live cap and the reserved checkout.
for agent in claude pye; do
  out=$(WT_AGENT=$agent WT_DRY_RUN=1 WT_NO_FETCH=1 "$wt" TEAM-1 2>&1)
  assert_contains "$agent respects Codex ownership" "$out" "reserved Codex worktree"
  out=$(WT_AGENT=$agent WT_DRY_RUN=1 WT_NO_FETCH=1 WT_MAX_LANES=1 "$wt" other 2>&1)
  assert_contains "$agent counts live Codex" "$out" "lane cap hit"
  out=$(WT_AGENT=$agent WT_DRY_RUN=1 WT_NO_FETCH=1 WT_MAX_LANES=2 "$wt" other 2>&1)
  assert_contains "$agent can plan another checkout" "$out" "would spawn lane"
  assert_not_contains "$agent receives no Codex flags" "$out" "--json"
done
# A separate simulated client also counts toward Codex admission.
for name in claude pi; do
  other="$PWD/.claude/worktrees/other-$name"
  git worktree add -q -b "feature/other-$name" "$other"
  mkdir -p "$other/.claude"
  ln -s "$(command -v bash)" "$TEST_TMP/bin/$name"
  mkfifo "$HOME/hold-$name"
  "$TEST_TMP/bin/$name" -c 'echo $$ > "$1/agent-pid"; read -r _ < "$2"' _ "$other/.claude" "$HOME/hold-$name" &
  other_pid=$!
  for ((i=0;i<100;i++)); do
    [[ -s "$other/.claude/agent-pid" ]] && break
    sleep 0.05
  done
  out=$(WT_DRY_RUN=1 WT_MAX_LANES=2 "$wt" TEAM-2 2>&1)
  assert_contains "Codex counts live $name" "$out" "lane cap hit"
  for agent in claude pye; do
    out=$(WT_AGENT=$agent WT_DRY_RUN=1 WT_NO_FETCH=1 WT_MAX_LANES=2 "$wt" other 2>&1)
    assert_contains "$agent counts Codex and $name" "$out" "lane cap hit"
  done
  kill -TERM "$other_pid"
  wait "$other_pid" 2>/dev/null || true
  out=$(WT_DRY_RUN=1 WT_MAX_LANES=2 "$wt" TEAM-2 2>&1)
  assert_contains "killed $name releases one slot" "$out" "wt[dry-run]"
done
"$wt" --resume TEAM-1 && fail duplicate owner
WT_MAX_LANES=1 "$wt" TEAM-2 && fail lane cap
RESULT=APPROVAL "$wt" TEAM-2
assert_rc "parallel approval" "$?" 2
assert_eq "waiting" "$(cat .claude/worktrees/2/.claude/agent-state)" "WAITING:input:Codex approval required"
record="$(git -C "$lane" rev-parse --absolute-git-dir)/wt-lifecycle"
assert_eq "approval evidence" "$(cut -f5 "$(git -C .claude/worktrees/2 rev-parse --absolute-git-dir)/wt-lifecycle")" approval
kill -TERM "$runner"
wait "$runner"
assert_eq "interrupted" "$(cat "$lane/agent-state")" "WAITING:input:Codex interrupted"
assert_eq "interruption independent of input tag" "$(cut -f2 "$record")" interrupted
assert_no_dir "interrupted supervisor releases lifecycle lock" "$record.lock"
assert_not_contains "no private output" "$(cat "$HOME/log")" PRIVATE
RC=1 "$wt" --resume TEAM-1
assert_eq "failed" "$(cat "$lane/agent-state")" "WAITING:verify:Codex failed"
RESULT=REVIEW "$wt" --resume TEAM-1
assert_eq "review" "$(cat "$lane/agent-state")" "WAITING:review:Codex review required"
assert_eq "review code" "$(cut -f3 "$record")" review
RESULT=UNKNOWN "$wt" --resume TEAM-1
assert_eq "missing evidence" "$(cat "$lane/agent-state")" "WAITING:verify:Codex evidence required"
"$wt" --resume TEAM-1
assert_eq "completed" "$(cat "$lane/agent-state")" DONE
assert_eq "local completion has no delivery claim" "$(cut -f2-5 "$record")" $'done\t-\tunknown\tturn-completed'
first=$(git -C "$lane" rev-parse --absolute-git-dir)
second=$(git -C .claude/worktrees/2 rev-parse --absolute-git-dir)
cp "$second/wt-codex/thread" "$first/wt-codex/thread"
"$wt" --resume TEAM-1 && fail wrong session
git -C "$lane" switch -qc changed
"$wt" --resume TEAM-1 && fail wrong branch
# Implementation turns get local caches while packages remain in the parent.
for id in 5 6; do
  printf -- '---\nlinear: TEAM-%s\nstatus: approved\n---\n**Repository** repo\n' "$id" > "$TICKETS_DIR/$id.md"
done
mkdir -p node_modules/.vite-temp
echo parent > node_modules/.vite-temp/proof
echo '{}' > package.json
git add package.json
git -c user.email=t@t -c user.name=t commit -qm node
out=$(WT_DRY_RUN=1 "$wt" --implement TEAM-5)
assert_contains "implementation preview" "$out" workspace-write
assert_no_dir "preview creates no lane" .claude/worktrees/5
NO_WRITE=1 "$wt" --implement TEAM-5
assert_rc "unsupported sandbox stops" "$?" 1
assert_no_dir "unsupported sandbox before checkout" .claude/worktrees/5
for agent in claude pye; do
  WT_AGENT=$agent WT_DRY_RUN=1 "$wt" --implement TEAM-5
  assert_rc "$agent rejects Codex implementation flag" "$?" 1
done
for id in 5 6; do
  "$wt" --implement TEAM-$id
  assert_rc "implementation $id" "$?" 0
done
cache=.claude/worktrees/5/node_modules
if [[ -d "$cache" ]]; then
  touch "$cache/keep"
  "$wt" --implement --resume TEAM-5
  assert_rc "implementation resume" "$?" 0
  assert_eq "preserved dependency" "$(test -f "$cache/keep" && echo yes)" yes
  assert_eq "first local cache" "$(cat "$cache/.vite-temp/proof")" 5
  assert_eq "second local cache" "$(cat .claude/worktrees/6/node_modules/.vite-temp/proof)" 6
  mv .claude/worktrees/6/node_modules/.vitest-cache "$cache/other-cache"
  ln -s "$PWD/node_modules" .claude/worktrees/6/node_modules/.vitest-cache
  "$wt" --implement --resume TEAM-6
  assert_rc "refuse redirected Vitest cache" "$?" 1
  mv "$cache/.vite-temp" "$cache/saved"
  ln -s "$PWD/node_modules/.vite-temp" "$cache/.vite-temp"
  "$wt" --implement --resume TEAM-5
  assert_rc "refuse redirected cache" "$?" 1
fi
assert_eq "parent cache untouched" "$(cat node_modules/.vite-temp/proof)" parent
echo preserved > .claude/agent-state
git add -f .claude/agent-state
git -c user.email=t@t -c user.name=t commit -qm tracked
"$wt" --type fix TEAM-3
assert_rc "tracked scratch rejected" "$?" 1
assert_no_dir "no checkout with tracked state" .claude/worktrees/3
git -C .claude/worktrees/2 add -f .claude/agent-state
"$wt" --resume TEAM-2
assert_rc "tracked state stops resume" "$?" 1
assert_eq "tracked state preserved" "$(cat .claude/worktrees/2/.claude/agent-state)" "WAITING:input:Codex approval required"
finish
