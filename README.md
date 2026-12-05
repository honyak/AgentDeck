# AgentDeck

A native macOS monitor for live Claude Code and Codex terminal sessions, with separate provider sections, activity feeds, usage, and input sent to the attached iTerm tab. The terminal stays in charge. Saved conversations live in a separate Chat History browser and resume in a new terminal tab.

![AgentDeck overview, shown in privacy mode](docs/overview.png)

## What it does

**See**

- Separate **Claude** and **Codex** sections in the sidebar, Overview, and menu bar show live terminal sessions by default, including idle sessions whose terminal process is still running. Desktop-only and saved Codex chats stay out of the live monitor.
- **Chat History** searches saved conversations by title or folder, with Claude/Codex filters and Recent (last 7 days, up to 500 per provider) or All scopes. Resume opens a new iTerm tab using `claude --resume <id>` or `codex resume <id>`; already-live conversations focus their existing tab.
- Codex activity includes up to 80 recent feed items plus locally recorded model, context, tokens and plan limits when available.
- Every running Claude Code session: title, state (working, idle, needs you), time in that state, folder, model, effort, permission mode, and whether Remote Control is on.
- A live activity feed per agent: prompts (including ones sent mid-turn), replies rendered as Markdown, and each run of tool calls folded into one line with failures marked, plus its subagents and their models. The Deck chat shows the same conversation the same way.
- Usage per agent: output, input and cache tokens, replies, context window fill, cost at API prices, and cache hit rate.
- Claude plan limits at the top: 5-hour, weekly across all models, and model caps such as the weekly Fable limit.
- An Overview with charts: output tokens per minute, output by agent, and a card per agent with a context ring and sparkline.
- An Environment tab per agent that shows the whole stack it runs on, as twelve layers in the order a request is built (model, system prompt, instructions, memory, tools, skills, agents, hooks, permissions, plugins, settings, session context). Each layer says in plain words what it is and when it reaches the model. Where the chat's transcript records what was actually sent (system prompt, tools, connectors, instruction files, skills, failed MCP servers, hook blocks, cost), that is shown; what is only in your files is shown faded. It also shows what the chat carried before your first message: the token count its first request reported, split by source.
- Compactions are explained in the feed (idle, context full, or yours), and a large idle Claude chat says when it is likely to be compacted for sitting unused.
- A **Usage** tab: tokens over the last 7, 30 or 90 days by day, folder, model, and main chats against subagents, with a list of what is worth changing (very long turns, contexts written to the cache again, plugins and MCP servers that are loaded but never used). Claude Code only.
- A menu bar item with working/total counts and your plan limits.
- The Deck: a pixel-art ship crewed by a readable active/recent selection of your agents, with All terminals for the full list. Each station has a plain-type card with the chat's name, a coloured state pill, the model and a context bar. Everything drawn stands for something, and KEY in the top bar lists it. The scene is drawn every frame, so the sea, weather and crew move fluidly; it slows down when AgentDeck is in the background or Reduce Motion is on. Working hands type at their desks under a bubble for what they are doing (a tool, writing a reply, thinking); idle ones stroll, and doze off after ten minutes; anyone who needs you waves under a "!", and the ship's cat sits on the desk of whoever has waited longest. A letter on a desk is a finished turn you have not opened; an hourglass is an idle chat likely to be auto-compacted soon. Crates beside a desk show context used, gulls are running subagents, headwear shows the model (a headset for Codex), the ship's speed and wake follow output tokens a minute, the casks at the bow drain as plan limits are spent, and it rains once one passes 80%. Click a crew member to open a chat panel with the cursor already in the message box: replies are rendered as Markdown (headings, lists, code, tables), each run of tool calls folds into one line with failures marked, and slash commands and compactions read as what they were. Drag a crew member to another desk to reorder; drop files on one to attach; double-click for its terminal; right-click for every action. The ship's wheel opens the bridge: who is waiting on you, an all-hands order, and the Deck's settings (theme, motion, weather, card detail, sound). The bell beside it takes you to whoever is waiting. Eight themes: four in the old handheld manner, three in fuller colour, and Midnight, a dark theme that can follow the Mac's Dark Mode.

**Do**

Send input and attachments to live terminal sessions for either provider, or use **Show Terminal**. Both providers support rename/icons, compact, new/clear conversation, interrupt and stop. Codex model/effort changes open its native terminal picker; Claude model aliases and Remote Control stay under Claude actions. Saved chats resume in a new terminal tab; AgentDeck does not run a separate conversation engine.

