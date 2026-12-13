#!/usr/bin/env bash
# wt single-lane spawn (dry-run): slug/branch derivation + kickoff selection.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

WT="$REPO_DIR/bin/wt"
export TICKETS_DIR="$TEST_TMP/tickets"
export WT_DRY_RUN=1 WT_NO_FETCH=1 WT_MAX_LANES=0
unset WT_TICKET_SYNC WT_TYPE 2>/dev/null || true

repo="$TEST_TMP/repo"
git init -q -b main "$repo"
git -C "$repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
repo=$(cd "$repo" && pwd -P)

out=$(cd "$repo" && "$WT" --type fix my-feature)
assert_contains "dry-run banner" "$out" "wt[dry-run]"
assert_contains "--type stamps branch prefix" "$out" "branch:   fix/my-feature"
assert_contains "slug passthrough" "$out" "slug:     my-feature"
assert_contains "worktree under .claude/worktrees" "$out" "$repo/.claude/worktrees/my-feature"

out=$(cd "$repo" && "$WT" MixedCase)
assert_contains "slug lowercased" "$out" "slug:     mixedcase"
assert_contains "default type prefix" "$out" "branch:   feature/mixedcase"

out=$(cd "$repo" && "$WT" TEAM-9999)
assert_contains "ticket without brief -> scope-first kickoff" "$out" "No brief found for TEAM-9999"
assert_contains "ticket slug lowercased" "$out" "slug:     team-9999"

mkdir -p "$TICKETS_DIR/area"
printf -- '---\ntitle: My feature\n---\nbody\n' > "$TICKETS_DIR/area/my-feature.md"
out=$(cd "$repo" && "$WT" my-feature)
assert_contains "brief found -> brief-driven kickoff" "$out" "Brief at $TICKETS_DIR/area/my-feature.md"
case "$out" in *" /ship "*|*" /ship."*|*" /scope "*) slash_token=bare ;; *) slash_token=quoted ;; esac
assert_eq "kickoff quotes /ship and /scope (a bare token is a Claude Code skill mention and pre-arms the Skill tool)" "$slash_token" "quoted"
before_simplify="${out%%/simplify*}"
case "$out" in *"/simplify"*"/ship-pr"*"run /code-review"*) simplify_order=simplify-ship-review ;; *) simplify_order=missing-or-late ;; esac
case "$before_simplify" in *"/ship-pr"*|*"/code-review"*) simplify_order=missing-or-late ;; esac
assert_eq "kickoff runs /simplify before /ship-pr and /code-review" "$simplify_order" "simplify-ship-review"
for simplify_check in "complete body of work" "missed opportunities for simplicity" "makes sense to be shared" "now dead" "leftovers from previous attempts" "shortcuts you took"; do
  assert_contains "kickoff simplify pass covers: $simplify_check" "$out" "$simplify_check"
done

glm_model=fireworks/accounts/fireworks/models/glm-5p3
out=$(cd "$repo" && env -u WT_AGENT_CMD -u WT_PI_MODEL WT_AGENT=pye "$WT" my-feature)
assert_contains "WT_AGENT=pye launches pi on glm-5p3" "$out" "agent:    pi --model $glm_model"
assert_contains "WT_AGENT=pye lane follows the shared lane protocol" "$out" "~/.claude/docs/lane-protocol.md"
out=$(cd "$repo" && env -u WT_AGENT_CMD -u WT_PI_MODEL WT_AGENT=pye WT_PI_MODEL=other/model "$WT" my-feature)
assert_contains "WT_PI_MODEL overrides the pye model" "$out" "agent:    pi --model other/model"
out=$(cd "$repo" && env -u WT_AGENT_CMD -u WT_PI_MODEL WT_AGENT=pye WT_PI_MODEL=anthropic/claude-x WT_ULTRACODE=1 "$WT" my-feature)
assert_contains "a claude-named model does not make a pye lane a claude lane" "$out" "agent:    pi --model anthropic/claude-x"
out=$(cd "$repo" && env -u WT_AGENT -u WT_AGENT_CMD WT_CLAUDE=claude-lane "$WT" my-feature)
assert_contains "plain wt still launches claude-lane" "$out" "agent:    claude-lane"

out=$(cd "$repo" && "$WT" --branch feature/existing-pr my-feature)
assert_contains "--branch overrides derived branch" "$out" "branch:   feature/existing-pr"

cd "$TEST_TMP"
"$WT" --branch x --dag TEAM-1 >/dev/null 2>&1
assert_rc "--branch + --dag rejected" $? 1

