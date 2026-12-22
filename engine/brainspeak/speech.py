"""One speaker for many agents. The rules users rely on:

- Only an explicit mute silences: a muted (quiet) session, or Mute all, never speaks and saves nothing,
  and muting a session mid-sentence stops it (Ken 2026-11-25: "if I pause something, that doesn't mean I
  don't want updates, that's what mute all is for").
- A subagent, or a run another agent started (a reviewer a script runs as `claude -p`), speaks only when the user turned
  helpers' speech on for its parent's tab, and never while that tab is muted; it speaks in that tab, labelled.
- Turned off (quitting the menu-bar app, or `brain-speak off`) nothing speaks: the update playing stops, the ones
  waiting give up, and afplay never takes over from the app. Opening the app or `brain-speak on` turns it back on.
- One utterance at a time, and every update waits its turn: behind the one playing, while the user answers
  by voice, or while the app holds for the microphone (and a few seconds after the user stops talking).
- The tab the user just prompted speaks first: for FLOOR_SECONDS after a prompt, or until that tab answers, other
  tabs wait, and one already handed to the app but not yet started takes its request back. Pausing one update pauses that update alone; it gives
  the speaker to the next. Only an update still waiting after TURN_WAIT_SECONDS is saved for later instead.
- The same text from the same session within DUPLICATE_SECONDS is spoken once (an approval never counts).
- Every update is saved as a WAV; the newest twenty stay for replay.
- When the menu-bar app is running it plays the audio (pause, seek, speed); otherwise afplay does. With the Qwen engine the
  app gets a live update as soon as its first audio is made and plays it as it streams in (the WAV follows).
- An approval request (kind "approval") or a tab's answer while the user talks with it by voice (kind
  "answer": the app sets the session's conversation_until) also ends a replay the user started.
"""
from __future__ import annotations

import fcntl
import hashlib
import os
import shutil
import signal
import subprocess
import time
from pathlib import Path

from . import history, state, tts

POLL_SECONDS = 0.2
DUPLICATE_SECONDS = state.DIGEST_KEEP_SECONDS
MIN_LIMIT_SECONDS = 120
MAX_LIMIT_SECONDS = 20 * 60
SPOKEN_WORDS_PER_SECOND = 2.2
TURN_WAIT_SECONDS = 20 * 60  # an update waits this long for the speaker, then is saved for later; only a mute silences


def time_limit(text: str, seconds: float = 0) -> float:
    """Kill runaway playback, not long answers: the cap follows the text's own length and the audio's."""
    words = len(text.split())
    return min(MAX_LIMIT_SECONDS, max(MIN_LIMIT_SECONDS, words / SPOKEN_WORDS_PER_SECOND * 1.5 + 30, seconds * 1.5 + 30))


