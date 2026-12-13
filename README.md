# wt-lanes

Parallel autonomous lanes for Claude Code — a worktree per ticket, a tmux
window per lane, one status board that watches them all.

```
LANES                         STATE              CTX
teams-error-mapping r✓4/7     ACTIVE:Bash        74K
oauth-rotation                IDLE                51K
webhook-replay      r✓3/3     DONE                88K
sla-tracking                  WAITING:review     32K
```

## What it is

A small bundle of bash + tmux glue (plus a python status board) that turns
Claude Code from "one terminal window" into "an arbitrary number of fire-and-forget
lanes you can see at a glance." The unit of work is a git worktree on its own
branch, driven by its own agent session, observable from a pinned status board.

If you are setting this up for the first time, four words carry most of this
page:

- A **ticket** (or **brief**) is a text file that describes one piece of work
  and what done looks like.
- A **worktree** is a second copy of your repository on its own branch. It is a
  git feature, and it lets several agents work at once without touching each
  other's files.
- **tmux** is a program that keeps several terminal windows open inside one
  terminal and lets you switch between them.
- A **lane** is one agent working on one ticket in its own worktree and its own
  tmux window.

The pieces:

| Piece | Role |
|---|---|
| `wt <slug>` | Spawner. Creates a worktree, a branch, an agent-state file, and a tmux window/pane running `claude` (or whatever `WT_CLAUDE` / `WT_AGENT_CMD` names). The lane is fire-and-forget from there. |
| `wt-gc` | Reaper. Cleans up lanes whose worktree is gone or whose agent pid is dead. |
| `agent-board` | The status board. Reads every lane's `agent-state` file, renders one row per lane, color-coded. Pin it in a tmux pane. |
| `lane-watch` | Per-lane monitor pane. Renders one lane's state + git status. Attached automatically by `wt`. |
| `lane-paint` | Tab painter. Colours each lane's tmux tab by state, so a lane that is blocked on you is visible from any window without opening anything. |
| `lane-menu` | Jump menu (`prefix + a`). Every live lane, sorted blockers-first, with the reason it stopped; pick one to jump straight to it. `prefix + b` goes to the next blocked lane. |
| `lane-pause` | Manual state writer. Call from inside a lane to record why you've paused (`review`, `ambiguity`, `creds`, etc.). |
| Hooks | `agent-state-active`, `agent-state-idle`, `agent-state-waiting`, `precheck-stop` — Claude Code hooks that keep the state file in sync with what the agent is actually doing. |
| Lane session hooks | `lane-ctx-nudge` tells a lane to wrap up and hand off as its context grows. `lane-reaper` kills build processes a dead lane left running. Both do nothing outside a lane. |

## Install

```bash
git clone https://github.com/gitpancake/wt-lanes ~/.wt-lanes
~/.wt-lanes/install.sh
```

Then complete two one-time steps the installer prints:

1. Merge the hook registration block into `~/.claude/settings.json`.
2. Add the tmux keybinding for the agent-board pane.

Uninstall: `~/.wt-lanes/uninstall.sh`.

### Dependencies

