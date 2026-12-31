#!/usr/bin/env bash
# lane-run.sh: respawn on the handoff-doc sentinel, terminal-state exit,
# respawn cap, immunity to agent-state clobbers.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

LANE_RUN="$REPO_DIR/scripts/lane-run.sh"

# Under .claude/worktrees/ so _state-write.sh (used by lane-pause at the
# respawn cap) routes the WAITING write to the lane's agent-state.
wt="$TEST_TMP/repo/.claude/worktrees/lane"
mkdir -p "$wt/.claude"
calls="$TEST_TMP/calls"
doc="$TEST_TMP/handoff.md"
printf 'handoff doc\n' > "$doc"

# Fake agent: logs each invocation's prompt, sets the state scripted for that
# call number in $TEST_TMP/state.<n> (default DONE), and — mimicking
# lane-handoff.sh — drops the respawn sentinel when $TEST_TMP/sentinel.<n>
# exists.
agent="$TEST_TMP/agent.sh"
cat > "$agent" <<EOF
#!/usr/bin/env bash
echo "\$1" >> "$calls"
n=\$(wc -l < "$calls" | tr -d ' ')
next="$TEST_TMP/state.\$n"
if [[ -f "\$next" ]]; then cp "\$next" "$wt/.claude/agent-state"
else echo "DONE" > "$wt/.claude/agent-state"; fi
sent="$TEST_TMP/sentinel.\$n"
if [[ -f "\$sent" ]]; then cp "\$sent" "$wt/.claude/handoff-doc"; fi
EOF
chmod +x "$agent"

reset() { rm -f "$calls" "$TEST_TMP"/state.* "$TEST_TMP"/sentinel.* "$wt/.claude/handoff-doc"; }

template='resume {N}/{MAX} doc={DOC}'

# 1) first session hands off, second finishes -> exactly two invocations,
#    second prompted from the template with the doc substituted, sentinel
#    consumed by the respawn.
printf 'HANDOFF:%s\n' "$doc" > "$TEST_TMP/state.1"
printf '%s\n' "$doc" > "$TEST_TMP/sentinel.1"
WT_MAX_RESPAWNS=3 "$LANE_RUN" "$wt" "$agent" "kickoff" "$template" >/dev/null
assert_eq "respawned once then stopped" "$(wc -l < "$calls" | tr -d ' ')" "2"
assert_contains "resume prompt substituted" "$(tail -n1 "$calls")" "resume 1/3 doc=$doc"
assert_eq "final state DONE" "$(cat "$wt/.claude/agent-state")" "DONE"
assert_eq "sentinel consumed" "$(cat "$wt/.claude/handoff-doc" 2>/dev/null || echo none)" "none"

# 2) terminal pause state, no sentinel -> no respawn.
reset
printf 'WAITING:review:PR pending\n' > "$TEST_TMP/state.1"
WT_MAX_RESPAWNS=3 "$LANE_RUN" "$wt" "$agent" "kickoff" "$template" >/dev/null
assert_eq "no respawn on WAITING" "$(wc -l < "$calls" | tr -d ' ')" "1"

# 3) empty resume template (Pi lanes) -> no respawn even with a sentinel.
reset
printf 'HANDOFF:%s\n' "$doc" > "$TEST_TMP/state.1"
printf '%s\n' "$doc" > "$TEST_TMP/sentinel.1"
"$LANE_RUN" "$wt" "$agent" "kickoff" "" >/dev/null
assert_eq "no respawn without template" "$(wc -l < "$calls" | tr -d ' ')" "1"

# 4) the race lane-run must survive: an in-flight ACTIVE hook clobbered the
#    HANDOFF state after lane-handoff's kill landed. Sentinel present ->
#    respawn anyway (pre-sentinel, this exited and closed the tmux window).
reset
printf 'ACTIVE:Bash\n' > "$TEST_TMP/state.1"
printf '%s\n' "$doc" > "$TEST_TMP/sentinel.1"
WT_MAX_RESPAWNS=3 "$LANE_RUN" "$wt" "$agent" "kickoff" "$template" >/dev/null
assert_eq "respawn despite clobbered state" "$(wc -l < "$calls" | tr -d ' ')" "2"
assert_contains "clobbered-state resume prompt" "$(tail -n1 "$calls")" "resume 1/3 doc=$doc"