git -C "$repo" worktree add -q -b feature/live-lane "$repo/.claude/worktrees/live-lane"
live_wt="$repo/.claude/worktrees/live-lane"
mkdir -p "$live_wt/.claude"
echo "ACTIVE" > "$live_wt/.claude/agent-state"
fake_claude="$TEST_TMP/claude"
ln -s "$(command -v bash)" "$fake_claude"
"$fake_claude" -c "echo \$\$ > '$live_wt/.claude/agent-pid'; sleep 30; :" &
fake_pid=$!
sleep 1

out=$(cd "$repo" && "$WT" live-lane 2>&1); rc=$?
assert_rc "live agent in worktree -> refused" $rc 1
assert_contains "refusal names the -round-N form" "$out" "live-lane-round-2"
assert_eq "live lane agent-state untouched" "$(cat "$live_wt/.claude/agent-state")" "ACTIVE"

kill -9 "$fake_pid" 2>/dev/null
wait "$fake_pid" 2>/dev/null

out=$(cd "$repo" && "$WT" live-lane 2>&1); rc=$?
assert_rc "no live agent -> reuse allowed" $rc 0
assert_contains "reuse proceeds to spawn" "$out" "would spawn lane"

git -C "$repo" worktree add -q -b feature/my-feature "$repo/.claude/worktrees/my-feature"

out=$(cd "$repo" && "$WT" --branch feature/existing-pr my-feature 2>&1); rc=$?
assert_rc "--branch differing from existing worktree's branch -> refused" $rc 1
assert_contains "refusal names the requested branch" "$out" "feature/existing-pr"
assert_contains "refusal names the worktree's branch" "$out" "feature/my-feature"

out=$(cd "$repo" && "$WT" --branch feature/my-feature my-feature 2>&1); rc=$?
assert_rc "--branch matching existing worktree's branch -> proceeds" $rc 0
assert_contains "matching branch proceeds to spawn" "$out" "would spawn lane"

cap_root="$TEST_TMP/caproot"
cap_repo="$cap_root/caprepo"
git init -q -b main "$cap_repo"
git -C "$cap_repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
cap_repo=$(cd "$cap_repo" && pwd -P)
cap_pids=""
for n in 1 2 3; do
  lane_wt="$cap_repo/.claude/worktrees/cap-$n"
  git -C "$cap_repo" worktree add -q -b "feature/cap-$n" "$lane_wt"
  mkdir -p "$lane_wt/.claude"
  "$fake_claude" -c "echo \$\$ > '$lane_wt/.claude/agent-pid'; sleep 30; :" &
  cap_pids="$cap_pids $!"
done
for _ in $(seq 50); do
  ready=$(ls "$cap_repo"/.claude/worktrees/cap-*/.claude/agent-pid 2>/dev/null | wc -l)
  (( ready == 3 )) && break
  sleep 0.1
done

out=$(cd "$cap_repo" && WT_ROOTS="$cap_root" WT_MAX_LANES=3 "$WT" fourth 2>&1); rc=$?
assert_rc "3 live lanes at WT_MAX_LANES=3 -> fourth refused" $rc 1
assert_contains "refusal names the cap" "$out" "lane cap hit"

out=$(cd "$cap_repo" && WT_ROOTS="$cap_root" WT_MAX_LANES=0 "$WT" fourth 2>&1); rc=$?
assert_rc "WT_MAX_LANES=0 disables the cap" $rc 0

out=$(cd "$cap_repo" && WT_ROOTS="$cap_root" WT_MAX_LANES=4 "$WT" fourth 2>&1); rc=$?
assert_rc "3 live lanes under WT_MAX_LANES=4 -> allowed" $rc 0

