#!/usr/bin/env bash
# Sourced only by wt after resolution. One supervised turn, no respawn.
umask 077
reject() { echo "wt: $*" >&2; exit 1; }
for tool in codex jq; do
  command -v "$tool" >/dev/null || reject "missing $tool"
done
[[ -f "$ticket_file" && "$ticket_file" == /* ]] || reject "expected an absolute brief path"
validate_brief() {
  if [[ -n "${WT_BATCH_PIN:-}" ]]; then
    python3 -B "$HOME/.claude/scripts/work_admission.py" "$repo" "$ticket" "$ticket_file" \
      "$slug" "$branch" "$base" || reject "batch admission failed"
    return
  fi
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
}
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
# A foreground batch supervisor verifies the grant under the admission lock
# and again before dispatch. Previews and tmux parents exit before that lock.
if [[ -z "${WT_BATCH_PIN:-}" || "${WT_DRY_RUN:-}" == 1 ||
      ( -n "${TMUX:-}" && "${WT_CODEX_FOREGROUND:-}" != 1 ) ]]; then
  validate_brief
fi
max=${WT_MAX_LANES:-10}
[[ "$max" =~ ^(0|[1-9][0-9]*)$ ]] || reject "invalid lane limit"
session=""
uuid='^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
state_files=(.claude/agent-state .claude/agent-pid .claude/agent-owner .claude/codex-lane .claude/tmux-paint .claude/tmux-window .claude/parent-cwd)
check_lane() {
  [[ -d "$lane" && ! -L "$lane" && ! -L "$meta" && -f "$lane/.git" &&
     "$(git -C "$lane" branch --show-current)" == "$branch" &&
     "$(git -C "$lane" rev-parse --show-toplevel)" == "$lane" ]] || reject "wrong worktree or branch"
  local file
  [[ -z "$(git -C "$lane" ls-files -- "${state_files[@]}")" ]] || reject "tracked lane state"
  for file in codex-lane agent-state agent-pid agent-owner tmux-paint tmux-window parent-cwd; do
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
    if lane_busy_pid "$lane" >/dev/null; then reject "lane already running"; fi
  else
    [[ -z "$(git -C "$repo" ls-tree --name-only "$base" -- "${state_files[@]}")" ]] || reject "tracked lane state"
    [[ ! -e "$lane" && ! -L "$lane" ]] || reject "worktree already exists"
    if git show-ref --verify --quiet "refs/heads/$branch" ||
       git show-ref --verify --quiet "refs/remotes/origin/$branch"; then reject "branch already exists"; fi
  fi
  (( max == 0 || $(count_live_lanes "${repo%/*}") < max )) || reject "lane cap hit"
}
echo "Codex $mode $ticket in ${repo##*/} on $branch from $base"
if (( implement )); then echo "Codex implementation sandbox: workspace-write"; fi
if [[ "${WT_DRY_RUN:-}" == 1 ]]; then
  check_owner
  echo "wt[dry-run]: $slug under .claude/worktrees"
  exit 0
fi
for action in exec 'exec resume'; do
  help=$(codex $action --help 2>/dev/null) || reject "missing codex $action"
  if (( implement )) && [[ "$action" == exec ]]; then
    [[ "$help" == *--sandbox* && "$help" == *workspace-write* ]] ||
      reject "codex exec needs --sandbox workspace-write"
  fi
  [[ "$help" == *--json* ]] || reject "codex $action needs --json"
done
[[ "$help" == *SESSION_ID* ]] || reject "missing explicit resume support"

# Start the supervisor itself in the invoking session. Recheck ownership under
# the lock in the pane, since two callers may race after this preview.
if [[ -n "${TMUX:-}" && "${WT_CODEX_FOREGROUND:-}" != 1 ]]; then
  check_owner
  [[ -n "${TMUX_PANE:-}" ]] || reject "missing invoking pane"
  target=$(tmux display-message -p -t "$TMUX_PANE" '#{session_id}') ||
    reject "cannot resolve invoking tmux session"
  [[ "$target" =~ ^[$][0-9]+$ ]] || reject "invalid tmux session"
  launcher=$0
  [[ "$launcher" == /* ]] || launcher="$PWD/$launcher"
  launch=(--type "$type_prefix")
  if (( implement )); then launch+=(--implement); fi
  if [[ "$mode" == resume ]]; then launch+=(--resume); else launch+=(--base "$base"); fi
  env_args=(-e "CODEX_HOME=${CODEX_HOME:-$HOME/.codex}")
  for key in HOME PATH TICKETS_DIR WT_ROOTS WT_MAX_LANES WT_BATCH_PIN AGENT_TICKETS_ROOT AGENT_CONFIG_ROOT; do
    env_args+=(-e "$key=${!key-}")
  done
  pane=$(tmux new-window -d -P -F '#{pane_id}' -t "$target:" -n "$ticket" -c "$repo" \
    "${env_args[@]}" -e WT_AGENT=codex -e WT_DAG=0 -e WT_CODEX_FOREGROUND=1 -e WT_BASE= \
    -e WT_AGENT_CMD= -e WT_DRY_RUN= /bin/bash -c '
      tmux set-option -p -t "$TMUX_PANE" remain-on-exit on || exit 1
      export WT_CODEX_PANE="$TMUX_PANE"
      exec "$@"
    ' wt "$launcher" "${launch[@]}" "$ticket") || reject "cannot open tmux window"
  echo "wt: launched $ticket in tmux pane $pane"
  exit 0
fi

# Serialize admission only. No lock or polling while other turns run.
lock="$HOME/.claude/wt-codex-start"
for ((attempt=0; ; attempt++)); do
  mkdir "$lock" 2>/dev/null && break
  (( attempt < 30 )) || reject "Codex admission locked"
  sleep 0.1
done
trap 'rmdir "$lock"' EXIT
check_owner
if [[ -n "${WT_BATCH_PIN:-}" ]]; then validate_brief; fi
args=(exec)
if (( implement )); then args+=(--sandbox workspace-write); fi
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
# Vite writes temporary configs under the nearest node_modules. A local
# directory shadows the cache location without shadowing parent packages.
if (( implement )) && [[ -f package.json ]]; then
  for dir in node_modules node_modules/.vite-temp node_modules/.vite node_modules/.vitest-cache; do
    [[ ! -L "$dir" ]] || reject "refusing linked cache path: $dir"
    [[ -d "$dir" ]] || mkdir "$dir" || reject "cannot create $dir"
    [[ -w "$dir" ]] || reject "not writable: $dir"
  done
fi
if [[ -n "${WT_CODEX_PANE:-}" && "$WT_CODEX_PANE" == "${TMUX_PANE:-}" ]]; then
  tmux set-option -p -t "$WT_CODEX_PANE" @wt_codex_lane "$lane"
  printf '%s\n' "$ticket" > "$meta/tmux-window"
  printf '%s\n' "$repo" > "$meta/parent-cwd"
fi
if [[ -n "${WT_BATCH_PIN:-}" ]]; then
  validate_brief
  unset WT_BATCH_PIN
fi
source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../share/lane-state.sh" || exit 1
store=${private%/*}
codex_state() {
  owns_run || return 1
  phase=closed
  lane_record "$1" "" "$2" "${3:-}"
}
state() {
  if [[ "$1" == ACTIVE ]]; then
    lane_locked "$lane" "$store" start lane_begin "${stream##*/}" || return 1
  else
    lane_locked "$lane" "$store" "${stream##*/}" codex_state "$@" || return 1
  fi
  echo "$1"
  "$HOME/.claude/scripts/lane-paint.sh" "$lane" >/dev/null 2>&1 || true
}
stream=$(mktemp -d "$private/run.XXXXXX")
mkfifo "$stream/events"
client=""
owner=""
owns_run() {
  [[ -f "$store/wt-lifecycle" && "$(<"$store/wt-lifecycle")" == "${stream##*/}"$'\t'* && -n "$owner" && -f "$meta/agent-owner" && ! -L "$meta/agent-owner" &&
     -f "$meta/agent-pid" && ! -L "$meta/agent-pid" &&
     "$(<"$meta/agent-owner")" == "$owner" && "$(<"$meta/agent-pid")" == "$run_pid" ]]
}
stop_client() {
  owns_run && [[ "$(lane_busy_pid "$lane")" == "$client" ]] || return 1
  kill -TERM "$client" 2>/dev/null
}
cleanup_codex() {
  trap - INT TERM HUP
  if [[ -n "$client" ]]; then
    if stop_client; then
      wait "$client" 2>/dev/null || true
    elif owns_run && lane_busy_pid "$lane" >/dev/null; then
      state "WAITING:verify:Cannot confirm client exit" uncertain
      owner=""
    fi
    owns_run && state "WAITING:input:Codex interrupted" signal interrupted
  fi
  if owns_run; then rm -f "$meta/agent-pid" "$meta/agent-owner"; fi
  rm -f "$stream/events"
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
run_pid=$client
owner=$(lane_owner_record "$lane" codex "$client" "${stream##*/}")
printf '%s\n' "$owner" > "$stream/owner"
mv "$stream/owner" "$meta/agent-owner"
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
        stop_client || true
        failed=yes
      else
        if [[ -z "$session" ]]; then
          printf '%s\n' "$id" "$lane $branch $ticket" > "$private/thread"
        fi
        started=yes
      fi ;;
    command) echo "Running command" ;;
    edit) echo "Editing files" ;;
    tool) echo "Using tool" ;;
    WT_*) result=${event#WT_} ;;
    complete) complete=yes ;;
    *) failed=yes ;;
  esac
