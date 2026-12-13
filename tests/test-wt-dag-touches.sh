#!/usr/bin/env bash
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

WT="$REPO_DIR/bin/wt"
bash_major=$(/bin/bash -c 'echo "${BASH_VERSINFO[0]}"')
[[ "$bash_major" -ge 4 ]] && echo "  note /bin/bash is $bash_major.x: the empty-touches case cannot fail here, run on bash 3.2 to cover it"
export HOME="$TEST_TMP/home"
export TICKETS_DIR="$TEST_TMP/tickets"
export WT_DRY_RUN=1 WT_SKIP_GC=1 WT_NO_FETCH=1 WT_MAX_LANES=0
unset WT_TICKET_SYNC WT_TYPE 2>/dev/null || true
mkdir -p "$HOME/.claude/plans" "$HOME/.claude/scripts"
cp "$REPO_DIR/share/agent-select.sh" "$HOME/.claude/agent-select.sh"
cp "$REPO_DIR/share/lane-dirs.sh" "$HOME/.claude/lane-dirs.sh"
ln -s "$REPO_DIR/scripts/dag-parse.sh" "$HOME/.claude/scripts/dag-parse.sh"

repo="$TEST_TMP/repo"
git init -q -b main "$repo"
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init

write_plan() {
  local name=$1 s2_touches=$2
  cat > "$HOME/.claude/plans/$name.md" <<PLAN
# $name

<!-- slice-dag:start -->
slices:
  - id: s1
    name: first
    needs: []
    touches: [a.ts]
  - id: s2
    name: second
    needs: []
    touches: $s2_touches
<!-- slice-dag:end -->
PLAN
}

write_plan TEAM-11 "[]"
out=$(cd "$repo" && /bin/bash "$WT" --dag TEAM-11 2>&1); rc=$?
assert_rc "empty touches slice -> rc 0" "$rc" 0
assert_contains "both slices spawn" "$out" "spawning 2 ready slice(s)"

write_plan TEAM-12 "[a.ts]"
out=$(cd "$repo" && /bin/bash "$WT" --dag TEAM-12 2>&1); rc=$?
assert_rc "shared path -> rc 0" "$rc" 0
assert_contains "shared path serialised" "$out" "spawning 1 ready slice(s)"
assert_contains "second slice deferred" "$out" "deferring s2"

finish
