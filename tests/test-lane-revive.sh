#!/usr/bin/env bash
# lane-revive.sh: the handoff doc resolves from an explicit arg, the
# respawn-cap-doc sidecar, or the state line, in that order.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

REVIVE="$REPO_DIR/scripts/lane-revive.sh"

home="$TEST_TMP/home"
bin="$TEST_TMP/bin"
mkdir -p "$home/.claude" "$bin"
cp "$REPO_DIR/share/lane-windows.sh" "$home/.claude/lane-windows.sh"
cp "$REPO_DIR/share/agent-select.sh" "$home/.claude/agent-select.sh"
cp "$REPO_DIR/share/lane-dirs.sh" "$home/.claude/lane-dirs.sh"
cp "$REPO_DIR/share/state-codes.sh" "$home/.claude/state-codes.sh"
cat > "$bin/wt" <<'WT'
#!/usr/bin/env bash
# ---- lane kickoff prompt fragments ------------------------------------------
resume_template="resume {N}/{MAX} doc={DOC}"
# ---- single-lane mode ------------------------------------------------------
WT
chmod +x "$bin/wt"

lane="$TEST_TMP/repo/.claude/worktrees/lane"
mkdir -p "$lane/.claude"
long_doc="$TEST_TMP/$(printf 'd%.0s' $(seq 1 200)).md"
short_doc="$TEST_TMP/short.md"
printf 'doc\n' > "$long_doc"
printf 'doc\n' > "$short_doc"

revive() {
  HOME="$home" PATH="$bin:$PATH" WT_DRY_RUN=1 "$REVIVE" "$lane" "$@" 2>&1
}

printf 'WAITING:input:handoff respawn cap (3) hit — /resume manually: %s\n' "${long_doc:0:60}" > "$lane/.claude/agent-state"
printf '%s\n' "$long_doc" > "$lane/.claude/respawn-cap-doc"
assert_contains "sidecar beats the truncated state line" "$(revive)" "doc=$long_doc"
assert_contains "explicit doc beats the sidecar" "$(revive "$short_doc")" "doc=$short_doc"

rm -f "$lane/.claude/respawn-cap-doc"
printf 'WAITING:input:handoff respawn cap (3) hit — /resume manually: %s\n' "$short_doc" > "$lane/.claude/agent-state"
assert_contains "state line still works without a sidecar" "$(revive)" "doc=$short_doc"

printf 'WAITING:input:a different question\n' > "$lane/.claude/agent-state"
printf '%s\n' "$long_doc" > "$lane/.claude/respawn-cap-doc"
assert_contains "stale sidecar is ignored once the lane is paused for something else" "$(revive)" "no resume doc"

printf 'WAITING:input:handoff respawn cap (3) hit — /resume manually: %s\n' "$short_doc" > "$lane/.claude/agent-state"
printf '%s\n' "$TEST_TMP/moved.md" > "$lane/.claude/respawn-cap-doc"
assert_contains "sidecar pointing at a missing doc falls back to the state line" "$(revive)" "doc=$short_doc"

printf 'WAITING:input:handoff respawn cap (3) hit — /resume manually: %s\n' "$short_doc" > "$lane/.claude/agent-state"
launch_with() { env -u WT_AGENT_CMD "$@" HOME="$home" PATH="$bin:$PATH" WT_CLAUDE=claude WT_DRY_RUN=1 "$REVIVE" "$lane" 2>&1; }
assert_not_contains "ultracode is off when WT_ULTRACODE is unset" "$(launch_with -u WT_ULTRACODE)" "--effort ultracode"
assert_contains "ultracode is on when WT_ULTRACODE=1" "$(launch_with WT_ULTRACODE=1)" "--effort ultracode"

finish