def speak(text: str, session_id: str | None = None, *, voice: str | None = None, backend: str = "auto",
          kind: str | None = None, subagent: str | None = None) -> dict:
    """Speak for a session. `subagent` names the agent's helper when one is speaking (Claude Code's agent type, such as
    Explore, or OpenCode's agent): it speaks in its parent's tab, as the parent's session, and is labelled as such."""
    text = " ".join(text.split())
    subagent = subagent_label(subagent or state.take_speaker(session_id, text))
    if not text:
        return {"status": "failed", "reason": "empty-text"}
    entry = state.session(session_id)
    if state.is_helper(entry) and not subagent:  # named by its agent type, or a run another agent started by its tool
        subagent = subagent_label(entry.get("subagent") or entry.get("agent") or "helper")
    allowed, reason = state.speech_status(session_id, subagent=bool(subagent))
    if not allowed:
        return {"status": "suppressed", "reason": reason}
    # A helper run speaks in its parent's tab, as a subagent does: that tab's voice, label and mute.
    session_id = entry.get("parent_session") or session_id
    if not kind and state.session(session_id).get("conversation_until", 0) > time.time():
        kind = "answer"
    if kind != "approval" and repeated(text, session_id):
        return {"status": "suppressed", "reason": "duplicate-update"}
    folder = state.home()
    folder.mkdir(parents=True, exist_ok=True)
    deadline, item, stream = time.monotonic() + TURN_WAIT_SECONDS, None, None
    while True:
        with (folder / "playback.lock").open("a+") as lock:
            if not take_turn(lock, deadline, session_id):
                allowed, reason = state.speech_status(session_id)
                if not allowed:
                    if item:
                        item, stream = finish_stream(item, stream)
                    return {"status": "suppressed", "reason": reason} | ({"id": item["id"]} if item else {})
                if item:
                    history.save(history.read(item["id"]) | {"skipped": "waited"})
                else:
                    item, _ = record(text, session_id, voice=voice, backend=backend, kind=kind, skipped="waited", subagent=subagent)
                item, stream = finish_stream(item, stream)
                return {"status": "suppressed", "reason": "speech-busy", "saved": item["id"]}
            if item is None:
                item, stream = record(text, session_id, voice=voice, backend=backend, kind=kind, stream=state.app_alive(),
                                      subagent=subagent)
            if session_id and not subagent:  # a helper speaking is not the tab's answer, so the tab keeps the floor
                state.update_session(session_id, last_spoken_at=time.time())
            limit = time_limit(text, item["duration"])
            result = hand_to_app(item, limit, deadline) if state.app_alive() else None
            if result is None:
                item, stream = finish_stream(item, stream)  # afplay needs the whole WAV
                allowed, reason = state.speech_status(session_id)  # turned off or muted while it was made or waiting
                result = play_with_afplay(item, limit) if allowed else {"status": "suppressed", "reason": reason}
            if result.get("status") != "yielded":
                item, stream = finish_stream(item, stream)
                return result | {"id": item["id"], "backend": item["backend"]}
        # The user prompted another tab before this update started: it waits for that answer, then its turn again.


def take_turn(lock, deadline: float, session_id: str | None) -> bool:
    """Take the speaker once it is free and the user is not waiting on another tab's answer, until `deadline`. False at
    the deadline, or at once when Brain Speak is turned off or the tab muted while it waits."""
    while True:
        if not state.speech_status(session_id)[0]:
            return False
        if not state.must_wait_for_floor(session_id):
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
                return True
            except BlockingIOError:
                pass
        if time.monotonic() >= deadline:
            return False
        time.sleep(POLL_SECONDS)


def repeated(text: str, session_id: str | None) -> bool:
    """True when this session said the same text within DUPLICATE_SECONDS; otherwise remembers it."""
    digest = hashlib.sha256(text.encode()).hexdigest()
    path = state.state_path("utterances", session_id or "anonymous")
    last = state.read_state(path)
    if last.get("digest") == digest and time.time() - last.get("at", 0) < DUPLICATE_SECONDS:
        return True
    state.write_state(path, {"digest": digest, "at": time.time()})
    return False


def subagent_label(name: str | None) -> str | None:
    """An agent type as shown and said: one line, at most 40 characters; None for the main agent."""
    label = " ".join(str(name or "").split())[:40].strip()
    return label or None


def spoken_text(text: str, info: dict, settings: dict, subagent: str | None = None) -> str:
    """With "announce" on, an update starts with its project's name, and a subagent's with its own name too, so the ear
    can tell tabs and helpers apart."""
    project = Path(info.get("cwd") or "").name.replace("-", " ").replace("_", " ").strip()
    speaker = ", ".join(part for part in (project, f"{subagent} subagent" if subagent else "") if part)
    return f"{speaker}: {text}" if settings.get("announce") and speaker else text


def engine_voice(session_id: str | None, settings: dict, engine: str, asked: str | None) -> str:
    """The voice to read with: the one asked for when this engine has it, otherwise the tab's voice in this engine."""
    available = (tts.voices(engine) or (list(tts.QWEN_VOICES) if engine == "qwen" else [])) if engine in tts.ENGINES else []
    if asked and (not available or asked in available):
        return asked
    return state.voice_for(session_id, settings, available, engine if engine in tts.ENGINES else "kokoro")


