#!/usr/bin/env bash
# lane-ctx-nudge.sh: silent outside a lane and below the first tier, each tier
# fires once per session, the post-PR tiers apply when gh reports an open PR,
# and ~/.claude/lane.config overrides the thresholds.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

NUDGE="$REPO_DIR/hooks/lane-ctx-nudge.sh"

home="$TEST_TMP/home"
lane="$TEST_TMP/repo/.claude/worktrees/lane"
cockpit="$TEST_TMP/repo"
mkdir -p "$home/.claude" "$lane" "$TEST_TMP/bin"

# gh stub: prints whatever state the test put in $TEST_TMP/pr-state.
cat > "$TEST_TMP/bin/gh" <<STUB
#!/usr/bin/env bash
cat "$TEST_TMP/pr-state" 2>/dev/null
STUB
chmod +x "$TEST_TMP/bin/gh"

transcript_at() {  # <tokens> -> path of a transcript whose last turn billed that much
  local path="$TEST_TMP/transcript-$1.jsonl"
  printf '%s\n' \
    '{"type":"user","message":{}}' \
    '{"type":"assistant","message":{"usage":{"input_tokens":10,"cache_read_input_tokens":1000}}}' \
    "{\"type\":\"assistant\",\"message\":{\"usage\":{\"input_tokens\":0,\"cache_creation_input_tokens\":0,\"cache_read_input_tokens\":$1}}}" \
    > "$path"
  printf '%s' "$path"
}

nudge() {  # <cwd> <session> <tokens> -> hook stdout
  printf '{"cwd":"%s","session_id":"%s","transcript_path":"%s"}' "$1" "$2" "$(transcript_at "$3")" \
    | HOME="$home" PATH="$TEST_TMP/bin:$PATH" bash "$NUDGE"
}

echo CLOSED > "$TEST_TMP/pr-state"

assert_eq "cockpit cwd is silent" "$(nudge "$cockpit" s-cockpit 400000)" ""
assert_eq "below first tier is silent" "$(nudge "$lane" s-low 259000)" ""

out=$(nudge "$lane" s-pre 300000)
assert_contains "first tier fires" "$out" "🟡 LANE CTX 300K"
assert_contains "first tier carries a directive" "$out" '"hookEventName":"PostToolUse"'
assert_eq "first tier fires once" "$(nudge "$lane" s-pre 300000)" ""
assert_contains "second tier fires" "$(nudge "$lane" s-pre 330000)" "🟠 LANE CTX 330K"
assert_contains "last tier fires" "$(nudge "$lane" s-pre 390000)" "🔴 LANE CTX 390K"
assert_eq "last tier silent inside its refire window" "$(nudge "$lane" s-pre 395000)" ""
assert_contains "last tier refires past the window" "$(nudge "$lane" s-pre 425000)" "🔴 LANE CTX 425K"

echo OPEN > "$TEST_TMP/pr-state"
assert_eq "PR open: silent below the post-PR tier" "$(nudge "$lane" s-pr 300000)" ""
assert_contains "PR open: finish in place" "$(nudge "$lane" s-pr 350000)" "🟡 LANE CTX 350K (PR open)"
assert_contains "PR open: hand off" "$(nudge "$lane" s-pr 380000)" "🔴 LANE CTX 380K (PR open)"

echo CLOSED > "$TEST_TMP/pr-state"
printf 'LANE_CTX_PRE_PR_TIERS="100000 200000 300000"\n' > "$home/.claude/lane.config"
assert_contains "lane.config overrides the tiers" "$(nudge "$lane" s-config 150000)" "🟡 LANE CTX 150K"

finish