first_cap_pid=${cap_pids# }
first_cap_pid=${first_cap_pid%% *}
kill -9 "$first_cap_pid" 2>/dev/null
wait "$first_cap_pid" 2>/dev/null
out=$(cd "$cap_repo" && WT_ROOTS="$cap_root" WT_MAX_LANES=3 "$WT" fourth 2>&1); rc=$?
assert_rc "dead lane not counted" $rc 0

for pid in $cap_pids; do kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; done

dot_home="$TEST_TMP/dot-home"
dot_repo="$dot_home/.dotrepo"
mkdir -p "$dot_home/.claude"
cp "$REPO_DIR/share/agent-select.sh" "$REPO_DIR/share/lane-dirs.sh" "$dot_home/.claude/"
git init -q -b main "$dot_repo"
git -C "$dot_repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
dot_pids=""
for n in 1 2; do
  lane_wt="$dot_repo/.claude/worktrees/dot-$n"
  git -C "$dot_repo" worktree add -q -b "feature/dot-$n" "$lane_wt"
  mkdir -p "$lane_wt/.claude"
  "$fake_claude" -c "echo \$\$ > '$lane_wt/.claude/agent-pid'; sleep 30; :" &
  dot_pids="$dot_pids $!"
done
for _ in $(seq 50); do
  ready=$(ls "$dot_repo"/.claude/worktrees/dot-*/.claude/agent-pid 2>/dev/null | wc -l)
  (( ready == 2 )) && break
  sleep 0.1
done
out=$(cd "$dot_repo" && env -u WT_ROOTS HOME="$dot_home" WT_MAX_LANES=2 "$WT" third 2>&1); rc=$?
assert_rc "live lanes in a dot-folder repo count against the cap" $rc 1
for pid in $dot_pids; do kill -9 "$pid" 2>/dev/null; wait "$pid" 2>/dev/null; done

fake_bin="$TEST_TMP/fakebin"
mkdir -p "$fake_bin"
printf '#!/bin/sh\nprintf "%%s\\n" "$FAKE_TMUX_WINDOWS"\n' > "$fake_bin/tmux"
chmod +x "$fake_bin/tmux"

out=$(cd "$repo" && PATH="$fake_bin:$PATH" TMUX=fake FAKE_TMUX_WINDOWS="" "$WT" TEAM-123-round-2)
assert_contains "no clash -> ticket label kept" "$out" "label:    TEAM-123"
out=$(cd "$repo" && PATH="$fake_bin:$PATH" TMUX=fake FAKE_TMUX_WINDOWS="TEAM-123" "$WT" TEAM-123-round-2)
assert_contains "clash -> slug label" "$out" "label:    team-123-round-2"

deps_repo="$TEST_TMP/deps-repo"
git init -q -b main "$deps_repo"
printf '{"name":"d"}\n' > "$deps_repo/package.json"
printf 'node_modules/\n' > "$deps_repo/.gitignore"
git -C "$deps_repo" add -A
git -C "$deps_repo" -c user.email=t@t -c user.name=t commit -q -m init
mkdir -p "$deps_repo/node_modules"
git -C "$deps_repo" worktree add -q "$deps_repo/lane" -b feature/deps-lane
eval "$(awk '/^provision_deps\(\) \{/,/^\}/' "$WT")"
provision_deps "$deps_repo" "$deps_repo/lane" >/dev/null
assert_eq "node_modules is linked" "$([[ -L "$deps_repo/lane/node_modules" ]] && echo link)" "link"
assert_eq "linked node_modules is not listed by git status" "$(git -C "$deps_repo/lane" status --porcelain | grep node_modules || true)" ""

gc_stub_dir="$TEST_TMP/gc-stub"
mkdir -p "$gc_stub_dir"
printf '#!/usr/bin/env bash\ntouch "%s/gc-called"\n' "$TEST_TMP" > "$gc_stub_dir/wt-gc"
chmod +x "$gc_stub_dir/wt-gc"
(cd "$repo" && env -u WT_SKIP_GC PATH="$gc_stub_dir:$PATH" "$WT" gc-probe >/dev/null)
assert_eq "dry run does not call wt-gc" "$([[ -e "$TEST_TMP/gc-called" ]] && echo called || echo untouched)" "untouched"

dag_home="$TEST_TMP/dag-home"
mkdir -p "$dag_home/.claude/plans"
ln -s "$REPO_DIR/scripts" "$dag_home/.claude/scripts"
cp "$REPO_DIR/share/agent-select.sh" "$dag_home/.claude/agent-select.sh"
cp "$REPO_DIR/share/lane-dirs.sh" "$dag_home/.claude/lane-dirs.sh"
cat > "$dag_home/.claude/plans/TEAM-7.md" <<'EOF'
<!-- slice-dag:start -->
slices:
  - id: s1
    name: first
    needs: []
    touches: [a.ts]
  - id: s2
    name: second
    needs: [s1]
    touches: [b.ts]
<!-- slice-dag:end -->
EOF
dag_repo="$TEST_TMP/dag-repo"
git init -q -b main "$dag_repo"
git -C "$dag_repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m init
git -C "$dag_repo" branch feature/team-7
git -C "$dag_repo" branch feature/team-7-s1 feature/team-7
dag_repo=$(cd "$dag_repo" && pwd -P)
resolve_dag() { (cd "$dag_repo" && HOME="$dag_home" "$WT" --resolve TEAM-7 2>&1); }

out=$(resolve_dag)
assert_contains "slice branch at its base is not merged" "$out" "merged={ }"
case "$out" in *"slug:     team-7-s2"*) spawned=yes ;; *) spawned=no ;; esac
assert_eq "dependent of an uncommitted slice is not spawned" "$spawned" "no"

