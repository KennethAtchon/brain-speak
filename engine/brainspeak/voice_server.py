"""Warm voice: keeps one model (Kokoro or Qwen3-TTS) loaded and writes WAVs on request over a Unix socket.

Runs in the Python that has mlx-audio (tts.mlx_python()). The engine starts one per voice engine (<engine>.sock) on first
use, and it exits after IDLE_SECONDS without a request, so loading the model (Kokoro about two seconds, Qwen about three)
is paid once instead of on every update. When Brain Speak is turned off (off.json beside the socket: the app quit) it exits
within OFF_CHECK_SECONDS of its last request, so no Brain Speak process, nor Qwen's memory, outlives it. One JSON request
line per connection:
  {"text", "voice", "lang_code", "output": "/path/out.wav", "instruct"?: "...", "stream"?: "/path/out.pcm"}, or {"ping": true}
Without "stream" the reply is one line, {"ok": true} | {"error": "..."}. With it the audio is also appended to the .pcm
file (float32 mono samples) as it is made, so the app can start playing at once: a first line,
{"streaming": true, "sample_rate": n}, comes when the first audio is on disk, the second when the WAV is written, and
<stream>.end appears once nothing more will be added (after the WAV, or after a failure).
"""
from __future__ import annotations

import fcntl
import json
import os
import socket
import sys
import time
from pathlib import Path

IDLE_SECONDS = 30 * 60
OFF_CHECK_SECONDS = 30
STREAM_SECONDS = 0.4  # Qwen hands over audio this often while streaming (5 of its 12.5 Hz codec frames)


def serve(socket_path: Path, engine: str, model_id: str) -> int:
    lock = socket_path.with_suffix(".lock").open("a+")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0  # another server for this engine is starting or running
    from mlx_audio.tts.utils import load_model
    model = load_model(model_id)
    if engine == "qwen":  # its first generation compiles kernels (about two seconds): pay that before anyone waits
        for _ in generate(model, engine, {"text": "Ready.", "voice": "ryan", "lang_code": "english"}, streaming=False):
            pass
    socket_path.unlink(missing_ok=True)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(socket_path))
    os.chmod(socket_path, 0o600)
    server.listen(8)
    server.settimeout(OFF_CHECK_SECONDS)
    print(f"{engine} server ready: {model_id}", flush=True)
    last_request = time.monotonic()
    try:
        while True:
            try:
                connection, _ = server.accept()
            except socket.timeout:
                if (socket_path.parent / "off.json").exists() or time.monotonic() - last_request >= IDLE_SECONDS:
                    return 0
                continue
            with connection:
                synthesize(model, engine, connection)
            last_request = time.monotonic()
    finally:
        server.close()
        socket_path.unlink(missing_ok=True)


def send(connection: socket.socket, reply: dict) -> None:
    try:
        connection.sendall((json.dumps(reply) + "\n").encode())
    except OSError:
        pass  # the engine gave up waiting; the files on disk still say what happened


def generate(model, engine: str, request: dict, streaming: bool):
    if engine == "qwen":
        options = {"text": request["text"], "voice": request["voice"], "lang_code": request.get("lang_code") or "auto"}
        if request.get("instruct"):
            options["instruct"] = request["instruct"]
        if streaming:
            options |= {"stream": True, "streaming_interval": STREAM_SECONDS}
        return model.generate(**options)
    return model.generate(text=request["text"], voice=request["voice"], speed=1.0, lang_code=request["lang_code"])


def synthesize(model, engine: str, connection: socket.socket) -> None:
    import mlx.core as mx
    import numpy as np
    from mlx_audio.audio_io import write
    stream = None
    try:
        request = json.loads(connection.makefile().readline())
        if request.get("ping"):
            return send(connection, {"ok": True, "engine": engine})
        stream = Path(request["stream"]) if request.get("stream") else None
        chunks = []
        with (stream.open("wb") if stream else open(os.devnull, "wb")) as pcm:
            for result in generate(model, engine, request, streaming=stream is not None):
                audio = np.asarray(result.audio, dtype=np.float32).reshape(-1)
                chunks.append(audio)
                if stream:
                    pcm.write(audio.tobytes())
                    pcm.flush()
                    if len(chunks) == 1:
                        send(connection, {"streaming": True, "sample_rate": model.sample_rate})
        if not chunks:
            raise RuntimeError("the model made no audio")
        write(request["output"], np.concatenate(chunks), model.sample_rate, format="wav")
        reply = {"ok": True}
    except Exception as exc:  # noqa: BLE001 - any failure goes back to the engine, which then takes the cold path
        reply = {"error": f"{type(exc).__name__}: {exc}"[-600:]}
    finally:
        if stream:
            stream.with_name(stream.name + ".end").touch()
        (getattr(mx, "clear_cache", None) or mx.metal.clear_cache)()
    send(connection, reply)


if __name__ == "__main__":
    raise SystemExit(serve(Path(sys.argv[1]), sys.argv[2], sys.argv[3]))
