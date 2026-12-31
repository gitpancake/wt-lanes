#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
source "$REPO_DIR/share/lane-dirs.sh"

export HOME="$TEST_TMP/home" PATH="$TEST_TMP/bin:$PATH"
root="$TEST_TMP/code"
lane="$root/project/.claude/worktrees/example"
meta="$lane/.claude"
mkdir -p "$HOME/.claude" "$TEST_TMP/bin" "$meta/sessions" "$HOME/.pi/agent/sessions/example"
ln -s "$root" "$TEST_TMP/alias"
export WT_ROOTS="$root:$TEST_TMP/alias"
touch "$lane/.git"
echo ACTIVE > "$meta/agent-state"
echo $$ > "$meta/agent-pid"
touch "$meta/sessions/$$"
export PROBE_PID=$$ PROBE_CWD="$TEST_TMP/alias/project/.claude/worktrees/example"
printf '{"type":"session","cwd":"%s"}\n' "$lane" > "$HOME/.pi/agent/sessions/example/test.jsonl"
cat > "$TEST_TMP/bin/ps" <<'PS'
#!/usr/bin/env bash
case "$2" in
  lstart=) printf '%s\n' "$STAMP" ;;
  comm=) printf '%s\n' "$COMM" ;;
  pid=,comm=) printf '%s %s\n' "$PROBE_PID" "$COMM" ;;
  *) exit 1 ;;
esac
PS
printf '#!/bin/sh\necho "n$PROBE_CWD"\n' > "$TEST_TMP/bin/lsof"
chmod +x "$TEST_TMP/bin/"*
board_probe() {
  python3 -B - "$REPO_DIR/tmux/agent-board.py" "$lane" <<'PY'
import runpy, sys
b = runpy.run_path(sys.argv[1])
lanes = b['collect_lane_cwds'](b['collect_sessions']())
print(len(lanes), len(b['collect_sessions']()), b['lane_owners'](lanes)[lanes[0]])
PY
}
export STAMP="Thu Dec 31 00:01:02 2026"
assert_eq "aliases list once" "$(list_lane_dirs)" "$lane"
for COMM in pi '/opt/Pi Tools/pi'; do
  export COMM
  lane_owner_record "$lane" pi $$ > "$meta/agent-owner"
  echo >> "$meta/agent-owner"
  STAMP="Thu Dec 31 00:01:02 2026    "
  assert_eq "admission recognizes $COMM" "$(lane_busy_pid "$lane")" "$$"
  STAMP="Thu Dec 31 00:01:02 2026"
  assert_eq "board agrees on $COMM and aliases" "$(board_probe)" "1 1 $$"
done
STAMP="Thu Dec 31 00:02:02 2026"
assert_eq "same executable, reused PID releases capacity" "$(lane_busy_pid "$lane")" ""
assert_eq "board rejects reused PID" "$(board_probe)" "1 1 vacant"
STAMP=""
assert_eq "unavailable inspection reserves capacity" "$(lane_busy_pid "$lane")" unknown
assert_eq "board preserves uncertain owner" "$(board_probe)" "1 1 unknown"
cp "$REPO_DIR/share/lane-dirs.sh" "$HOME/.claude/"
out=$("$REPO_DIR/bin/wt-gc" --force --hours 0 --dry-run 2>&1)
assert_contains "forced GC refuses uncertain owner" "$out" "SKIP example"
printf 'bad\n' > "$meta/agent-owner"
assert_eq "malformed ownership blocks" "$(lane_busy_pid "$lane")" unknown
finish
