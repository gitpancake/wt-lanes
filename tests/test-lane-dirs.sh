#!/usr/bin/env bash
# list_lane_dirs (shell) and collect_root_lanes (board) must agree on every lane.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

BOARD="$REPO_DIR/tmux/agent-board.py"
fake_home="${TEST_TMP//\/\///}/home"
mkdir -p "$fake_home/.dotrepo/.claude/worktrees/dot-lane" \
         "$fake_home/plain/.claude/worktrees/plain-lane" \
         "$fake_home/Documents/code/repo/.claude/worktrees/code-lane" \
         "$fake_home/Documents/code/.hidden/.claude/worktrees/hidden-code-lane" \
         "$fake_home/norepo/src" \
         "$fake_home/plain/.claude/worktrees/husk-lane"
for lane in "$fake_home"/.dotrepo/.claude/worktrees/dot-lane "$fake_home"/plain/.claude/worktrees/plain-lane \
            "$fake_home"/Documents/code/repo/.claude/worktrees/code-lane \
            "$fake_home"/Documents/code/.hidden/.claude/worktrees/hidden-code-lane; do
  echo "gitdir: x" > "$lane/.git"
done

shell_lanes() {
  HOME="$fake_home" bash -c 'source "$1"; list_lane_dirs' _ "$REPO_DIR/share/lane-dirs.sh" | sort
}

board_lanes() {
  HOME="$fake_home" BOARD="$BOARD" python3 - <<'PY' | sort
import importlib.util, os
spec = importlib.util.spec_from_file_location("board", os.environ["BOARD"])
board = importlib.util.module_from_spec(spec)
spec.loader.exec_module(board)
for lane in board.collect_root_lanes():
    print(lane)
PY
}

unset WT_ROOTS
default_shell=$(shell_lanes)
batch_roots=$(HOME="$fake_home" bash -c 'source "$1"; lane_roots' _ "$REPO_DIR/share/lane-dirs.sh")
assert_eq "batch uses the same default roots" "$(WT_ROOTS="$batch_roots" shell_lanes)" "$default_shell"
assert_contains "default roots list a dot-folder repo lane" "$default_shell" "$fake_home/.dotrepo/.claude/worktrees/dot-lane"
assert_contains "default roots list a plain repo under HOME" "$default_shell" "$fake_home/plain/.claude/worktrees/plain-lane"
assert_contains "default roots list a Documents/code repo lane" "$default_shell" "$fake_home/Documents/code/repo/.claude/worktrees/code-lane"
assert_contains "default roots list a dot-folder under Documents/code" "$default_shell" "$fake_home/Documents/code/.hidden/.claude/worktrees/hidden-code-lane"
assert_eq "four lanes, each once" "$(printf '%s\n' "$default_shell" | wc -l | tr -d ' ')" "4"
assert_eq "board matches the shell helper on default roots" "$(board_lanes)" "$default_shell"

export WT_ROOTS="$fake_home/Documents/code"
override_shell=$(shell_lanes)
assert_not_contains "WT_ROOTS replaces the default list" "$override_shell" ".dotrepo"
assert_eq "board matches the shell helper under WT_ROOTS" "$(board_lanes)" "$override_shell"

export WT_ROOTS="$fake_home/Documents/code:$fake_home/Documents/code/"
assert_eq "a root named twice lists each lane once" "$(shell_lanes | wc -l | tr -d ' ')" "2"
assert_eq "board dedupes a root named twice" "$(board_lanes | wc -l | tr -d ' ')" "2"

assert_eq "worktree lister skips a husk" "$(shell_lanes | grep -c husk-lane)" "0"
assert_contains "folder lister keeps a husk" "$(unset WT_ROOTS; HOME="$fake_home" bash -c 'source "$1"; list_lane_folders' _ "$REPO_DIR/share/lane-dirs.sh")" "husk-lane"

finish
