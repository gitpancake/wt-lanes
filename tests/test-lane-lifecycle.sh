#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
source "$REPO_DIR/share/lane-state.sh"
export HOME="$TEST_TMP/home"
lane="$TEST_TMP/repo/.claude/worktrees/demo"
meta="$lane/.claude"
mkdir -p "$meta" "$HOME/.claude"
git init -q "$lane"
store=$(lane_state_dir "$lane")
lane_locked "$lane" "$store" start lane_begin old || exit 1
snapshot=$(lane_snapshot "$store")
lane_locked "$lane" "$store" start lane_begin new || exit 1
echo pending > "$meta/handoff-doc"
lane_locked "$lane" "$store" old lane_finish DONE merged stale
assert_rc "late exit rejected" "$?" 1
lane_locked "$lane" "$store" "snapshot:$snapshot" lane_record IDLE
assert_rc "late sweep rejected" "$?" 1
source "$REPO_DIR/hooks/_state-write.sh"
CLAUDE_PROJECT_DIR="$lane" WT_STATE_DIR="$store" WT_RUN_ID=old write_state IDLE
assert_rc "late hook rejected" "$?" 1
printf '#!/bin/sh\nexit 0\n' > "$meta/precheck.sh"
chmod +x "$meta/precheck.sh"
CLAUDE_PROJECT_DIR="$lane" WT_STATE_DIR="$store" WT_RUN_ID=old bash "$REPO_DIR/hooks/precheck-stop.sh"
CLAUDE_PROJECT_DIR="$lane" WT_STATE_DIR="$store" WT_RUN_ID=old bash "$REPO_DIR/scripts/lane-handoff.sh" "$meta/precheck.sh"
assert_rc "late handoff rejected" "$?" 1
assert_eq "new run survives" "$(cat "$meta/agent-state")" ACTIVE
assert_eq "new sentinel survives" "$(cat "$meta/handoff-doc")" pending
lane_locked "$lane" "$store" new lane_record DONE pushed proof
lane_locked "$lane" "$store" new lane_finish WAITING:review:detail
assert_eq "pause preserves delivery and evidence" "$(lane_snapshot "$store")" $'new\tpaused\treview\tpushed\tproof\topen'
finish
