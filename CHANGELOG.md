# Changelog

One entry per version in `VERSION`, newest first. `scripts/check.sh` fails if the current version has no entry.

## 0.17.2

- Resuming a Claude chat answers the "trust this folder" prompt, as starting one already did. The same New Session setting turns it off.
- Wrapped list items in replies are no longer cut off.

## 0.17.1

- Starting an agent while iTerm is launching uses iTerm's startup window instead of opening a second one.
- Activity shows what a working agent is doing now, as the Deck does.

## 0.17.0

- Plan limits move into the title bar as one slim bar per limit, with numbers shown past 75% or on hover.
- `--render-usage-strip` draws the strip from demo limits.

## 0.16.0

- Voice input in every prompt field: hold Space or click the microphone. Speech is recognised on the Mac.
- On macOS 26, uses Apple's newer on-device transcriber; Dictation's recogniser remains the fallback.
- `build.sh` signs with an Apple Development certificate when there is one, so permissions survive rebuilds.

## 0.15.2

- Relative times tick together, and minor updates wait while no window is visible.

## 0.15.1

- Lower background CPU: the working-chat pulse runs only while the app is in front, and transcripts are read only where they grew.

## 0.15.0

- The Environment tab shows twelve layers in the order a request is built, from what the chat's transcript records it was sent.
- Privacy Mode covers the Environment tab. `--render-environment` draws it.

## 0.14.0

- LM Studio sessions, through opencode, appear alongside Claude and Codex with the same controls.
- An LM Studio card on Overview shows the server state and loaded models, with Start and Stop.

## 0.13.0

- Midnight, a proper dark theme for the Deck, replaces Night Watch. The extra worlds from 0.12.0 are removed.

## 0.12.0

- Added four worlds beside the ship (removed in 0.13.0).

## 0.11.0

- Four more Deck themes, eight in all.
- The ship's wheel opens the bridge: who is waiting, an all-hands order, and Deck settings. The bell takes you to whoever is waiting.

## 0.10.0

- New Usage tab: Claude Code tokens over 7, 30 or 90 days by day, folder and model, with a list of what is worth changing.

## 0.9.0

- The Environment tab shows the tokens a chat carried before your first message.
- Compaction notes say why, and a large idle chat warns when it is likely to auto-compact.
- Activity and the Deck chat show the same conversation, with tool runs folded into one line.

## 0.8.1

- Toggling Privacy Mode no longer leaves the chat scrolled partway up.

## 0.8.0

- The Deck is drawn every frame, with smoother sea, weather and motion. Reduce Motion holds it still.
- Privacy Mode moves to the sidebar footer and the View menu (⇧⌘P).

## 0.7.0

- Codex sessions, Chat History with resume, a Subagents tab, and Markdown replies.
- Safer input: refused when a session's process has changed or a permission prompt is showing.
- `scripts/check.sh`, `scripts/status.sh` and a pre-push hook.

## 0.6.0

- Native macOS dashboard for Claude Code sessions, with rename, emoji, ordering, question answers and Privacy Mode.
