#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

BOARD="$REPO_DIR/tmux/agent-board.py"
lane="$TEST_TMP/lane"

state_after_render() {
  rm -rf "$lane"; mkdir -p "$lane/.claude"
  printf '%s\n' "$1" > "$lane/.claude/agent-state"
  touch -t 200001010000 "$lane/.claude/agent-state"
  [[ "$2" == with-dead-pid ]] && echo 999999 > "$lane/.claude/agent-pid"
  BOARD="$BOARD" LANE="$lane" EXPECT="$1" python3 -B - <<'PY' >/dev/null
import importlib.util, os
spec = importlib.util.spec_from_file_location("board", os.environ["BOARD"])
board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(board)
row = board.lane_row_from_state_file(os.path.join(os.environ["LANE"], ".claude", "agent-state"), os.environ["LANE"])
expected = "input" if os.environ["EXPECT"].count(":") >= 2 else "IDLE"
assert expected in row[1].split(), row
PY
  [[ $? == 0 ]] || return 1
  head -n1 "$lane/.claude/agent-state"
}

cap='WAITING:input:handoff respawn cap hit doc=/x/handoff.md'
assert_eq "tagged pause, pid file missing, stays" "$(state_after_render "$cap" no-pid)" "$cap"
assert_eq "tagged pause, dead pid, stays" "$(state_after_render "$cap" with-dead-pid)" "$cap"
assert_eq "untagged WAITING, dead pid, renders idle without writing" "$(state_after_render WAITING with-dead-pid)" "WAITING"
assert_eq "hook-written WAITING:input, dead pid, renders idle without writing" "$(state_after_render WAITING:input with-dead-pid)" "WAITING:input"
assert_eq "untagged WAITING, no pid, renders idle without writing" "$(state_after_render WAITING no-pid)" "WAITING"
assert_eq "ACTIVE, dead pid, renders idle without writing" "$(state_after_render ACTIVE with-dead-pid)" "ACTIVE"

husk="$TEST_TMP/proj/.claude/worktrees/husk"
mkdir -p "$husk/.claude" "$TEST_TMP/proj/.claude/worktrees/real"
echo IDLE > "$husk/.claude/agent-state"
echo gitdir: x > "$TEST_TMP/proj/.claude/worktrees/real/.git"
mkdir -p "$TEST_TMP/proj/.claude/worktrees/real/.claude"
echo IDLE > "$TEST_TMP/proj/.claude/worktrees/real/.claude/agent-state"
fake_jsonl="$TEST_TMP/fake.jsonl"
echo '{"message":{"usage":{"input_tokens":5}}}' > "$fake_jsonl"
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

HOME="$TEST_TMP/home" WT_ROOTS="$TEST_TMP" TMUX=fake TMUX_PANE=%1 AGENT_BOARD_WINDOW_NAME=test \
  python3 -B - "$BOARD" "$fake_jsonl" <<'PY' >/dev/null
import os, runpy, sys
violations = []
def audit(event, args):
    if event == "open" and args[2] & (os.O_WRONLY | os.O_RDWR | os.O_CREAT | os.O_TRUNC):
        violations.append(event)
    if event.startswith("socket.") or event in ("os.remove", "os.mkdir", "os.rename", "os.utime"):
        violations.append(event)
    if event == "subprocess.Popen":
        cmd = args[1]
        if cmd[:2] != ["tmux", "list-panes"] and cmd[0] not in ("ps", "lsof", "bash"):
            violations.append(cmd)
sys.addaudithook(audit)
board = runpy.run_path(sys.argv[1])
board["main"]()
assert board["ctx_from_jsonl"](sys.argv[2], sys.argv[2]+".cache") == 5
assert not violations, violations
PY
assert_rc "render and cache miss use only local read operations" "$?" 0

finish
