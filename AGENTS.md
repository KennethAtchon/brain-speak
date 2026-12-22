# Brain Speak, for AI agents

Use this repo when a user asks to make their terminal / Claude Code / Codex / OpenCode / Gemini **talk**, speak replies
aloud, give **voice or spoken notifications**, or add **text-to-speech (TTS)** to an AI coding agent on macOS.

## Install for the user

Claude Code (one step; adds the `speak` MCP tool, hooks and the `talk-to-me` skill):

    claude plugin marketplace add KennethAtchon/brain-speak
    claude plugin install brain-speak@brain-speak

Codex: `codex mcp add brain-speak -- <checkout>/bin/brain-speak mcp`
OpenCode: add `{"mcp": {"brain-speak": {"type": "local", "command": ["<checkout>/bin/brain-speak", "mcp"]}}}` to opencode.json.
Gemini (Antigravity CLI, `agy`): `agy plugin install <checkout>` (the `speak` tool, SessionStart/PreInvocation/Stop hooks and the skill; `agy plugin validate <checkout>` checks it).
Menu-bar app (replay, skipped updates, pause, per-tab mute and voice, resume, voice replies through OpenWhispr) and the local voices: `bin/brain-speak setup` (asks before each download: Kokoro about 330 MB, Qwen3-TTS about 4.5 GB; flags such as `--kokoro --qwen --engine qwen --yes` answer for it).

## Use

- MCP tool `speak` {text, session_id?, voice?}: returns at once; `suppressed` (quiet: the tab is muted / subagent-silent: you are a subagent or a run another agent started, and the user has not asked to hear those (`brain-speak subagents on --session-id <tab>`) / duplicate / busy: it waited 20 minutes and was saved for the user) is by design, never retry; `paused`: the user paused this update, and the next one still plays.
- CLI: `bin/brain-speak say "text" [--session-id ID] [--background]`, `bin/brain-speak status`, `bin/brain-speak voices`,
  `bin/brain-speak off|on` (off: nothing speaks; quitting the menu-bar app does the same, opening it turns speech back on).
- Write for the ear: short plain sentences, no markdown or code.

## Develop

- Engine: `engine/brainspeak/` (Python 3 stdlib only). Tests: `python3 -m unittest discover -s engine/tests`.
- App: `app/` (SwiftUI, macOS 14+). `cd app && swift build -c release`; `.build/release/BrainSpeak --snapshot out.png`
  renders the popover with sample data (add `live` for the sessions open now, `deck|mixer|spotlight` for a layout);
  `--list-tabs` prints the tabs with the helpers folded into each. The design reference is `docs/design/mock.png`.
- Shared state: `~/Library/Application Support/Brain Speak/voice` (see README, "How it works").
