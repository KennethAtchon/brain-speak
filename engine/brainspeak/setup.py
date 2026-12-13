"""brain-speak setup: everything Brain Speak needs on this Mac, asked one step at a time (or answered with flags).

  1. A Python with mlx-audio for the local voices: the configured one, or a new one in
     ~/Library/Application Support/Brain Speak/venv (uv, or python3 -m venv, then pip install mlx-audio).
  2. The voices you opt into, downloaded from Hugging Face with a progress bar (resumable):
     Kokoro, about 330 MB, fast, 50+ voices; Qwen3-TTS, about 4.5 GB on disk and 8-9 GB of memory while it speaks,
     more expressive, nine voices.
  3. Which engine speaks (settings.json; the gear menu changes it later).
  4. The menu-bar app (scripts/install.sh), when Swift is here.
  5. Your agents (Claude Code, Codex, OpenCode, Gemini in Antigravity): each one found and not yet connected is offered.
  6. A test line in the chosen voice.

Without a terminal to ask in, a question takes its default: Kokoro yes, Qwen no, the app yes, agents no.
"""
from __future__ import annotations

import argparse
import json
import os
import shutil
import subprocess
import sys
from pathlib import Path

from . import state, tts

ROOT = Path(__file__).resolve().parents[2]
BIN = ROOT / "bin" / "brain-speak"
SIZES = {"kokoro": "about 330 MB", "qwen": "about 4.5 GB, and 8-9 GB of memory while it speaks"}
PITCH = {"kokoro": "fast and light, 50+ voices", "qwen": "more expressive and natural, nine voices, streams as it speaks"}


def add_parser(sub) -> None:
    setup = sub.add_parser("setup", help="download the voices you opt into, build the menu-bar app and connect your agents")
    for name in tts.ENGINES:
        setup.add_argument(f"--{name}", action=argparse.BooleanOptionalAction, default=None, help=f"download the {tts.ENGINE_NAMES[name]} voice ({SIZES[name]})")
    setup.add_argument("--engine", choices=tts.ENGINES, help="the engine that speaks")
    setup.add_argument("--app", action=argparse.BooleanOptionalAction, default=None, help="build and install the menu-bar app")
    setup.add_argument("--agents", action=argparse.BooleanOptionalAction, default=None, help="connect the agents found here")
    setup.add_argument("--yes", action="store_true", help="take every question's default without asking")
    setup.add_argument("--test", action=argparse.BooleanOptionalAction, default=True, help="speak a test line at the end")


def ask(question: str, answer: bool | None, default: bool, yes: bool) -> bool:
    if answer is not None:
        return answer
    if yes or not sys.stdin.isatty():
        return default
    reply = input(f"{question} [{'Y/n' if default else 'y/N'}] ").strip().lower()
    return default if not reply else reply.startswith("y")


def say(line: str) -> None:
    print(line, flush=True)


def has_mlx_audio(python: str | None) -> bool:
    return bool(python) and subprocess.run([python, "-c", "import mlx_audio"], capture_output=True).returncode == 0


def make_python() -> str:
    """A new venv with mlx-audio (and the English phonemizer Kokoro reads with), in the support folder."""
    venv = state.home().parent / "venv"
    python = venv / "bin" / "python"
    uv = shutil.which("uv")
    say(f"Installing mlx-audio into {venv} (a few minutes, once)...")
    if uv:
        subprocess.run([uv, "venv", "--python", "3.12", str(venv)], check=True)
        subprocess.run([uv, "pip", "install", "--python", str(python), "mlx-audio", "misaki[en]"], check=True)
    else:
        base = next((found for found in (shutil.which(name) for name in ("python3.13", "python3.12", "python3.11", "python3.10")) if found), None)
        if base is None:
            raise SystemExit("Brain Speak needs Python 3.10 or newer (brew install python@3.12, or install uv) for its local voices.")
        subprocess.run([base, "-m", "venv", str(venv)], check=True)
        subprocess.run([str(python), "-m", "pip", "install", "--upgrade", "pip", "mlx-audio", "misaki[en]"], check=True)
    return str(python)


def download(name: str, python: str) -> bool:
    """Fetch the engine's model into the Hugging Face cache (or confirm the configured folder), with a progress bar."""
    if tts.installed(name):
        say(f"  {tts.ENGINE_NAMES[name]} is already downloaded ({tts.model_folder(name)}).")
        return True
    if Path(tts.model_id(name)).expanduser().is_dir():
        say(f"  {tts.model_id(name)} is configured for {tts.ENGINE_NAMES[name]} but holds no weights.")
        return False
    say(f"Downloading {tts.ENGINE_NAMES[name]} ({tts.model_id(name)}, {SIZES[name].split(',')[0]})...")
    code = "import sys\nfrom huggingface_hub import snapshot_download\nprint(snapshot_download(sys.argv[1]))"
    result = subprocess.run([python, "-c", code, tts.model_id(name)], env=tts.mlx_env())
    return result.returncode == 0 and tts.installed(name)


