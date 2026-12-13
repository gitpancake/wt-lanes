#!/usr/bin/env bash
# wt-gc safety gates: age threshold, dirty skip, unpushed skip, clean reap.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

GC="$REPO_DIR/bin/wt-gc"
export WT_GC_LOG_DIR="$TEST_TMP/logs"

root="$TEST_TMP/code"
origin="$TEST_TMP/origin.git"
repo="$root/proj"
mkdir -p "$root"
git init -q --bare -b main "$origin"
git clone -q "$origin" "$repo" 2>/dev/null
gitc() { git -C "$repo" -c user.email=t@t -c user.name=t "$@"; }
printf '# proj\n' > "$repo/README.md"
gitc add README.md
gitc commit -q -m init
gitc push -q -u origin main

lanes="$repo/.claude/worktrees"
mk_lane() {
  local name=$1 branch=$2
  gitc worktree add -q "$lanes/$name" -b "$branch"
  mkdir -p "$lanes/$name/.claude"
  echo IDLE > "$lanes/$name/.claude/agent-state"
}
age_lane() { touch -t 202001010000 "$lanes/$1/.claude/agent-state"; }
age_lane_24h() {
  local ts
  ts=$(date -v-24H '+%Y%m%d%H%M' 2>/dev/null || date -d '24 hours ago' '+%Y%m%d%H%M')
  touch -t "$ts" "$lanes/$1/.claude/agent-state"
}

mk_lane young feature/young

mk_lane old-clean feature/old-clean
age_lane old-clean

# Past the gc threshold (10h) but inside the notify-dirty window (120h) -> SKIP.
mk_lane old-dirty feature/old-dirty
echo "real user work" > "$lanes/old-dirty/wip.txt"
age_lane_24h old-dirty

# Way past the notify-dirty window -> NOTIFY (still never removed).
mk_lane ancient-dirty feature/ancient-dirty
echo "real user work" > "$lanes/ancient-dirty/wip.txt"
age_lane ancient-dirty

mk_lane old-linked feature/old-linked
mkdir -p "$TEST_TMP/shared-node-modules"
ln -s "$TEST_TMP/shared-node-modules" "$lanes/old-linked/node_modules"
age_lane old-linked

mk_lane old-unpushed feature/old-unpushed
git -C "$lanes/old-unpushed" push -q -u origin feature/old-unpushed
git -C "$lanes/old-unpushed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m wip
age_lane old-unpushed

# Old + clean (reapable) but a live process whose comm matches *claude* holds
# the lane — Safety 0 must keep it, even with --force.
mk_lane old-live feature/old-live
age_lane old-live
# Symlink, not copy — macOS AMFI SIGKILLs copied platform binaries. Exec via
# the symlink makes comm carry "claude" on both macOS (full exec path) and
# Linux (basename of the execve path).
ln -s "$(command -v sleep)" "$TEST_TMP/claude"
"$TEST_TMP/claude" 300 &
live_pid=$!
echo "$live_pid" > "$lanes/old-live/.claude/agent-pid"
touch -t 202001010000 "$lanes/old-live/.claude/agent-state"

mk_lane old-pi feature/old-pi
age_lane old-pi
(exec -a pi sleep 300) &
pi_pid=$!
echo "$pi_pid" > "$lanes/old-pi/.claude/agent-pid"
touch -t 202001010000 "$lanes/old-pi/.claude/agent-state"

out=$(WT_ROOTS="$root" "$GC" --dry-run)
assert_contains "pi session lane skipped" "$out" "SKIP old-pi — live claude session (pid $pi_pid"
assert_contains "dry-run reports the reapable lane" "$out" "DRY-RUN would remove old-clean"
assert_dir "dry-run removes nothing" "$lanes/old-clean"

