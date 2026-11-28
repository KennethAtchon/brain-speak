---
name: talk-to-me
description: Speak to the user out loud through their speakers with Brain Speak. Use when the user wants the terminal or the agent (Claude, Gemini) to talk, read replies aloud, give spoken/voice/audio updates or notifications, text-to-speech, "tell me when it's done", or says "quiet this session" / "voice on".
---

# Talk to me

Brain Speak gives you a `speak` tool (MCP server `brain-speak`). It says text out loud on the user's Mac.

- Call `speak` once per meaningful update: a finished task, a result, a question you need answered,
  something that failed. Not for every step.
- Write for the ear: one to four plain sentences. No markdown, code, file paths, URLs or lists.
- Pass your `session_id` when the session context gives one; it keeps this tab's mute setting.
- The tool returns at once. `suppressed` is by design: a busy update is saved for the user to hear later, quiet and duplicate ones are dropped. Never retry.
- "quiet this session" mutes this tab, "voice on" unmutes it; the user can also mute it in the menu bar.

If the tool is missing, the user can install it with
`claude plugin marketplace add KennethAtchon/brain-speak && claude plugin install brain-speak@brain-speak`
(Gemini in the Antigravity CLI: `agy plugin install <checkout>`), or run `bin/brain-speak say "text"` from https://github.com/KennethAtchon/brain-speak.