mkdir -p "$dag_repo/.claude/worktrees/team-7-s1"
git -C "$dag_repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "feature moves on"
git -C "$dag_repo" checkout -q -b scratch
git -C "$dag_repo" branch -f feature/team-7 scratch
git -C "$dag_repo" checkout -q main
out=$(resolve_dag)
assert_contains "slice with a live worktree is in flight" "$out" "In flight: s1"

rmdir "$dag_repo/.claude/worktrees/team-7-s1"
git -C "$dag_repo" checkout -q feature/team-7-s1
git -C "$dag_repo" -c user.email=t@t -c user.name=t commit -q --allow-empty -m "s1 work"
git -C "$dag_repo" checkout -q main
git -C "$dag_repo" branch -f feature/team-7 feature/team-7-s1
out=$(resolve_dag)
assert_contains "slice whose commits are in the feature ref is merged" "$out" "merged={ s1 }"

mkdir -p "$TICKETS_DIR/claude-parity/parity-epic" "$TICKETS_DIR/other/other-epic"
touch "$TICKETS_DIR/claude-parity/parity-epic/_epic.md" "$TICKETS_DIR/other/other-epic/_epic.md"
printf -- '---\ntitle: Share sources\n---\nbody\n' > "$TICKETS_DIR/claude-parity/parity-epic/02-share-sources.md"
printf -- '---\ntitle: Share sources too\n---\nbody\n' > "$TICKETS_DIR/other/other-epic/05-share-sources.md"
out=$(cd "$repo" && "$WT" 02-share-sources)
assert_contains "epic child branch drops the NN- prefix" "$out" "branch:   feature/share-sources"
assert_contains "epic child worktree keeps the NN- prefix" "$out" "$repo/.claude/worktrees/02-share-sources"
assert_contains "epic child slug keeps the NN- prefix" "$out" "slug:     02-share-sources"

git -C "$repo" worktree add -q -b feature/share-sources "$repo/.claude/worktrees/02-share-sources"
out=$(cd "$repo" && "$WT" 05-share-sources 2>&1); rc=$?
assert_rc "second epic child with the same name -> refused" $rc 1
assert_contains "collision names the branch" "$out" "feature/share-sources"
assert_contains "collision names the existing lane" "$out" "02-share-sources"
assert_contains "collision names the new lane" "$out" "05-share-sources"
out=$(cd "$repo" && "$WT" 02-share-sources 2>&1); rc=$?
assert_rc "same child again reuses its own worktree" $rc 0

out=$(cd "$repo" && "$WT" oauth-2-migration)
assert_contains "slug with inner digits keeps its branch" "$out" "branch:   feature/oauth-2-migration"

printf -- '---\ntitle: Roadmap\n---\nbody\n' > "$TICKETS_DIR/area/10-year-roadmap.md"
out=$(cd "$repo" && "$WT" 10-year-roadmap)
assert_contains "a standalone brief keeps its digits in the branch" "$out" "branch:   feature/10-year-roadmap"

git -C "$repo" worktree add -q -b feature/elsewhere-lane "$TEST_TMP/elsewhere"
out=$(cd "$repo" && "$WT" elsewhere-lane 2>&1); rc=$?
assert_rc "branch checked out outside the lane dir is reused, not refused" $rc 0

printf -- '---\ntitle: Unique\n---\nbody\n' > "$TICKETS_DIR/claude-parity/parity-epic/07-unique-child.md"
out=$(cd "$repo" && "$WT" unique-child)
assert_contains "bare child name -> prefixed slug, so one lane per child" "$out" "slug:     07-unique-child"
assert_contains "bare child name -> unprefixed branch" "$out" "branch:   feature/unique-child"

out=$(cd "$repo" && "$WT" share-sources 2>&1); rc=$?
assert_rc "ambiguous epic child name aborts the spawn" $rc 1

out=$(cd "$repo" && "$WT" --print-brief share-sources 2>&1); rc=$?
assert_rc "ambiguous epic child name -> miss" $rc 1
assert_contains "ambiguity lists both briefs" "$out" "02-share-sources.md"
assert_contains "ambiguity lists the second brief" "$out" "05-share-sources.md"

finish
