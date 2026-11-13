# Brain Speak

**One local voice for many AI coding agents.** Run Claude Code, Codex and OpenCode in five terminal tabs at
once; they take turns talking to you through one speaker, and a menu-bar popover shows who is speaking, what
they said, and lets you replay, pause, mute or jump to any tab.

![Brain Speak popover](docs/screenshot.png)

Most "make Claude talk" tools read every reply aloud. Brain Speak is built for running several agents at once:

- **The model decides what's worth saying.** Agents call a `speak` tool (MCP) with a short spoken update;
  everything else stays text.
- **One voice, no pile-up.** If an update arrives while another is playing, it is dropped instead of
  queued (a queue of stale progress is worse than silence). The tab shows "1 skipped while busy"; click it to hear it.
- **Duplicates play once**, and a muted tab never speaks (muting mid-sentence stops it).
- **Replay the last three updates**, with a real waveform, scrubber, ±10 s and speed (0.8×–2×).
- **Per-tab control**: every open agent tab is listed by tool (Claude Code / Codex / OpenCode) with its
  status (Speaking, Working, Idle), a mute switch and a button that brings its iTerm2 or Terminal tab to the front.
- **Local and free.** Kokoro-82M through [MLX-Audio](https://github.com/Blaizzy/mlx-audio) on Apple Silicon,
  macOS `say` as the fallback. No API keys, nothing leaves your Mac.

## Install

Requires macOS 14+ and the Swift toolchain (Xcode or Command Line Tools). The engine is plain Python 3 (stdlib only).

```bash
git clone https://github.com/KennethAtchon/brain-speak && cd brain-speak
pip install mlx-audio            # optional: Kokoro voice (Apple Silicon); otherwise macOS `say` is used
scripts/install.sh               # builds ~/Applications/Brain Speak.app and starts it at login
bin/brain-speak say "Hello from Brain Speak"
```

If mlx-audio lives in its own virtualenv, point the installer at it:
`BRAIN_SPEAK_MLX_PYTHON=/path/to/venv/bin/python scripts/install.sh` (and `BRAIN_SPEAK_HF_HOME` for a
non-default Hugging Face cache). The voice list in the popover comes from the Kokoro model in that cache.

## Connect your agents

**Claude Code**: add the MCP server and the session hook (the hook labels the tab with its folder and title):

```bash
claude mcp add brain-speak -- /path/to/brain-speak/bin/brain-speak mcp
```

```jsonc
// ~/.claude/settings.json
{
  "hooks": {
    "SessionStart": [{ "hooks": [{ "type": "command", "command": "/path/to/brain-speak/bin/brain-speak register --event session --remind" }] }],
    "UserPromptSubmit": [{ "hooks": [{ "type": "command", "command": "/path/to/brain-speak/bin/brain-speak register --event prompt --remind" }] }]
  }
}
```

`--remind` tells the model to use the `speak` tool and passes its session id. Typing "quiet this session"
or "voice on" as a prompt mutes or unmutes that tab.

**Codex**: `codex mcp add brain-speak -- /path/to/brain-speak/bin/brain-speak mcp`. Codex sets
`CODEX_THREAD_ID`, so each thread gets its own row.

**OpenCode**: add an MCP entry to `opencode.json`:

```json
{ "mcp": { "brain-speak": { "type": "local", "command": ["/path/to/brain-speak/bin/brain-speak", "mcp"] } } }
```

**Anything else** can shell out: `brain-speak say "text" --session-id <id> --background`.

## How it works

```
agent ──speak──▶ brain-speak engine ──────────────▶ Brain Speak.app (menu bar)
                 │ quiet? busy? duplicate?          │ plays the WAV (AVAudioPlayer):
                 │ Kokoro / say → recent/<id>.wav   │ pause, seek, speed, waveform
                 └ requests/<id>.json  ─────────────┘ reports playback.json
                   (no app running → afplay)
```

The engine and the app share one folder, `~/Library/Application Support/Brain Speak/voice`
(override with `BRAIN_SPEAK_HOME`): `sessions/` (one file per agent session: tab, folder, title, mute,
skipped updates), `recent/` (the last three WAVs), `settings.json` (voice, speed), `control.json` (pause),
`playback.json` (what is playing). A file lock gives one speaker; the app's heartbeat (`app.json`) decides
whether it or `afplay` plays.

Open tabs come from Claude Code's live session registry (`~/.claude/sessions`) and from each agent process
still alive on its terminal; a `/clear` keeps the tab's mute.

## Develop

```bash
python3 -m unittest discover -s engine/tests     # engine rules
cd app && swift build -c release
.build/release/BrainSpeak --snapshot /tmp/popover.png   # render the popover with sample data
```

`docs/design/mock.png` is the design the popover was built from.

## License

MIT