- Send a message, or drag files and images onto an agent to attach them.
- Dictate any prompt (a new session's tasks, a message, the Deck's All Hands order): hold Space in the field, or click the microphone at its end. Return ends voice mode. Speech is recognised on the Mac only: on macOS 26 with Apple's `SpeechTranscriber` (its language model is fetched from Apple once, by macOS), before that with Dictation's on-device recogniser. Voice is never sent anywhere.
- A Subagents tab per agent: how many helpers are running or finished, and each one's runtime, output tokens, tool calls, context and model. Workflow-launched agents are included.
- Answer an agent's multiple-choice question by clicking an option.
- Turn Remote Control on for a chat by clicking its "RC off" badge.
- Rename a chat (right-click it, or the pencil beside its title). This sends `/rename`, so the iTerm tab and the `/resume` list change too.
- Give a chat an emoji and put the list in your own order: drag rows in the sidebar, or use Move Up / Move Down. These two live only in AgentDeck.
- Compact, clear, change model, change effort, interrupt, stop, or jump to the agent's terminal tab.
- Act on all agents at once: compact idle ones, set model or effort for all.
- Open new sessions: pick a project folder, preview what it will load, and launch one agent per task with a chosen model, effort and permission mode. The "trust this folder" prompt can be answered for you.
- Privacy Mode (the eye icon in the sidebar footer) hides chat titles, messages and folders so you can share a screenshot.

## Requirements

- macOS 14 or later, Apple silicon or Intel
- Xcode command line tools (Swift 5.9+)
- [Claude Code](https://claude.com/claude-code) and/or Codex CLI with local session data
- Codex desktop history is also visible in Chat History when its local index is available
- iTerm2, for the control features. Sessions in other terminals can be watched but not controlled.

## Build and install

```sh
./build.sh --install   # build, copy to /Applications, launch
./build.sh --open      # build and run from ./build
./build.sh --install --local-only  # install and launch without usage endpoint requests
./build.sh             # build only
scripts/make-icon.sh   # regenerate Resources/AppIcon.icns
```

`scripts/setup.sh` turns on the pre-push hook once per clone. `scripts/check.sh` is the gate every push must pass (build, tests, render smoke test), and `scripts/status.sh` shows where things stand: the branch against main, the last check, open pull requests, and whether the installed app matches main.

The app is ad-hoc signed. The first time you use a control, macOS asks whether AgentDeck may control iTerm, and asks again after each rebuild.

## How it works

AgentDeck reads files Claude Code, Codex and opencode already write. It does not talk to a model and uses none of your plan.

| What | Where it comes from |
| --- | --- |
| Live Codex terminal sessions | Native processes with a real TTY, shown immediately, then matched to exact saved thread IDs through open rollout files or explicit resume arguments |
| Saved Codex chat titles and folders | Read-only SQLite metadata in `~/.codex/`, loaded on demand |
| Saved Claude conversations | Main project transcripts and sessions indexes in `~/.claude/projects/`, loaded on demand |
| Codex model, context, tokens and rate-limit snapshots | Local rollout files in `~/.codex/sessions/`; no OpenAI API requests |
| Live LM Studio sessions | `opencode` processes with a real TTY, matched by folder (or a `--session` argument) to sessions in opencode's read-only SQLite store, `~/.local/share/opencode/opencode.db`. Only sessions whose model provider is `lmstudio` are shown |
| LM Studio session model, activity, tokens, context | The same store, read with bounded queries; a likely permission prompt is inferred from `~/.local/share/opencode/log/opencode.log` |
| Whether LM Studio and its server are up, loaded models | LM Studio's own `lms server status` and `lms ps`, about every ten seconds while the app is open. Start and Stop Server run `lms server start` / `stop` |
| Live Claude sessions, state, Remote Control | `~/.claude/sessions/<pid>.json` |
| Model, effort, activity, tokens | Session transcripts in `~/.claude/projects/`, read from the tail and counted incrementally |
| Subagents | `<session>/subagents/*.meta.json` |
| Before your first message | The opening records of the chat's transcript (attachments, the recorded request, the first reply's usage), read once |
| Usage tab | Every transcript under `~/.claude/projects/`, chats and subagents. Read in full once when the tab is first opened, then only what was added |
| Environment tab, what the chat got | The chat's transcript, which records each request's system prompt, tools, instruction files, skill and agent lists, request settings, hook blocks, refusals and cost. Read in full once when the tab opens, then only what was added, and only while the tab is open |
| Environment tab, what the files say | `CLAUDE.md` and its `@imports`, `AGENTS.md`, `.claude/` (rules, agents, skills, commands, workflows, output styles, agent memory), `.mcp.json`, `~/.claude.json`, settings files, installed plugins in `~/.claude/plugins/`, and organisation policy in `/Library/Application Support/ClaudeCode/` |
| Context window size, cost, cache hits | A status line script (optional, see below) |
| Plan limits and model caps | Anthropic's usage endpoint (optional, see below) |

Input works by finding the agent's iTerm tab through the TTY of its `claude`, `codex` or `opencode` process and typing into it with AppleScript. Resume launches the provider's own CLI in a new tab, in the conversation's original folder.

### Optional data sources

The status line script is opt-in. The **Claude plan usage** card controls the existing optional Anthropic usage polling; `--local-only` suppresses all usage endpoint requests for that run. Codex tracking uses local data only.

