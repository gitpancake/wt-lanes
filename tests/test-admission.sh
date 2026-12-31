#!/usr/bin/env bash
# Use the installed bridge with only its tracker transport replaced.
set -eo pipefail
if [[ ! -f "$HOME/.claude/scripts/linear-brief.py" ]]; then
  echo "SKIP installed bridge unavailable"
  exit 0
fi

pull_fixture() {
  python3 -B - "$scripts" "$1" <<'PY'
import runpy, sys
bridge = runpy.run_path(sys.argv[1] + "/linear-brief.py")
def issue(key):
    return dict(identifier=key, title="Example" + sys.argv[2],
                description="**Repository** `repo` · **Pilot step** 7 (R2)",
                project=dict(name="Example"), state=dict(name="Todo"))
bridge["pull"].__globals__["fetch_issue"] = issue
bridge["pull"]("TEAM-11")
PY
}

bridge_checks() {
  local file="$epic/01-first.md" out
  pull_fixture ""
  grep -q '^status: open$' "$file"
  if WT_DRY_RUN=1 "$wt" --implement --base main TEAM-11; then exit 1; fi
  if WT_BATCH_PIN=1 WT_DRY_RUN=1 "$wt" --implement --base main TEAM-11; then exit 1; fi
  out=$(WT_DRY_RUN=1 dag)
  assert_contains "unchanged pull eligible" "$out" "would launch TEAM-11"
  pull_fixture " changed"
  out=$(WT_DRY_RUN=1 dag)
  assert_contains "changed pull held" "$out" "TEAM-11 (missing or stale implementation grant)"
  python3 -B "$scripts/linear-brief.py" approve TEAM-11
  cp "$file" "$TICKETS_DIR/duplicate.md"
  if WT_DRY_RUN=1 dag; then exit 1; fi
  mv "$TICKETS_DIR/duplicate.md" "$TEST_TMP/duplicate.md"
  git init -q "$TEST_TMP/other/repo"
  if WT_ROOTS="$WT_ROOTS:$TEST_TMP/other" WT_DRY_RUN=1 dag; then exit 1; fi
  # Mutate after preview, during client capability checks, before worktree creation.
  mv "$TEST_TMP/bin/codex" "$TEST_TMP/bin/client"
  cat > "$TEST_TMP/bin/codex" <<'CLIENT'
#!/bin/bash
echo 'New scope' >> "$TICKETS_DIR/Example/area/epic/01-first.md"
exec client "$@"
CLIENT
  chmod +x "$TEST_TMP/bin/codex"
  if dag; then exit 1; fi
  test ! -e .claude/worktrees/01-first
  test ! -e "$HOME/starts"
  mv "$TEST_TMP/bin/client" "$TEST_TMP/bin/codex"
  pull_fixture ""
  python3 -B "$scripts/linear-brief.py" approve TEAM-11
  pull_fixture ""
  dag
  assert_eq "unchanged pull admitted" "$(sort "$HOME/starts")" "$(printf '01-first\n02-second')"
}
source "$(dirname "$0")/test-codex-dag.sh" bridge
