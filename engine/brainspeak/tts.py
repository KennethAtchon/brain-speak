"""Text to a WAV file. Two local voice engines through MLX-Audio on Apple Silicon, macOS `say` when neither can run:

- kokoro: Kokoro-82M. Small (about 330 MB) and fast (a ten-second update in under half a second); 50+ voices.
- qwen: Qwen3-TTS 1.7B CustomVoice. Larger (about 4.5 GB on disk, 8-9 GB of memory while it speaks) and about twice
  as fast as real time, so it streams: the app starts playing its first audio within half a second; nine voices.

The settings (settings.json, written by the app) choose the engine; config.json (written by setup or install.sh) says
which Python has mlx-audio and where the models are. Every backend writes a WAV, so the app can draw its waveform,
seek it and replay it. Each engine runs warm in voice_server.py once it has been started; until then (and if it fails)
an update loads the model in its own process.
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

ENGINES = ("kokoro", "qwen")
ENGINE_NAMES = {"kokoro": "Kokoro", "qwen": "Qwen", "say": "macOS"}
DEFAULT_MODELS = {"kokoro": "mlx-community/Kokoro-82M-bf16", "qwen": "mlx-community/Qwen3-TTS-12Hz-1.7B-CustomVoice-bf16"}
MODEL_ENV = {"kokoro": "BRAIN_SPEAK_KOKORO_MODEL", "qwen": "BRAIN_SPEAK_QWEN_MODEL"}
MODEL_CONFIG = {"kokoro": "model", "qwen": "qwen_model"}
DEFAULT_MODEL = DEFAULT_MODELS["kokoro"]
WARM_SOCKET = "kokoro.sock"
WARM_TIMEOUT_SECONDS = 120
FIRST_AUDIO_SECONDS = 60  # a streamed update that has not started by then is made whole instead
SERVER_START_SECONDS = 90  # Qwen is loaded once, by its server: an update waits this long for it rather than load a copy
# Qwen's preset speakers, as the model card describes them. All of them read English; the order is the order tabs get them
# (English natives first). Sohee comes last: in a test she dropped half of an English sentence.
QWEN_VOICES = {
    "ryan": "Ryan · male, English", "aiden": "Aiden · male, American English", "vivian": "Vivian · female, bright",
    "serena": "Serena · female, warm", "ono_anna": "Ono Anna · female, Japanese", "uncle_fu": "Uncle Fu · male, low",
    "eric": "Eric · male, lively", "dylan": "Dylan · male, young", "sohee": "Sohee · female, Korean",
}


def engine(settings: dict | None = None) -> str:
    """The engine the user picked (settings.json "engine"), kokoro by default."""
    chosen = os.environ.get("BRAIN_SPEAK_ENGINE") or (settings if settings is not None else state.settings()).get("engine")
    return chosen if chosen in ENGINES else "kokoro"


def mlx_python() -> str | None:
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


kokoro_python = mlx_python  # the name older callers use


def mlx_env() -> dict:
    environment = os.environ.copy()
    hf_home = os.environ.get("BRAIN_SPEAK_HF_HOME") or state.config().get("hf_home")
    if hf_home:
        environment["HF_HOME"] = hf_home
    return environment


kokoro_env = mlx_env


def model_id(name: str = "kokoro") -> str:
    return os.environ.get(MODEL_ENV[name]) or state.config().get(MODEL_CONFIG[name]) or DEFAULT_MODELS[name]


def kokoro_model() -> str:
    return model_id("kokoro")


def model_folder(name: str = "kokoro") -> Path | None:
    """Where the engine's model is on disk: the configured folder, or its newest snapshot in the Hugging Face cache."""
    configured = Path(model_id(name)).expanduser()
    if configured.is_dir():
        return configured
    hf_home = Path(mlx_env().get("HF_HOME") or Path.home() / ".cache/huggingface")
    snapshots = hf_home / "hub" / ("models--" + model_id(name).replace("/", "--")) / "snapshots"
    found = sorted(snapshots.glob("*/config.json"), key=lambda path: path.stat().st_mtime, reverse=True)
    return found[0].parent if found else None


