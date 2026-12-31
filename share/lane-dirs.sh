#!/usr/bin/env bash
# Source me. list_lane_folders prints every folder under the lane roots'
# .claude/worktrees/, one per line, no trailing slash, each once; list_lane_dirs
# prints only those that are git worktrees (have a .git), skipping husks. Roots are WT_ROOTS (colon-separated)
# or $HOME/Documents/code:$HOME. Each root is scanned one level deep, dot-folders
# included. tmux/agent-board.py mirrors this in collect_root_lanes; keep them equal.

# Populate the caller's local roots array (Bash 3.2).
lane_read_roots() {
  IFS=':' read -r -a roots <<< "${WT_ROOTS:-$HOME/Documents/code:$HOME}"
}

lane_roots() {
  local roots IFS=:
  lane_read_roots
  printf '%s\n' "${roots[*]}"
}

list_lane_folders() {
  local root repo lane roots
  lane_read_roots
  for root in "${roots[@]}" "$@"; do
    [[ -n "$root" ]] || continue
    root=${root%/}
    for repo in "$root"/* "$root"/.[!.]*; do
      for lane in "$repo"/.claude/worktrees/*/; do
        [[ -d "$lane" ]] || continue
        (CDPATH= cd -P -- "$lane" && printf '%s\t%s\n' "$PWD" "${lane%/}")
      done
    done
  done | awk -F '\t' 'NF==2 && !seen[$1]++ {print $2}'
}

list_lane_dirs() {
  local lane
  list_lane_folders "$@" | while IFS= read -r lane; do
    [[ -e "$lane/.git" || -L "$lane/.git" ]] && printf '%s\n' "$lane"
  done
}

# Process names come from comm, never argv (which can contain private IDs).
lane_adapter() {
  case "${1##*/}" in
    pi) echo pi ;;
    *claude*) echo claude ;;
    *) return 1 ;;
  esac
}

lane_valid_start() {
  [[ "$1" =~ ^[[:space:]]*[A-Za-z]{3}[[:space:]]+[A-Za-z]{3}[[:space:]]+[0-9]{1,2}[[:space:]]+[0-9:]{8}[[:space:]]+[0-9]{4}$ ]]
}

lane_start() {
  local stamp
  stamp=$(LC_ALL=C ps -o lstart= -p "$1" 2>/dev/null) || return 1
  # BSD ps pads the last column, sometimes to a different terminal width.
  stamp=${stamp%"${stamp##*[![:space:]]}"}
  lane_valid_start "$stamp" || return 1
  printf '%s' "$stamp"
}

# One local run token per process lifetime. Keep the legacy numeric pid
# contract for consumers that don't understand the companion record.
lane_owner_record() {
  local path start run
  path=$(CDPATH= cd -P -- "$1" && pwd -P) || return 1
  start=$(lane_start "$3") || start=-
  run="${4:-$3-${start// /_}}"
  printf '%s\t%s\t%s\t%s\t%s' "$run" "$2" "$3" "$start" "$path"
}

# Print a blocking pid, "unknown" for ambiguous evidence, or nothing for
# a vacant lane. Only a confirmed missing process or start mismatch proves
# a recorded process gone. Sessions can outlive the main pid sentinel.
lane_busy_pid() {
  local meta="${1%/}/.claude" file pid primary="" run adapter owner="" start path stamp error comm
  for file in "$meta" "$meta/agent-pid" "$meta/agent-owner" "$meta/sessions" "$meta/codex-lane"; do
    if [[ -L "$file" ]]; then echo unknown; return 0; fi
  done
  if [[ -e "$meta/agent-pid" ]]; then
    [[ -f "$meta/agent-pid" ]] && primary=$(<"$meta/agent-pid")
    [[ "$primary" =~ ^[1-9][0-9]{0,8}$ ]] || { echo unknown; return 0; }
  fi
  if [[ -e "$meta/agent-owner" ]]; then
    if [[ ! -f "$meta/agent-owner" ]] ||
       [[ $(<"$meta/agent-owner") == *$'\n'* ]] ||
       ! IFS=$'\t' read -r run adapter owner start path < "$meta/agent-owner" ||
       { [[ "$start" != - ]] && ! lane_valid_start "$start"; } ||
       [[ -z "$run" || ! "$owner" =~ ^[1-9][0-9]{0,8}$ || "$owner" != "$primary" ||
          ! "$adapter" =~ ^(claude|pi|codex)$ || "$path" != "$(CDPATH= cd -P -- "$1" && pwd -P)" ||
          ( "$adapter" == codex && ! -f "$meta/codex-lane" ) ||
          ( "$adapter" != codex && -e "$meta/codex-lane" ) ]]; then
      echo unknown; return 0
    fi
  fi
  for file in "$meta/agent-pid" "$meta/sessions/"*; do
    if [[ -L "$file" ]]; then echo unknown; return 0; fi
    [[ -f "$file" ]] || continue
    if [[ "$file" == "$meta/agent-pid" ]]; then
      pid=$primary
    else
      pid=${file##*/}
      [[ "$pid" != "$primary" ]] || continue
    fi
    [[ "$pid" =~ ^[1-9][0-9]{0,8}$ ]] || { echo unknown; return 0; }
    if ! error=$(LC_ALL=C kill -0 "$pid" 2>&1); then
      [[ "$error" == *"No such process"* ]] && continue
      echo unknown; return 0
    fi
    if [[ "$pid" == "$owner" ]]; then
      if [[ "$start" == - ]] || ! stamp=$(lane_start "$pid"); then echo unknown; return 0; fi
      [[ "$stamp" == "$start" ]] || continue
      # The supervised client can be a wrapper, including before exec.
      if [[ "$adapter" == codex ]]; then echo "$pid"; return 0; fi
    fi
    comm=$(ps -o comm= -p "$pid" 2>/dev/null) || comm=""
    if ! comm=$(lane_adapter "$comm") || [[ "$pid" == "$owner" && "$comm" != "$adapter" ]]; then
      echo unknown; return 0
    fi
    echo "$pid"; return 0
  done
  return 1
}
