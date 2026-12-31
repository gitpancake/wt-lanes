# Bash 3.2. The per-worktree Git directory keeps lifecycle data out of
# commits and GC's worktree inventory. TSV, no prompts or free-form detail:
# run id, execution, pause code, delivery, evidence, writer status.
# agent-state is the legacy projection. Serialize both renames and any
# associated sentinel changes. Never steal a lock from an unknown writer.
lane_state_dir() {
  local root=$1
  if [[ -e "$root/.git" ]]; then
    git -C "$root" rev-parse --absolute-git-dir
  else
    # Standalone lanes without a Git checkout.
    printf '%s\n' "$root/.claude"
  fi
}

lane_snapshot() {
  local file="$1/wt-lifecycle"
  [[ ! -L "$file" ]] || return 1
  if [[ -e "$file" ]]; then
    [[ -f "$file" ]] || return 1
    cat "$file"
  else
    printf '%s\n' '-'
  fi
}

lane_locked() (
  local root=$1 store=$2 expected=$3 meta="$1/.claude" current
  local run=- execution=idle reason=- delivery=unknown evidence=- phase=open
  shift 3
  [[ ! -L "$meta" && ! -L "$meta/agent-state" && -d "$store" ]] || exit 1
  mkdir "$store/wt-lifecycle.lock" || exit 1
  trap 'rmdir "$store/wt-lifecycle.lock"' EXIT
  # An interrupted supervisor is already inside an EXIT trap. Bash 3.2
  # can skip a nested EXIT trap, so explicitly release on every normal return.
  local result=0
  lane_apply_locked "$@" || result=$?
  trap - EXIT
  rmdir "$store/wt-lifecycle.lock" || exit 1
  exit "$result"
)

lane_apply_locked() {
  if [[ -e "$store/wt-lifecycle" || -L "$store/wt-lifecycle" ]]; then
    [[ -f "$store/wt-lifecycle" && ! -L "$store/wt-lifecycle" ]] || return 1
    current=$(<"$store/wt-lifecycle")
    IFS=$'\t' read -r run execution reason delivery evidence phase < "$store/wt-lifecycle" || return 1
    [[ -n "$run" && -n "$phase" && "$current" != *$'\n'* ]] || return 1
  else
    current=-
  fi
  case "$expected" in
    start) ;;
    snapshot:*) [[ "$current" == "${expected#snapshot:}" ]] || return 1 ;;
    *) [[ "$run" == "$expected" && "$phase" == open ]] || return 1 ;;
  esac
  "$@"
}

lane_replace() {
  local tmp="$1.tmp.$$"
  (set -C; printf '%s\n' "$2" > "$tmp") || return 1
  mv -f "$tmp" "$1"
}

# Called inside lane_locked. A turn result alone never proves publication.
lane_record() {
  local state=$1 line
  reason=-
  case "$state" in
    WAITING*) execution=paused
      reason=${state#WAITING:}
      reason=${reason%%:*}
      [[ "$reason" =~ ^[a-z-]+$ ]] || reason=input ;;
    ACTIVE*|RUNNING*) execution=running ;;
    DONE*) execution=done ;;
    HANDOFF*) execution=handoff ;;
    FAILED*) execution=failed ;;
    *) execution=idle ;;
  esac
  [[ -z "${2:-}" ]] || delivery=$2
  [[ -z "${3:-}" ]] || evidence=$3
  [[ -z "${4:-}" ]] || execution=$4
  printf -v line '%s\t%s\t%s\t%s\t%s\t%s' "$run" "$execution" "$reason" "$delivery" "$evidence" "$phase"
  lane_replace "$store/wt-lifecycle" "$line" || return 1
  lane_replace "$meta/agent-state" "$state"
}

lane_begin() {
  run=$1
  phase=open
  delivery=unknown
  evidence=-
  lane_record ACTIVE
}

lane_finish() {
  lane_record "$@" && rm -f "$meta/handoff-doc"
}
