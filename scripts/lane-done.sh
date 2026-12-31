#!/usr/bin/env bash
# Mark the lane finished: agent-state → DONE, lane's tmux window flashes then
# stays green. The lane agent runs this as its FINAL tool call, once the PR is
# open, every /code-review finding is addressed + pushed, and CI is green on the
# head sha; it refuses (exit 1, no state write) while `gh pr checks` is red,
# pending or has no PR. Safe outside tmux — the state write still happens.
#
# Window resolution: $TMUX_PANE (authoritative — the lane agent's own pane),
# falling back to the .claude/tmux-window label wt stamped at spawn.
# macOS bash 3.2 compatible.

set -u

if [[ -z "${CLAUDE_PROJECT_DIR:-}" ]]; then
  CLAUDE_PROJECT_DIR=$(git rev-parse --show-toplevel 2>/dev/null) || CLAUDE_PROJECT_DIR="$PWD"
fi
export CLAUDE_PROJECT_DIR
dir="$CLAUDE_PROJECT_DIR"

refuse() { printf 'lane-done: refusing — %s\n' "$1" >&2; exit 1; }

refuse_broken_images() {
  local body broken
  body=$(cd "$dir" && gh pr view --json body --jq .body 2>/dev/null) \
    || refuse "could not read the PR body to check its images"
  broken=$(printf '%s\n' "$body" \
    | awk '/^[[:space:]]*(```|~~~)/ { fenced = !fenced; next } !fenced' \
    | sed -E 's/`[^`]*`//g' \
    | tr '\n' ' ' \
    | sed -E 's/<!--([^-]|-[^-]|--[^>])*-->//g' \
    | grep -oiE '!\[[^]]*\]\(<?[^)[:space:]>]+|<img[^>]*[[:space:]]src=["'"'"']?[^"'"'"'[:space:]>]+' \
    | sed -E 's/^!\[[^]]*\]\(<?//; s/^<img[^>]*src=["'"'"']?//I' \
    | grep -viE '^(https?:)?//|^data:' || true)
  [[ -z "$broken" ]] || refuse "the PR body has images that will not load; use an https URL or an upload that gh pr edit --attach rewired:
$broken"
}

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../share/lane-state.sh" || exit 1
store=$(lane_state_dir "$dir") || exit 1
delivery=unknown
evidence=-
head_sha=$(git -C "$dir" rev-parse --verify HEAD 2>/dev/null || true)
command -v gh >/dev/null 2>&1 || refuse "gh is required to verify the PR head, and it is not on PATH"

origin_url=$(git -C "$dir" remote get-url origin 2>/dev/null || true)
if [[ -n "$origin_url" && "$origin_url" != *github.com* ]]; then
  [[ -z "$(git -C "$dir" status --porcelain --untracked-files=no 2>/dev/null)" ]] \
    || refuse "the working tree has uncommitted changes"
  upstream=$(git -C "$dir" rev-parse --abbrev-ref '@{u}' 2>/dev/null) \
    || refuse "the branch has no upstream; push it first"
  [[ "$(git -C "$dir" rev-parse HEAD)" == "$(git -C "$dir" rev-parse "$upstream")" ]] \
    || refuse "HEAD is not pushed to $upstream"
  delivery=pushed
  evidence=$head_sha
  printf 'lane-done: skipped the PR checks because there is no GitHub remote; the branch is pushed and the tree is clean\n'
else
  checks=$(cd "$dir" && gh pr checks 2>&1)
  checks_rc=$?
  if [[ $checks_rc -ne 0 && "$checks" != *"no checks reported"* ]]; then
    refuse "the PR head has a failed or pending check (or no PR):
$checks"
  fi
  refuse_broken_images
  # Check the PR identity separately. A green result can belong to another head.
  pr=$(cd "$dir" && gh pr view --json headRefOid,state --jq '[.headRefOid,.state] | @tsv' 2>/dev/null) || pr=""
  if [[ -n "$head_sha" ]]; then
    case "$pr" in
      "$head_sha"$'\t'MERGED) delivery=merged; evidence=$head_sha ;;
      "$head_sha"$'\t'OPEN) delivery=pushed; evidence=$head_sha ;;
    esac
  fi
fi

mkdir -p "$dir/.claude"
lane_locked "$dir" "$store" "${WT_RUN_ID:--}" lane_finish DONE "$delivery" "$evidence" \
  || refuse "run changed or state unavailable"

# Pre-ship review telemetry: the protocol caps reviewer rounds at 3. Surface a
# breach where the cockpit reads it (stdout + a sidecar /worker-status picks up).
if [[ -f "$dir/.claude/preship-rounds" ]]; then
  rounds=$(head -n1 "$dir/.claude/preship-rounds" | tr -dc '0-9')
  if [[ -n "$rounds" && "$rounds" -gt 3 ]]; then
    printf 'WARN: pre-ship review ran %s rounds (cap 3) — protocol breach, see lane-protocol §Pre-ship\n' "$rounds"
    printf '%s\n' "$rounds" > "$dir/.claude/preship-rounds.breach"
  fi
fi

# Shared palette, so the steady green a finished lane keeps is the same green
# `lane-paint.sh --all` would repaint it. Guarded — an older install without
# lane-windows.sh must still mark the lane DONE.
green='fg=#1d2021,bg=#a9b665,bold'
if [[ -f "$HOME/.claude/lane-windows.sh" ]]; then
  source "$HOME/.claude/lane-windows.sh"
  green=$(lane_class_style done)
  printf 'done\n' > "$dir/.claude/tmux-paint" 2>/dev/null || true
fi

[[ -z "${TMUX:-}" ]] && exit 0

win=""
if [[ -n "${TMUX_PANE:-}" ]]; then
  win=$(tmux display-message -t "$TMUX_PANE" -p '#{window_id}' 2>/dev/null || true)
fi
if [[ -z "$win" && -f "$dir/.claude/tmux-window" ]]; then
  label=$(head -n1 "$dir/.claude/tmux-window")
  win=$(tmux list-windows -a -F '#{window_id} #{window_name}' 2>/dev/null \
    | awk -v l="$label" '$2 == l { print $1; exit }')
fi
[[ -z "$win" ]] && exit 0

(
  i=0
  while [[ $i -lt 6 ]]; do
    tmux set-option -w -t "$win" window-status-style "$green" 2>/dev/null
    sleep 0.35
    tmux set-option -w -t "$win" -u window-status-style 2>/dev/null
    sleep 0.35
    i=$((i + 1))
  done
  tmux set-option -w -t "$win" window-status-style "$green" 2>/dev/null
) </dev/null >/dev/null 2>&1 &
disown 2>/dev/null || true

printf '\a'
exit 0
