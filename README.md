<p align="center">
  <img src="docs/banner.svg" alt="wt-lanes: one ticket, one worktree, one agent" width="100%">
</p>

<p align="center">
  <a href="https://github.com/gitpancake/wt-lanes/actions/workflows/ci.yml"><img src="https://github.com/gitpancake/wt-lanes/actions/workflows/ci.yml/badge.svg?branch=main" alt="ci"></a>
  <a href="https://github.com/gitpancake/wt-lanes/releases"><img src="https://img.shields.io/github/v/release/gitpancake/wt-lanes?sort=semver&label=version" alt="version"></a>
  <img src="https://img.shields.io/badge/bash-3.2%2B-blue" alt="bash 3.2+">
  <a href="LICENSE"><img src="https://img.shields.io/github/license/gitpancake/wt-lanes" alt="MIT licence"></a>
</p>

Run several Claude Code agents at once, each on its own ticket, and see at a glance which one needs you.

`wt <slug>` gives one piece of work its own git worktree, its own branch and its own tmux window with an agent running in it. A status board and coloured tabs show the state of every one.

- **One command per lane.** `wt my-feature` makes the worktree, the branch and the window, and starts the agent.
- **No shared files.** Each agent works in its own copy of the repo, so two never edit the same checkout.
- **State you can see.** Hooks record what each agent is doing. A tab turns red when its lane is blocked on you.
- **Lanes that outlive a full context.** When a session fills up, the agent writes a handoff note and a fresh session carries on from it.
- **Cleanup that will not eat your work.** `wt-gc` removes old worktrees. It leaves a dirty one alone unless you force it, and never touches one with a live agent.

```
LANES                         STATE              CTX
teams-error-mapping r✓4/7     ACTIVE:Bash        74K
oauth-rotation                IDLE                51K
webhook-replay      r✓3/3     DONE                88K
sla-tracking                  WAITING:review     32K
```

