# Brain Speak: make your terminal talk to you

[![KennethAtchon/brain-speak MCP server](https://glama.ai/mcp/servers/KennethAtchon/brain-speak/badges/score.svg)](https://glama.ai/mcp/servers/KennethAtchon/brain-speak)

**Text-to-speech for Claude Code, Codex, OpenCode and Gemini (Antigravity CLI) on macOS.** Your AI coding agent says short updates out
loud ("the build passed", "I need your answer on the schema") in a natural local voice, so you can look away
from the terminal. Run five agent tabs at once and they take turns through one speaker. A menu-bar popover
shows who is speaking and what they said, and lets you replay, pause, mute or jump to any tab.

Free and local: two neural voices on Apple Silicon, fast Kokoro-82M or the more expressive Qwen3-TTS (macOS `say` as
fallback), no API keys, no cloud. `brain-speak setup` downloads the ones you opt into.

```
/plugin install brain-speak --marketplace KennethAtchon/brain-speak
```

![Brain Speak popover: now playing, recent replays, agent tabs](docs/screenshot.png)

Most "make Claude talk" tools read every reply aloud. Brain Speak is built for running several agents at once:

- **The model decides what's worth saying.** Agents call a `speak` tool (MCP) with a short spoken update;
  everything else stays text.
- **One voice, nothing dropped.** An update that arrives while another is playing waits its turn and plays
  next; only muting a tab, or Mute all, silences one. An update still waiting after 20 minutes, or one you
  paused that a newer update cut off, is saved, audio and all, as *skipped*. The menu-bar icon shows how
  many you have not heard, Recent pins them on top, and **Play all** (or ⌃⌥S) catches you up oldest first.
  Your own replays are never cut off by new speech: it waits for them.
- **Duplicates play once**, and a muted tab never speaks (muting mid-sentence stops it).
- **Replay the last 20 updates**, with a real waveform, scrubber, ±10 s and speed (0.8×–2×). Recent shows
  the newest five; older ones are pruned with their audio (heard ones first, unheard skipped ones last).
- **Four layouts**, picked under Look in the gear menu: **Classic** (player, Recent and Agents), **Command Deck** (a
  wide two-pane view: the voice thread with your last answer and the skipped queue beside an agent switchboard with
  tabs waiting on you pinned on top), **Studio Mixer** (the update playing over a grid of agent tiles, their state in
  their borders) and **Spotlight** (keyboard first: ⌘1–⌘4 pick the tab your voice reply goes to, and one voice timeline
  replaces the Recent and Agents split).
- **Themes**: Brain Speak's own look or any of OpenCode's 33 themes (Catppuccin, Dracula, Gruvbox, Nord, Tokyo Night,
  Orng and more, imported from OpenCode's MIT-licensed theme files by `scripts/import-opencode-themes.py`), picked in
  the gear menu; every dropdown is Brain Speak's own, a short scrolling list that opens on your current choice.
- **Per-tab control**: every open agent tab is listed by tool (Claude Code / Codex / OpenCode / Gemini) with its
  status (Speaking, Working, Idle, Muted), its own updates (click the row), its skipped count, a mute switch
  and a button that brings its iTerm2 or Terminal tab to the front.
- **Resume closed sessions**: tabs closed in the last two days stay listed with a **Resume** button that
  opens a new terminal tab running `claude --resume` (or `codex resume`, `opencode --session`, `agy --conversation`) in the
  session's folder, with the switches and experimental flags it was started with.
- **Holds speech while you talk**: when an app is recording from the microphone (a call, dictation), new
  updates wait until it stops, and five seconds more, instead of playing over you (Hold for mic). After you prompt
  a tab (typed, dictated or by voice reply), the other tabs wait up to 45 seconds for its answer, so the agent you
  are talking to answers first. Optional: say the project name first, so you can tell tabs apart by ear.
- **Talk back.** When a live update from Claude Code, Codex, OpenCode or Gemini finishes, Brain Speak chimes and
  gives you ten seconds to start speaking. [OpenWhispr](https://github.com/OpenWhispr/openwhispr)'s local model
  transcribes your reply. After a moment to cancel (Cancel or ⌃⌥.), it goes back to the same session,
  via the local OpenCode service if there is no terminal tab,
  so you can go back and forth without touching the keyboard. The agent's answer is never skipped: for five
  minutes after you reply, its updates wait for the speaker. ⌃⌥V replies to the newest update at any time.
  Guards: it never types into a tab whose screen (or Claude's own session registry) shows an approval
  prompt, since Return there would approve it; it does not listen while another app records (OpenWhispr
  dictation, a call) or plays sound (a video, whose words the mic would hear); and it checks the tab took
  your words, copying them for you if it did not. Your replies are saved with the updates.
- **Two voice engines**, switched in the gear menu: **Kokoro** (about 330 MB, a ten-second update ready in under half
  a second) or **Qwen3-TTS** (1.7B, about 4.5 GB on disk and 8-9 GB of memory while it speaks; more natural and
  expressive). Qwen makes speech about twice as fast as real time, so it streams: the menu-bar app starts playing an
  update's first audio within about half a second and plays the rest as it is made. Each engine keeps its own voices.
- **A voice per tab**: each open tab speaks with its own voice of the engine in use (your main voice first: Kokoro's
  American and British voices, or Qwen's nine speakers, all of whom read English), so you can
  tell agents apart by ear. Right-click a tab to pick its voice; turn it off in the gear menu.
- **Approval alerts**: when Claude Code stops to ask permission, you hear "azelify needs your permission to
  use Bash." It waits for the current update rather than being skipped (Notification hook).
- **Fast**: the engine stays loaded in a small background server, so an update is ready in a fraction of a
  second instead of reloading the model each time (about 2.5 s); it exits after 30 idle minutes.
- **Shortcuts anywhere**: ⌃⌥P pause/resume, ⌃⌥. stop (or cancel a reply), ⌃⌥R replay the latest, ⌃⌥S play
  skipped, ⌃⌥V reply by voice.
- **Local and free.** Kokoro-82M and Qwen3-TTS (Apache-2.0) through [MLX-Audio](https://github.com/Blaizzy/mlx-audio) on Apple Silicon,
  macOS `say` as the fallback. No API keys, nothing leaves your Mac.

## Install

**Claude Code, one step** (adds the `speak` MCP tool, the session hook and a `talk-to-me` skill):

```
/plugin install brain-speak --marketplace KennethAtchon/brain-speak
```

or from a shell: `claude plugin marketplace add KennethAtchon/brain-speak && claude plugin install brain-speak@brain-speak`.
Claude can talk right away (through `afplay`); the menu-bar app below adds replay, skipped updates, pause and per-tab mute.

**Gemini in the Antigravity CLI (`agy`), one step** (the same `speak` tool, hooks and skill, as an Antigravity plugin):

```bash
git clone https://github.com/KennethAtchon/brain-speak && agy plugin install ./brain-speak
```

Its hooks label the tab with its folder and the title Antigravity gives the conversation, show it as Working until
the turn stops, and tell Gemini to use `speak` (once at the start; again only when you say "quiet this session" or
"voice on").

**Menu-bar app and local voices, one command** (macOS 14+ and Xcode, whose Swift builds SwiftUI's macros where the Command Line Tools' does not; the engine is plain Python 3):

```bash
git clone https://github.com/KennethAtchon/brain-speak && cd brain-speak
bin/brain-speak setup
```

Setup asks one step at a time: install mlx-audio (in its own venv when no Python here has it), download Kokoro
(yes by default) and Qwen3-TTS (no by default; it is large), pick the engine that speaks, build and start the
menu-bar app, connect the agents it finds (Claude Code, Codex, OpenCode, Gemini) that are not connected yet, and
speak a test line. Downloads show progress and resume if interrupted. Flags answer without asking:
`bin/brain-speak setup --kokoro --qwen --engine qwen --app --no-agents --yes`.

By hand: `pip install mlx-audio` (optional; otherwise macOS `say` is used), then `scripts/install.sh`. If mlx-audio
lives in its own virtualenv, point the installer at it: `BRAIN_SPEAK_MLX_PYTHON=/path/to/venv/bin/python
scripts/install.sh` (and `BRAIN_SPEAK_HF_HOME` for a non-default Hugging Face cache). The voice lists in the popover
come from the models in that cache (`BRAIN_SPEAK_KOKORO_MODEL` and `BRAIN_SPEAK_QWEN_MODEL`, or `model` and
`qwen_model` in config.json, name other models or local folders).

## Connect your agents

**Claude Code** (if you did not use the plugin): add the MCP server and the session hook (the hook labels the tab with its folder and title):

```bash
claude mcp add brain-speak -- /path/to/brain-speak/bin/brain-speak mcp
```

```jsonc
// ~/.claude/settings.json
{
  "hooks": {
    "SessionStart": [{ "hooks": [{ "type": "command", "command": "/path/to/brain-speak/bin/brain-speak register --event session --remind" }] }],
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/path/to/brain-speak/bin/brain-speak register --event prompt --remind" }] }],
    "Notification": [{ "matcher": "permission_prompt|elicitation_dialog", "hooks": [{ "type": "command", "command": "/path/to/brain-speak/bin/brain-speak notify" }] }]
  }
}
```

`--remind` tells the model to use the `speak` tool and passes its session id; `notify` speaks approval requests. Typing "quiet this session"
or "voice on" as a prompt mutes or unmutes that tab.

**Codex**: `codex mcp add brain-speak -- /path/to/brain-speak/bin/brain-speak mcp`. Codex sets
`CODEX_THREAD_ID`, so each thread gets its own row.

**OpenCode**: add an MCP entry to `opencode.json`:

```json
{ "mcp": { "brain-speak": { "type": "local", "command": ["/path/to/brain-speak/bin/brain-speak", "mcp"] } } }
```

**Gemini (Antigravity CLI)** without the plugin: `agy mcp add brain-speak /path/to/brain-speak/bin/brain-speak mcp`, and
the hooks in `~/.gemini/config/hooks.json`:

```json
{
  "brain-speak": {
    "SessionStart": [{ "command": "/path/to/brain-speak/bin/brain-speak register --event session --remind" }],
    "PreInvocation": [{ "command": "/path/to/brain-speak/bin/brain-speak register --event prompt --remind" }],
    "Stop": [{ "command": "/path/to/brain-speak/bin/brain-speak register --event stop" }]
  }
}
```

**Anything else** can shell out: `brain-speak say "text" --session-id <id> --background`.

## FAQ

**How do I make my terminal talk to me?** Install Brain Speak (above). Your agent calls its `speak` tool and
you hear the update through your speakers. From any script: `bin/brain-speak say "Deploy finished"`.

**Can Claude Code read its responses out loud?** Yes. Claude Code's built-in `/voice` is speech-to-text (you
talk, it types). Brain Speak is the other direction: Claude talks back. It speaks a short spoken version
chosen by the model, not the whole reply with code and markdown.

**How do I get a voice notification when Claude Code (or Codex) finishes?** The plugin's hook tells Claude to
speak when it finishes something meaningful, fails, or needs your input. You hear it even when another app is in front.

**Does it work with several agents at once?** That is what it is for. Updates take turns through one voice:
an update that arrives while another is playing waits and plays next, so nothing is talked over and nothing
is dropped, and the tab you just prompted answers before the others. Each tab can be muted on its own, or all at once with Mute all.

**Is it free? Does it send my code anywhere?** Free and MIT-licensed. Speech is generated on your Mac
(Kokoro or Qwen3-TTS through MLX-Audio, or macOS `say`). Nothing is sent to a server.

**Which voices?** With Kokoro, all the voices in your local model (American and British English and more); with
Qwen, its nine speakers (Ryan, Aiden, Vivian, Serena, Ono Anna, Uncle Fu, Eric, Dylan, Sohee). Pick the main voice in
the footer and a tab's own voice by right-clicking it. Playback speed 0.8× to 2×.

**Kokoro or Qwen?** Kokoro is instant and light. Qwen sounds more like a person and follows tone, and needs a
recent Apple Silicon Mac with memory to spare (8-9 GB while it speaks; its server quits after 30 idle minutes).

**In an IDE or a desktop app?** Yes: Claude Code in the Claude app or in Cursor or VS Code (the extension or the built-in
terminal), Codex in the ChatGPT app or an IDE, and Gemini in the Antigravity IDE speak like a terminal tab and are listed
as open tabs, marked with the app ("in Cursor"), with their own mute and voice. The arrow brings that app forward (an app's
windows cannot be picked out from outside, so it shows the app, not the one session). Nothing can type into those apps from
outside, so after their updates Brain Speak does not listen for a reply; ⌃⌥V still takes one, copies it and brings the app
forward for you to paste. A closed one resumes in a terminal tab without the app's own switches.

**OpenCode in its desktop app?** Its sessions are tabs inside the OpenCode window, not terminal tabs. Brain Speak shows
them with OpenCode's own icon, the arrow brings OpenCode forward on that session's project (OpenCode's links open a
project, not one session), and voice replies go to the session through the local OpenCode service.

**Subagents?** Silent unless you ask to hear them. A subagent, and a run another agent starts (a headless `claude -p`
or `codex exec`, such as a reviewer a script runs), follows its parent tab's mute and only speaks once you turn its tab's
helpers on: `brain-speak subagents on --session-id <the tab's session>` (`off` silences them again; a `/clear` starts
silent). Then it is heard in its parent's tab, as the parent's session, and its update is
labelled with it ("Explore subagent"), with no voice reply offered. It is never an agent of its own in the menu bar, in any
layout: no row, tile, chip, voice or mute switch. Its tab reads Working while it works, with "3 subagents" in the tab's
second line (Classic, Command Deck) or tooltip (Studio Mixer, Spotlight), and muting the tab mutes it. Gemini, Codex and
OpenCode run a subagent as a conversation of its own, so Brain Speak reads who spawned it from their own records
(Antigravity's index, Codex's `state_*.sqlite`, OpenCode's `opencode.db`). Claude Code's hooks see a subagent's tool calls
(`agent_type`); a hook that sees one call `speak` runs `brain-speak mark-speaker --session-id <parent> --subagent
<type> --text <its text>` first, or the caller passes `subagent` to `speak` / `brain-speak say --subagent`. In
OpenCode a subagent runs in a child session, named from that session's agent.

**Can I answer by voice?** Yes, with OpenWhispr installed and its local model selected (it runs the
transcription server Brain Speak uses). macOS asks once for microphone access. Replies go to Claude Code,
Codex, OpenCode and Gemini tabs in iTerm2 or Terminal (a session open in an IDE or desktop app gets the reply copied
for pasting); turn the mic button in the popover off to stop listening after updates.

**Linux or Windows?** The engine is portable Python; the menu-bar app and the defaults (`say`, `afplay`) are macOS only for now.

**How do I stop it?** Press ⌃⌥. to stop the current update or ⌃⌥P to pause it (a pause holds that one update;
the next still plays). Say "quiet this session" in the chat, flip the tab's switch in the menu bar, or press Mute all
(it also reaches agents running with no terminal tab of their own, such as a `codex exec` another agent started).
To turn Brain Speak off, quit the menu-bar app: what is playing stops, updates waiting their turn are dropped, and
nothing speaks (not even through `afplay`) until you open the app again. Without the app, `bin/brain-speak off` and
`bin/brain-speak on` do the same.

## How it works

```
agent ──speak──▶ brain-speak engine ──────────────▶ Brain Speak.app (menu bar)
                 │ muted? duplicate? else waits     │ plays the WAV (AVAudioPlayer):
                 │ Kokoro / Qwen / say → <id>.wav   │ pause, seek, speed, waveform
                 │ (Qwen streams → <id>.pcm first)  │ (a stream: AVAudioEngine as it grows)
                 └ requests/<id>.json  ─────────────┘ reports playback.json
                   (no app running → afplay; app quit → off.json: silent)
```

The engine and the app share one folder, `~/Library/Application Support/Brain Speak/voice`
(override with `BRAIN_SPEAK_HOME`): `sessions/` (one file per agent session: tab, folder, title, mute, how
it was launched; closed ones are forgotten after two days), `recent/` (the last 20 updates and their WAVs,
skipped ones marked), `settings.json` (engine, voices, speed, announce, hold for mic), `control.json` (which update is paused),
`playback.json` (what is playing). A file lock gives one speaker; the app's heartbeat (`app.json`) decides
whether it or `afplay` plays.

Open tabs come from Claude Code's live session registry (`~/.claude/sessions`) and from each agent process
still alive on its terminal; a `/clear` keeps the tab's mute. A process counts as a tab only while a terminal tab runs
it: one left behind by a closed tab (adopted by launchd), or one another tool runs in a pseudo-terminal of its own (agy
starting `claude -p`), is not a tab, so closing a terminal moves its session to Recently closed at once. A process with
no terminal counts as a tab open in an app when a regular app (one with a Dock icon) sits above it and no other agent
process sits in between: the Claude app, Cursor, the ChatGPT app, Antigravity, but not a `claude -p` or `codex exec`
another agent started. A Claude process there is one session, open while it lives (its registry entry is
`kind: interactive`); Codex's app server and Antigravity's language server run every conversation of the app in one
process, so each of those counts while it was active in the last three hours, and a new conversation there does not take
another one's mute. A Claude tab in an IDE's built-in terminal, or in a terminal app other than iTerm2 and Terminal, is
marked with that app too, since only those two can be scripted by tty. A session in
the OpenCode app (no terminal) counts while the app runs and the session was active in the last three hours. Since
OpenCode 2, `opencode` in a terminal is a client of its background service (`opencode serve --service`), which runs the
agents and their MCP servers, so a session records the service, not a terminal: it shows in the tab of the OpenCode
client started on it (`--session`), else the newest one in its folder, while it has been active since that client
started (`BrainSpeak --list-tabs` prints what the app sees). Gemini tabs are told apart by their Antigravity
conversation id, and their hooks record Working and Idle, which the menu bar shows and voice replies check. The
Antigravity IDE's hooks name no folder, so its title and workspace come from the IDE's own index
(`~/.gemini/antigravity/conversation_summaries.db`), as agy's come from `~/.gemini/antigravity-cli/`; one outside
a project has no folder (the hooks run in Antigravity's config folder, which is not the conversation's).

## Develop

```bash
python3 -m unittest discover -s engine/tests     # engine rules
cd app && swift build -c release
.build/release/BrainSpeak --snapshot /tmp/popover.png [agents] [deck|mixer|spotlight] [--theme orng]   # the popover with sample data
.build/release/BrainSpeak --snapshot-menu /tmp/menus.png   # the dropdowns
.build/release/BrainSpeak --listen-test   # listen once like a voice reply, transcribe through OpenWhispr, type nothing
```

`docs/design/mock.png` is the design the popover was built from.

## License

MIT
