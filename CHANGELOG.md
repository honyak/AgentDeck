# Changelog

One entry per version in `VERSION`, newest first. `scripts/check.sh` fails if the current version has no entry.

## 0.18.5

- Message boxes handle long text. They grow to a set number of whole lines (more than before) and then scroll, so every part of a long message or paste can be reached and edited; the New Session sheet is wider and grows with its task.
- Typing no longer slows down as a message gets longer. In the Activity tab a keystroke in a 3,000-character draft took about 65 ms and now takes about 13 ms; in the Deck's chat, 33 ms and now 3 ms.
- Dictation keeps the words being heard in view when the message is longer than its box.

## 0.18.4

- The "trust this folder" prompt is answered again. Claude Code 2.1.352 prints the dialog's "enter to confirm · esc to cancel" line in lower case, and the exact match on the capitalised line left every new tab waiting.
- If the prompt stays up in a form that is not recognised, a notice in the window says it needs answering by hand, so the tab is not left waiting unseen.

## 0.18.3

- The "trust this folder" prompt is found wherever it is drawn. In a new tab it sits at the top with the rest of the screen empty, and only the bottom rows were being read, so it went unanswered in most new tabs and resumes.
- When iTerm is closed, the first launch or resume goes into its startup window again. Empty rows were counted as output, so that window always looked used and a second tab was opened beside it.

## 0.18.2

- Each colour has one meaning. Usage meters (plan limits and context) are grey with room left, then yellow, then red; the gradient in the title bar is gone.
- A limit on one model carries that model's colour, matching its badge. Providers are shown by name rather than colour.

## 0.18.1

- The "trust this folder" prompt is answered in Claude Code's current layout, where the options are unnumbered and "No, exit" comes first; the cursor is moved to Yes from wherever it starts.
- Resuming or launching while iTerm is closed waits for its startup window's shell before typing, so the first click no longer leaves an empty tab.

## 0.18.0

- Launch and resume commands are written to a private script file and run with one fixed typed line, so folder names never reach the shell as keystrokes.
- Folders, session IDs, names and dropped files containing control characters or backslashes are refused.
- Answering the "trust this folder" prompt is off by default, matches only Claude Code's own dialog for the folder being opened, and on resume applies only to the home folder.
- Plan limits from Anthropic's usage endpoint are off by default.
- Links in replies open only web and mail addresses.
- `--send` and `--launch-test` exist only in debug builds. `build.sh` signs with the hardened runtime.
- The status line installer keeps a symlinked `settings.json` and its permissions. Prompt and drop files are private to your user.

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
