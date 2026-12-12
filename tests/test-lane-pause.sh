#!/usr/bin/env bash
# lane-pause.sh: resolves the lane at the worktree root from a subdirectory.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

LANE_PAUSE="$REPO_DIR/scripts/lane-pause.sh"
[[ -f "$HOME/.claude/state-codes.sh" && -f "$HOME/.claude/hooks/_state-write.sh" ]] || { echo "lane-pause deps not installed; skipping"; exit 0; }

wt="$TEST_TMP/repo/.claude/worktrees/lane"
mkdir -p "$wt/apps/web"
git -C "$wt" init -q

(cd "$wt/apps/web" && env -u CLAUDE_PROJECT_DIR "$LANE_PAUSE" input "need a call" >/dev/null 2>&1)
assert_eq "subdir run writes WAITING at root" "$(cat "$wt/.claude/agent-state" 2>/dev/null || echo none)" "WAITING:input:need a call"
assert_no_dir "subdir run leaves no .claude in subdir" "$wt/apps/web/.claude"

mkdir -p "$wt/.claude"
printf '/x.md\n' > "$wt/.claude/handoff-doc"
(cd "$wt/apps/web" && env -u CLAUDE_PROJECT_DIR "$LANE_PAUSE" input "again" >/dev/null 2>&1)
assert_eq "subdir pause clears root sentinel" "$(cat "$wt/.claude/handoff-doc" 2>/dev/null || echo none)" "none"

finish
