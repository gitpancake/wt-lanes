#!/usr/bin/env bash
# A lane whose agent is pi (process name `pi`) keeps a live agent-pid, and the
# readers that check that pid's process name accept it.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

home="$TEST_TMP/home"
lane="$TEST_TMP/code/proj/.claude/worktrees/lane"
mkdir -p "$home/.claude" "$lane/.claude"

# Symlink, not copy — macOS AMFI SIGKILLs copied platform binaries.
ln -s "$(command -v bash)" "$TEST_TMP/pi"

run_hook_under_pi() {
  "$TEST_TMP/pi" -c "
    echo \$\$ > '$TEST_TMP/pi.pid'
    HOME='$home' CLAUDE_PROJECT_DIR='$lane' bash -c '
      source \"$REPO_DIR/hooks/_state-write.sh\"
      write_state ACTIVE:Bash'
    true"
}

run_hook_under_pi
pi_pid=$(cat "$TEST_TMP/pi.pid")
assert_eq "hook under a pi parent records the pi pid as agent-pid" \
  "$(cat "$lane/.claude/agent-pid" 2>/dev/null)" "$pi_pid"
assert_eq "hook under a pi parent writes the per-pid session file" \
  "$([[ -f "$lane/.claude/sessions/$pi_pid" ]] && echo yes)" "yes"
