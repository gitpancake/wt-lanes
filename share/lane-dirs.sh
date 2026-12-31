#!/usr/bin/env bash
# Source me. list_lane_folders prints every folder under the lane roots'
# .claude/worktrees/, one per line, no trailing slash, each once; list_lane_dirs
# prints only those that are git worktrees (have a .git), skipping husks. Roots are WT_ROOTS (colon-separated)
# or $HOME/Documents/code:$HOME. Each root is scanned one level deep, dot-folders
# included. tmux/agent-board.py mirrors this in collect_root_lanes; keep them equal.

list_lane_folders() {
  local roots root repo lane
  IFS=':' read -r -a roots <<< "${WT_ROOTS:-$HOME/Documents/code:$HOME}"
  for root in "${roots[@]}" "$@"; do
    [[ -n "$root" ]] || continue
    root=${root%/}
    for repo in "$root"/* "$root"/.[!.]*; do
      for lane in "$repo"/.claude/worktrees/*/; do
        [[ -d "$lane" ]] && printf '%s\n' "${lane%/}"
      done
    done
  done | awk '!seen[$0]++'
}

list_lane_dirs() {
  local lane
  list_lane_folders "$@" | while IFS= read -r lane; do
    [[ -e "$lane/.git" || -L "$lane/.git" ]] && printf '%s\n' "$lane"
  done
}
