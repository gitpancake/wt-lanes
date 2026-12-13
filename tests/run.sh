#!/usr/bin/env bash
# Run the whole wt-lanes test suite. Exit non-zero if any file fails
# or if any test wrote to the real log folder.
set -u

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
real_log_dir="$HOME/.claude/logs"
test_root_marker="wt-lanes-test."

log_sizes() {
  [[ -d "$real_log_dir" ]] || return 0
  find "$real_log_dir" -type f -exec stat -f '%z %N' {} + 2>/dev/null
}

appended_test_lines() {
  local size path
  while read -r size path; do
    tail -c +"$((size + 1))" "$path" 2>/dev/null | grep -F "$test_root_marker"
  done
}

sizes_before=$(log_sizes)
rc=0
for t in "$dir"/test-*.sh; do
  printf '\n== %s ==\n' "$(basename "$t")"
  bash "$t" || rc=1
done

stray=$(printf '%s\n' "$sizes_before" | appended_test_lines)
if [[ -n "$stray" ]]; then
  printf '\nFAIL tests wrote to the real log folder %s:\n%s\n' "$real_log_dir" "$stray"
  rc=1
fi
exit $rc
