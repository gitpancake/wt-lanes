#!/usr/bin/env bash
# rotate_log <file> [max_bytes] — past max_bytes (default 262144), move <file> to <file>.1,
# replacing the previous .1. Sourced by wt-gc and lane-sweeper.

rotate_log() {
  local file="$1" max="${2:-262144}" size
  [[ -f "$file" ]] || return 0
  size=$(wc -c < "$file")
  (( size > max )) || return 0
  mv -f "$file" "$file.1"
}