**Contents:** [Quick start](#quick-start) · [Usage](#usage) · [Reading the lanes](#reading-the-lanes) · [Configuration](#configuration) · [How it works](#how-it-works) · [What you bring yourself](#what-you-bring-yourself) · [Contributing](#contributing) · [Releases](#releases) · [Tests](#tests) · [Licence](#licence)

## Quick start

If you are new to this, four words carry most of the page:

- A **ticket** (or **brief**) is a text file that describes one piece of work and what done looks like.
- A **worktree** is a second copy of your repository on its own branch. It is a git feature, and it lets several agents work at once without touching each other's files.
- **tmux** is a program that keeps several terminal windows open inside one terminal and lets you switch between them.
- A **lane** is one agent working on one ticket in its own worktree and its own tmux window.

You need `bash`, `git`, `tmux` and an agent CLI, which is [Claude Code](https://claude.com/claude-code) by default. `jq` and `gh` are optional, as are `terminal-notifier` (macOS) and `notify-send` (Linux) for notifications. It runs on macOS and Linux.

```bash
git clone https://github.com/gitpancake/wt-lanes ~/.wt-lanes
~/.wt-lanes/install.sh
```

The installer symlinks everything into place, so a `git pull` in the clone updates it. `wt`, `wt-gc` and `lane-sweeper` go to `~/.local/bin`, which must be on your `PATH`.

It then prints two steps to do by hand, because they change files it will not edit for you:

1. Merge the hook block it prints into `~/.claude/settings.json`.
2. Add the tmux key bindings it prints to `~/.tmux.conf`.

Now, inside a git repo and inside tmux:

```bash
WT_DRY_RUN=1 wt my-feature     # print what would happen
wt my-feature                  # do it
```

A new window opens on branch `feature/my-feature`, in a worktree at `.claude/worktrees/my-feature`, with the agent running.

To uninstall, run `~/.wt-lanes/uninstall.sh`.

## Usage

```
wt [--type <prefix>] <slug-or-ticket>
wt --branch <name> <slug>
wt --base <ref> <slug>
wt --print-brief <slug-or-ticket>
wt --dag <TICKET>
wt --resolve <TICKET>
```

| Command | What it does |
| --- | --- |
| `wt <slug>` | Starts one lane on a new branch `feature/<slug>`. If a brief with that name exists under `$TICKETS_DIR`, the agent is sent a first message that points it at the brief. With no brief you get the worktree and the agent, and no first message. |
| `wt TEAM-123` | Finds the brief whose frontmatter has `linear: TEAM-123` and starts a lane on it. The lane takes the brief's own filename as its slug. |
| `wt <epic-folder>` | Uses the epic's `_epic.md` as the brief. |
| `wt --type fix <slug>` | Names the branch `fix/<slug>`. The default prefix is `feature`. `WT_TYPE` does the same. |
| `wt --branch <name> <slug>` | Starts the lane on a branch that already exists, such as the head of an open pull request. |
| `wt --base <ref> <slug>` | Cuts the new branch from `<ref>`. The default is the default branch on `origin`. `WT_BASE` does the same. |
| `wt --print-brief <slug>` | Prints the path of the brief the argument resolves to, then exits. |
| `wt --plan <epic> [--json]` | Read a Linear parent or local epic without fetching Git refs, syncing tickets or starting lanes. |
| `wt --dag <TICKET>` | Reads a slice plan from `~/.claude/plans/<TICKET>.md` and starts a lane for each slice that is ready. Dormant: it needs that plan file. |
| `wt --resolve <TICKET>` | After some slices merge, starts the lanes that are now unblocked. Dormant, like `--dag`. |
| `wt --help` | Prints the full reference, with every environment variable. |

`wt-gc` removes worktrees whose lane is finished or abandoned. The branch is always kept.

| Command | What it does |
| --- | --- |
| `wt-gc` | Removes lanes whose state file has not changed for 10 hours, if the tree is clean and nothing is unpushed. |
| `wt-gc --dry-run` | Reports what it would do and changes nothing. |
| `wt-gc --hours 24` | Uses a different age. |
| `wt-gc --reap-merged` | Also removes any lane whose pull request is merged, whatever its age. |
| `wt-gc --notify-dirty-hours 120` | Logs a notice for dirty lanes older than this. It does not remove them. |
| `wt-gc --codex-only` | Only check completed Codex worktrees. Combine with `--dry-run` to preview. |
| `wt-gc --force` | For non-Codex lanes only, skips the clean-tree and unpushed-commits checks, so it can delete work. It still never removes a lane with a live agent. |
| `wt-gc --quiet` | Prints nothing. It still writes `~/.claude/logs/wt-gc.log`. |

`lane-sweeper [--dry-run] [--quiet]` kills runaway build processes inside lane worktrees. It only looks at processes on its own allowlist of build tools.

The pieces, by name:

| Piece | Role |
|---|---|
| `wt <slug>` | Spawner. Creates a worktree, a branch, an agent-state file, and a tmux window/pane running `claude` (or whatever `WT_CLAUDE` / `WT_AGENT_CMD` names). The lane is fire-and-forget from there. |
| `wt-gc` | Cleaner. Removes the worktrees of finished and abandoned lanes, after its safety checks. |
| `agent-board` | The status board. Reads every lane's `agent-state` file, renders one row per lane, color-coded. Pin it in a tmux pane. |
| `lane-watch` | Per-lane monitor pane. Renders one lane's state + git status. Attached automatically by `wt`. |
| `lane-paint` | Tab painter. Colours each lane's tmux tab by state, so a lane that is blocked on you is visible from any window without opening anything. |
| `lane-menu` | Jump menu (`prefix + a`). Every live lane, sorted blockers-first, with the reason it stopped; pick one to jump straight to it. `prefix + b` goes to the next blocked lane. |
| `lane-pause` | Manual state writer. Call from inside a lane to record why you've paused (`review`, `ambiguity`, `creds`, etc.). |
| Hooks | `agent-state-active`, `agent-state-idle`, `agent-state-waiting`, `precheck-stop` — Claude Code hooks that keep the state file in sync with what the agent is actually doing. |
| Lane session hooks | `lane-ctx-nudge` tells a lane to wrap up and hand off as its context grows. `lane-reaper` kills build processes a dead lane left running. Both do nothing outside a lane. |

## Reading the lanes

Open the status board:

```bash
# prefix + A  (after install.sh's tmux binding)
# or one-shot:
~/.tmux/agent-board.sh
```

Or skip the board entirely. Lane tabs carry their own state, so you never have to walk `prefix + <number>` through them to find out who needs you:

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

Switching to a lane's tab acknowledges it and the colour clears, so a tab you have already dealt with is not still lit on the way out. It lights again when that lane blocks on something new.

### The states

Every lane writes to `<worktree>/.claude/agent-state` via the registered hooks:

| State | Written by | Meaning |
|---|---|---|
| `IDLE` | `agent-state-idle` (Stop) | Lane is between tool calls — at a chat prompt or done. |
| `ACTIVE:<tool>` | `agent-state-active` (PreToolUse) | Lane is mid-tool-use. The tool name lands in the suffix. |
| `WAITING:<code>:<detail>` | `agent-state-waiting` (Notification) and `lane-pause <code> <detail>` (manual) | Lane needs attention. See `share/agent-state-vocab.md` for the code vocabulary. |
| `RUNNING:precheck` / `DONE` / `FAILED:<step>` | `precheck-stop` | Lane just stopped — the precheck contract is running (typecheck, tests, etc.). |
| `HANDOFF:<doc-path>` | `lane-handoff.sh` (lane's final tool call after `/handoff`) | Context forced a session swap mid-brief. The script also TERMs the lane's claude (pid from `agent-pid`, ~20s grace — an interactive session never exits by itself) so `lane-run.sh` unblocks, reads the state, and respawns a fresh session that `/resume`s the doc; persists only if the respawn cap is hit. |

The pause codes are listed in [`share/agent-state-vocab.md`](share/agent-state-vocab.md).

## Inspect an epic

Run `./install.sh` to link the planner. Use `wt --plan example-epic` for an
offline plan or `wt --plan TEAM-123 --json` for live Linear status and
incoming blocking relations. The latter requires the optional
`~/.claude/scripts/linear-brief.py` bridge and access to the project.
The planner uses only the query function. It never files or refreshes briefs.

Use a project-scoped `TICKETS_DIR` for faster lookup. An epic folder has
an `_epic.md` and numbered children such as `02-tests.md`. Example child header:

```yaml
---
status: open
needs: [01]
touches: [src/parser, tests/parser.test.sh]
---
```

Use single-line lists of exact child numbers or issue IDs and literal
repository-relative paths. A numbered parent story such as
`2. 02-tests [depends: 01]` adds a dependency. Prose ordering is not inferred.
For linked epics, live states take precedence. Local edges are combined
with Linear blockers. Unmatched local children and truncated blocker data
stop planning. External blockers are reported as missing.

The JSON `children` list explains missing edges, cycles, waiting prerequisites
and path conflicts. The deterministic `batch` reserves active paths first,
then picks ready children in numeric order. Unknown ownership requires
exclusive use. A cancelled prerequisite does not unblock its dependants.
This is advisory. Status comes from the selected source and can be stale.
The planner never verifies merges or grants permission to launch.
Existing slice commands and the Codex supervisor are separate.

## Supervised Codex lanes

Run `./install.sh` to link the runner. Use a trusted checkout and an absolute
`TICKETS_DIR` containing a unique Markdown brief with frontmatter
`linear: TEAM-123`, `status: approved` or `status: in-progress`, and a body
line `**Repository** repo-name` matching the checkout directory. An optional suffix such as
` · **Pilot step** 7 (R2)` is accepted. Refresh and
verify the local base first. The runner skips fetch, dependency installation,
ticket sync, automatic handoff and cleanup.

```bash
WT_AGENT=codex WT_DRY_RUN=1 wt --implement --base main TEAM-123
WT_AGENT=codex wt --implement --base main TEAM-123
# In the same tmux session, or a second terminal outside tmux
WT_AGENT=codex wt --implement --base main TEAM-124
# After inspecting the stop and resolving any blocker
WT_AGENT=codex wt --implement --resume TEAM-123
```

Use `--implement` for an approved editing turn. The runner selects the
native `workspace-write` sandbox from inside the verified worktree.
Repeat the flag on explicit resume. Omit it to leave sandbox selection to
Codex and its session settings. Neither form changes tool approvals or
global configuration. A preview shows the requested mode without writing
files. Actual launches check CLI support before creating the worktree.

For a root `package.json`, implementation turns prepare writable
`.vite`, `.vite-temp` and `.vitest-cache` directories under the lane’s
`node_modules`. Node can still find packages installed in the parent. The launcher
does not install, copy or link packages. It refuses symlinks at these
cache paths or at the lane's `node_modules` directory. Inspect an existing
link before proceeding. Other tools may require their own cache settings.

In tmux each launch or resume opens a ticket-named window in the calling
session and keeps focus on the current window. The launcher returns after
opening the window. Check the lane board or pane for the actual outcome.
Activity labels show command, edit and tool events without printing raw
commands or model output. Approval stops the turn. Inspect the request in
local Codex history and resolve it before resuming from the original checkout.
The finished pane stays available for inspection until you close it.

Outside tmux, or with `WT_CODEX_FOREGROUND=1`, the caller waits for one
turn and receives its exit code. Use this mode for scripts that need to
wait for completion. All modes use the installed Codex configuration.
The checkout uses the same brief slug as Claude and Pye, so each client
reserves the same directory for that ticket. Keep the brief filename and
slug stable until cleanup. The default branch for TEAM-123 is
`feature/team-123`. Repeat any custom
`--type` on resume. Keep the project under `WT_ROOTS` for board discovery and
cross-project counting. Dry run checks executable presence. Launch also
checks JSON execution and explicit session resume support before checkout.
Use jq 1.6+ and a Codex CLI supporting `exec --json` and
`exec resume --json SESSION_ID`. Command overrides are rejected.

The board shows ACTIVE while running. Tagged WAITING states distinguish
approval, interruption, failure, missing evidence and review. Exit 2 means
attention required, exit 1 indicates failure, and interrupted clients return
a signal status. DONE requires a clean turn and a completion marker from the
client. These are model reports. Independently review changes and checks
before shipping. Codex enforces the selected sandbox and tool policy.
It discards raw client output, retaining a session binding in the worktree's
private Git directory. Normal Codex history settings still apply.

Unset `WT_AGENT` for new Claude lanes or select `pye`.

### Launch independent epic children

Use the Linear parent ID with an approved local epic. Preview first.

```bash
WT_AGENT=codex WT_DRY_RUN=1 wt --implement --dag --base main TEAM-100
WT_AGENT=codex wt --implement --dag --base main TEAM-100
```

Batch admission requires the installed v1 Linear bridge. Run
`linear-brief.py approve TEAM-100` for the parent and approve each child
you intend to launch. Each brief needs a title, a unique Linear ID and one
`**Repository** repo-name` declaration. Backticks around the name and the
legacy pilot suffix are accepted. Use the primary checkout with a unique
name across `WT_ROOTS`. Each child needs a numbered filename.

Linear must show the parent as unstarted or started and each launch
candidate as unstarted. A pull that changes only status preserves the grant.
Changed scope needs fresh approval. Local status alone cannot grant batch
access. Direct single-ticket turns retain their existing status checks.

Supply literal `touches` lists for
parallelism. Undeclared ownership reserves the whole checkout. Existing
child worktrees, branches and active tickets retain their reservations.
The scheduler stops on cycles, missing blockers or incomplete child lists.

This runs one batch at a pinned base, subject to `WT_MAX_LANES`. Child
previews run up to four at a time. After all previews pass, the scheduler
rechecks tracker state and local briefs once before launching the batch.
Each supervisor rechecks the pinned checkout, briefs and grants locally
before dispatch. Foreground mode waits for the batch. In tmux, inspect each window
for its outcome. Repeating the command skips reserved children. Failed
admission can leave earlier children running. Inspect those lanes first.
There is no background scheduler, automatic retry, ticket update, push or
merge. The initial batch defers children with prerequisites, even when Linear
marks the prerequisite complete. `WT_DAG=1`
alone cannot authorize a Codex batch. Claude slice plans are unchanged.

### Resolve a batch after integration

Update the local base before resolution. Run the
following after a merge or from an explicitly triggered event handler.

```bash
WT_AGENT=codex WT_DRY_RUN=1 wt --implement --resolve --base main TEAM-100
WT_AGENT=codex wt --implement --resolve --base main TEAM-100
```

Each invocation recomputes one batch. A prerequisite needs Linear completion,
a clean, idle DONE lane or its Codex cleanup record, and a matching PR merged
into main or master since lane creation. The branch and head must match and
the merge commit must be in the selected base. The resolver reads the latest
100 merged PRs once per repository using GitHub CLI. It requires at least one
successful check, allows skipped checks and holds on pending review, failed
checks or missing evidence. Older PRs can require manual
verification and single-ticket handling.

After successful Codex collection, wt-gc stores the head and lane creation
time under a hashed name in `.git/wt-codex-merged/`. The name binds the
repository, lane, branch and ticket. Resolution requires the original branch
at that head with no other worktree using it. GitHub checks and base ancestry
are verified again. Keep the local branch until resolution. Missing records,
including manual removals and lanes collected before this feature, hold the
chain for manual verification.

Interrupted lanes and lanes awaiting approval, review or verification retain
their paths. Inspect and address the reason before explicitly resuming a child
with `WT_AGENT=codex wt --implement --resume TEAM-101`. Repeat resolution
after integration. Independent approved children remain eligible. No event
listener is installed and resolution never retries an existing lane.

### Cleanup after merge

Run `./install.sh` to link the Python 3.9+ helper. Scheduled `wt-gc` runs
include Codex lanes after the normal age threshold. No new daemon is needed.
The opportunistic sweep during other client launches skips the GitHub check.
Preview without waiting for the age threshold with
`wt-gc --codex-only --reap-merged --dry-run`. Remove `--dry-run` to apply.

Only a bound DONE checkout qualifies. Its exact tip must appear among the
100 most recent merged same-repository GitHub PRs into main or master, with
the merge no earlier than the lane. The published branch name can differ.
GitHub, Git or tmux lookup failures leave the checkout intact. A live pane,
agent PID file, Git lock, changed files or unknown ignored files block
removal even with `--force`. Known lane metadata, TypeScript build info
and recognized Vitest artifacts are disposable. Lock the worktree with
`git worktree lock PATH` to retain it. Cleanup keeps the local branch but
drops the worktree and resume binding. Only finished, single-pane windows
tagged by the runner for that checkout are eligible for closing.

For deeper projects, list absolute repository directories one per line in
`~/.claude/wt-codex-repos`. An explicit `WT_ROOTS` overrides this list.
Set `WT_SKIP_CODEX_GC=1` on the collector to disable Codex cleanup.

If the launch process was forcibly
killed, verify that no launch is active before removing an empty
`~/.claude/wt-codex-start` lock directory. Never guess a missing session ID.

Offline dry-run medians over 12 local launches per path with a fixture repo
and fetch disabled were 93 ms for the previous Claude launcher, 97 ms for
Claude and 114 ms for Codex. These measurements exclude model startup.
The supervisor streams one client through jq with no periodic checks
or added idle processes after exit. The fake-client test covers two concurrent
tickets, interrupted execution and explicit recovery. Separate simulated Claude and
Pye clients respected the reserved checkout and the shared concurrency cap.

A supervised disposable Codex CLI 0.180.0 run reached the approval marker
in 8.2 seconds. An explicit resume ran the approved local check and reached
DONE in 11.1 seconds with the same session binding. The supervisor had two
direct children at peak and none after exit. No tracked files changed.
To reproduce, use an isolated fixture with a known check, ask the client to
stop for approval first, then authorize that check in the brief and resume.
Independently verify its outcome before removing the disposable worktree.

## Configuration

| Env | Default | Purpose |
|---|---|---|
| `WT_ROOTS` | `~/Documents/code:~` | Colon-separated roots agent-board, wt-gc and the lane cap scan for worktrees, one level deep, dot-folder repos (`~/.pye`) included. |
| `WT_LAYOUT` | `window` | `pane`, `window`, or `session` — how the lane attaches to tmux. |
| `WT_CLAUDE` | `claude` | The Claude launcher a lane runs. Point it at a wrapper script to give lanes their own settings. |
| `WT_AGENT` | `claude` | `pye` runs `pi --model $WT_PI_MODEL`. See supervised lanes above for `codex`. |
| `WT_PI_MODEL` | `fireworks/accounts/fireworks/models/glm-5p3` | Model for `WT_AGENT=pye`. |
| `WT_AGENT_CMD` | (unset) | Full launch command override; available for Claude and Pye. Use it to run another agent CLI, e.g. `WT_AGENT_CMD='pi ...'`. |
| `WT_MAX_LANES` | `10` | Refuse to spawn past this many running lanes (worktrees under `WT_ROOTS` with a live agent PID). `0` disables the cap. |
| `WT_MAX_RESPAWNS` | `3` | How many times a lane is restarted after a context handoff before it is left for you. |
| `WT_NO_WATCH` | (unset) | Set to `1` to skip the auto-attached monitor pane. |
| `WT_TMUX_SESSION` | `wt` | When run outside tmux, which session to target. |
| `WT_TICKET_SYNC` | (unset) | Optional executable invoked with the slug on lane spawn. Pair with [tix](https://github.com/gitpancake/tix). |
| `TICKETS_DIR` | `~/.claude/tickets` | Where `wt <slug>` resolves slugs to brief files. Optional — `wt --branch` works without tickets. |

`wt --help` lists the rest: `WT_TYPE`, `WT_BASE`, `WT_NO_FETCH`, `WT_NO_DEPS`, `WT_NO_LINK`, `WT_ULTRACODE`, `WT_DRY_RUN` and `WT_DAG`.

The context nudge reads its thresholds from `~/.claude/lane.config`, a shell file. Without it the defaults apply:

```bash
LANE_CTX_PRE_PR_TIERS="260000 320000 380000"   # before a PR: nudge, overdue, stop now
LANE_CTX_POST_PR_TIERS="340000 375000"         # PR open: finish in place, hand off
LANE_CTX_REFIRE_PAST_LAST=60000                # repeat interval past the last pre-PR tier
LANE_CTX_POST_PR_REFIRE=15000                  # repeat interval past the last post-PR tier
```

To run a check each time an agent stops, put an executable `.claude/precheck.sh` in your repo. The `precheck-stop` hook runs it in the background and sets the lane to `DONE` or `FAILED:<step>`.

## How it works

```mermaid
flowchart LR
    wt["wt &lt;slug&gt;"] --> lane["worktree + branch<br/>+ tmux window"]
    lane --> run["lane-run.sh<br/>starts the agent"]
    run --> agent["agent session"]
    agent -->|"hooks on each tool call"| state[".claude/agent-state"]
    state --> board["agent-board"]
    state --> tabs["tab colours<br/>and jump menu"]
    agent -->|"context full"| handoff["lane-handoff.sh"]
    handoff -->|"fresh session resumes"| run
    agent -->|"work finished"| done["lane-done.sh"]
    done --> state
```

1. `wt` resolves its argument to a brief, if there is one. It fetches, then creates the worktree at `<repo>/.claude/worktrees/<slug>` and the branch `<type>/<slug>`.
2. It writes `IDLE` to `<worktree>/.claude/agent-state` and gives the lane its own port number in `.env.local.port`, counting up from 3100.
3. It opens a tmux window and starts the agent through `scripts/lane-run.sh`. If there is a brief, the agent's first message tells it to read the brief and work through it.
4. While the agent works, Claude Code hooks write its state to the state file: `ACTIVE:<tool>` before each tool call, `IDLE` when it stops, `WAITING:<code>` when it needs you.
5. The board, the tab painter and the jump menu only read that file. The board redraws every 2 seconds.
6. When the context is nearly full, a hook tells the agent to hand off. The agent writes a note and runs `lane-handoff.sh`, which stops the session. `lane-run.sh` then starts a fresh one that resumes from the note, up to `WT_MAX_RESPAWNS` times.
7. When the work is finished the agent runs `lane-done.sh`. It refuses unless the lane's pull request is open and its checks are green. Then it writes `DONE` and the tab turns green.
8. Later, `wt-gc` removes the worktree.

The state file is the contract. Hooks write it, and everything else reads it.

| Path | Job |
| --- | --- |
| `bin/wt` | Starts a lane. |
| `bin/wt-gc` | Removes finished and abandoned worktrees. |
| `bin/lane-sweeper` | Kills runaway build processes across all lanes. |
| `scripts/lane-run.sh` | Runs the agent, and starts a fresh one after a handoff. |
| `scripts/lane-done.sh` | The agent's last call: marks the lane `DONE`. |
| `scripts/lane-handoff.sh` | The agent's last call before a session swap: marks the lane `HANDOFF` and stops the session. |
| `scripts/lane-revive.sh` | Restarts a lane from its handoff note. |
| `scripts/lane-pause.sh` | Records why a lane has paused. |
| `scripts/lane-paint.sh` | Colours a lane's tmux tab by state. |
| `scripts/lane-watch.sh` | The monitor pane for one lane. |
| `scripts/lane-state-sweep.sh` | Clears state files that are stuck. |
| `scripts/dag-parse.sh` | Reads the slice plan for `--dag`. |
| `hooks/agent-state-*.sh` | Claude Code hooks that write `ACTIVE`, `IDLE` and `WAITING`. |
| `hooks/_state-write.sh` | Shared by those hooks. Writes the state file in one step. |
| `hooks/precheck-stop.sh` | Runs your repo's `.claude/precheck.sh` when the agent stops. |
| `hooks/lane-ctx-nudge.sh` | Tells a lane to wrap up as its context grows. |
| `hooks/lane-reaper.sh` | Kills build processes a finished session left running. |
| `share/state-codes.sh` | The pause codes, for scripts. |
| `share/agent-state-vocab.md` | The pause codes, for people. |
| `share/lane-windows.sh` | The tab colours, and the lookup from tmux window to worktree. |
| `share/agent-select.sh` | Turns `WT_AGENT` into the command to launch. |
| `share/lane-dirs.sh` | Lists every lane worktree under `WT_ROOTS`. |
| `share/log-rotate.sh` | Keeps one previous copy of each log. |
| `tmux/agent-board.py` | The status board. |
| `tmux/agent-board.sh` | Starts the board. |
| `tmux/lane-menu.sh` | The jump menu. |
| `tests/` | The test suite. Plain bash and git. |
| `install.sh`, `uninstall.sh` | Make and remove the symlinks. |
| `VERSION` | The version. See [Releases](#releases). |

It works with [`tix`](https://github.com/gitpancake/tix), a terminal ticket board. `wt <slug>` looks for the brief under `$TICKETS_DIR`, and the `p` key in `tix` calls `wt`.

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

What this repo is not: a prompt library, a ticket system, or a Windows tool.

## Contributing

Pull requests are welcome. A few rules keep the pieces working together:

- **Hooks are the only writers of the state file.** The exceptions are the agent's own last calls: `lane-pause.sh`, `lane-done.sh` and `lane-handoff.sh`.
- **A new state needs a home everywhere.** Add it to `share/agent-state-vocab.md` and `share/state-codes.sh`, give it a class in `lane_class` in `share/lane-windows.sh`, and update each reader.
- **Bash 3.2.** The spawner, the cleaner, the hooks and the lane scripts must run on the bash that ships with macOS. Only the board is Python.
- **Hooks must be fast.** They run on every tool call.
- **Do not change what an existing `wt` flag means.** Adding a flag is fine.

Run `./install.sh` and then `tests/run.sh` after you touch `bin/`, `scripts/` or `hooks/`. `CLAUDE.md` has the full list of invariants.

## Releases

Versions follow [semantic versioning](https://semver.org/). The one line in the `VERSION` file is the source of truth.

To cut a release:

1. On a branch, change the number in `VERSION`.
2. Open a pull request with that change and merge it.

When the new version lands on `main` and CI passes, the workflow creates the `v0.2.0` tag and a GitHub release. The release notes list every pull request merged since the last release. If the version did not change, nothing happens. Nobody pushes a tag by hand.

A release is a named point in history. Installing is still a `git clone`, and a clone of `main` gets you whatever is newest.

All releases are on the [releases page](https://github.com/gitpancake/wt-lanes/releases).

## Tests

```bash
./install.sh        # the tests call the scripts through their installed paths
tests/run.sh        # whole suite; plain bash + git, no bats needed
```

Each `tests/test-*.sh` file also runs alone. The suite covers the plan parser, how `wt` resolves slugs, ticket ids, epics and moved briefs, the dry-run spawn, the safety checks in `wt-gc`, and the lane scripts and hooks. tmux is stubbed, so no server is needed.

CI runs the same two commands on macOS for every push to `main` and every pull request, in `.github/workflows/ci.yml`.

## Licence

MIT. See [`LICENSE`](LICENSE).