def record(text: str, session_id: str | None, *, voice: str | None, backend: str, kind: str | None = None,
           skipped: str | None = None, stream: bool = False, subagent: str | None = None) -> tuple[dict, "tts.Stream | None"]:
    """Synthesize the update into the history folder and save it (skipped: why it could not play). With `stream` and
    the Qwen engine it returns as soon as the first audio is on disk, with the Stream still making the rest."""
    settings = state.settings()
    info = state.session(session_id)
    engine = tts.backend_for(backend)
    voice = engine_voice(session_id, settings, engine, voice)
    instruct = (settings.get("qwen_style") or "").strip() or None
    item_id = history.new_id()
    wav = history.folder() / f"{item_id}.wav"
    words = spoken_text(text, info, settings, subagent)
    live = None
    if stream and not skipped and engine == "qwen":
        live = tts.start_stream(words, voice, wav, history.folder() / f"{item_id}.pcm", instruct)
    used = "qwen" if live else tts.synthesize(words, wav, voice, backend, instruct=instruct)
    item = {
        "id": item_id, "text": text, "wav": str(wav), "session_id": session_id, "backend": used, "voice": voice,
        "agent": info.get("agent", ""), "title": info.get("title", ""), "cwd": info.get("cwd", ""),
        "tty": info.get("tty", ""), "created_at": time.time(), "duration": 0.0 if live else tts.duration(wav),
    }
    if live:
        item |= {"stream": str(live.pcm), "sample_rate": live.sample_rate}
    if skipped:
        item["skipped"] = skipped
    if kind:
        item["kind"] = kind
    if subagent:
        item["subagent"] = subagent
    history.save(item)
    history.prune()
    state.prune_sessions()
    return item, live


def finish_stream(item: dict, live: "tts.Stream | None") -> tuple[dict, None]:
    """Wait for a streamed update's WAV, record its length and drop the stream files. Should the stream have failed
    part way, the update is made whole now, so a replay has all of it."""
    if live is None:
        return item, None
    wav = Path(item["wav"])
    if not live.finish() or not wav.exists():
        voice = item.get("voice") or ""
        item["backend"] = tts.synthesize(item["text"], wav, voice, "auto")
    Path(live.pcm).unlink(missing_ok=True)
    Path(f"{live.pcm}.end").unlink(missing_ok=True)
    saved = history.read(item["id"]) or item
    saved = {key: value for key, value in saved.items() if key not in {"stream", "sample_rate"}}
    saved |= {"duration": tts.duration(wav), "backend": item["backend"]}
    history.save(saved)
    return saved, None


def withdraw(request: Path) -> bool:
    """Take a request back before the app starts it. The app claims a request by deleting it, so exactly one side
    succeeds: False means the app already has it."""
    try:
        request.unlink()
        return True
    except FileNotFoundError:
        return False


def hand_to_app(item: dict, limit: float, deadline: float) -> dict | None:
    """Give the utterance to the menu-bar app and wait until it finishes, stops, replaces it or the user pauses it.
    A paused update gives the speaker back: the app keeps it to resume, and the next update plays. While the app has
    not started it, it is taken back ("yielded") when the user prompts another tab, whose answer goes first."""
    request = state.home() / "requests" / f"{item['id']}.json"
    state.write_state(request, item)
    handed = time.monotonic()
    started = None
    while True:
        time.sleep(POLL_SECONDS)
        playback = state.read_state(state.home() / "playback.json")
        if request.exists():
            # The app leaves a request waiting while another update plays, the user answers by voice or holds for
            # the microphone; it only stops taking requests when it quits.
            allowed, reason = state.speech_status(item.get("session_id"))
            if not allowed and withdraw(request):
                return {"status": "suppressed", "reason": reason, "player": "app"}  # turned off (the app quit) or muted
            if not state.app_alive():
                if withdraw(request):
                    return None  # the app quit; afplay plays it instead
                continue
            if state.must_wait_for_floor(item.get("session_id")) and withdraw(request):
                return {"status": "yielded"}
            if time.monotonic() > deadline and withdraw(request):
                history.save(history.read(item["id"]) | {"skipped": "waited"})
                return {"status": "suppressed", "reason": "speech-busy", "saved": item["id"], "player": "app"}
            continue
        started = started or time.monotonic()
        skipped = history.read(item["id"]).get("skipped")
        if skipped:
            return {"status": "suppressed", "reason": "app-held", "skipped": skipped, "player": "app"}  # the app saved it as skipped
        if playback.get("id") == item["id"]:
            if playback.get("status") in {"finished", "stopped"}:
                return {"status": "completed" if playback["status"] == "finished" else "cancelled", "player": "app"}
            if playback.get("status") == "paused":
                return {"status": "paused", "player": "app"}
        elif time.monotonic() - started > 2:
            return {"status": "cancelled", "reason": "replaced", "player": "app"}
        if not state.app_alive():
            return {"status": "cancelled", "reason": "app-quit", "player": "app"}
        if time.monotonic() - started > limit:
            return {"status": "cancelled", "reason": "speech-time-limit", "player": "app"}


