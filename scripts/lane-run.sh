#!/usr/bin/env bash
# Lane runner: keeps "the next session /resumes the handoff doc" honest.
#
# wt launches every lane through this wrapper instead of the raw agent
# command. When the agent process exits, the runner checks the lane's
# handoff sentinel (.claude/handoff-doc, written by lane-handoff.sh as the
# agent's final tool call) → consume it and respawn a fresh agent session
# prompted to /resume the doc; no sentinel (DONE, WAITING:*, quit, crash) →
# exit and let the tmux window close as before. Without this, the ctx-cap
# doctrine's "next lane session resumes" was fiction — a lane that handed
# off mid-brief just died silently.
#
# Why a sentinel and not agent-state: the state file has five writers, and
# the ACTIVE hooks write unconditionally. A hook still in flight when
# lane-handoff's delayed kill landed could clobber HANDOFF between the
# watcher's re-assert and this loop's read — the runner then exited instead
# of respawning and the tmux window vanished mid-handoff. The sentinel has
# exactly one writer (lane-handoff.sh) and one consumer (this loop), so kill
# timing can't race it. agent-state still carries HANDOFF for the board.
#
# Exit trigger: an interactive claude session never exits when its turn ends
# (it idles at the REPL prompt), so lane-handoff.sh kills the session after a
# grace period — that's what makes this loop's eval return on the handoff
# path. DONE/WAITING lanes keep their session alive; the window stays
# interactive until the human closes it.
#
# Usage: lane-run.sh <worktree> <agent_cmd> <initial_prompt> [resume_template]
#   agent_cmd:       shell string (may carry args, e.g. WT_AGENT_CMD='pi ...')
#   resume_template: prompt for respawned sessions; {DOC} {N} {MAX} are
#                    substituted. Empty → never respawn (Pi lanes).
#
# Respawn cap: WT_MAX_RESPAWNS (default 3). Hitting it re-tags the lane
# WAITING:input via lane-pause.sh so the board flags it red for a human.
# macOS bash 3.2 compatible.

set -u

if (( $# < 3 )); then
  printf 'usage: lane-run.sh <worktree> <agent_cmd> <initial_prompt> [resume_template]\n' >&2
  exit 2
fi

wt_path=$1
agent_cmd=$2
prompt=$3
resume_template=${4:-}
max_respawns=${WT_MAX_RESPAWNS:-3}
doc_file="$wt_path/.claude/handoff-doc"

cd "$wt_path" || exit 1

# Lanes that ship cleanly keep forgetting lane-done.sh as their final tool
# call, so the session ends IDLE and a finished lane is indistinguishable from
# a crashed one (three lanes in a row did this on 2026-08-23). On exit with
# no handoff pending and no WAITING tag: if the lane's PR is merged, or an open
# PR's local HEAD sha has every check green, stamp DONE for it. Network or
# gh failure → leave the state alone; this only upgrades certainty, never
# invents it.
finalize_if_shipped() {
  local state branch merged_heads sha repo checks
  state=$(head -n1 "$wt_path/.claude/agent-state" 2>/dev/null || true)
  case "$state" in DONE*|WAITING*|HANDOFF*) return 0 ;; esac
  command -v gh >/dev/null 2>&1 || return 0
  branch=$(git -C "$wt_path" branch --show-current 2>/dev/null)
  [[ -n "$branch" ]] || return 0

  sha=$(git -C "$wt_path" rev-parse HEAD 2>/dev/null)
  [[ -n "$sha" ]] || return 0
  merged_heads=$(gh pr list --head "$branch" --state merged --json headRefOid --jq '.[].headRefOid' 2>/dev/null)
  if printf '%s\n' "$merged_heads" | grep -qx "$sha"; then
    "$HOME/.claude/scripts/lane-done.sh"
    return 0
  fi

  [[ "$(gh pr list --head "$branch" --state open --json number --jq 'length' 2>/dev/null)" -ge 1 ]] || return 0
  repo=$(gh repo view --json nameWithOwner --jq '.nameWithOwner' 2>/dev/null)
  [[ -n "$repo" ]] || return 0
  # At least one check-run ran, every one has completed, and all succeeded.
  checks=$(gh api "repos/$repo/commits/$sha/check-runs" \
    --jq '.check_runs as $all
          | if ($all | length) == 0 then "none"
            elif ($all | map(select(.status != "completed")) | length) > 0 then "pending"
            elif ($all | map(select(.conclusion != "success" and .conclusion != "neutral" and .conclusion != "skipped")) | length) == 0 then "green"
            else "red" end' 2>/dev/null)
  [[ "$checks" == "green" ]] && "$HOME/.claude/scripts/lane-done.sh"
  return 0
}

respawns=0
while :; do
  if [[ -n "$prompt" ]]; then
    eval "$agent_cmd $(printf '%q' "$prompt")"
  else
    eval "$agent_cmd"
  fi

  doc=$(head -n1 "$doc_file" 2>/dev/null || true)
  if [[ -z "$doc" ]]; then
    finalize_if_shipped
    exit 0
  fi
  [[ -n "$resume_template" ]] || exit 0

  rm -f "$doc_file"
  # A respawn is a FRESH session. An outage revive launches this runner with
  # `--resume <id>`; replaying that verbatim reopened the same session on every
  # handoff (2026-10-15: one lane ran to 760K ctx across three "handoffs").
  agent_cmd=$(printf '%s' "$agent_cmd" | sed -E 's/[[:space:]]+(--resume|-r)[[:space:]]+[^[:space:]]+//g; s/[[:space:]]+--continue([[:space:]]|$)/\1/g')
  if (( respawns >= max_respawns )); then
    printf '%s\n' "$doc" > "$wt_path/.claude/respawn-cap-doc"
    "$HOME/.claude/scripts/lane-pause.sh" input \
      "handoff respawn cap ($max_respawns) hit — /resume manually: $doc"
    exit 0
  fi

  respawns=$((respawns + 1))
  printf 'lane-run: HANDOFF detected, respawning (%d/%d) with %s\n' \
    "$respawns" "$max_respawns" "$doc"
  prompt=$resume_template
  prompt=${prompt//\{DOC\}/$doc}
  prompt=${prompt//\{N\}/$respawns}
  prompt=${prompt//\{MAX\}/$max_respawns}
done
