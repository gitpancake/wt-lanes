#!/usr/bin/env bash
# lane-reaper.sh: does nothing outside a lane; inside one it kills a build
# process whose cwd is under the lane and leaves one outside the lane alive.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

REAPER="$REPO_DIR/hooks/lane-reaper.sh"

home="$TEST_TMP/home"
lane="$TEST_TMP/repo/.claude/worktrees/lane"
cockpit="$TEST_TMP/repo"
mkdir -p "$home" "$lane"

# A process ps reports as `vitest 60`, with the given cwd.
spawn_vitest() {  # <cwd> -> sets spawned_pid
  (cd "$1" && exec -a vitest sleep 60) &
  spawned_pid=$!
  disown "$spawned_pid" 2>/dev/null
}

reap() {  # <session cwd>
  printf '{"cwd":"%s"}' "$1" | HOME="$home" bash "$REAPER"
}

is_alive() { kill -0 "$1" 2>/dev/null; }

spawn_vitest "$lane";    in_lane=$spawned_pid
spawn_vitest "$cockpit"; outside_lane=$spawned_pid
sleep 1

reap "$cockpit"
is_alive "$in_lane" && alive=yes || alive=no
assert_eq "cockpit session reaps nothing" "$alive" "yes"
assert_eq "cockpit session writes no log" "$(ls "$home/.claude/logs" 2>/dev/null | wc -l | tr -d ' ')" "0"

reap "$lane"
is_alive "$in_lane" && alive=yes || alive=no
assert_eq "build process under the lane is killed" "$alive" "no"
is_alive "$outside_lane" && alive=yes || alive=no
assert_eq "build process outside the lane survives" "$alive" "yes"
assert_contains "reap is logged" "$(cat "$home/.claude/logs/lane-reaper.log" 2>/dev/null)" "reaping pids: $in_lane"

kill "$outside_lane" 2>/dev/null
finish