out=$(WT_ROOTS="$root" "$GC")
assert_no_dir "old + clean + merged -> reaped" "$lanes/old-clean"
assert_no_dir "lane with linked node_modules -> reaped" "$lanes/old-linked"
assert_dir  "young lane untouched" "$lanes/young"
assert_dir  "dirty lane kept" "$lanes/old-dirty"
assert_dir  "ancient dirty lane kept" "$lanes/ancient-dirty"
assert_dir  "unpushed lane kept" "$lanes/old-unpushed"
assert_contains "dirty skip logged" "$out" "SKIP old-dirty — uncommitted changes"
assert_contains "ancient dirty notifies, never removes" "$out" "NOTIFY ancient-dirty"
assert_contains "unpushed skip logged" "$out" "1 unpushed commit(s)"
assert_contains "branch survives the reap" "$(gitc branch --list feature/old-clean)" "feature/old-clean"
assert_dir "live-session lane kept" "$lanes/old-live"
assert_contains "live-session skip logged" "$out" "SKIP old-live — live claude session (pid $live_pid"

out=$(WT_ROOTS="$root" "$GC" --force)
assert_dir "live-session lane survives --force" "$lanes/old-live"

kill "$pi_pid" 2>/dev/null; wait "$pi_pid" 2>/dev/null
kill "$live_pid" 2>/dev/null; wait "$live_pid" 2>/dev/null
out=$(WT_ROOTS="$root" "$GC")
assert_no_dir "dead pid -> lane reaped normally" "$lanes/old-live"

