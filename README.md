# AgentDeck

[![CI](https://github.com/honyak/AgentDeck/actions/workflows/ci.yml/badge.svg)](https://github.com/honyak/AgentDeck/actions/workflows/ci.yml)

A native macOS app for people who run several coding-agent terminals at once. With Claude Code, Codex and LM Studio (through opencode) sessions open in different tabs, it is easy to lose track of which one is working, which is waiting on you, and what each is costing. AgentDeck shows every live session in one window and lets you answer or steer them, while the terminal stays in charge. It reads files those tools already write; it does not talk to a model or use any of your plan allowance.

![Overview: totals, output per minute, and a card per live session with state, model and context used](docs/overview.png)

![The Deck: each crew member on the ship is a session, with its state, model and context on a card](docs/deck.png)

![Environment tab: the twelve layers a Claude Code request is built from, as recorded in the chat's transcript](docs/environment.png)

The screenshots are drawn from built-in demo sessions.

## Features

### What it shows

- Live sessions for Claude Code, Codex and LM Studio: state (working, idle, needs you), time in that state, model, effort and context used.
- An activity feed per session: your prompts, replies rendered as Markdown, and each run of tool calls folded into one line.
- Tokens, cost at API prices and cache hit rate per session; Claude and Codex plan limits in the title bar and menu bar.
- An Environment tab showing what a Claude chat actually loaded: system prompt, tools, instruction files, skills, hooks, plugins, settings.
- A Usage tab with Claude Code token history over 7, 30 or 90 days, and a list of what is worth changing.
- Subagents per session, with runtime, tokens and model.
- The Deck: a pixel-art ship where each crew member is a session. Who needs you waves; who is working types at a desk.
- Chat History: search saved Claude and Codex conversations.

### What you can do

- Send a message, or drop files and images on a session to attach them.
- Answer a multiple-choice question from Claude by clicking an option.
- Compact, clear, interrupt, stop, rename, change model or effort, or jump to the session's iTerm tab.
- Start new sessions in a folder with a chosen model, effort and permission mode, or resume a saved chat in a new tab.
- Dictate any prompt: hold Space or click the microphone. Speech is recognised on the Mac.
- Privacy Mode (the eye in the sidebar footer, or ⇧⌘P) hides titles, messages and paths so you can share a screenshot.

## Security and privacy

- It reads local files only: session records, transcripts and settings under `~/.claude/`, `~/.codex/` and `~/.local/share/opencode/`.
- It writes only these:
  - `~/.agentdeck/usage-history.json`: token counts per transcript, day and model for the Usage tab (folder paths and counts, no message text)
  - `~/.agentdeck/drops/`: images dropped in without a file behind them
  - `~/Library/Application Support/AgentDeck/prompts/`: task prompts for sessions it starts
  - `~/.agentdeck/run/`: the command for each session it starts or resumes, deleted after a day
  - `~/.agentdeck/statusline.sh` and `~/.agentdeck/status/`, only if you install the status line script
  - Drops, prompts and old status reports are deleted after Claude Code's `cleanupPeriodDays` (30 days by default).
- Text you type goes only to the iTerm tab that owns the session, found through the TTY of its `claude`, `codex` or `opencode` process. Input is refused if that process id now belongs to something else.
- Starting or resuming a session types one fixed line that runs a private script file. Folder names and other values are never typed into the shell.
- Links in replies open only web and mail addresses.
- There is one network request, and it is off by default. Turning on plan limits makes the app read your Claude Code login token from the keychain and ask `api.anthropic.com/api/oauth/usage` for your limits every five minutes, the same request `/usage` makes. The token is not stored. The endpoint is undocumented and may change. `--local-only` blocks it for a run.
- The status line script is opt-in. It adds one `statusLine` entry to `~/.claude/settings.json` (keeping a backup as `settings.json.agentdeck-backup`) so Claude Code passes it context size, cost and limits. It makes no network calls. Delete the `statusLine` block to remove it.
- Answering Claude's "trust this folder" prompt is off by default. When on, it answers only the dialog naming the folder it just opened. On resume it answers only for your home folder, which Claude Code asks about every time.
- Speech is recognised on the Mac. On macOS 26 the system downloads Apple's on-device speech model once; audio and text never leave the Mac.

## Requirements

- macOS 14 or later to run
- Xcode 26 or its command line tools (the macOS 26 SDK) to build
- Claude Code, Codex CLI and/or opencode with LM Studio, used in iTerm2. Sessions in other terminals are shown but cannot be controlled.

## Build and install

There is no prebuilt download; build it from source.

```sh
./build.sh --install               # build, copy to /Applications, launch
./build.sh --open                  # build and run from ./build
./build.sh --install --local-only  # as above, with no usage endpoint requests
```

`build.sh` signs with your Apple Development certificate when there is one (or `AGENTDECK_SIGN_IDENTITY`), so macOS keeps the iTerm, microphone and speech permissions across rebuilds. Without one it signs ad hoc and macOS asks again after each rebuild. The first time you use a control, macOS asks whether AgentDeck may control iTerm.

To uninstall, delete the app, `~/.agentdeck/` and `~/Library/Application Support/AgentDeck/`, and the `statusLine` block in `~/.claude/settings.json` if you installed the status line script.

Command-line checks, none of which open a window:

```sh
AgentDeck --check-sessions          # session counts per provider, without chat contents
AgentDeck --usage-report --days 30  # the Usage tab's report
AgentDeck --render-deck out.png --demo   # draw views from demo data; see CONTRIBUTING.md
```

## How it works

| What | Where it comes from |
| --- | --- |
| Live Claude sessions, state | `~/.claude/sessions/<pid>.json` |
| Claude model, activity, tokens | Transcripts in `~/.claude/projects/`, read from the tail and counted incrementally |
| Subagents | `<session>/subagents/*.meta.json` |
| Live Codex sessions | `codex` processes with a real TTY, matched to saved threads |
| Codex titles, model, tokens, limits | Read-only SQLite in `~/.codex/` and rollout files in `~/.codex/sessions/` |
| Live LM Studio sessions | `opencode` processes with a real TTY, matched to opencode's read-only store, `~/.local/share/opencode/opencode.db`; only `lmstudio` models are shown |
| LM Studio server and loaded models | `lms server status` and `lms ps` |
| Environment tab | The chat's transcript (what was actually sent), plus `CLAUDE.md`, `.claude/`, `.mcp.json`, settings and plugins (what the files say) |
| Usage tab | Every Claude transcript, read once when the tab is first opened, then only what was added |
| Context size, cost | The optional status line script |
| Claude plan limits and model caps | Anthropic's usage endpoint (optional, off by default) |

Input and controls are typed into the session's iTerm tab with AppleScript. Resume runs the provider's own CLI in a new tab, in the conversation's folder.

## Known limits

- Controls need iTerm2.
- The session registry and transcript formats of all three tools are undocumented and may change.
- Slash commands are typed like any other text. They work on an idle session; whether they take effect mid-turn is not confirmed.
- Questions with several parts, multi-select or a typed answer must be answered in the terminal.
- Codex approval prompts and opencode permission prompts must be answered in the terminal; opencode's are detected on a best-effort basis.
- LM Studio's own chat window and opencode sessions on other providers are not shown.
- The Usage tab covers Claude Code only.
- Without the status line script, the context window size is estimated from the model.

## Layout

The main files:

```
Sources/AgentDeck/
  AgentDeckApp.swift        app entry, menu bar item, command-line flags
  SessionStore.swift        app state, polling, actions
  Scanner.swift             Claude sessions and transcripts
  CodexScanner.swift, CodexProcesses.swift        Codex
  OpenCodeScanner.swift, OpenCodeProcesses.swift  opencode on LM Studio
  LMStudioControl.swift     LM Studio status, start and stop through `lms`
  TerminalControl.swift     iTerm AppleScript: send, interrupt, focus, launch
  Environment*.swift, RecordedEnvironment.swift, StackLayers.swift  Environment tab
  UsageHistory*.swift       Usage tab
  PlanLimits.swift          Anthropic usage endpoint
  UsageHook.swift           status line script installer
  DeckScene.swift, DeckView.swift  the Deck
  VoiceInput.swift          on-device dictation
  *View.swift, Components.swift, Markdown.swift   other UI
Tests/AgentDeckTests/       unit tests
scripts/                    check, setup, status, icon
```

See [CONTRIBUTING.md](CONTRIBUTING.md) to build and change it.

## License

MIT. See [LICENSE](LICENSE).
