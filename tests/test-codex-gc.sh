#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
export HOME="$TEST_TMP/home" WT_ROOTS="$TEST_TMP/root" PATH="$TEST_TMP/bin:$PATH"
unset TMUX TMUX_PANE
mkdir -p "$HOME/.claude/scripts" "$WT_ROOTS" "$TEST_TMP/bin"
cp "$REPO_DIR/share/lane-dirs.sh" "$HOME/.claude/"
cp "$REPO_DIR/scripts/codex-gc.py" "$HOME/.claude/scripts/" || exit 1
WT_ROOTS=$(cd "$WT_ROOTS" && pwd -P)
repo="$(cd "$WT_ROOTS" && pwd -P)/demo"
git init -q -b main "$repo"
cd "$repo" || exit 1
git remote add origin https://github.com/example/demo.git
echo '.env' > .gitignore
echo tracked > file
git add .
git -c user.name=t -c user.email=t@t commit -qm base
lane="$repo/.claude/worktrees/demo"
git worktree add -qb feature/team-5 "$lane"
git -C "$lane" -c user.name=t -c user.email=t@t commit --allow-empty -qm change
meta="$lane/.claude"
private="$(git -C "$lane" rev-parse --absolute-git-dir)/wt-codex"
mkdir -p "$meta" "$private"
touch "$meta/codex-lane"
printf '00000000-0000-0000-0000-000000000005\n%s feature/team-5 TEAM-5\n' "$lane" > "$private/thread"
echo DONE > "$meta/agent-state"
export MERGED=$(git -C "$lane" rev-parse HEAD)
cat > "$TEST_TMP/bin/gh" <<'GH'
#!/bin/bash
[[ "$*" == *github.com/example/demo* && -n "$MERGED" ]] || exit 1
printf '[{"baseRefName":"main","isCrossRepository":false,"headRefOid":"%s","mergedAt":"2099-01-01T00:00:00Z"}]' "$MERGED"
GH
chmod +x "$TEST_TMP/bin/gh"
socket="$TEST_TMP/socket"
tmux -S "$socket" -f /dev/null new-session -d -s test 'sleep 120' || exit 1
trap 'tmux -S "$socket" kill-server 2>/dev/null; rm -rf "$TEST_TMP"' EXIT
export TMUX="$socket,$(tmux -S "$socket" display-message -p '#{pid}'),0"
gc() { "$REPO_DIR/bin/wt-gc" --codex-only --reap-merged "$@"; }
echo "$repo" > "$HOME/.claude/wt-codex-repos"
out=$(WT_ROOTS="" gc --dry-run)
assert_contains 'exact merged head preview' "$out" 'would remove'
assert_dir 'preview preserved' "$lane"
MERGED='' gc
assert_dir 'lookup failure' "$lane"
MERGED=$(git rev-parse HEAD) gc --force
assert_dir 'different head even with force' "$lane"
git -C "$lane" worktree lock "$lane"
gc
assert_dir 'locked' "$lane"
git -C "$lane" worktree unlock "$lane"
gc --dry-run >/dev/null
"$REPO_DIR/bin/wt-gc" --codex-only --hours 10
assert_dir 'grace period' "$lane"
echo WAITING:review > "$meta/agent-state"
gc
assert_dir 'waiting' "$lane"
echo DONE > "$meta/agent-state"
echo $$ > "$meta/agent-pid"
gc
assert_dir 'active pid' "$lane"
rm "$meta/agent-pid"
for path in extra .env .claude/notes; do
  echo keep > "$lane/$path"
  gc --force
  assert_dir "preserve $path" "$lane"
  rm "$lane/$path"
done
mkdir -p "$lane/node_modules/.vitest-cache"
echo generated > "$lane/node_modules/.vitest-cache/CACHEDIR.TAG"
echo node_modules >> "$repo/.git/info/exclude"
echo edited >> "$lane/file"
gc
assert_dir 'modified tracked' "$lane"
git -C "$lane" restore file
pane=$(tmux new-window -dP -F '#{pane_id}' -c "$lane" 'sleep 90')
gc
assert_dir 'live shell' "$lane"
tmux kill-pane -t "$pane"
tmux set-option -gw remain-on-exit on
pane=$(tmux new-window -dP -F '#{pane_id}' -c "$lane" 'exit 0')
tmux set-option -p -t "$pane" @wt_codex_lane "$lane"
"$REPO_DIR/bin/wt-gc" --hours 0
assert_no_dir 'scheduled collection' "$lane"
assert_eq 'retired dead pane' "$(tmux list-panes -a -F '#{pane_id}' | grep -Fx "$pane")" ''
assert_eq 'kept branch tip' "$(git rev-parse feature/team-5)" "$MERGED"
gc
assert_rc 'repeat safe' "$?" 0
finish
