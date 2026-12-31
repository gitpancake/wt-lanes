# Offline lane comparison

Run from a trusted checkout on the same host before and after a change.
Use the same PATH, temporary path length, tool versions and load. No live
client, tracker or paid API is required. Supply the trusted companion bridge
for the cross-repository probe.

```sh
bash tests/run.sh
python3 -B tests/characterize-lanes.py "$(agent-paths config)/scripts/linear-brief.py"
python3 -B tests/lane-baseline.py --samples 10
```

The existing Codex suites exercise mixed caps, alias roots, invoking tmux
sessions, foreground admission, interrupted turns, explicit resume and
collection. Board stale-state, Pi PID, lane-run and handoff fixtures cover
active and paused state and legacy behavior. At this baseline a synthetic
Pi session is discovered for bare pi but missed for a full executable path.
Refreshing approved with identical Linear Todo content yields open. Recheck
both observations after changes without requiring the old discrepancies.

Each pair uses a fresh temporary repo and HOME. Cold is the first pass and
warm is the second with another set of ticket IDs and the same repo after
removing the four temporary worktrees. No OS caches are flushed. Each pass
previews one child, runs four independent fake turns in the foreground,
resumes one, then renders the board. Batch duration includes completion.
Quantiles use nearest rank. With ten observations p95 is the maximum.

Processes count PATH shim invocations for bash, git, python3, jq, grep,
find, sed, awk, ps, tmux, gh and codex. These are instrumented counts,
excluding absolute-path tools and shell internals. Remote counts measure
stub requests, with zero actual network calls. Bytes sum fake client stdin.
Wrappers add overhead. Compare equivalent instrumented runs only.

Initial macOS sample at 137a89d with companion configuration 97730dc

```text
operation phase n ms50 ms95 processes50 processes95 remote50 remote95 bytes50 bytes95
preview cold 10 665.2 726.8 13 13 0 0 0 0
batch cold 10 2043.5 2352.5 158 158 1 1 2008 2008
resume cold 10 239.0 296.6 23 23 0 0 502 502
board cold 10 339.9 401.9 3 3 0 0 0 0
preview warm 10 132.1 235.3 13 13 0 0 0 0
batch warm 10 1776.8 1913.8 158 158 1 1 2008 2008
resume warm 10 239.2 295.5 23 23 0 0 502 502
board warm 10 76.9 131.5 3 3 0 0 0 0
```

Compare each row separately. Investigate additional commands, calls or
prompt bytes. Repeat timing differences with larger samples on an idle
host before attributing a regression. Do not relax approval or ownership
checks to meet a latency target.