done < <(jq --unbuffered -r '
  if .type=="thread.started" then
    if (.thread_id|test("^[a-f0-9-]{36}$")) then "thread:"+.thread_id else "failed" end
  elif .type=="item.started" then
    if .item.type=="command_execution" then "command"
    elif .item.type=="file_change" then "edit"
    elif .item.type=="mcp_tool_call" then "tool"
    else empty end
  elif .type=="turn.completed" then "complete"
  elif .type=="turn.failed" or .type=="error" then "failed"
  elif .type=="item.completed" and .item.type=="agent_message" then
    (.item.text|split("\n")|map(select(length>0))|last) as $line |
    if (["WT_DONE","WT_APPROVAL","WT_REVIEW"]|index($line)) then $line else "WT_BLOCKED" end
  else empty end' < "$stream/events" 2>/dev/null || echo failed)
rc=0
wait "$client" || rc=$?
client=""
owns_run || reject "lane ownership changed"
if (( rc >= 128 )); then state "WAITING:input:Codex interrupted" signal interrupted; exit "$rc"; fi
if [[ "$rc" != 0 || "$failed" == yes || "$started" != yes || "$complete" != yes ]]; then
  state "WAITING:verify:Codex failed" error failed
  exit 1
fi
case "$result" in
  DONE) state DONE turn-completed ;;
  APPROVAL)
    state "WAITING:input:Codex approval required" approval
    echo "Inspect the request locally. After resolving it, resume from the original checkout:"
    option=""
    if (( implement )); then option=" --implement"; fi
    printf 'WT_AGENT=codex wt%s --type %q --resume %q\n' "$option" "$type_prefix" "$ticket"
    exit 2 ;;
  REVIEW) state "WAITING:review:Codex review required" review; exit 2 ;;
  *) state "WAITING:verify:Codex evidence required" blocked; exit 2 ;;
esac