def play_with_afplay(item: dict, limit: float) -> dict:
    afplay = shutil.which("afplay")
    if afplay is None:
        return {"status": "failed", "reason": "no-player"}
    speed = float(state.settings().get("speed") or 1.0)
    process = subprocess.Popen([afplay, "-r", str(speed), item["wav"]], start_new_session=True)
    playback_path = state.home() / "playback.json"
    started, paused, paused_at = time.monotonic(), False, 0.0
    try:
        while process.poll() is None:
            wanted = state.paused_for(item["id"])
            if wanted != paused:
                os.killpg(process.pid, signal.SIGSTOP if wanted else signal.SIGCONT)
                if wanted:
                    paused_at = time.monotonic()
                else:
                    started += time.monotonic() - paused_at
                paused = wanted
            state.write_state(playback_path, {"id": item["id"], "session_id": item.get("session_id"), "status": "paused" if paused else "playing",
                                              "player": "afplay", "duration": item["duration"], "updated_at": time.time()})
            allowed, reason = state.speech_status(item.get("session_id"))
            if not allowed or (not paused and time.monotonic() - started > limit):
                return {"status": "cancelled", "reason": reason if not allowed else "speech-time-limit", "player": "afplay"}
            time.sleep(POLL_SECONDS)
        return {"status": "completed" if process.returncode == 0 else "failed", "player": "afplay"}
    finally:
        if paused and process.poll() is None:
            os.killpg(process.pid, signal.SIGCONT)
        stop(process)
        state.write_state(playback_path, {"id": item["id"], "session_id": item.get("session_id"), "status": "finished", "player": "afplay", "updated_at": time.time()})


def stop(process: subprocess.Popen) -> None:
    if process.poll() is not None:
        return
    try:
        os.killpg(process.pid, signal.SIGTERM)
        process.wait(timeout=1)
    except ProcessLookupError:
        pass
    except subprocess.TimeoutExpired:
        os.killpg(process.pid, signal.SIGKILL)
        process.wait(timeout=1)


def render(text: str, output: Path, *, voice: str | None = None, backend: str = "auto") -> str:
    """Write speech to a file and play it nowhere (.wav, or .m4a/.mp4 through afconvert)."""
    output = output.expanduser()
    settings = state.settings()
    voice = engine_voice(None, settings, tts.backend_for(backend), voice)
    instruct = (settings.get("qwen_style") or "").strip() or None
    if output.suffix.lower() == ".wav":
        return tts.synthesize(text, output, voice, backend, instruct=instruct)
    staging = output.with_suffix(".staging.wav")
    try:
        used = tts.synthesize(text, staging, voice, backend, instruct=instruct)
        file_format = {".mp4": "mp4f", ".m4a": "m4af"}.get(output.suffix.lower())
        if file_format is None:
            raise ValueError("output must be .wav, .m4a or .mp4")
        output.unlink(missing_ok=True)
        subprocess.run(["afconvert", "-f", file_format, "-d", "aac", str(staging), "-o", str(output)], check=True, capture_output=True)
        return used
    finally:
        staging.unlink(missing_ok=True)
