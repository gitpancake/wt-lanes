#!/usr/bin/env bash
# lane-state-sweep: a stale lane resolves to DONE only when a merged PR's head
# sha is the lane's HEAD.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

SWEEP="$REPO_DIR/scripts/lane-state-sweep.sh"
sweep_home="$TEST_TMP/home"
sweep_bin="$TEST_TMP/bin"
lane="$TEST_TMP/code/proj/.claude/worktrees/lane"
mkdir -p "$sweep_home/.claude" "$sweep_bin" "$lane/.claude"
cp "$REPO_DIR/share/lane-windows.sh" "$sweep_home/.claude/lane-windows.sh"
cp "$REPO_DIR/share/lane-dirs.sh" "$sweep_home/.claude/lane-dirs.sh"
cp "$REPO_DIR/share/state-codes.sh" "$sweep_home/.claude/state-codes.sh"

cat > "$sweep_bin/gh" <<STUB
#!/usr/bin/env bash
[[ -f "$TEST_TMP/gh-fails" ]] && exit 1
cat "$TEST_TMP/merged-shas" 2>/dev/null
STUB
chmod +x "$sweep_bin/gh"

git init -q -b lane-branch "$lane"
git -C "$lane" -c user.name=t -c user.email=t@t commit -q --allow-empty -m init

sweep_with() {  # head|other|fail -> resulting state
  rm -f "$TEST_TMP/gh-fails" "$TEST_TMP/merged-shas"
  case "$1" in
    head) git -C "$lane" rev-parse HEAD > "$TEST_TMP/merged-shas" ;;
    other) echo 0000000000000000000000000000000000000000 > "$TEST_TMP/merged-shas" ;;
    fail) touch "$TEST_TMP/gh-fails" ;;
  esac
  printf 'WAITING:input\n' > "$lane/.claude/agent-state"
  touch -t 200001010000 "$lane/.claude/agent-state"
  HOME="$sweep_home" PATH="$sweep_bin:$PATH" WT_ROOTS="$TEST_TMP/code" bash "$SWEEP" >/dev/null 2>&1
  head -n1 "$lane/.claude/agent-state"
}

assert_eq "sweep: merged PR with the lane head sha resolves DONE" "$(sweep_with head)" "DONE"
assert_eq "merged delivery" "$(cut -f4 "$lane/.git/wt-lifecycle")" merged
assert_eq "merged evidence" "$(cut -f5 "$lane/.git/wt-lifecycle")" "$(git -C "$lane" rev-parse HEAD)"
assert_eq "sweep: merged PR with another head sha resolves IDLE" "$(sweep_with other)" "IDLE"
assert_eq "sweep: gh failure resolves IDLE" "$(sweep_with fail)" "IDLE"

sweep_local() {
  HOME="$sweep_home" PATH="$sweep_bin:$PATH" WT_ROOTS="$TEST_TMP/code" bash "$SWEEP" --no-pr >/dev/null
}
for transient in ACTIVE RUNNING WAITING WAITING:input; do
  echo "$transient" > "$lane/.claude/agent-state"
  echo 99999999 > "$lane/.claude/agent-pid"
  sweep_local
  assert_eq "dead pid repairs $transient" "$(cat "$lane/.claude/agent-state")" IDLE
done
echo ACTIVE > "$lane/.claude/agent-state"
touch -t 200001010000 "$lane/.claude/agent-state"
sweep_local
assert_eq "missing pid repairs old transient" "$(cat "$lane/.claude/agent-state")" IDLE
echo WAITING:review:pending > "$lane/.claude/agent-state"
touch -t 200001010000 "$lane/.claude/agent-state"
sweep_local
assert_eq "tagged pause survives sweep" "$(cat "$lane/.claude/agent-state")" WAITING:review:pending

cat > "$sweep_bin/stat" <<'GNU'
#!/usr/bin/env bash
case "$1" in
  -f) printf '  File: "%s"\n    ID: 0 Namelen: 255 Type: ext2/ext3\n' "$3" ;;
  -c) /usr/bin/stat -f %m "$3" 2>/dev/null || /usr/bin/stat -c %Y "$3" ;;
  *) exec /usr/bin/stat "$@" ;;
esac
GNU
chmod +x "$sweep_bin/stat"

printf 'WAITING:input\n' > "$lane/.claude/agent-state"
HOME="$sweep_home" PATH="$sweep_bin:$PATH" WT_ROOTS="$TEST_TMP/code" bash "$SWEEP" --no-pr >/dev/null 2>&1
assert_eq "sweep: GNU stat leaves a freshly paused lane alone" "$(head -n1 "$lane/.claude/agent-state")" "WAITING:input"

touch -t 200001010000 "$lane/.claude/agent-state"
HOME="$sweep_home" PATH="$sweep_bin:$PATH" WT_ROOTS="$TEST_TMP/code" bash "$SWEEP" --no-pr >/dev/null 2>&1
assert_eq "sweep: GNU stat still sweeps a week-old lane" "$(head -n1 "$lane/.claude/agent-state")" "IDLE"

# A sweep must not orphan a companion record and block every later admission.
source "$REPO_DIR/share/lane-dirs.sh"
echo 99999999 > "$lane/.claude/agent-pid"
lane_owner_record "$lane" pi 99999999 > "$lane/.claude/agent-owner"
echo >> "$lane/.claude/agent-owner"
assert_eq "sweep: dead owner can settle" "$(sweep_with fail)" "IDLE"
assert_eq "sweep: owner pair remains vacant" "$(lane_busy_pid "$lane")" ""
finish
