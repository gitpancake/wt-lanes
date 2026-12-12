#!/usr/bin/env bash
# precheck-stop.sh: a second Stop kills the whole first precheck (wrapper and
# its children), the log holds only the latest run, and a stale pid file
# naming an unrelated process kills nothing.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

HOOK="$REPO_DIR/hooks/precheck-stop.sh"

home="$TEST_TMP/home"
lane="$TEST_TMP/repo/.claude/worktrees/lane"
mkdir -p "$home" "$lane/.claude"

write_precheck() {  # <marker>
  printf '#!/usr/bin/env bash\necho "run %s"\nexec -a precheck-child sleep 60\n' "$1" > "$lane/.claude/precheck.sh"
  chmod +x "$lane/.claude/precheck.sh"
}

fire() { CLAUDE_PROJECT_DIR="$lane" HOME="$home" bash "$HOOK"; }

children() { ps -axo pid=,command= | grep '[p]recheck-child' | awk '{print $1}'; }
count_children() { children | wc -l | tr -d ' '; }

wait_for_children() {  # <expected count>
  local i
  for i in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    [[ "$(count_children)" == "$1" ]] && return 0
    sleep 0.25
  done
  return 1
}

write_precheck first
fire
wait_for_children 1
first_child=$(children)

write_precheck second
fire
wait_for_children 1
second_child=$(children)

assert_eq "one precheck process alive after second Stop" "$(count_children)" "1"
[[ "$first_child" != "$second_child" ]] && replaced=yes || replaced=no
assert_eq "survivor is the second run's child" "$replaced" "yes"
assert_eq "log holds only the latest run" "$(cat "$lane/.claude/precheck.log")" "run second"

kill "$(cat "$lane/.claude/precheck.pid")" 2>/dev/null
kill -- "-$(cat "$lane/.claude/precheck.pid")" 2>/dev/null
wait_for_children 0

(exec -a unrelated-bystander sleep 60) &
bystander=$!
echo "$bystander" > "$lane/.claude/precheck.pid"
write_precheck third
fire
wait_for_children 1
kill -0 "$bystander" 2>/dev/null && alive=yes || alive=no
assert_eq "stale pid naming an unrelated process kills nothing" "$alive" "yes"

kill "$bystander" 2>/dev/null
kill -- "-$(cat "$lane/.claude/precheck.pid")" 2>/dev/null
finish
