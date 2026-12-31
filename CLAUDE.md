# CLAUDE.md

## Project

`wt-lanes` is the parallel-lane infrastructure for Claude Code. Shell-only.
Three roles in the system:

1. **Producer** — `bin/wt` spawns a worktree + branch + tmux pane + Claude
   session, launched through `scripts/lane-run.sh`: the runner relaunches the
   agent with a /resume prompt when it exits with a `.claude/handoff-doc`
   sentinel present (capped at `WT_MAX_RESPAWNS`, default 3; cap hit →
   re-tag `WAITING:input` via lane-pause). An interactive claude never exits on its own, so
   `lane-handoff.sh` TERMs the lane's claude (pid from `agent-pid`, NEVER an
   ancestor walk — that kills the cockpit on manual runs) after a grace
   period; that exit is what unblocks the runner. Seeds
   `<wt>/.claude/agent-state` to `IDLE` and writes
   `<wt>/.claude/tmux-window` for the board to label the lane.
2. **State machine** — hooks (`hooks/agent-state-*.sh`, `hooks/precheck-stop.sh`)
   are the *only* writers of `<wt>/.claude/agent-state`. They run inside
   Claude Code, registered in the user's `~/.claude/settings.json`.
   `_state-write.sh` routes by cwd: lanes get the in-worktree files; cockpit
   sessions write only `~/.claude/wt-sessions/<pid>` so ordinary repos never
   accumulate `.claude/` state churn.
   Two more hooks ride the same install but never write state:
   `hooks/lane-ctx-nudge.sh` (PostToolUse) tells a lane to finish or hand
   off as its context passes the tiers in `~/.claude/lane.config`, and
   `hooks/lane-reaper.sh` (SessionEnd) kills build processes a dead lane
   left running. Both exit at once outside a lane worktree.
3. **Consumer** — `tmux/agent-board.py` (via the `agent-board.sh` launcher)
   and `scripts/lane-watch.sh` read the state file and render. One sanctioned
   write: the board's stale-reap resets ACTIVE/WAITING/RUNNING to IDLE when
   the recorded agent pid is dead (writer crashed without firing Stop).
   `scripts/lane-paint.sh` and `tmux/lane-menu.sh` are the *ambient* consumers:
   the painter colours each lane's tmux tab by state so a blocker is visible
   without visiting the tab, and the menu (`prefix + a`) lists every lane
   blockers-first and jumps straight to one. Both resolve lanes through
   `share/lane-windows.sh`, which owns the tab palette, the state→class
   mapping, and the pane-cwd lookup from tmux window to worktree.

## Invariants

1. **The state file is the contract.** Every reader assumes it follows the
   vocab in `share/agent-state-vocab.md`. New states require updates in
   vocab + every reader.
2. **State writers.** For explicitly selected Codex lanes, the foreground
   supervisor in `scripts/lane-codex.sh` writes ACTIVE, tagged WAITING and
   DONE and repaints the lane. Claude and Pye use hooks. Exceptions are the lane's deliberate
   final tool calls — `lane-pause.sh` (WAITING), `lane-done.sh` (DONE),
   `lane-handoff.sh` (HANDOFF:<doc>) — and the Stop-chain hooks preserve
   those states instead of clobbering them to IDLE/precheck verdicts.
   The ACTIVE hooks write unconditionally, so agent-state is display-only
   for handoffs: the respawn contract is `<wt>/.claude/handoff-doc`,
   written only by lane-handoff.sh, consumed (deleted) only by lane-run.sh,
   cleared by lane-done/lane-pause so a deliberate final call wins. Hooks
   must never touch it — that immunity to hook races is its entire point.
3. **Bins resolve scripts/hooks via absolute paths** to `~/.claude/scripts`
   and `~/.claude/hooks`. install.sh symlinks files there. Do not
   `dirname $0`-relative — bins are symlinked onto PATH and would lose
   their repo location.
4. **Bash for glue, python for the board.** Spawner, gc, hooks, and lane
   scripts stay bash 3.2-compatible (scriptable in any tmux pane, no
   startup cost on hooks). The agent-board is python (`tmux/agent-board.py`)
   — it outgrew bash (assoc-array workarounds, awk scans per lane per tick;
   the port renders ~27x faster). Don't add python to the hooks.
