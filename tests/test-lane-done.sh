#!/usr/bin/env bash
# lane-done.sh: refuses a red or pending head, passes a green one, state write
# only on pass, skips the gate when gh is absent.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

LANE_DONE="$REPO_DIR/scripts/lane-done.sh"

wt="$TEST_TMP/lane"
mkdir -p "$wt/.claude" "$TEST_TMP/bin"

stub_gh() {  # stub_gh <exit-code> <message>
  printf '#!/usr/bin/env bash\necho "%s"\nexit %s\n' "$2" "$1" > "$TEST_TMP/bin/gh"
  chmod +x "$TEST_TMP/bin/gh"
}
run_done() { (cd "$wt" && env -u TMUX PATH="$TEST_TMP/bin:$PATH" CLAUDE_PROJECT_DIR="$wt" "$LANE_DONE" 2>&1); }

stub_gh 1 "lint fail"
out=$(run_done); rc=$?
assert_rc "failed check refused" "$rc" 1
assert_eq "failed check writes no state" "$(cat "$wt/.claude/agent-state" 2>/dev/null || echo none)" "none"
assert_contains "failed check reported" "$out" "refusing"

stub_gh 8 "build pending"
out=$(run_done); rc=$?
assert_rc "pending check refused" "$rc" 1
assert_eq "pending check writes no state" "$(cat "$wt/.claude/agent-state" 2>/dev/null || echo none)" "none"

stub_gh 0 "all pass"
out=$(run_done); rc=$?
assert_rc "green head accepted" "$rc" 0
assert_eq "green head writes DONE" "$(cat "$wt/.claude/agent-state")" "DONE"

rm -f "$wt/.claude/agent-state"
stub_gh 1 "no checks reported on the 'x' branch"
out=$(run_done); rc=$?
assert_rc "repo without CI accepted" "$rc" 0

rm -f "$wt/.claude/agent-state" "$TEST_TMP/bin/gh"
out=$(cd "$wt" && env -u TMUX PATH="/usr/bin:/bin" CLAUDE_PROJECT_DIR="$wt" "$LANE_DONE" 2>&1); rc=$?
assert_rc "no gh skips the gate" "$rc" 0
assert_eq "no gh writes DONE" "$(cat "$wt/.claude/agent-state")" "DONE"

# 8) run from a subdirectory of a git lane with CLAUDE_PROJECT_DIR unset ->
#    state lands at the worktree root, not the subdirectory.
gitlane="$TEST_TMP/gitlane"
mkdir -p "$gitlane/apps/web"
git -C "$gitlane" init -q
stub_gh 0 "all pass"
(cd "$gitlane/apps/web" && env -u TMUX -u CLAUDE_PROJECT_DIR PATH="$TEST_TMP/bin:$PATH" "$LANE_DONE" >/dev/null 2>&1)
assert_eq "subdir run writes DONE at root" "$(cat "$gitlane/.claude/agent-state" 2>/dev/null || echo none)" "DONE"
assert_no_dir "subdir run leaves no .claude in subdir" "$gitlane/apps/web/.claude"

finish
