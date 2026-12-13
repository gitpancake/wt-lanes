#!/usr/bin/env bash
rotate_log() {
  local file="$1" max="${2:-262144}" size
  [[ -f "$file" ]] || return 0
  size=$(wc -c < "$file")
  (( size > max )) || return 0
  mv -f "$file" "$file.1"
}
