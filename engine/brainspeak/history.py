"""Saved updates: each utterance's text and WAV in recent/<id>.json + .wav, the newest HISTORY_KEEP kept.

An update that could not play (another one was playing, or the app held it while the microphone was
in use) is saved too, with `skipped` set to the reason. It stays unheard until it is played or marked
heard (`heard_at`), and pruning deletes heard updates before unheard ones.
"""
from __future__ import annotations

import time
import uuid
from pathlib import Path

from . import state

HISTORY_KEEP = 20
ORPHAN_AUDIO_SECONDS = 600  # a WAV with no JSON this old is left over from a crashed synthesis


def folder() -> Path:
    return state.home() / "recent"


def new_id() -> str:
    return time.strftime("%Y%m%d-%H%M%S-") + uuid.uuid4().hex[:6]


def items() -> list[dict]:
    found = [state.read_state(path) for path in folder().glob("*.json")]
    return sorted((item for item in found if item.get("id")), key=lambda item: item.get("created_at", 0), reverse=True)


def unheard(item: dict) -> bool:
    return bool(item.get("skipped")) and not item.get("heard_at")


def save(item: dict) -> None:
    state.write_state(folder() / f"{item['id']}.json", item)


def read(item_id: str) -> dict:
    return state.read_state(folder() / f"{item_id}.json")


def prune(keep: int = HISTORY_KEEP) -> None:
    """Keep `keep` updates. Past that, delete heard ones oldest first; unheard skipped ones go last. Never the
    newest update (it is about to be spoken, and the app marks it skipped or heard after this) or the one playing
    or paused now (a paused one cut off by a newer update is kept as skipped)."""
    found = items()
    excess = max(0, len(found) - keep)
    playback = state.read_state(state.home() / "playback.json")
    live = {found[0]["id"]} if found else set()
    if playback.get("status") in {"playing", "paused"}:
        live.add(playback.get("id"))
    candidates = [item for item in found if item["id"] not in live]
    for item in sorted(candidates, key=lambda item: (unheard(item), item.get("created_at", 0)))[:excess]:
        for suffix in (".json", ".wav", ".pcm", ".pcm.end"):
            (folder() / f"{item['id']}{suffix}").unlink(missing_ok=True)
    for audio in [*folder().glob("*.wav"), *folder().glob("*.pcm"), *folder().glob("*.pcm.end")]:
        try:
            orphan = not (folder() / f"{audio.name.split('.')[0]}.json").exists() and time.time() - audio.stat().st_mtime > ORPHAN_AUDIO_SECONDS
        except OSError:
            continue
        if orphan:
            audio.unlink(missing_ok=True)