Required: `bash`, `git`, `tmux`, and an agent CLI — [Claude Code](https://claude.com/claude-code) by default.
Optional: `jq`, `gh`, `terminal-notifier` (macOS) / `notify-send` (linux).

## Quickstart

```bash
wt my-feature                          # spawn a lane on a fresh branch
wt --branch existing-pr-branch         # spawn a lane on an existing branch
wt --dag epic-slug                     # spawn ready-set lanes from a plan DAG (dormant; needs ~/.claude/plans/<TICKET>.md)
wt-gc                                  # reap dead lanes
```

Open the status board:

```bash
# prefix + A  (after install.sh's tmux binding)
# or one-shot:
~/.tmux/agent-board.sh
```

Or skip the board entirely. Lane tabs carry their own state, so you never have
to walk `prefix + <number>` through them to find out who needs you:

| Tab colour | Meaning |
|---|---|
| red | Blocked on you — `ambiguity`, `creds`, `input`, `test-loop`, `merge-conflict`, `scope`, `verify`, or a failed precheck |
| yellow | Blocked on something external (`external`), or handed off mid-respawn |
| blue | Expected pause — waiting on PR review |
| green | Done |
| default | Working, or idle |

```bash
# prefix + a   the jump menu: every lane, blockers first, with why it stopped
# prefix + b   jump to the next blocked lane
```

Switching to a lane's tab acknowledges it and the colour clears, so a tab you
have already dealt with is not still lit on the way out. It lights again when
that lane blocks on something new.

## The state machine

Every lane writes to `<worktree>/.claude/agent-state` via the registered hooks:

| State | Written by | Meaning |
|---|---|---|
| `IDLE` | `agent-state-idle` (Stop) | Lane is between tool calls — at a chat prompt or done. |
| `ACTIVE:<tool>` | `agent-state-active` (PreToolUse) | Lane is mid-tool-use. The tool name lands in the suffix. |
| `WAITING:<code>:<detail>` | `agent-state-waiting` (Notification) and `lane-pause <code> <detail>` (manual) | Lane needs attention. See `share/agent-state-vocab.md` for the code vocabulary. |
| `RUNNING:precheck` / `DONE` / `FAILED:<step>` | `precheck-stop` | Lane just stopped — the precheck contract is running (typecheck, tests, etc.). |
| `HANDOFF:<doc-path>` | `lane-handoff.sh` (lane's final tool call after `/handoff`) | Context forced a session swap mid-brief. The script also TERMs the lane's claude (pid from `agent-pid`, ~20s grace — an interactive session never exits by itself) so `lane-run.sh` unblocks, reads the state, and respawns a fresh session that `/resume`s the doc; persists only if the respawn cap is hit. |

The board reads each lane's state file every 2 seconds and renders accordingly.
Red = needs attention, yellow = external dep, green = active or done.

## Configuration

| Env | Default | Purpose |
|---|---|---|
| `WT_ROOTS` | `~/Documents/code:~` | Colon-separated roots agent-board, wt-gc and the lane cap scan for worktrees, one level deep, dot-folder repos (`~/.pye`) included. |
| `WT_LAYOUT` | `window` | `pane`, `window`, or `session` — how the lane attaches to tmux. |
| `WT_CLAUDE` | `claude` | The Claude launcher a lane runs. Point it at a wrapper script to give lanes their own settings. |
| `WT_AGENT` | `claude` | `pye` runs the lane in Pye: `pi --model $WT_PI_MODEL`. |
| `WT_PI_MODEL` | `fireworks/accounts/fireworks/models/glm-5p3` | Model for `WT_AGENT=pye`. |
| `WT_AGENT_CMD` | (unset) | Full launch command override; wins over `WT_AGENT` and `WT_CLAUDE`. Use it to run another agent CLI, e.g. `WT_AGENT_CMD='pi ...'`. |
| `WT_MAX_LANES` | `10` | Refuse to spawn past this many running lanes (worktrees under `WT_ROOTS` with a live claude `agent-pid`). `0` disables the cap. |
| `WT_MAX_RESPAWNS` | `3` | How many times a lane is restarted after a context handoff before it is left for you. |
| `WT_NO_WATCH` | (unset) | Set to `1` to skip the auto-attached monitor pane. |
| `WT_TMUX_SESSION` | `wt` | When run outside tmux, which session to target. |
| `WT_TICKET_SYNC` | (unset) | Optional executable invoked with the slug on lane spawn. Pair with [tix](https://github.com/gitpancake/tix). |
| `TICKETS_DIR` | `~/.claude/tickets` | Where `wt <slug>` resolves slugs to brief files. Optional — `wt --branch` works without tickets. |

The context nudge reads its thresholds from `~/.claude/lane.config`, a shell file. Without it the defaults apply:

```bash
LANE_CTX_PRE_PR_TIERS="260000 320000 380000"   # before a PR: nudge, overdue, stop now
LANE_CTX_POST_PR_TIERS="340000 375000"         # PR open: finish in place, hand off
LANE_CTX_REFIRE_PAST_LAST=60000                # repeat interval past the last pre-PR tier
LANE_CTX_POST_PR_REFIRE=15000                  # repeat interval past the last post-PR tier
```

## Integrations

- **[`tix`](https://github.com/gitpancake/tix)** — ticket TUI. `wt <slug>` resolves
  against `$TICKETS_DIR`. Tix's `p` key pickups call back into `wt`.
- **Linear** — `wt <linear-id>` resolves the id against `linear:` frontmatter in
  your briefs and spawns a lane on it.

## Layout

```
wt-lanes/
├── bin/                  on-PATH executables
│   ├── wt                lane spawner
│   ├── wt-gc             dead-lane reaper
│   └── lane-sweeper      periodic reaper for runaway build processes across all lanes
├── scripts/              called by absolute path from wt + hooks
│   ├── lane-run.sh       lane runner: respawns the agent to /resume a handoff doc
│   ├── lane-done.sh      final call: marks the lane DONE
│   ├── lane-handoff.sh   final call: marks the lane HANDOFF and TERMs its claude
│   ├── lane-revive.sh    restarts a lane from its handoff doc
│   ├── lane-state-sweep.sh  clears wedged agent-state files
│   ├── lane-watch.sh     per-lane monitor pane
│   ├── lane-pause.sh     manual state writer
│   ├── lane-paint.sh     colours a lane's tmux tab by state
│   └── dag-parse.sh      DAG-mode plan parser
├── hooks/                Claude Code hooks
│   ├── _state-write.sh   shared helper (routes lane vs cockpit, atomic writes)
│   ├── agent-state-active.sh
│   ├── agent-state-idle.sh
│   ├── agent-state-waiting.sh
│   ├── precheck-stop.sh
│   ├── lane-ctx-nudge.sh context-size nudge (PostToolUse, lane-only)
│   └── lane-reaper.sh    kills a dead lane's build processes (SessionEnd, lane-only)
├── share/
│   ├── agent-state-vocab.md   reason-code vocab (human docs)
│   ├── state-codes.sh         reason-code vocab (machine source of truth)
│   └── lane-windows.sh        tab palette, state→class, window↔worktree lookup
├── tests/                     dependency-free bash suite — tests/run.sh
├── tmux/
│   ├── agent-board.py         the status board
│   ├── agent-board.sh         thin launcher (installed path contract)
│   └── lane-menu.sh           the lane jump menu
├── install.sh
└── uninstall.sh
```

## Tests

```bash
tests/run.sh        # whole suite; plain bash + git, no bats needed
```

Covers dag-parse's exit-code contract, `wt`'s slug/ticket/epic/tombstone
resolution and dry-run spawn derivation, and wt-gc's safety gates
(age / dirty / unpushed / notify).

## What you bring yourself

`wt` starts an agent, hands it a ticket, and shows you what state it is in. It
does not tell the agent how to do the work. That part comes from skills and
slash commands, which live in your own Claude Code config and not in this repo.

If those words are new:

- A **skill** is a text file of instructions that the agent opens when a task
  calls for it.
- A **slash command** is a saved prompt with a name. You run it by typing a
  forward slash and the name, like `/handoff`.

Both live under `~/.claude/` on your machine.

The first message `wt` sends a new agent names six of them. This is what each
one does and where to get it.

| Name | What it does | Where to get it |
|---|---|---|
| `tdd` skill | The agent writes a failing test, makes it pass, tidies up, and repeats. | [mattpocock/skills → tdd](https://github.com/mattpocock/skills/tree/main/skills/engineering/tdd). Video: [5 Claude Code skills I use every single day](https://www.youtube.com/watch?v=EJyuu6zlQCg) |
| `/handoff` | When a session is nearly full, the agent writes a note so that a fresh agent can carry on. | [mattpocock/skills → handoff](https://github.com/mattpocock/skills/tree/main/skills/productivity/handoff), explained at [aihero.dev/skills-handoff](https://aihero.dev/skills-handoff). Video: [/handoff is my new favourite skill](https://www.youtube.com/watch?v=dtAJ2dOd3ko) |
| `/resume` | A fresh agent reads that note and continues the work. | [claude-config → commands/resume.md](https://github.com/gitpancake/claude-config/blob/main/commands/resume.md). The handoff video above shows the idea. |
| `/ship-pr` | The agent commits, pushes, opens the pull request, and starts a review of it. | [claude-config → commands/ship-pr.md](https://github.com/gitpancake/claude-config/blob/main/commands/ship-pr.md) |
| `/simplify` | Before it opens the pull request, the agent goes over its whole change and makes it simpler: it reuses code that should be shared, removes dead code and leftovers, and redoes any shortcut properly. | Ships with Claude Code. |
| `/code-review` | The agent reviews its own change for bugs. | Ships with Claude Code. |

I learned most of this way of working from
[Matt Pocock](https://github.com/mattpocock/skills), and my `tdd` and `handoff`
skills started as his. His video
[A complete AI Coding workflow, end-to-end](https://www.youtube.com/watch?v=M6mYodf0dJM)
walks through the whole set. To install it in Claude Code:

```bash
claude plugin install mattpocock-skills@claude-plugins-official
```

Then run `/setup-matt-pocock-skills` once in each repo you use them in.

My own versions of all of these, and the rest of my Claude Code setup, are in
[gitpancake/claude-config](https://github.com/gitpancake/claude-config).

If you have none of these, a lane still gets its own copy of the code, its
branch, its tab colour and its row on the board, and the agent does what it can
from the ticket alone.

## Non-goals

- Not a prompt library. No slash commands, skills, or subagents
  here — those belong in your own agent config.
- Not a ticket system. See `tix`.
- Not a windows-native tool. macOS + Linux only.

## License

MIT.
