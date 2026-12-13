#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

BOARD="$REPO_DIR/tmux/agent-board.py"
lane="$TEST_TMP/lane"

state_after_render() {
  rm -rf "$lane"; mkdir -p "$lane/.claude"
  printf '%s\n' "$1" > "$lane/.claude/agent-state"
  touch -t 200001010000 "$lane/.claude/agent-state"
  [[ "$2" == with-dead-pid ]] && echo 999999 > "$lane/.claude/agent-pid"
  BOARD="$BOARD" LANE="$lane" python3 - <<'PY' >/dev/null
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
assert_eq "hook-written WAITING:input, dead pid, heals" "$(state_after_render WAITING:input with-dead-pid)" "IDLE"
assert_eq "untagged WAITING, no pid, heals" "$(state_after_render WAITING no-pid)" "IDLE"
assert_eq "ACTIVE, dead pid, heals" "$(state_after_render ACTIVE with-dead-pid)" "IDLE"

husk="$TEST_TMP/proj/.claude/worktrees/husk"
mkdir -p "$husk/.claude" "$TEST_TMP/proj/.claude/worktrees/real"
echo IDLE > "$husk/.claude/agent-state"
echo gitdir: x > "$TEST_TMP/proj/.claude/worktrees/real/.git"
mkdir -p "$TEST_TMP/proj/.claude/worktrees/real/.claude"
echo IDLE > "$TEST_TMP/proj/.claude/worktrees/real/.claude/agent-state"
fake_jsonl="$TEST_TMP/fake.jsonl"
echo '{"usage":{"input_tokens":5}}' > "$fake_jsonl"
husk_probe=$(BOARD="$BOARD" ROOT="$TEST_TMP" HUSK="$husk" JSONL="$fake_jsonl" python3 - <<'PY'
import importlib.util, os
spec = importlib.util.spec_from_file_location("board", os.environ["BOARD"])
board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(board)
board.ROOTS[:] = [os.environ["ROOT"]]
lanes = [os.path.basename(p) for p in board.collect_root_lanes()]
board.enc_project_dir = lambda d: os.path.dirname(os.environ["JSONL"])
board.lane_ctx_tokens(os.environ["HUSK"])
print(",".join(sorted(lanes)), os.path.exists(os.path.join(os.environ["HUSK"], ".claude", "ctx-cache")))
PY
)
assert_eq "board skips husk, keeps worktree; no cache written in husk" "$husk_probe" "real False"

finish
