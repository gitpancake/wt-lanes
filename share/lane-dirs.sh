#!/usr/bin/env bash
# Source me. list_lane_dirs prints every lane folder under the lane roots, one
# per line, no trailing slash, each once. Roots are WT_ROOTS (colon-separated)
# or $HOME/Documents/code:$HOME. Each root is scanned one level deep, dot-folders
# included. tmux/agent-board.py mirrors this in collect_root_lanes; keep them equal.

list_lane_dirs() {
  local roots root repo lane
  IFS=':' read -r -a roots <<< "${WT_ROOTS:-$HOME/Documents/code:$HOME}"
  for root in "${roots[@]}"; do
    [[ -n "$root" ]] || continue
    root=${root%/}
    for repo in "$root"/* "$root"/.[!.]*; do
      for lane in "$repo"/.claude/worktrees/*/; do
        [[ -d "$lane" ]] && printf '%s\n' "${lane%/}"
      done
    done
  done | awk '!seen[$0]++'
}