def installed(name: str) -> bool:
    """The engine's model is on disk (its weights, not only a config)."""
    folder = model_folder(name)
    return bool(folder and any(folder.glob("*.safetensors")))


def voices(name: str = "kokoro") -> list[str]:
    """The engine's voices, read from the model on disk (never a hand-kept list): Kokoro's voice files, Qwen's speakers."""
    folder = model_folder(name)
    if folder is None:
        return []
    if name == "qwen":
        try:
            speakers = json.loads((folder / "config.json").read_text())["talker_config"]["spk_id"]
        except (OSError, ValueError, KeyError, TypeError):
            return []
        order = list(QWEN_VOICES)
        return sorted(speakers, key=lambda speaker: (order.index(speaker) if speaker in order else len(order), speaker))
    return sorted(path.stem for path in folder.glob("voices/*.safetensors"))


def kokoro(text: str, voice: str, output: Path) -> None:
    speak_with("kokoro", text, voice, output)


def speak_with(name: str, text: str, voice: str, output: Path, instruct: str | None = None) -> None:
    """Make the whole WAV with this engine: warm when its server runs, otherwise by loading the model once."""
    python = mlx_python()
    if python is None:
        raise FileNotFoundError("mlx-audio is not installed (run `brain-speak setup`), or set BRAIN_SPEAK_MLX_PYTHON")
    if name == "qwen" and not installed("qwen"):
        raise FileNotFoundError("the Qwen voice is not downloaded (run `brain-speak setup --qwen`)")
    if warm(name, request(name, text, voice, output, instruct)):
        return
    start_warm(name, python)
    if name == "qwen" and wait_for_server(name) and warm(name, request(name, text, voice, output, instruct)):
        return
    cold(name, python, text, voice, output, instruct)


def request(name: str, text: str, voice: str, output: Path, instruct: str | None = None) -> dict:
    lang_code = "english" if name == "qwen" else voice[:1] or "a"
    return {"text": text, "voice": voice, "lang_code": lang_code, "output": str(output)} | ({"instruct": instruct} if instruct else {})


def socket_path(name: str) -> Path:
    return state.home() / (WARM_SOCKET if name == "kokoro" else f"{name}.sock")


def wait_for_server(name: str, seconds: float = SERVER_START_SECONDS) -> bool:
    """Wait for the engine's warm server to take requests; False if it never does (then the update is made cold)."""
    import time
    deadline = time.monotonic() + seconds
    while True:
        try:
            with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as probe:
                probe.settimeout(5)
                probe.connect(str(socket_path(name)))
                probe.sendall(b'{"ping": true}\n')
                if json.loads(probe.makefile().readline() or "{}").get("ok"):
                    return True
        except (OSError, ValueError):
            pass
        if time.monotonic() >= deadline:
            return False
        time.sleep(0.25)


def warm(name: str, ask: dict) -> bool:
    """Ask the warm server; False when none is running or it failed, so the caller takes the cold path."""
    try:
        with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as client:
            client.settimeout(WARM_TIMEOUT_SECONDS)
            client.connect(str(socket_path(name)))
            client.sendall((json.dumps(ask) + "\n").encode())
            reply = json.loads(client.makefile().readline() or "{}")
    except (OSError, ValueError):
        return False
    if reply.get("ok") and Path(ask["output"]).exists():
        return True
    print(f"brain-speak: warm {ENGINE_NAMES[name]} failed ({reply.get('error')}); loading it for this update", file=sys.stderr)
    return False


def warm_kokoro(text: str, voice: str, output: Path) -> bool:
    return warm("kokoro", request("kokoro", text, voice, output))


class Stream:
    """A Qwen update being made: its first audio is in `pcm` (float32 mono at `sample_rate`), more follows, and the WAV
    is written when it is done. `finish()` waits for that and says whether it worked."""

    def __init__(self, client: socket.socket, reader, pcm: Path, sample_rate: int):
        self.client, self.reader, self.pcm, self.sample_rate = client, reader, pcm, sample_rate

    def finish(self, timeout: float = WARM_TIMEOUT_SECONDS) -> bool:
        try:
            self.client.settimeout(timeout)
            return bool(json.loads(self.reader.readline() or "{}").get("ok"))
        except (OSError, ValueError):
            return False
        finally:
            self.client.close()


