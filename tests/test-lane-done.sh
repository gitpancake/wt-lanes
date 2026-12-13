#!/usr/bin/env bash
# lane-done.sh: refuses a red or pending head, passes a green one, state write
# only on pass, refuses without gh, skips checks only for a non-GitHub origin.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

LANE_DONE="$REPO_DIR/scripts/lane-done.sh"

wt="$TEST_TMP/lane"
mkdir -p "$wt/.claude" "$TEST_TMP/bin"
git -C "$wt" init -q
git -C "$wt" remote add origin https://github.com/acme/widgets.git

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
assert_rc "no gh refused" "$rc" 1
assert_contains "no gh says gh is required" "$out" "gh is required"
assert_eq "no gh writes no state" "$(cat "$wt/.claude/agent-state" 2>/dev/null || echo none)" "none"

stub_gh 1 "no pull requests found for branch x"
out=$(run_done); rc=$?
assert_rc "github repo with no PR refused" "$rc" 1

bare="$TEST_TMP/origin.git"
local_lane="$TEST_TMP/locallane"
git init -q --bare "$bare"
git clone -q "$bare" "$local_lane" 2>/dev/null
git -C "$local_lane" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$local_lane" push -q -u origin HEAD 2>/dev/null
mkdir -p "$local_lane/.claude"
stub_gh 1 "no pull requests found"
run_local() { (cd "$local_lane" && env -u TMUX PATH="$TEST_TMP/bin:$PATH" CLAUDE_PROJECT_DIR="$local_lane" "$LANE_DONE" 2>&1); }

out=$(run_local); rc=$?
assert_rc "non-github remote, pushed and clean, accepted" "$rc" 0
assert_contains "non-github skip is announced" "$out" "no GitHub remote"
assert_eq "non-github writes DONE" "$(cat "$local_lane/.claude/agent-state")" "DONE"

rm -f "$local_lane/.claude/agent-state"
echo x > "$local_lane/tracked.txt"
git -C "$local_lane" add tracked.txt
echo untracked > "$local_lane/scratch.txt"
out=$(run_local); rc=$?
assert_rc "non-github dirty tree refused" "$rc" 1
git -C "$local_lane" -c user.email=t@t -c user.name=t commit -q -m tracked
git -C "$local_lane" push -q 2>/dev/null

git -C "$local_lane" -c user.email=t@t -c user.name=t commit -q --allow-empty -m unpushed
out=$(run_local); rc=$?
assert_rc "non-github unpushed refused" "$rc" 1
assert_eq "non-github refusal writes no state" "$(cat "$local_lane/.claude/agent-state" 2>/dev/null || echo none)" "none"

# 8) run from a subdirectory of a git lane with CLAUDE_PROJECT_DIR unset ->
#    state lands at the worktree root, not the subdirectory.
gitlane="$TEST_TMP/gitlane"
mkdir -p "$gitlane/apps/web"
git -C "$gitlane" init -q
git -C "$gitlane" remote add origin https://github.com/acme/widgets.git
stub_gh 0 "all pass"
(cd "$gitlane/apps/web" && env -u TMUX -u CLAUDE_PROJECT_DIR PATH="$TEST_TMP/bin:$PATH" "$LANE_DONE" >/dev/null 2>&1)
assert_eq "subdir run writes DONE at root" "$(cat "$gitlane/.claude/agent-state" 2>/dev/null || echo none)" "DONE"
assert_no_dir "subdir run leaves no .claude in subdir" "$gitlane/apps/web/.claude"

finish
