"""Warm Kokoro: keeps the model loaded and writes WAVs on request over a Unix socket.

Runs in the Python that has mlx-audio (tts.kokoro_python()). The engine starts it on first use and it
exits after IDLE_SECONDS without a request, so a cold start (loading the model, about two seconds)
is paid once instead of on every update. One JSON line per connection:
  {"text": ..., "voice": "af_heart", "lang_code": "a", "output": "/path/out.wav"} -> {"ok": true} | {"error": "..."}
"""
from __future__ import annotations

import fcntl
import json
import os
import socket
import sys
from pathlib import Path

IDLE_SECONDS = 30 * 60


def serve(socket_path: Path, model_id: str) -> int:
    lock = socket_path.with_suffix(".lock").open("a+")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError:
        return 0  # another server is starting or running
    from mlx_audio.tts.utils import load_model
    model = load_model(model_id)
    socket_path.unlink(missing_ok=True)
    server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
    server.bind(str(socket_path))
    os.chmod(socket_path, 0o600)
    server.listen(8)
    server.settimeout(IDLE_SECONDS)
    print(f"kokoro server ready: {model_id}", flush=True)
    try:
        while True:
            try:
                connection, _ = server.accept()
            except socket.timeout:
                return 0
            with connection:
                reply = synthesize(model, connection.makefile().readline())
                connection.sendall((json.dumps(reply) + "\n").encode())
    finally:
        socket_path.unlink(missing_ok=True)


def synthesize(model, line: str) -> dict:
    import numpy as np
    from mlx_audio.audio_io import write
    try:
        request = json.loads(line)
        chunks = [np.array(result.audio) for result in model.generate(text=request["text"], voice=request["voice"],
                                                                        speed=1.0, lang_code=request["lang_code"])]
        write(request["output"], np.concatenate(chunks), model.sample_rate, format="wav")
        return {"ok": True}
    except Exception as exc:  # noqa: BLE001 - any failure goes back to the engine, which then takes the cold path
        return {"error": f"{type(exc).__name__}: {exc}"[-600:]}


if __name__ == "__main__":
    raise SystemExit(serve(Path(sys.argv[1]), sys.argv[2]))
