"""Text to a WAV file. Kokoro-82M through MLX-Audio when available (Apple Silicon), macOS `say` otherwise.

Every backend writes a WAV, so the app can draw its waveform, seek it and replay it. Kokoro runs warm
in kokoro_server.py once it has been started; until then (and if it fails) each update loads the model
in its own process.
"""
from __future__ import annotations

import json
import os
import shutil
import socket
import subprocess
import sys
import tempfile
from pathlib import Path

from . import state

DEFAULT_MODEL = "mlx-community/Kokoro-82M-bf16"
WARM_SOCKET = "kokoro.sock"
WARM_TIMEOUT_SECONDS = 120


def kokoro_python() -> str | None:
    """The Python that has mlx-audio installed: BRAIN_SPEAK_MLX_PYTHON, config.json, or this interpreter."""
    for candidate in (os.environ.get("BRAIN_SPEAK_MLX_PYTHON"), state.config().get("mlx_python")):
        if candidate and Path(candidate).exists():
            return candidate
    try:
        import importlib.util
        if importlib.util.find_spec("mlx_audio") is not None:
            return sys.executable
    except (ImportError, ValueError):
        pass
    return None


def kokoro_env() -> dict:
    environment = os.environ.copy()
    hf_home = os.environ.get("BRAIN_SPEAK_HF_HOME") or state.config().get("hf_home")
    if hf_home:
        environment["HF_HOME"] = hf_home
    return environment


def kokoro_model() -> str:
    return os.environ.get("BRAIN_SPEAK_KOKORO_MODEL") or state.config().get("model") or DEFAULT_MODEL


def voices() -> list[str]:
    """Voices of the Kokoro model in the local Hugging Face cache (read from the model, never a hand-kept list)."""
    hf_home = Path(kokoro_env().get("HF_HOME") or Path.home() / ".cache/huggingface")
    snapshots = hf_home / "hub" / ("models--" + kokoro_model().replace("/", "--")) / "snapshots"
    names = {path.stem for path in snapshots.glob("*/voices/*.safetensors")}
    return sorted(names)


def kokoro(text: str, voice: str, output: Path) -> None:
    python = kokoro_python()
    if python is None:
        raise FileNotFoundError("mlx-audio is not installed (pip install mlx-audio), or set BRAIN_SPEAK_MLX_PYTHON")
    if warm_kokoro(text, voice, output):
        return
    start_warm_kokoro(python)
    cold_kokoro(python, text, voice, output)


def warm_kokoro(text: str, voice: str, output: Path) -> bool:
    """Ask the warm server; False when none is running or it failed, so the caller takes the cold path."""
    request = {"text": text, "voice": voice, "lang_code": voice[:1] or "a", "output": str(output)}
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(WARM_TIMEOUT_SECONDS)
            client.connect(str(state.home() / WARM_SOCKET))
            client.sendall((json.dumps(request) + "\n").encode())
            reply = json.loads(client.makefile().readline() or "{}")
    except (OSError, ValueError):
        return False
    if reply.get("ok") and output.exists():
        return True
    print(f"brain-speak: warm Kokoro failed ({reply.get('error')}); loading it for this update", file=sys.stderr)
    return False


def start_warm_kokoro(python: str) -> None:
    """Start kokoro_server.py in the background (it refuses to run twice and exits when idle)."""
    log = state.home() / "kokoro.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    environment = kokoro_env() | {"PYTHONPATH": str(Path(__file__).resolve().parents[1])}
    with log.open("ab") as handle:
        subprocess.Popen([python, "-m", "brainspeak.kokoro_server", str(state.home() / WARM_SOCKET), kokoro_model()],
                         stdin=subprocess.DEVNULL, stdout=handle, stderr=subprocess.STDOUT, start_new_session=True, env=environment)


def cold_kokoro(python: str, text: str, voice: str, output: Path) -> None:
    with tempfile.TemporaryDirectory(prefix="kokoro-") as folder:
        command = [python, "-m", "mlx_audio.tts.generate", "--model", kokoro_model(), "--text", text,
                   "--voice", voice, "--lang_code", voice[:1] or "a", "--output_path", folder,
                   "--file_prefix", "speech", "--join_audio"]
        result = subprocess.run(command, capture_output=True, text=True, env=kokoro_env())
        if result.returncode != 0:
            raise RuntimeError((result.stderr or result.stdout or "mlx-audio failed").strip()[-600:])
        made = sorted(Path(folder).glob("*.wav"))
        if not made:
            raise RuntimeError("mlx-audio finished without writing a WAV")
        shutil.copyfile(made[0], output)


def macos_say(text: str, output: Path) -> None:
    say = shutil.which("say")
    if say is None:
        raise FileNotFoundError("no speech engine: install mlx-audio for Kokoro, or run on macOS for `say`")
    subprocess.run([say, "-o", str(output), "--data-format=LEI16@24000", text], check=True, capture_output=True)


def synthesize(text: str, output: Path, voice: str, backend: str = "auto") -> str:
    output.parent.mkdir(parents=True, exist_ok=True)
    if backend in {"auto", "kokoro"}:
        try:
            kokoro(text, voice, output)
            return "kokoro"
        except (FileNotFoundError, OSError, RuntimeError) as exc:
            if backend == "kokoro":
                raise
            print(f"brain-speak: Kokoro unavailable, using macOS say ({exc})", file=sys.stderr)
    macos_say(text, output)
    return "say"


def duration(path: Path) -> float:
    """Seconds of audio, from the RIFF header (the wave module rejects the float WAVs mlx-audio writes)."""
    try:
        data = path.read_bytes()
    except OSError:
        return 0.0
    position, byte_rate = 12, 0
    while position + 8 <= len(data):
        chunk, size = data[position:position + 4], int.from_bytes(data[position + 4:position + 8], "little")
        if chunk == b"fmt ":
            byte_rate = int.from_bytes(data[position + 16:position + 20], "little")
        elif chunk == b"data" and byte_rate:
            return min(size, len(data) - position - 8) / byte_rate
        position += 8 + size + (size & 1)
    return 0.0
