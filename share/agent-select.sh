case "${WT_AGENT:-claude}" in
  claude|codex) ;;
  pye)
    : "${WT_AGENT_CMD:=pi --model $(printf '%q' "${WT_PI_MODEL:-fireworks/accounts/fireworks/models/glm-5p3}")}"
    ;;
  *) echo "wt: unknown WT_AGENT='$WT_AGENT' (expected claude, codex or pye)" >&2; exit 1 ;;
esac

is_claude_launcher() { [[ "${1%% *}" == *claude* ]]; }
