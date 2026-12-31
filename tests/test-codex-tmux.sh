#!/usr/bin/env bash
# Exercise a real isolated tmux server, never the developer's session.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
unset TMUX TMUX_PANE WT_BASE WT_TYPE WT_AGENT_CMD WT_DRY_RUN WT_CODEX_FOREGROUND
export HOME="$TEST_TMP/home" TICKETS_DIR="$TEST_TMP/ticket files" WT_ROOTS="$TEST_TMP"
export WT_AGENT=codex PATH="$TEST_TMP/bin:$PATH"
mkdir -p "$HOME/.claude/scripts" "$TICKETS_DIR" "$TEST_TMP/bin"
cp "$REPO_DIR/share/"{agent-select,lane-dirs}.sh "$HOME/.claude/"
mkdir -p "$HOME/.claude/share"
cp "$REPO_DIR/share/lane-state.sh" "$HOME/.claude/share/"
cp "$REPO_DIR/scripts/lane-codex.sh" "$HOME/.claude/scripts/"
wt="$REPO_DIR/bin/wt"
git init -q -b main "$TEST_TMP/repo"
cd "$TEST_TMP/repo" || exit 1
git -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
printf -- '---\nlinear: TEAM-8\nstatus: approved\n---\n**Repository** repo\n' > "$TICKETS_DIR/demo.md"
cat > "$TEST_TMP/bin/codex" <<'CLIENT'
#!/usr/bin/env bash
if [[ "$*" == *--help ]]; then echo '--json SESSION_ID --sandbox workspace-write'; exit 0; fi
cat >/dev/null
echo '{"type":"thread.started","thread_id":"00000000-0000-0000-0000-000000000008"}'
echo '{"type":"item.started","item":{"type":"command_execution","command":"PRIVATE"}}'
if [[ "$*" == *resume* ]]; then
  [[ "$*" == "exec --sandbox workspace-write resume "* ]] || exit 12
  [[ ! -d node_modules ]] || exit 13
  echo '{"type":"item.completed","item":{"type":"agent_message","text":"WT_DONE"}}'
else
  echo '{"type":"item.completed","item":{"type":"agent_message","text":"PRIVATE\nWT_APPROVAL"}}'
fi
echo '{"type":"turn.completed"}'
CLIENT
chmod +x "$TEST_TMP/bin/codex"
socket="$TEST_TMP/socket"
tmux -S "$socket" -f /dev/null new-session -d -s here -n cockpit 'sleep 120' || exit 1
trap 'tmux -S "$socket" kill-server 2>/dev/null; rm -rf "$TEST_TMP"' EXIT
tmux -S "$socket" new-session -d -s other 'sleep 120'
export TMUX="$socket,$(tmux -S "$socket" display-message -p '#{pid}'),0"
export TMUX_PANE=$(tmux display-message -t here:cockpit -p '#{pane_id}')
WT_DRY_RUN=1 "$wt" TEAM-8 || exit 1
assert_eq 'dry run creates no window' "$(tmux list-windows -t here -F '#{window_name}')" cockpit
"$wt" TEAM-8
assert_rc 'launch returns to caller' "$?" 0
wait_for_exit() {
  local i
  for ((i=0;i<100;i++)); do
    [[ "$(tmux display-message -p -t "$1" '#{pane_dead}' 2>/dev/null)" == 1 ]] && return 0
    sleep .05
  done
  return 1
}
pane=$(tmux list-panes -s -t here -F '#{window_name} #{pane_id}' | awk '$1=="TEAM-8"{print $2}')
[[ -n "$pane" ]] || { fail 'missing ticket window' 'expected TEAM-8'; finish; exit 1; }
wait_for_exit "$pane" || exit 1
out=$(tmux capture-pane -p -t "$pane")
assert_contains 'activity visible' "$out" 'Running command'
assert_contains 'approval visible' "$out" 'Codex approval required'
assert_not_contains 'no private contents' "$out" PRIVATE
assert_eq 'pane identifies its worktree' "$(tmux show-options -p -v -t "$pane" @wt_codex_lane)" "$(cd .claude/worktrees/demo && pwd -P)"
assert_eq 'board label' "$(cat .claude/worktrees/demo/.claude/tmux-window)" TEAM-8
assert_eq 'focus preserved' "$(tmux display-message -p -t here: '#{window_name}')" cockpit
assert_eq 'other session untouched' "$(tmux list-windows -t other | wc -l | tr -d ' ')" 1
"$wt" --implement --resume TEAM-8 || exit 1
next=$(tmux list-panes -s -t here -F '#{window_name} #{pane_id}' | awk -v prev="$pane" '$1=="TEAM-8" && $2!=prev{print $2}')
[[ -n "$next" ]] && wait_for_exit "$next" || exit 1
assert_contains 'resume visible' "$(tmux capture-pane -p -t "$next")" DONE
assert_eq 'retained first pane' "$(tmux display-message -p -t "$pane" '#{pane_dead}')" 1
assert_eq 'no idle worker' "$(tmux display-message -p -t "$next" '#{pane_dead}')" 1
out=$(WT_CODEX_FOREGROUND=1 "$wt" --implement --resume TEAM-8)
assert_contains 'explicit foreground waits for completion' "$out" DONE
assert_eq 'foreground creates no window' "$(tmux list-windows -t here -F '#{window_id}' | wc -l | tr -d ' ')" 3
finish