# 5) agent that hands off every time -> capped, lane re-tagged WAITING:input,
#    spent sentinel removed so a manual runner restart can't insta-respawn.
#    lane-pause.sh resolves vocab via ~/.claude/state-codes.sh; point HOME at
#    a sandbox with the repo's copy + a stub lane-pause call path.
reset
sandbox_home="$TEST_TMP/home"
mkdir -p "$sandbox_home/.claude/scripts" "$sandbox_home/.claude/hooks"
cp "$REPO_DIR/share/state-codes.sh" "$sandbox_home/.claude/state-codes.sh"
mkdir -p "$sandbox_home/.claude/share"
cp "$REPO_DIR/share/lane-state.sh" "$sandbox_home/.claude/share/"
cp "$REPO_DIR/scripts/lane-pause.sh" "$sandbox_home/.claude/scripts/lane-pause.sh"
cp "$REPO_DIR/hooks/_state-write.sh" "$sandbox_home/.claude/hooks/_state-write.sh"
for n in 1 2 3 4; do
  printf 'HANDOFF:%s\n' "$doc" > "$TEST_TMP/state.$n"
  printf '%s\n' "$doc" > "$TEST_TMP/sentinel.$n"
done
HOME="$sandbox_home" WT_MAX_RESPAWNS=3 CLAUDE_PROJECT_DIR="$wt" \
  "$LANE_RUN" "$wt" "$agent" "kickoff" "$template" >/dev/null
assert_eq "cap: kickoff + 3 respawns" "$(wc -l < "$calls" | tr -d ' ')" "4"
assert_contains "cap re-tags WAITING:input" "$(cat "$wt/.claude/agent-state")" "WAITING:input:handoff respawn cap"
assert_eq "cap clears sentinel" "$(cat "$wt/.claude/handoff-doc" 2>/dev/null || echo none)" "none"

# 5b) a doc path far longer than the state line can hold: lane-pause truncates
#     the tag, so the full path must survive in the respawn-cap-doc sidecar.
reset
long_doc="$TEST_TMP/$(printf 'd%.0s' $(seq 1 200)).md"
for n in 1 2 3 4; do
  printf 'HANDOFF:%s\n' "$long_doc" > "$TEST_TMP/state.$n"
  printf '%s\n' "$long_doc" > "$TEST_TMP/sentinel.$n"
done
HOME="$sandbox_home" WT_MAX_RESPAWNS=3 CLAUDE_PROJECT_DIR="$wt" \
  "$LANE_RUN" "$wt" "$agent" "kickoff" "$template" >/dev/null
assert_eq "cap keeps the full long doc path" "$(cat "$wt/.claude/respawn-cap-doc" 2>/dev/null || echo none)" "$long_doc"
assert_eq "cap tag stays within the board width" "$([[ $(wc -c < "$wt/.claude/agent-state") -le 200 ]] && echo fits || echo long)" "fits"
rm -f "$wt/.claude/respawn-cap-doc"

# 6) an outage revive launches the runner with `--resume <id>` in agent_cmd.
#    A respawn must drop it, or every "fresh" session reopens the same one.
reset
argv_agent="$TEST_TMP/argv-agent.sh"
argv_calls="$TEST_TMP/argv-calls"
cat > "$argv_agent" <<EOF
#!/usr/bin/env bash
echo "\$*" >> "$argv_calls"
exec "$agent" "\${@: -1}"
EOF
chmod +x "$argv_agent"
printf 'HANDOFF:%s\n' "$doc" > "$TEST_TMP/state.1"
printf '%s\n' "$doc" > "$TEST_TMP/sentinel.1"
WT_MAX_RESPAWNS=3 "$LANE_RUN" "$wt" "$argv_agent --resume abc-123 --continue" "kickoff" "$template" >/dev/null
assert_contains "first spawn keeps --resume" "$(sed -n 1p "$argv_calls")" "--resume abc-123"
assert_eq "respawn drops --resume/--continue" "$(sed -n '$p' "$argv_calls")" "resume 1/3 doc=$doc"

