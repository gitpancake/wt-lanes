#!/usr/bin/env bash
# board stale-reap: a tagged WAITING pause survives a dead or missing agent-pid;
# untagged transient states heal to IDLE.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

BOARD="$REPO_DIR/tmux/agent-board.py"
lane="$TEST_TMP/lane"

state_after_render() {  # <state line> <with-dead-pid|no-pid> -> state file first line
  rm -rf "$lane"; mkdir -p "$lane/.claude"
  printf '%s\n' "$1" > "$lane/.claude/agent-state"
  touch -t 200001010000 "$lane/.claude/agent-state"
  [[ "$2" == with-dead-pid ]] && echo 999999 > "$lane/.claude/agent-pid"
  BOARD="$BOARD" LANE="$lane" python3 - <<'PY' >/dev/null 2>&1
import importlib.util, os
spec = importlib.util.spec_from_file_location("board", os.environ["BOARD"])
board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(board)
board.lane_row_from_state_file(os.path.join(os.environ["LANE"], ".claude", "agent-state"), os.environ["LANE"])
PY
  head -n1 "$lane/.claude/agent-state"
}

cap='WAITING:input:handoff respawn cap hit doc=/x/handoff.md'
assert_eq "tagged pause, pid file missing, stays" "$(state_after_render "$cap" no-pid)" "$cap"
assert_eq "tagged pause, dead pid, stays" "$(state_after_render "$cap" with-dead-pid)" "$cap"
assert_eq "untagged WAITING, dead pid, heals" "$(state_after_render WAITING with-dead-pid)" "IDLE"
assert_eq "untagged WAITING, no pid, heals" "$(state_after_render WAITING no-pid)" "IDLE"
assert_eq "ACTIVE, dead pid, heals" "$(state_after_render ACTIVE with-dead-pid)" "IDLE"

finish
