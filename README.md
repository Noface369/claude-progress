# Claude Progress

A small macOS menu bar app that shows how far along [Claude Code](https://claude.com/claude-code) is on each job:
percent done, the step it's on, about how long is left, and a **Needs you** flag when Claude stops and waits for
your answer.

![Claude Progress in the menu bar](docs/menu.png)

## Why I built it

I run long jobs with Claude Code (builds, research, video renders), often in several windows at once. I kept
switching windows just to check whether Claude was still working or sitting there waiting on me. Now one look at the
menu bar tells me.

It also gets better at guessing. Claude gives each step a minute estimate when it plans a job. Every finished step is
logged with how long it really took, and later estimates for the same kind of step are corrected from that history.

## What you see

- **Menu bar:** a hammer and a percentage (one job), "N jobs" (several), or a raised hand with "Needs you".
- **Click it:** every job, its steps, what Claude is doing right now, and the time left.
- **Notifications:** when a job finishes, or when Claude stops and waits for you after working on it for 3+ minutes.
- **Right-click a job** to remove it.

Everything stays on your Mac. Nothing goes online.

## How it works

1. You tell Claude (in `~/.claude/CLAUDE.md`) to report progress with `cprog`, a small Python command line tool.
2. When Claude starts a job it runs `cprog start` with its plan: steps and a minute guess for each. As it works it
   runs `cprog done`, `note`, `pct` or `watch`. Each job is one JSON file in `~/.claude-progress/projects/`.
3. Two Claude Code hooks (`UserPromptSubmit` and `Stop`) flip a job to "Needs you" when Claude ends its turn and back
   to "Working" when you reply.
4. The Swift menu bar app reads those files every 1.5 seconds and works out the percentage and time left. Finished
   steps go to `~/.claude-progress/history.jsonl`, which is what corrects future estimates.

`cprog watch <logfile>` follows a long-running log and moves the bar on its own. It reads the last "N/M" or "N%" it
finds, or Blender's `Fra:` lines with `--frames 1-600`.

## Requirements

- A Mac with Apple silicon, macOS 14 or later
- Xcode Command Line Tools (`xcode-select --install`), for `swiftc` and `/usr/bin/python3`
- Claude Code

## Install

**1. Build the app.** It installs to `~/Applications/Claude Progress.app`, opens at login, and starts.

```bash
git clone https://github.com/Noface369/claude-progress.git ~/claude-progress
cd ~/claude-progress
./build.sh
```

**2. Add the hooks** to `~/.claude/settings.json` (merge into your existing `hooks` block if you have one):

```json
{
  "hooks": {
    "UserPromptSubmit": [
      { "hooks": [{ "type": "command", "command": "/usr/bin/python3 ~/claude-progress/cprog hook prompt", "timeout": 5 }] }
    ],
    "Stop": [
      { "hooks": [{ "type": "command", "command": "/usr/bin/python3 ~/claude-progress/cprog hook stop", "timeout": 5 }] }
    ]
  }
}
```

**3. Tell Claude to use it.** Add this to `~/.claude/CLAUDE.md` so every chat in every folder reports progress:

```markdown
# Progress tracker
For any job with 3+ steps or that will take more than ~10 minutes, report progress with
`~/claude-progress/cprog` (always the full path). Skip it for quick questions.
- Start: `cprog start "<Job name>" "<step>~<min>" "<step>~<min>" ...` (3 to 8 short steps, honest minute guesses).
- After each step: `cprog done`. What is happening now: `cprog note "running tests"`.
- Long background work: `cprog watch <logfile>` or `cprog pct 40`. If you end your turn while it keeps running,
  run `cprog bg` first.
- Need my answer mid-job: `cprog ask "<the question>"`.
- More steps after delivery: `cprog add "fix notes~15"`. Continue in a new chat: `cprog resume "<Job name>"`.
```

## Commands

| Command | What it does |
|---|---|
| `cprog start "Name" "step~10" "step~20"` | Plan a job: steps with a minute guess each |
| `cprog done` | Current step finished, the next one starts |
| `cprog note "text"` | What is happening right now |
| `cprog pct 40` | Progress inside the current step |
| `cprog watch LOG [--frames A-B]` | Follow a log file and move the bar by itself |
| `cprog bg` | Current step runs in the background (don't flag "Needs you") |
| `cprog ask "question"` | Waiting on you for something specific |
| `cprog add "step~15"` | More steps (reopens a finished job) |
| `cprog finish` | Close the job early |
| `cprog resume "Name"` | Continue a job in a new chat |
| `cprog list` / `rm NAME` / `clear` | See, remove or clear jobs |

## Files

- `cprog`: the tracker Claude runs (Python, standard library only).
- `app/main.swift`: the menu bar app. `app/make-icon.swift`: draws the app icon.
- `build.sh`: builds and installs the app and sets it to open at login.

## Remove it

Quit it from its menu, then delete `~/Applications/Claude Progress.app`,
`~/Library/LaunchAgents/com.claudeprogress.app.plist`, `~/.claude-progress/`, the two `cprog hook` entries in
`~/.claude/settings.json` and the section in `~/.claude/CLAUDE.md`.

## License

MIT. Built with Claude Code.
