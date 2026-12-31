#!/usr/bin/env bash
# Sourced only by wt after resolution. One foreground turn, no respawn.
umask 077
reject() { echo "wt: $*" >&2; exit 1; }
for tool in codex jq; do
  command -v "$tool" >/dev/null || reject "missing $tool"
done
[[ -f "$ticket_file" && "$ticket_file" == /* ]] || reject "expected an absolute brief path"
matches=$(grep -rlE "^linear:[[:space:]]+$ticket[[:space:]]*$" "$TICKETS_DIR" --include='*.md') || reject "cannot verify ticket"
[[ "$matches" == "$ticket_file" ]] || reject "ambiguous ticket"
awk -v id="$ticket" '
  NR==1 && $0!="---" {exit 1}
  NR>1 && $0=="---" {closed=1;exit}
  $1=="linear:" && $2==id {found=1}
  $1=="status:" && $2~/^(approved|in-progress)$/ {ready=1}
  END {if (!(closed && ready && found)) exit 1}
' "$ticket_file" || reject "brief must be approved or in-progress"
project=$(grep -F '**Repository**' "$ticket_file") || reject "missing brief repository"
pilot='^ · [*][*]Pilot step[*][*] [0-9]+ [(][A-Z]+[0-9]+[)]$'
expected="**Repository** ${repo##*/}"
[[ "$project" == "$expected" || ( "$project" == "$expected"* && "${project#"$expected"}" =~ $pilot ) ]] ||
  reject "brief repository mismatch"
[[ ! -L "$repo/.claude" && ! -L "$wt_dir" ]] || reject "unsafe worktree root"
# All clients must reserve the same path even for a filename-based slug.
[[ "$slug" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || reject "invalid brief slug"
lane="$wt_dir/$slug"
branch="$type_prefix/$ticket_lower"
meta="$lane/.claude"
if [[ "$mode" == resume ]]; then
  [[ -z "$base_override" ]] || reject "cannot change the base on resume"
  base=$(git -C "$lane" rev-parse HEAD) || reject "missing lane"
else
  base=$(git rev-parse --verify --end-of-options "$lane_base_ref^{commit}") || reject "invalid base"
fi
max=${WT_MAX_LANES:-10}
[[ "$max" =~ ^(0|[1-9][0-9]*)$ ]] || reject "invalid lane limit"
session=""
uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
state_files=(.claude/agent-state .claude/agent-pid .claude/codex-lane .claude/tmux-paint)
check_lane() {
  [[ -d "$lane" && ! -L "$lane" && ! -L "$meta" && -f "$lane/.git" &&
     "$(git -C "$lane" branch --show-current)" == "$branch" &&
     "$(git -C "$lane" rev-parse --show-toplevel)" == "$lane" ]] || reject "wrong worktree or branch"
  local file
  [[ -z "$(git -C "$lane" ls-files -- "${state_files[@]}")" ]] || reject "tracked lane state"
  for file in codex-lane agent-state agent-pid tmux-paint; do
    [[ ! -L "$meta/$file" ]] || reject "unsafe state path"
  done
  private="$(git -C "$lane" rev-parse --absolute-git-dir)/wt-codex"
}
check_owner() {
  if [[ "$mode" == resume ]]; then
    check_lane
    [[ -f "$meta/codex-lane" && -f "$private/thread" ]] || reject "no matching session"
    session=$(head -1 "$private/thread")
    [[ "$session" =~ $uuid && "$(tail -1 "$private/thread")" == "$lane $branch $ticket" ]] ||
      reject "invalid session binding"
    if live_claude_pid "$lane" >/dev/null; then reject "lane already running"; fi
  else
    [[ -z "$(git -C "$repo" ls-tree --name-only "$base" -- "${state_files[@]}")" ]] || reject "tracked lane state"
    [[ ! -e "$lane" && ! -L "$lane" ]] || reject "worktree already exists"
    if git show-ref --verify --quiet "refs/heads/$branch" ||
       git show-ref --verify --quiet "refs/remotes/origin/$branch"; then reject "branch already exists"; fi
  fi
  (( max == 0 || $(count_live_lanes "${repo%/*}") < max )) || reject "lane cap hit"
}
echo "Codex $mode $ticket in ${repo##*/} on $branch from $base"
if [[ "${WT_DRY_RUN:-}" == 1 ]]; then
  check_owner
  echo "wt[dry-run]: $slug under .claude/worktrees"
  exit 0
fi
for action in exec 'exec resume'; do
  help=$(codex $action --help 2>/dev/null) || reject "missing codex $action"
  [[ "$help" == *--json* ]] || reject "codex $action needs --json"
done
[[ "$help" == *SESSION_ID* ]] || reject "missing explicit resume support"

# Serialize admission only. No lock or polling while other turns run.
lock="$HOME/.claude/wt-codex-start"
for ((attempt=0; ; attempt++)); do
  mkdir "$lock" 2>/dev/null && break
  (( attempt < 30 )) || reject "Codex admission locked"
  sleep 0.1
done
trap 'rmdir "$lock"' EXIT
check_owner
args=(exec)
if [[ "$mode" == resume ]]; then
  args+=(resume --json "$session" -)
else
  git worktree add --quiet -b "$branch" "$lane" "$base"
  check_lane
  mkdir -p "$meta"
  mkdir "$private"
  touch "$meta/codex-lane"
  args+=(--json -)
fi
cd "$lane"
state() {
  printf '%s\n' "$1" > "$meta/agent-state"
  echo "$1"
  "$HOME/.claude/scripts/lane-paint.sh" "$lane" >/dev/null 2>&1 || true
}
stream=$(mktemp -d "$private/run.XXXXXX")
mkfifo "$stream/events"
client=""
cleanup_codex() {
  trap - INT TERM HUP
  if [[ -n "$client" ]]; then
    kill -TERM "$client" 2>/dev/null || true
    wait "$client" 2>/dev/null || true
    state "WAITING:input:Codex interrupted"
  fi
  rm -f "$meta/agent-pid" "$stream/events"
  rmdir "$stream"
  if [[ -n "$lock" ]]; then rmdir "$lock"; fi
}
trap cleanup_codex EXIT
trap 'exit 130' INT TERM HUP
state ACTIVE
codex "${args[@]}" > "$stream/events" 2>/dev/null <<PROMPT &
Work only on $ticket in this worktree. Read the approved brief at $ticket_file.
Follow repository checks and resource limits. No external writes, commits,
shipping, destructive cleanup, handoff or retries of blocked actions.
Stop for approvals, review findings or missing evidence. End your final
message with one line WT_APPROVAL, WT_REVIEW, WT_BLOCKED or WT_DONE.
Only use WT_DONE after verifying all local checks with evidence.
PROMPT
client=$!
echo "$client" > "$meta/agent-pid"
rmdir "$lock"
lock=""
# Stream only allowlisted events. Never persist model output or command details.
result=BLOCKED
complete=no
started=no
failed=no
while IFS= read -r event; do
  case "$event" in
    thread:*)
      id=${event#thread:}
      if [[ "$started" == yes || ! "$id" =~ $uuid || ( -n "$session" && "$id" != "$session" ) ]]; then
        kill -TERM "$client" 2>/dev/null || true
        failed=yes
      else
        if [[ -z "$session" ]]; then
          printf '%s\n' "$id" "$lane $branch $ticket" > "$private/thread"
        fi
        started=yes
      fi ;;
    WT_*) result=${event#WT_} ;;
    complete) complete=yes ;;
    *) failed=yes ;;
  esac
done < <(jq --unbuffered -r '
  if .type=="thread.started" then
    if (.thread_id|test("^[a-f0-9-]{36}$")) then "thread:"+.thread_id else "failed" end
  elif .type=="turn.completed" then "complete"
  elif .type=="turn.failed" or .type=="error" then "failed"
  elif .type=="item.completed" and .item.type=="agent_message" then
    (.item.text|split("\n")|map(select(length>0))|last) as $line |
    if (["WT_DONE","WT_APPROVAL","WT_REVIEW"]|index($line)) then $line else "WT_BLOCKED" end
  else empty end' < "$stream/events" 2>/dev/null || echo failed)
rc=0
wait "$client" || rc=$?
client=""
if (( rc >= 128 )); then state "WAITING:input:Codex interrupted"; exit "$rc"; fi
if [[ "$rc" != 0 || "$failed" == yes || "$started" != yes || "$complete" != yes ]]; then
  state "WAITING:verify:Codex failed"
  exit 1
fi
case "$result" in
  DONE) state DONE ;;
  APPROVAL) state "WAITING:input:Codex approval required"; exit 2 ;;
  REVIEW) state "WAITING:review:Codex review required"; exit 2 ;;
  *) state "WAITING:verify:Codex evidence required"; exit 2 ;;
esac