5. **Cockpit is a structural concept.** The agent-board has a LANES
   section (worktree-backed) and a COCKPIT section (live Claude sessions
   outside worktrees). The two are distinct rendering paths — don't merge.

6. **Painting is a side effect, never a state write.** Every writer calls
   into `lane_paint_one` (hooks, sourced — no extra process per tool call) or
   `scripts/lane-paint.sh` (detached writers). None of them may touch
   agent-state; the painter only sets tmux styles and its own
   `<wt>/.claude/tmux-paint` cache. That cache holds what the tab is currently
   *showing*, which is not the same as the lane's state: switching to a tab
   writes `ack:<class>`, so a flag you have already looked at stays clear until
   the lane's state genuinely moves on. Adding a state to the vocab means
   giving it a class in `lane_class`, or it silently classifies as idle.

## Coupling boundaries

- **Tickets:** soft. `wt <slug>` resolves against `$TICKETS_DIR` if set,
  otherwise expects `--branch`. No hard dep on tix.
- **Slash commands / subagents / skills:** none. Those belong in a separate
  doctrine repo.
- **`WT_TICKET_SYNC`:** the one optional callback. Lets users plug in
  `tix-sync` or any other slug-aware status reconciler.

## Reserved tmux window names

`agent-board.sh` ignores these when walking pid → window for lane labels,
because lanes routinely run inside them:

- `cockpit` (the user's primary tmux window)
- `agent-board` (the board pane itself)
- `agents` (legacy)

Lane labels use `<wt>/.claude/tmux-window` (written by wt at spawn) as the
authoritative source. The pid → window walk is a fallback.

## Install / runtime layout

| Repo path | Installed at |
|---|---|
| `bin/*` | `~/.local/bin/` |
| `scripts/*` | `~/.claude/scripts/` |
| `hooks/*` | `~/.claude/hooks/` |
| `share/agent-state-vocab.md` | `~/.claude/agent-state-vocab.md` |
| `share/state-codes.sh` | `~/.claude/state-codes.sh` |
| `tmux/agent-board.sh` | `~/.tmux/agent-board.sh` |

All symlinks. Edits in the clone land immediately. `agent-board.py` is not
linked — the `.sh` launcher resolves it next to its own symlink target.
Runtime state the hooks own: `~/.claude/wt-sessions/<pid>` (cockpit per-pid
states, pruned on write).

## Editing rules

- Run `tests/run.sh` after touching `bin/`, `scripts/` or `hooks/` — plain bash + git,
  no test deps.
- `bin/wt` is the spawn contract. Adding flags is fine; changing existing
  flag semantics is breaking.
- `tmux/agent-board.py` runs every 2s inside `watch` (launched through
  `agent-board.sh`). Keep render fast — any per-lane data must cache via
  mtime+size keyed files (see `<wt>/.claude/ctx-cache`).
- Hooks run on every Claude tool call. Keep them <10ms. If you need
  network or heavy IO, fork.
- `_state-write.sh` walks the process tree to find the Claude pid and
  writes it to `<wt>/.claude/agent-pid`. The board uses agent-pid to
  detect orphans. Don't change the walk depth without auditing the board.

## CI and releases

- CI is `.github/workflows/ci.yml`, on a macOS runner. `verify` installs tmux, runs `./install.sh`, then `tests/run.sh`. The install step is needed because bins resolve scripts through `~/.claude` (invariant 3).
- Its `release` job runs on `main` after `verify` passes. It reads `VERSION` and, if no `v<version>` release exists, creates the tag and a GitHub release with generated notes. Cut a release by merging a PR that changes `VERSION`. Never push a tag by hand.
- The README opens with `docs/banner.svg`. Its version badge reads the newest GitHub release.

## Non-goals

- No Windows support.
- No GUI.
- No remote lanes — lanes are local worktrees only.
- No bundled prompt library — Claude Code prompts/agents/skills are out of
  scope. This bundle is infrastructure.
