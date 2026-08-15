# Pi Coach for Neovim

Pi Coach is an event-driven coaching layer for Neovim, built for LazyVim and powered by [Pi](https://pi.dev). It watches meaningful coding milestones, asks Pi for one goal-aware recommendation with read-only tools, and grants edit or command access only after explicit confirmation.

This is deliberately not another chat window or completion engine:

- Watches `BufWritePost`, `InsertLeave`, and diagnostic changes.
- Sends the recent diff, cursor-local excerpt, and LSP diagnostics to a persistent Pi RPC session.
- Reads the shared project objective from `GOAL.md`.
- Debounces and rate-limits automatic analysis.
- Opens a small Markdown coach buffer with one recommended next move.
- Keeps automatic coaching read-only.
- Starts a separate write-capable Pi run only after `PiCoachApply` and confirmation.
- Includes [aliou/nvim-pi](https://github.com/aliou/nvim-pi) for a full interactive Pi terminal.

## Requirements

- Neovim with a LazyVim configuration.
- [Pi](https://pi.dev) installed and authenticated.

Install Pi, then run `/login` inside it and select your provider:

```sh
curl -fsSL https://pi.dev/install.sh | sh
pi
```

## Install

Clone this repository and run its installer:

```sh
git clone https://github.com/StarGazerM/pi-coach.nvim.git
cd pi-coach.nvim
chmod +x install.sh
./install.sh
```

The installer backs up conflicting target files, installs the coach and its LazyVim specification, then installs only the `nvim-pi` dependency. It does not update or clean unrelated plugins. Restart Neovim after it finishes.

If a target is managed through a symlink, the installer stops instead of silently changing the linked dotfiles source. Update that source directly, or explicitly allow the write with `PI_COACH_ALLOW_SYMLINKS=1`.

For a manual installation, copy `lua/pi-coach/` and `lua/plugins/pi-coach.lua` into the matching paths under `~/.config/nvim/`, then run:

```vim
:Lazy install nvim-pi
```

### Optional quiet `:` completion

The included Blink configuration keeps command completion available on demand without opening the full list immediately after `:`. Because this changes command-line completion globally, it is opt-in:

```sh
PI_COACH_INSTALL_CMDLINE_QUIET=1 ./install.sh
```

## Give the project a goal

Create `GOAL.md` in the project root. Pi Coach rereads it for every recommendation and approved action, so edits take effect without restarting Neovim.

```markdown
# Current goal

Implement the parser recovery path without changing valid-input behavior.

## Done when

- Focused tests pass.
- Invalid input reports a useful diagnostic.
```

`GOAL.md` is the shared repository objective. `:PiCoachGoal` sets a persistent, per-machine override. The override wins until `:PiCoachGoal!` clears it, after which the coach resumes using `GOAL.md`.

## Commands and keys

| Command/key | Action |
|---|---|
| `<leader>ac` / `:PiCoach` | Toggle the coach buffer |
| `<leader>aC` / `:PiCoachAnalyze` | Analyze immediately |
| `<leader>ag` / `:PiCoachGoal [goal]` | Set a local goal override |
| `:PiCoachGoal!` | Clear the override and resume using `GOAL.md` |
| `a` in coach buffer / `:PiCoachApply` | Confirm and implement the recommendation |
| `c` in coach buffer / `<leader>ap` | Open full interactive Pi |
| `g` in coach buffer | Set or edit the local goal override |
| `e` in coach buffer | Toggle automatic coaching |
| `:PiCoachDisable` / `:PiCoachEnable` | Temporarily disable or enable automatic coaching |
| `:PiCoachStop` | Stop the persistent RPC session |

Automatic analysis receives only `read`, `grep`, `find`, and `ls`. The separately confirmed action run receives `edit`, `write`, and `bash` as well.

## Configure it

Edit `~/.config/nvim/lua/plugins/pi-coach.lua`. The main options are:

```lua
require("pi-coach").setup({
  auto_open = true,
  debounce_ms = 2500,
  cooldown_ms = 12000,
  thinking = "low",
  action_thinking = "medium",
  goal_file = "GOAL.md",
  max_goal_bytes = 4096,
  -- provider = "...",
  -- model = "...",
})
```

The provider and model default to the existing Pi configuration.

## Verify a checkout

Run the focused headless goal tests and isolated installer safety tests:

```sh
./tests/run.sh
```

## Related Neovim projects

Several excellent projects overlap with parts of this workflow:

| Project | Overlap | Pi Coach distinction |
|---|---|---|
| [sidekick.nvim](https://github.com/folke/sidekick.nvim) | Automatic next-edit suggestions and coding-agent terminals | Pi Coach recommends a goal-directed next move rather than predicting an edit. |
| [avante.nvim](https://github.com/yetone/avante.nvim) | Cursor-style sidebar, agents, project instructions, and apply flows | Pi Coach separates automatic read-only coaching from explicitly approved write access. |
| [CodeCompanion.nvim](https://github.com/olimorris/codecompanion.nvim) | Chat, rules, diagnostics, diffs, agents, and tool approvals | Pi Coach initiates concise coaching at editor milestones instead of starting from a user chat. |
| [Agentic.nvim](https://github.com/carlos-algms/agentic.nvim) | Native agent UI, sessions, permissions, and Pi through `pi-acp` | Pi Coach adds event-triggered observation and a dedicated current-objective file. |
| [wtf.nvim](https://github.com/piersolenski/wtf.nvim) | AI explanations and fixes for diagnostics | Pi Coach uses diffs, diagnostics, project goals, and a persistent coaching session. |

The closest components are complementary, but none of these projects combines the same `GOAL.md`-driven, event-triggered, read-only recommendation followed by a separately confirmed action run.

## Credits

Pi Coach builds its proactive workflow on [Pi](https://pi.dev) and [aliou/nvim-pi](https://github.com/aliou/nvim-pi). The terminal integration belongs to `nvim-pi`; this repository adds the coaching, goal, context, safety, and approval layers.