mkdir -p "$TEST_TMP/ghbin"
cat > "$TEST_TMP/ghbin/gh" <<'GH'
#!/usr/bin/env bash
head=""
while (( $# )); do [[ "$1" == "--head" ]] && head=$2; shift; done
[[ " $GH_MERGED_BRANCHES " == *" $head "* ]] && echo 42
exit 0
GH
chmod +x "$TEST_TMP/ghbin/gh"

mk_lane squashed feature/squashed
git -C "$lanes/squashed" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "lane work"
mk_lane unmerged-noup feature/unmerged-noup
git -C "$lanes/unmerged-noup" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "lane work"
age_lane unmerged-noup

out=$(PATH="$TEST_TMP/ghbin:$PATH" GH_MERGED_BRANCHES="feature/squashed" WT_ROOTS="$root" "$GC" --reap-merged)
assert_no_dir "no upstream + merged PR -> reaped" "$lanes/squashed"
assert_dir "no upstream + no merged PR -> kept" "$lanes/unmerged-noup"
assert_contains "no-upstream skip logged" "$out" "SKIP unmerged-noup — no upstream and not merged"

mk_lane merged-live feature/merged-live
"$TEST_TMP/claude" 300 &
merged_live_pid=$!
echo "$merged_live_pid" > "$lanes/merged-live/.claude/agent-pid"
out=$(PATH="$TEST_TMP/ghbin:$PATH" GH_MERGED_BRANCHES="feature/merged-live" WT_ROOTS="$root" "$GC" --reap-merged)
assert_dir "merged PR + idle live session -> lane kept" "$lanes/merged-live"
assert_contains "merged lane with live session skip logged" "$out" "SKIP merged-live — live claude session (pid $merged_live_pid"
kill "$merged_live_pid" 2>/dev/null; wait "$merged_live_pid" 2>/dev/null

dot_home="$TEST_TMP/dothome"
dot_repo="$dot_home/.dotrepo"
mkdir -p "$dot_home/.claude"
cp "$REPO_DIR/share/lane-dirs.sh" "$dot_home/.claude/lane-dirs.sh"
git clone -q "$origin" "$dot_repo" 2>/dev/null
git -C "$dot_repo" worktree add -q "$dot_repo/.claude/worktrees/dot-lane" -b feature/dot-lane
mkdir -p "$dot_repo/.claude/worktrees/dot-lane/.claude"
echo IDLE > "$dot_repo/.claude/worktrees/dot-lane/.claude/agent-state"
touch -t 202001010000 "$dot_repo/.claude/worktrees/dot-lane/.claude/agent-state"
out=$(HOME="$dot_home" WT_ROOTS="" "$GC" --dry-run)
assert_contains "dot-folder repo lane considered with default roots" "$out" "DRY-RUN would remove dot-lane"

mk_husk() {
  mkdir -p "$lanes/$1/.claude"
  echo IDLE > "$lanes/$1/.claude/agent-state"
}
mk_husk husk-empty
mk_husk husk-young
mk_husk husk-live
"$TEST_TMP/claude" 300 &
husk_pid=$!
echo "$husk_pid" > "$lanes/husk-live/.claude/agent-pid"
mk_husk husk-extra
echo "stray" > "$lanes/husk-extra/notes.txt"
for h in husk-empty husk-live husk-extra; do age_lane "$h"; done

out=$(WT_ROOTS="$root" "$GC" --dry-run)
assert_contains "husk dry-run named" "$out" "DRY-RUN would clear husk husk-empty"
assert_dir "dry-run keeps husk" "$lanes/husk-empty"

out=$(WT_ROOTS="$root" "$GC")
assert_no_dir "husk removed" "$lanes/husk-empty"
assert_contains "husk removal logged" "$out" "REMOVED husk husk-empty"
assert_dir "live husk kept" "$lanes/husk-live"
assert_contains "live husk skipped" "$out" "SKIP husk-live — live claude session (pid $husk_pid"
assert_dir "husk with outside file kept" "$lanes/husk-extra"
assert_contains "husk with outside file reported" "$out" "SKIP husk-extra — not a worktree but holds files outside .claude/"
assert_dir "young husk kept" "$lanes/husk-young"
kill "$husk_pid" 2>/dev/null || true

count_lines() { grep -c -- "$2" "$1" || true; }
export WT_GC_LOG_DIR="$TEST_TMP/quiet-logs"
log_file="$WT_GC_LOG_DIR/wt-gc.log"
notify_file="$WT_GC_LOG_DIR/wt-gc-notify.log"

mk_lane quiet-dirty feature/quiet-dirty
echo "real user work" > "$lanes/quiet-dirty/wip.txt"
age_lane_24h quiet-dirty
mk_lane quiet-ancient feature/quiet-ancient
echo "real user work" > "$lanes/quiet-ancient/wip.txt"
age_lane quiet-ancient

WT_ROOTS="$root" "$GC" --quiet
WT_ROOTS="$root" "$GC" --quiet
assert_eq "unchanged dirty lane logs one SKIP" "$(count_lines "$log_file" 'SKIP quiet-dirty')" "1"
assert_eq "unchanged ancient dirty lane notifies once" "$(count_lines "$notify_file" 'NOTIFY quiet-ancient')" "1"
assert_eq "DONE logs every run" "$(count_lines "$log_file" 'DONE')" "2"

rm "$lanes/quiet-dirty/wip.txt"
WT_ROOTS="$root" "$GC" --quiet
assert_eq "changed lane logs the new line" "$(count_lines "$log_file" 'REMOVED quiet-dirty')" "1"

mk_lane quiet-dry feature/quiet-dry
echo "real user work" > "$lanes/quiet-dry/wip.txt"
age_lane_24h quiet-dry
WT_ROOTS="$root" "$GC" --quiet --dry-run
skips_after_dry_run=$(count_lines "$log_file" 'SKIP quiet-dry')
WT_ROOTS="$root" "$GC" --quiet
assert_eq "dry run does not hide the first real SKIP" "$(count_lines "$log_file" 'SKIP quiet-dry')" "$(( skips_after_dry_run + 1 ))"

WT_GC_LOG_MAX_BYTES=100 WT_ROOTS="$root" "$GC" --quiet
[[ -f "$log_file.1" ]] && pass "oversize log moved to .1" || fail "oversize log moved to .1" "no $log_file.1"
[[ -f "$notify_file.1" ]] && pass "oversize notify log moved to .1" || fail "oversize notify log moved to .1" "no $notify_file.1"

finish
