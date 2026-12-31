#!/usr/bin/env bash
# lane-state-sweep — clear wedged lane state files so the board stays honest.
#
# A lane killed without its SessionEnd/Stop hooks (OOM, tmux kill, reboot)
# leaves .claude/agent-state stuck on ACTIVE/WAITING/HANDOFF forever. The
# board, worker-status, and lane-revive --capped then report blockers that
# died weeks ago (2026-08-23 audit: 426 of 686 lanes wedged, some 72d old).
#
# A lane is wedged when ALL hold:
#   - agent-state is non-terminal (not DONE)
#   - the state file hasn't been touched in N days (default 7)
#   - the recorded agent-pid is dead or absent
#   - no tmux window carries the lane's label
#
# Resolution: branch's PR merged -> DONE; anything else -> IDLE. The old
# state is logged to ~/.claude/logs/lane-state-sweep.log, never silently lost.
# tmux-paint is cleared so a repaint can't resurrect a stale flag.
#
# Usage: lane-state-sweep.sh [--days N] [--dry-run] [--no-pr]
#   --no-pr  skip the gh merged-PR lookup (fast; everything resolves to IDLE)
# macOS bash 3.2 compatible.

set -u

source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../share/lane-state.sh" || exit 1
source "$HOME/.claude/lane-windows.sh"
# Never interpret a missing owner probe in an older install as a vacant lane.
source "$HOME/.claude/lane-dirs.sh" || exit 1
if ! declare -F lane_busy_pid >/dev/null; then
  source "$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")/../share/lane-dirs.sh" || exit 1
  declare -F lane_busy_pid >/dev/null || exit 1
fi

# Recheck after the optional remote lookup, inside the writer lock.
repair_lane() {
  [[ ! -e "$meta/codex-lane" && ! -e "$meta/handoff-doc" &&
     "$(<"$state_file")" == "$state" && "$(lane_mtime "$state_file")" == "$mtime" ]] || return 1
  lane_busy_pid "$lane" >/dev/null && return 1
  phase=closed
  if [[ "$resolved" == DONE ]]; then
    [[ "$(git -C "$lane" rev-parse HEAD)" == "$lane_head" ]] || return 1
    lane_record DONE merged "$lane_head" || return 1
  else
    touch -r "$state_file" "$store/wt-lifecycle.lock/age" || return 1
    lane_record IDLE "" stale interrupted || return 1
    touch -r "$store/wt-lifecycle.lock/age" "$state_file"
    rm -f "$store/wt-lifecycle.lock/age"
  fi
  rm -f "$meta/tmux-paint"
  [[ -e "$meta/agent-owner" ]] || rm -f "$meta/agent-pid"
}

explicit_days=0
days=7
dry_run=0
check_pr=1
while (( $# )); do
  case "$1" in
    --days) explicit_days=1; days=${2:?}; shift 2 ;;
    --dry-run) dry_run=1; shift ;;
    --no-pr) check_pr=0; shift ;;
    *) printf 'usage: lane-state-sweep.sh [--days N] [--dry-run] [--no-pr]\n' >&2; exit 2 ;;
  esac
done

log_file="$HOME/.claude/logs/lane-state-sweep.log"
mkdir -p "$HOME/.claude/logs"
now=$(date +%s)
cutoff=$(( now - days * 86400 ))

open_windows=$(tmux list-windows -a -F '#{window_name}' 2>/dev/null || true)

swept=0
scanned=0
while read -r -u 3 lane; do
  state_file="$lane/.claude/agent-state"
  [[ -f "$lane/.claude/codex-lane" ]] && continue
  [[ -f "$state_file" ]] || continue
  scanned=$((scanned + 1))

  store=$(lane_state_dir "$lane") || continue
  snapshot=$(lane_snapshot "$store") || continue
  [[ ! -e "$lane/.claude/handoff-doc" ]] || continue
  state=$(head -n1 "$state_file" 2>/dev/null || true)
  case "$state" in DONE*|WAITING:?*:*|HANDOFF*|"") continue ;; esac

  mtime=$(lane_mtime "$state_file")
  # Former board repair: transient states with dead pid or >5m without one.
  # Keep the longer threshold for PR lookups and explicit --days overrides.
  recent=0
  if (( mtime > cutoff )); then
    [[ "$explicit_days" == 0 ]] || continue
    case "$state" in ACTIVE*|WAITING*|RUNNING*) ;; *) continue ;; esac
    [[ -e "$lane/.claude/agent-pid" ]] || (( now - mtime > 300 )) || continue
    recent=1
  fi

  lane_busy_pid "$lane" >/dev/null && continue

  label=$(head -n1 "$lane/.claude/tmux-window" 2>/dev/null || true)
  if [[ -n "$label" ]] && printf '%s\n' "$open_windows" | grep -qx "$label"; then
    continue
  fi

  resolved="IDLE"
  if (( check_pr && ! recent )) && command -v gh >/dev/null 2>&1; then
    branch=$(git -C "$lane" branch --show-current 2>/dev/null || true)
    if [[ -n "$branch" ]]; then
      lane_head=$(git -C "$lane" rev-parse HEAD 2>/dev/null || true)
      merged_heads=$(cd "$lane" && gh pr list --head "$branch" --state merged \
        --json headRefOid --jq '.[].headRefOid' 2>/dev/null || true)
      if [[ -n "$lane_head" ]] && printf '%s\n' "$merged_heads" | grep -qx "$lane_head"; then
        resolved="DONE"
      fi
    fi
  fi

  case "$state" in IDLE*)
    [[ "$resolved" == "IDLE" ]] && continue ;;
  esac

  age_days=$(( (now - mtime) / 86400 ))
  if (( dry_run )); then
    printf 'would sweep %-55s %-28s -> %s (%dd)\n' \
      "$(basename "$lane")" "$state" "$resolved" "$age_days"
    continue
  fi

  lane_locked "$lane" "$store" "snapshot:$snapshot" repair_lane || continue
  printf '[%s] %s: %s -> %s (%dd stale)\n' \
    "$(date '+%Y-%m-%d %H:%M:%S')" "$lane" "$state" "$resolved" "$age_days" >> "$log_file"
  printf 'swept %-55s %-28s -> %s (%dd)\n' \
    "$(basename "$lane")" "$state" "$resolved" "$age_days"
  swept=$((swept + 1))
done 3< <(list_lane_dirs)

printf 'lane-state-sweep: %d scanned, %d swept (threshold %dd)\n' "$scanned" "$swept" "$days"