def write_config(python: str) -> None:
    path = state.home().parent / "config.json"
    config = state.read_state(path)
    config["mlx_python"] = python
    if os.environ.get("BRAIN_SPEAK_HF_HOME"):
        config["hf_home"] = os.environ["BRAIN_SPEAK_HF_HOME"]
    state.write_state(path, config)


def set_engine(name: str) -> None:
    path = state.home() / "settings.json"
    state.write_state(path, state.read_state(path) | {"engine": name})


# ---- agents: how to tell one is connected, and the documented command that connects it ----

def text_of(*paths: Path) -> str:
    return "".join(path.read_text(errors="ignore") for path in paths if path.is_file())


def agents() -> list[dict]:
    home = Path.home()
    found = []
    if shutil.which("claude"):
        found.append({"name": "Claude Code", "connected": "brain-speak" in text_of(home / ".claude/settings.json", home / ".claude/plugins/installed_plugins.json"),
                      "commands": [["claude", "plugin", "marketplace", "add", "KennethAtchon/brain-speak"], ["claude", "plugin", "install", "brain-speak@brain-speak"]]})
    if shutil.which("codex"):
        found.append({"name": "Codex", "connected": "brain-speak" in text_of(home / ".codex/config.toml"),
                      "commands": [["codex", "mcp", "add", "brain-speak", "--", str(BIN), "mcp"]]})
    if shutil.which("opencode"):
        config = home / ".config/opencode"
        found.append({"name": "OpenCode", "connected": "brain-speak" in text_of(config / "opencode.json", config / "opencode.jsonc"),
                      "commands": [["opencode", "mcp", "add", "--global", "brain-speak", "--", str(BIN), "mcp"]]})
    if shutil.which("agy"):
        listed = subprocess.run(["agy", "plugin", "list", "--json"], capture_output=True, text=True).stdout
        found.append({"name": "Gemini (Antigravity)", "connected": "brain-speak" in listed, "commands": [["agy", "plugin", "install", str(ROOT)]]})
    return found


def connect_agents(answer: bool | None, yes: bool) -> None:
    for agent in agents():
        if agent["connected"]:
            say(f"  {agent['name']}: connected.")
            continue
        if not ask(f"Connect {agent['name']} (adds the speak tool)?", answer, False, yes):
            say(f"  {agent['name']}: skipped. Later: {' && '.join(' '.join(command) for command in agent['commands'])}")
            continue
        for command in agent["commands"]:
            if subprocess.run(command).returncode != 0:
                say(f"  {agent['name']}: `{' '.join(command)}` failed; run it yourself to see why.")
                break
        else:
            say(f"  {agent['name']}: connected.")


def run(args: argparse.Namespace) -> int:
    say("Brain Speak setup\n")
    python = tts.mlx_python()
    if not has_mlx_audio(python):
        if not ask("Install mlx-audio for the local voices (Apple Silicon)? Without it Brain Speak uses macOS `say`.", None, True, args.yes):
            python = None
        else:
            python = make_python()
    if python:
        write_config(python)
        say(f"Voices run in {python}\n")
        for name in tts.ENGINES:
            wanted = ask(f"Download the {tts.ENGINE_NAMES[name]} voice ({SIZES[name]}; {PITCH[name]})?", getattr(args, name),
                         name == "kokoro" or tts.installed(name), args.yes)
            if wanted and not download(name, python):
                say(f"  The {tts.ENGINE_NAMES[name]} download did not finish; run setup again to resume it.")
    ready = [name for name in tts.ENGINES if python and tts.installed(name)]
    current = tts.engine()
    chosen = args.engine or current
    if not args.engine and "qwen" in ready and current != "qwen":
        chosen = "qwen" if ask("Speak with Qwen? (Kokoro stays as the fast one; switch any time in the gear menu)", None, False, args.yes) else current
    if chosen not in ready and ready:
        chosen = ready[0]
    if ready:
        set_engine(chosen)
        say(f"\nSpeaking with {tts.ENGINE_NAMES[chosen]}.")
    if sys.platform == "darwin" and shutil.which("swift") and ask("\nBuild and install the menu-bar app (replay, pause, per-tab voices)?", args.app, True, args.yes):
        environment = os.environ | ({"BRAIN_SPEAK_MLX_PYTHON": python} if python else {})
        if subprocess.run([str(ROOT / "scripts" / "install.sh")], env=environment).returncode != 0:
            say("The app did not build; see the output above.")
    say("\nAgents:")
    connect_agents(args.agents, args.yes)
    if args.test:
        from . import speech
        say("\nTesting the voice...")
        result = speech.speak("Brain Speak is set up. This is how your updates will sound.", None, kind="approval")
        say(f"  {result.get('status')} with {tts.ENGINE_NAMES.get(result.get('backend', ''), result.get('backend'))}")
    return 0
