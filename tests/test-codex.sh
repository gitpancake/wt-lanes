#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
export HOME="$TEST_TMP/home" TICKETS_DIR="$TEST_TMP/briefs" WT_ROOTS="$TEST_TMP"
export WT_AGENT=codex PATH="$TEST_TMP/bin:$PATH"
unset WT_MAX_LANES WT_AGENT_CMD WT_DRY_RUN WT_BASE WT_TYPE WT_DAG TMUX
mkdir -p "$HOME/.claude/scripts" "$TICKETS_DIR" "$TEST_TMP/bin"
cp "$REPO_DIR/share/"{agent-select,lane-dirs}.sh "$HOME/.claude/"
cp "$REPO_DIR/scripts/lane-codex.sh" "$HOME/.claude/scripts/"
wt="$REPO_DIR/bin/wt"
git init -q -b main "$TEST_TMP/repo"
cd "$TEST_TMP/repo" || exit 1
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
for id in 1 2 3; do
  printf -- '---\nlinear: TEAM-%s\nstatus: approved\n---\n**Repository** repo\n' "$id" > "$TICKETS_DIR/$id.md"
done
printf -- '---\nlinear: TEAM-4\nstatus: in-progress\n---\n**Repository** repo · **Pilot step** 7 (R2)\n' > "$TICKETS_DIR/4.md"
cat > "$TEST_TMP/bin/codex" <<'CLIENT'
#!/usr/bin/env bash
echo called >> "$HOME/calls"
if [[ "$*" == *--help ]]; then
  [[ -z "${OLD:-}" ]] || exit 1
  echo '--json SESSION_ID'
  exit 0
fi
id="00000000-0000-0000-0000-00000000000${PWD: -1}"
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
echo '**Repository** repo' >> "$TICKETS_DIR/4.md"
WT_DRY_RUN=1 "$wt" TEAM-4
assert_rc "ambiguous repository" "$?" 1
OLD=1 "$wt" TEAM-1 && fail missing capability
assert_no_dir "missing capability before checkout" .claude
git branch feature/team-3
"$wt" TEAM-3 && fail branch collision
mkfifo "$HOME/hold"
HOLD="$HOME/hold" "$wt" TEAM-1 > "$HOME/log" 2>&1 &
runner=$!
lane=.claude/worktrees/team-1/.claude
for ((i=0;i<100;i++)); do
  [[ -f "$HOME/team-1" ]] && break
  sleep 0.05
done
assert_eq "running" "$(cat "$lane/agent-state")" ACTIVE
"$wt" --resume TEAM-1 && fail duplicate owner
WT_MAX_LANES=1 "$wt" TEAM-2 && fail lane cap
RESULT=APPROVAL "$wt" TEAM-2
assert_rc "parallel approval" "$?" 2
assert_eq "waiting" "$(cat .claude/worktrees/team-2/.claude/agent-state)" "WAITING:input:Codex approval required"
kill -TERM "$runner"
wait "$runner"
assert_eq "interrupted" "$(cat "$lane/agent-state")" "WAITING:input:Codex interrupted"
assert_not_contains "no private output" "$(cat "$HOME/log")" PRIVATE
RC=1 "$wt" --resume TEAM-1
assert_eq "failed" "$(cat "$lane/agent-state")" "WAITING:verify:Codex failed"
RESULT=REVIEW "$wt" --resume TEAM-1
assert_eq "review" "$(cat "$lane/agent-state")" "WAITING:review:Codex review required"
RESULT=UNKNOWN "$wt" --resume TEAM-1
assert_eq "missing evidence" "$(cat "$lane/agent-state")" "WAITING:verify:Codex evidence required"
"$wt" --resume TEAM-1
assert_eq "completed" "$(cat "$lane/agent-state")" DONE
first=$(git -C "$lane" rev-parse --absolute-git-dir)
second=$(git -C .claude/worktrees/team-2 rev-parse --absolute-git-dir)
cp "$second/wt-codex/thread" "$first/wt-codex/thread"
"$wt" --resume TEAM-1 && fail wrong session
git -C "$lane" switch -qc changed
"$wt" --resume TEAM-1 && fail wrong branch
echo preserved > .claude/agent-state
git add -f .claude/agent-state
git -c user.email=t@t -c user.name=t commit -qm tracked
"$wt" --type fix TEAM-3
assert_rc "tracked scratch rejected" "$?" 1
assert_no_dir "no checkout with tracked state" .claude/worktrees/team-3
git -C .claude/worktrees/team-2 add -f .claude/agent-state
"$wt" --resume TEAM-2
assert_rc "tracked state stops resume" "$?" 1
assert_eq "tracked state preserved" "$(cat .claude/worktrees/team-2/.claude/agent-state)" "WAITING:input:Codex approval required"
finish
