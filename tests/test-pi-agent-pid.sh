#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

home="$TEST_TMP/home"
lane="$TEST_TMP/code/proj/.claude/worktrees/lane"
mkdir -p "$home/.claude" "$lane/.claude"

cp "$REPO_DIR/share/lane-dirs.sh" "$home/.claude/"
run_hook_under_pi() {
  (exec -a "$1" bash -c "
    echo \$\$ > '$TEST_TMP/pi.pid'
    HOME='$home' CLAUDE_PROJECT_DIR='$lane' bash -c '
      source \"$REPO_DIR/hooks/_state-write.sh\"
      write_state ACTIVE:Bash'
    true")
}

for executable in pi /opt/tools/pi; do
run_hook_under_pi "$executable"
pi_pid=$(cat "$TEST_TMP/pi.pid")
assert_eq "hook under a pi parent records the pi pid as agent-pid" \
  "$(cat "$lane/.claude/agent-pid" 2>/dev/null)" "$pi_pid"
assert_eq "hook under a pi parent writes the per-pid session file" \
  "$([[ -f "$lane/.claude/sessions/$pi_pid" ]] && echo yes)" "yes"
assert_eq "owner adapter for $executable" "$(cut -f2 "$lane/.claude/agent-owner")" pi
done
finish
