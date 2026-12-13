#!/usr/bin/env bash
# Run the whole wt-lanes test suite. Exit non-zero if any file fails
# or if any test wrote to the real log folder.
set -u

dir=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
real_log_dir="$HOME/.claude/logs"

log_fingerprint() {
  [[ -d "$real_log_dir" ]] || return 0
  find "$real_log_dir" -type f -exec wc -c {} + 2>/dev/null | sort
}

before=$(log_fingerprint)
rc=0
for t in "$dir"/test-*.sh; do
  printf '\n== %s ==\n' "$(basename "$t")"
  bash "$t" || rc=1
done

if [[ "$(log_fingerprint)" != "$before" ]]; then
  printf '\nFAIL tests wrote to the real log folder %s\n' "$real_log_dir"
  rc=1
fi
exit $rc