# 7) finalize on exit with an open PR: DONE only when every check-run on the
#    head has completed and passed. gh is stubbed; lane-done.sh is a recorder.
fin_home="$TEST_TMP/fin-home"
fin_bin="$TEST_TMP/fin-bin"
fin_wt="$TEST_TMP/fin-repo"
fin_marker="$TEST_TMP/lane-done-called"
mkdir -p "$fin_home/.claude/scripts" "$fin_bin"
cat > "$fin_home/.claude/scripts/lane-done.sh" <<EOF
#!/usr/bin/env bash
echo called > "$fin_marker"
EOF
chmod +x "$fin_home/.claude/scripts/lane-done.sh"
cat > "$fin_bin/gh" <<EOF
#!/usr/bin/env bash
jq_filter=""
prev=""
for a in "\$@"; do
  [[ "\$prev" == "--jq" ]] && jq_filter="\$a"
  prev="\$a"
done
case "\$1 \$2" in
  "pr list")
    if [[ " \$* " == *" merged "* ]]; then
      [[ -f "$TEST_TMP/merged-gh-fails" ]] && exit 1
      cat "$TEST_TMP/merged-shas" 2>/dev/null
    else git rev-parse HEAD; fi ;;
  "repo view") echo owner/repo ;;
  "api repos/owner/repo/commits/"*) cat "$TEST_TMP/check-runs.json" | jq -r "\$jq_filter" ;;
esac
EOF
chmod +x "$fin_bin/gh"
git init -q -b lane-branch "$fin_wt"
git -C "$fin_wt" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
mkdir -p "$fin_wt/.claude"
noop_agent="$TEST_TMP/noop-agent.sh"
printf '#!/usr/bin/env bash\nexit 0\n' > "$noop_agent"
chmod +x "$noop_agent"

finalize_with() {
  rm -f "$fin_marker"
  printf '%s\n' "$1" > "$TEST_TMP/check-runs.json"
  HOME="$fin_home" PATH="$fin_bin:$PATH" "$LANE_RUN" "$fin_wt" "$noop_agent" "kickoff" "" >/dev/null
  if [[ -f "$fin_marker" ]]; then echo done; else echo untouched; fi
}

assert_eq "finalize: pending check blocks DONE" \
  "$(finalize_with '{"check_runs":[{"status":"completed","conclusion":"success"},{"status":"in_progress","conclusion":null}]}')" "untouched"
assert_eq "finalize: queued check blocks DONE" \
  "$(finalize_with '{"check_runs":[{"status":"completed","conclusion":"success"},{"status":"queued","conclusion":null}]}')" "untouched"
assert_eq "finalize: all completed green marks DONE" \
  "$(finalize_with '{"check_runs":[{"status":"completed","conclusion":"success"},{"status":"completed","conclusion":"skipped"}]}')" "done"
assert_eq "finalize: failed check blocks DONE" \
  "$(finalize_with '{"check_runs":[{"status":"completed","conclusion":"failure"}]}')" "untouched"
assert_eq "finalize: no check-runs leaves state alone" \
  "$(finalize_with '{"check_runs":[]}')" "untouched"

merged_with() {
  rm -f "$fin_marker" "$TEST_TMP/merged-gh-fails" "$TEST_TMP/merged-shas"
  [[ "$1" == "fail" ]] && touch "$TEST_TMP/merged-gh-fails"
  [[ "$1" == "head" ]] && git -C "$fin_wt" rev-parse HEAD > "$TEST_TMP/merged-shas"
  [[ "$1" == "other" ]] && echo 0000000000000000000000000000000000000000 > "$TEST_TMP/merged-shas"
  printf '%s\n' '{"check_runs":[]}' > "$TEST_TMP/check-runs.json"
  HOME="$fin_home" PATH="$fin_bin:$PATH" "$LANE_RUN" "$fin_wt" "$noop_agent" "kickoff" "" >/dev/null
  if [[ -f "$fin_marker" ]]; then echo done; else echo untouched; fi
}

assert_eq "finalize: merged PR with another head sha leaves state alone" "$(merged_with other)" "untouched"
assert_eq "finalize: merged PR with the lane head sha marks DONE" "$(merged_with head)" "done"
assert_eq "finalize: gh failure on merged lookup leaves state alone" "$(merged_with fail)" "untouched"

finish
