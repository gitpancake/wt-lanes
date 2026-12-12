#!/usr/bin/env bash
# lane-sweeper --match: one-shot build/test runs are candidates; dev servers
# and watch modes never are.
source "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

SWEEPER="$REPO_DIR/bin/lane-sweeper"

is_candidate() {  # <cmdline> -> rc 0 candidate, 1 spared
  bash "$SWEEPER" --match "$1" >/dev/null 2>&1
}

assert_candidate() {
  is_candidate "$1"; assert_rc "candidate: $1" $? 0
}

assert_spared() {
  is_candidate "$1"; assert_rc "spared: $1" $? 1
}

assert_candidate 'node /repo/node_modules/.bin/vitest run'
assert_candidate 'node /repo/node_modules/typescript/bin/tsc --noEmit'
assert_candidate 'node /repo/node_modules/.bin/next build'
assert_candidate 'node /repo/node_modules/.bin/jest --ci'
assert_candidate 'esbuild --bundle src/index.ts'
assert_candidate 'node /repo/node_modules/.bin/webpack --mode production'
assert_candidate 'bun test tests/foo.test.ts'

assert_spared 'node_modules/esbuild/bin/esbuild --service=0.19.0 --ping'
assert_spared 'node /repo/node_modules/.bin/webpack serve'
assert_spared 'node /repo/node_modules/.bin/webpack-dev-server'
assert_spared 'node /repo/node_modules/.bin/webpack --watch'
assert_spared 'node /repo/node_modules/.bin/vite'
assert_spared 'node /repo/node_modules/.bin/vite --port 3000'
assert_spared 'node /repo/node_modules/vite/bin/vite.js dev'
assert_spared 'node /repo/node_modules/.bin/vitest --watch'
assert_spared 'node /repo/node_modules/.bin/vitest watch'
assert_spared 'node /repo/node_modules/.bin/jest --watch'
assert_spared 'node /repo/node_modules/.bin/jest --watchAll'
assert_spared 'node /repo/node_modules/.bin/next dev'
assert_spared 'claude --dangerously-skip-permissions vitest run'

finish