def start_stream(text: str, voice: str, output: Path, pcm: Path, instruct: str | None = None) -> Stream | None:
    """Start a Qwen update streaming into `pcm`; None when the warm server is not up or no audio came, so the caller makes
    it whole instead (which also starts the server for the next update)."""
    if mlx_python() is None or not installed("qwen"):
        return None
    ask = request("qwen", text, voice, output, instruct) | {"stream": str(pcm)}
    pcm.parent.mkdir(parents=True, exist_ok=True)
    if not wait_for_server("qwen", 0):
        start_warm("qwen", mlx_python())
        if not wait_for_server("qwen"):
            return None
    client = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    try:
        client.settimeout(FIRST_AUDIO_SECONDS)
        client.connect(str(socket_path("qwen")))
        client.sendall((json.dumps(ask) + "\n").encode())
        reader = client.makefile()
        first = json.loads(reader.readline() or "{}")
    except (OSError, ValueError):
        client.close()
        return None
    if not first.get("streaming"):
        client.close()
        print(f"brain-speak: Qwen did not stream ({first.get('error')}); making the update whole", file=sys.stderr)
        return None
    return Stream(client, reader, pcm, int(first.get("sample_rate") or 24000))


def start_warm(name: str, python: str) -> None:
    """Start voice_server.py for this engine in the background (it refuses to run twice and exits when idle)."""
    log = state.home() / f"{name}.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    environment = mlx_env() | {"PYTHONPATH": str(Path(__file__).resolve().parents[1])}
    with log.open("ab") as handle:
        subprocess.Popen([python, "-m", "brainspeak.voice_server", str(socket_path(name)), name, model_id(name)],
                         stdin=subprocess.DEVNULL, stdout=handle, stderr=subprocess.STDOUT, start_new_session=True, env=environment)


def start_warm_kokoro(python: str) -> None:
    start_warm("kokoro", python)


def cold(name: str, python: str, text: str, voice: str, output: Path, instruct: str | None = None) -> None:
    with tempfile.TemporaryDirectory(prefix=f"{name}-") as folder:
        ask = request(name, text, voice, output, instruct)
        command = [python, "-m", "mlx_audio.tts.generate", "--model", model_id(name), "--text", text, "--voice", voice,
                   "--lang_code", ask["lang_code"], "--output_path", folder, "--file_prefix", "speech", "--join_audio"]
        if instruct:
            command += ["--instruct", instruct]
        result = subprocess.run(command, capture_output=True, text=True, env=mlx_env())
        if result.returncode != 0:
            raise RuntimeError((result.stderr or result.stdout or "mlx-audio failed").strip()[-600:])
        made = sorted(Path(folder).glob("*.wav"))
        if not made:
            raise RuntimeError("mlx-audio finished without writing a WAV")
        shutil.copyfile(made[0], output)


def cold_kokoro(python: str, text: str, voice: str, output: Path) -> None:
    cold("kokoro", python, text, voice, output)


def macos_say(text: str, output: Path) -> None:
    say = shutil.which("say")
    if say is None:
        raise FileNotFoundError("no speech engine: run `brain-speak setup` for a local voice, or run on macOS for `say`")
    subprocess.run([say, "-o", str(output), "--data-format=LEI16@24000", text], check=True, capture_output=True)


def backend_for(backend: str = "auto") -> str:
    """auto means the engine in the settings; kokoro, qwen and say ask for one."""
    return engine() if backend == "auto" else backend


def synthesize(text: str, output: Path, voice: str, backend: str = "auto", instruct: str | None = None) -> str:
    output.parent.mkdir(parents=True, exist_ok=True)
    chosen = backend_for(backend)
    if chosen in ENGINES:
        try:
            speak_with(chosen, text, voice, output, instruct if chosen == "qwen" else None)
            return chosen
        except (FileNotFoundError, OSError, RuntimeError) as exc:
            if backend != "auto":
                raise
            print(f"brain-speak: {ENGINE_NAMES[chosen]} unavailable, using macOS say ({exc})", file=sys.stderr)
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