- **Status line script.** Adds `~/.agentdeck/statusline.sh` and one `statusLine` entry to `~/.claude/settings.json` (a backup is kept as `settings.json.agentdeck-backup`). Claude Code passes it the session's context size, cost and overall limits; the script saves them to `~/.agentdeck/status/` and prints a short line in the terminal. No network calls. To remove it, delete the `statusLine` block from the settings file.
- **Model caps from Anthropic.** Every five minutes the app reads your Claude Code login token from the keychain (through `/usr/bin/security`) and asks `api.anthropic.com/api/oauth/usage` for your limits, the same request `/usage` makes. This is the only source of model-specific caps. Reading usage is free. The token is used for that one request and never stored or refreshed.

## Files it creates

- `~/.agentdeck/statusline.sh`, `~/.agentdeck/status/`: status line script and its reports
- `~/.agentdeck/drops/`: images dragged in without a file behind them
- `~/.agentdeck/usage-history.json`: token counts per transcript, day and model for the Usage tab. It holds folder paths and counts, no message text. Delete it to have the history read again from the start
- `~/Library/Application Support/AgentDeck/prompts/`: task prompts for launched sessions

Drops, prompts and stale status reports are deleted once older than Claude Code's `cleanupPeriodDays` setting (default 30 days).

## Command-line checks

The app binary accepts a few flags for testing without the window:

```sh
AgentDeck --check-sessions            # provider counts and activity health, without chat contents
AgentDeck --local-only                # open the UI without usage endpoint requests
AgentDeck --dump                      # print both providers' scanned sessions
AgentDeck --usage-report --days 30    # print the Usage tab's report (updates the history file)
AgentDeck --render-environment out.png --demo   # draw the Environment tab (or --session <id> for a live chat)
AgentDeck --send /dev/ttys003 "text"  # send text to a session through the same path the UI uses
AgentDeck --launch-test <folder>      # open a blank session and answer the trust prompt
AgentDeck --parse-usage < usage.json  # check the plan-limits parser against a saved response
AgentDeck --write-usage-script        # write the status line script without touching settings
```

## Known limits

- Live Codex tracking requires an interactive foreground process with a real terminal. New terminals appear immediately; chat details remain unavailable until a saved-thread match is established. Desktop app servers and background exec jobs are excluded, and ambiguous shared terminals are not controlled.
- Codex Chat History excludes archived, attached child, and subagent chats. Working state is inferred conservatively from locally recorded turns; older unfinished turns are unknown. Handle approval prompts and provider-specific controls in the terminal.
- Codex output-per-minute charts show observed local snapshot deltas and can be incomplete for activity before AgentDeck started or outside the bounded recent log tail.
- Codex data formats are internal and can change. Missing model, context, usage or rate-limit data is left unavailable instead of inferred from Claude values.
- LM Studio is shown through opencode terminal sessions only: chats in LM Studio's own window, and opencode sessions on other providers, are not shown. opencode's permission prompts cannot be answered from AgentDeck, and are detected on a best-effort basis.
- Controls need iTerm2.
- Holding Space to talk needs key repeat on (System Settings › Keyboard); clicking the microphone works either way. Holding Space while text is selected replaces the selection, as a typed space would; the text comes back, the selection does not.
- Dictation works only in the built app, and only in languages this Mac can recognise offline. `build.sh` signs with your Apple Development certificate when there is one (or `AGENTDECK_SIGN_IDENTITY`), so macOS keeps its permissions across rebuilds; signed ad hoc, it asks again after each rebuild.
- Slash commands (`/compact`, `/clear`, `/model`, `/effort`, `/remote-control`) are typed into the session like any other text. This is confirmed to work on an idle agent; whether a slash command takes effect while the agent is mid-turn is not confirmed.
- Questions with several parts, multi-select, or a typed answer are shown but must be answered in the terminal.
- Launching a session opens a new iTerm tab and takes keyboard focus for a moment.
- The session registry and transcript formats are undocumented and may change between Claude Code versions.
- Without the status line script, the context window size is estimated from the model.

## Layout

```
Sources/AgentDeck/
  AgentDeckApp.swift      app entry, menu bar item, CLI test flags
  SessionStore.swift      app state, polling, actions
  Scanner.swift           Claude registry, transcript tail, token counting
  CodexScanner.swift      live Codex terminals and read-only SQLite/rollout data
  CodexProcesses.swift    native interactive terminal process discovery
  OpenCodeScanner.swift   live opencode terminals on LM Studio, read-only SQLite store
  OpenCodeProcesses.swift opencode terminal process discovery
  LMStudioControl.swift   LM Studio status, start and stop through `lms`
  ClaudeHistoryScanner.swift  saved Claude chat metadata
  HistoryView.swift       search and resume saved conversations
  TerminalControl.swift   iTerm AppleScript: send, interrupt, focus, launch, trust prompt
  Environment*.swift      what a folder's session will load, and the Environment tab
  RecordedEnvironment.swift  what a chat's transcript says it was actually sent
  StackLayers.swift       the twelve layers every provider's environment is shown as
  PlanLimits.swift        Anthropic usage endpoint
  UsageHook.swift         status line script installer
  DropSupport.swift       drag-and-drop attachments, retention cleanup
  VoiceInput.swift        on-device dictation into prompt fields
  *View.swift, Components.swift, LaunchSheet.swift   UI
```
