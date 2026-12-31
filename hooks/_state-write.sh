#!/usr/bin/env bash
# Shared helper: source-and-call from every state-writing hook.
#
# Routing by cwd:
#   Lane (under .claude/worktrees/): writes <lane>/.claude/agent-state,
#   refreshes <lane>/.claude/agent-pid with the parent Claude pid (the board
#   uses it to detect orphans), and a per-pid state in <lane>/.claude/sessions/.
#
#   Cockpit (anywhere else): the repo is left untouched — the per-pid state
#   goes to ~/.claude/wt-sessions/<pid>, where the board's COCKPIT section
#   reads it. Stops every Claude session from churning .claude/agent-state +
#   sessions/ files into every repo you work in.
#
# All writes are atomic (tmp + mv): state files have multiple writers (hooks,
# precheck worker, lane-done, the stale sweep) and readers tail them on
# a 2s tick.
#
# Usage in a hook:
#   source "$HOME/.claude/hooks/_state-write.sh"
#   write_state "ACTIVE:Bash"

if [[ -f "$HOME/.claude/lane-dirs.sh" ]]; then
  source "$HOME/.claude/lane-dirs.sh"
fi

WT_SESSIONS_DIR="$HOME/.claude/wt-sessions"

# Tab painting rides along with the write so a lane's tmux tab turns red the
# moment it blocks on you. Sourced, not spawned: an unchanged state class
# returns before tmux is forked, so the per-tool-call path stays fork-free.
# Guarded — an older install without lane-windows.sh must still write state.
if [[ -f "$HOME/.claude/lane-windows.sh" ]]; then
  source "$HOME/.claude/lane-windows.sh"
fi

_atomic_write() {
  local path=$1 content=$2 tmp="$1.tmp.$$"
  printf '%s\n' "$content" > "$tmp" 2>/dev/null || { rm -f "$tmp"; return 1; }
  mv -f "$tmp" "$path" 2>/dev/null || rm -f "$tmp"
}

# Walk up to find the parent agent process (claude or pi). Hook script's $$ is bash; one or
# two parents up is the agent. Cap depth so we don't loop forever on weird trees.
_find_agent_pid() {
  local pid=$$ comm i
  for i in 1 2 3 4 5; do
    pid=$(ps -o ppid= -p "$pid" 2>/dev/null | tr -d ' ')
    [[ -z "$pid" || "$pid" == "1" ]] && return 1
    comm=$(ps -o comm= -p "$pid" 2>/dev/null)
    case "${comm##*/}" in
      *claude*|pi) printf '%s %s' "$pid" "${comm##*/}"; return 0 ;;
    esac
  done
  return 1
}

# Drop central state files whose pid is gone (session over, crash, kill).
_prune_dead_sessions() {
  local f pid
  for f in "$WT_SESSIONS_DIR"/*; do
    [[ -f "$f" ]] || continue
    pid=$(basename "$f")
    [[ "$pid" == *[!0-9]* ]] && continue
    kill -0 "$pid" 2>/dev/null || rm -f "$f"
  done
}

_lane_hook_owner() {
  if [[ -n "$claude_pid" ]]; then
    if declare -F lane_owner_record >/dev/null; then
      adapter=$(lane_adapter "${agent#* }") || return 1
      record=$(lane_owner_record "$dir" "$adapter" "$claude_pid" "${WT_RUN_ID:-}") || return 1
      _atomic_write "$dir/.claude/agent-owner" "$record"
    fi
    _atomic_write "$dir/.claude/agent-pid" "$claude_pid"
    mkdir -p "$dir/.claude/sessions"
    _atomic_write "$dir/.claude/sessions/$claude_pid" "$state"
  fi
}

_lane_hook_write() {
  lane_record "$state" && _lane_hook_owner
}

write_state() {
  local state=$1
  local dir="${CLAUDE_PROJECT_DIR:-$PWD}"
  [[ -z "$dir" ]] && return 0

  # Lane fast path: an unchanged state re-written within 30s is a no-op for
  # every consumer (board reads content, staleness is judged in days), but the
  # full write path costs a pid walk (up to 5 `ps` forks) per tool call —
  # thousands of forks per lane session on Bash-heavy work. Skip it; the next
  # state CHANGE, or 30s of same-state heartbeat, still writes through.
  if declare -F lane_mtime >/dev/null && [[ "$dir" == */.claude/worktrees/* && "$(head -n1 "$dir/.claude/agent-state" 2>/dev/null)" == "$state" ]]; then
    local state_mtime
    state_mtime=$(lane_mtime "$dir/.claude/agent-state")
    (( $(date +%s) - state_mtime < 30 )) && return 0
  fi

  local claude_pid agent adapter record
  agent=$(_find_agent_pid) || agent=""
  claude_pid=${agent%% *}

  if [[ "$dir" == */.claude/worktrees/* ]]; then
    [[ ! -e "$dir/.claude/codex-lane" ]] || return 0
    mkdir -p "$dir/.claude"
    if [[ -n "${WT_RUN_ID:-}" ]]; then
      [[ -n "${WT_STATE_DIR:-}" ]] || return 1
      source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../share/lane-state.sh" || return 1
      lane_locked "$dir" "$WT_STATE_DIR" "$WT_RUN_ID" _lane_hook_write || return 1
    else
      _atomic_write "$dir/.claude/agent-state" "$state"
      _lane_hook_owner || return 1
    fi
    type lane_paint_one >/dev/null 2>&1 && lane_paint_one "$dir"
    return 0
  fi

  [[ -n "$claude_pid" ]] || return 0
  mkdir -p "$WT_SESSIONS_DIR"
  _atomic_write "$WT_SESSIONS_DIR/$claude_pid" "$state"
  _prune_dead_sessions
  return 0
}
