"""Shared state: one folder of small JSON files that the engine and the menu-bar app both read and write.

Layout (default ~/Library/Application Support/Brain Speak/voice, override with BRAIN_SPEAK_HOME):
  sessions/<sha256(id)>.json  one agent session: tab (pid, tty), agent, folder, title, quiet, when last prompted; for a
                              helper (a subagent with a conversation of its own, or a run another agent started), the
                              tab it works for (parent_session), its agent type (subagent) and, for a run, the pid of
                              the agent that started it (parent_pid): the app folds it into that tab, never a tab itself;
                              subagents_speak when the user turned on speech for the tab's helpers
  control.json                the pause of one utterance ({paused, id}), written by the app
  settings.json               engine (kokoro|qwen), voice, qwen_voice, qwen_style, speed, announce, hold_for_mic (the app)
  voices.json                 each engine's voices in the local models and which engines are installed, for the app
  playback.json               what is playing now, written by whoever plays
  app.json                    the app's heartbeat; when fresh, the app plays and the engine hands over
  off.json                    Brain Speak is turned off (quitting the app, or `brain-speak off`): nothing speaks until it is
                              turned on again (opening the app, or `brain-speak on`)
  requests/<id>.json          an utterance handed to the app to play
  recent/<id>.json + .wav     saved updates, spoken and skipped (history.py)
  utterances/<sha256(id)>.json  the last text each session said, for duplicate suppression
  speakers/<sha256(id+text)>.json  a subagent about to say this text for this session (from the agent's tool hook)
"""
from __future__ import annotations

import glob
import hashlib
import json
import os
import sqlite3
import subprocess
import tempfile
import time
from contextlib import closing
from pathlib import Path
from urllib.parse import unquote

# The app's main thread can stall for seconds (a terminal script), so only a long silence or a dead pid means it is gone;
# taking over with afplay any sooner plays a second voice over the one the app is still playing.
APP_HEARTBEAT_SECONDS = 20
CLOSED_KEEP_SECONDS = 2 * 86400  # a closed tab that spoke stays listed (and resumable) this long
SILENT_CLOSED_KEEP_SECONDS = 3600  # a closed tab that never spoke is forgotten after an hour
CLOSED_KEEP = 12  # at most this many closed tabs are kept
ORPHAN_KEEP_SECONDS = 86400  # session files with no session id (left by older hooks)
DIGEST_KEEP_SECONDS = 300  # duplicate suppression looks back this far
SPEAKER_MARK_SECONDS = 120  # a subagent's mark names the update it precedes, made within this long
# After the user prompts a tab (typed, dictated or a voice reply), other tabs wait this long for its answer, so another
# agent never starts talking the moment the user stops (Ken 2026-11-28: "comes as soon as I'm done").
FLOOR_SECONDS = 45
# The agent CLI's process name, and the name the menu bar shows. agy is Google's Antigravity CLI, which runs Gemini.
AGENT_NAMES = {"claude": "Claude", "codex": "Codex", "opencode": "OpenCode", "opencode.exe": "OpenCode", "agy": "Gemini"}
AGENT_EXECUTABLES = {"claude", "codex", "opencode", "agy"}  # the CLIs' executables, case and all (agent_above)
# Agents that run inside an IDE under another process name: the Antigravity IDE runs Gemini (and the hooks and MCP
# servers it starts) in its language server, one process for every conversation in the app. (path part, name, agent)
IDE_AGENTS = (("/Antigravity.app/", "language_server", "Gemini"),)
# Voices handed to tabs in order, so tabs can be told apart by ear: Kokoro's best-graded voices, alternating
# between female and male and American and British. The user's own voice always comes first.
VOICE_POOL = ("af_heart", "am_michael", "bf_emma", "am_fenrir", "af_bella", "bm_george", "af_nicole", "am_puck", "af_aoede", "bm_fable")
# The same for Qwen's preset speakers (tts.QWEN_VOICES), English natives first; Sohee is only used when picked.
QWEN_POOL = ("ryan", "vivian", "aiden", "serena", "ono_anna", "uncle_fu", "eric", "dylan")
# Each engine keeps its own voices: the main one in settings, a tab's pick and its automatic voice in the session file.
VOICE_KEYS = {"kokoro": ("voice", "voice", "auto_voice"), "qwen": ("qwen_voice", "qwen_voice", "qwen_auto_voice")}
LAUNCH_ENV_PREFIXES = ("CLAUDE_CODE_EXPERIMENTAL_",)  # feature flags a session needs again when it is resumed
SESSION_FLAGS = {"--resume", "--continue", "--print", "--session-id", "--fork-session", "--session",
                 "--conversation", "--prompt", "--prompt-interactive", "--new-project"}
TITLE_TAIL_BYTES = 2_000_000  # Claude appends its tab title ("ai-title") to the transcript; read only the tail
GEMINI_SUMMARIES = Path.home() / ".gemini/antigravity-cli/conversation_summaries.db"  # agy's conversation titles
GEMINI_IDE_SUMMARIES = Path.home() / ".gemini/antigravity/conversation_summaries.db"  # the Antigravity IDE's
CODEX_HOME = Path(os.environ.get("CODEX_HOME") or Path.home() / ".codex")  # state_<n>.sqlite: threads and who spawned them
OPENCODE_DB = Path(os.environ.get("XDG_DATA_HOME") or Path.home() / ".local/share") / "opencode/opencode.db"
# An agent that runs many conversations in one process tells the commands it runs which conversation they are for.
CONVERSATION_ENV = {"agy": "ANTIGRAVITY_ROOT_CONVERSATION_ID", "language_server": "ANTIGRAVITY_ROOT_CONVERSATION_ID",
                    "codex": "CODEX_THREAD_ID"}


def home() -> Path:
    configured = os.environ.get("BRAIN_SPEAK_HOME")
    return Path(configured).expanduser() if configured else Path.home() / "Library/Application Support/Brain Speak/voice"


def config() -> dict:
    """Per-machine engine settings (TTS python, model cache); install.sh writes it next to the state folder."""
    return read_state(home().parent / "config.json")


def state_path(group: str, key: str) -> Path:
    return home() / group / (hashlib.sha256(key.encode()).hexdigest() + ".json")


def read_state(path: Path) -> dict:
    try:
        result = json.loads(path.read_text())
        return result if isinstance(result, dict) else {}
    except (OSError, ValueError):
        return {}


def write_state(path: Path, value: dict) -> None:
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False, suffix=".tmp") as out:
        temporary = Path(out.name)
        json.dump(value, out)
    try:
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def settings() -> dict:
    return {"voice": "af_heart", "qwen_voice": "ryan", "engine": "kokoro", "speed": 1.0} | read_state(home() / "settings.json")


def caller_session_id() -> str | None:
    for key in ("BRAIN_SPEAK_SESSION_ID", "CODEX_THREAD_ID", "CLAUDE_SESSION_ID"):
        if os.environ.get(key):
            return os.environ[key]
    return None


def agent_process(pid: int | None = None) -> dict:
    """Walk up to the agent CLI that owns this call, so the app can tell terminal tabs apart."""
    pid = pid or os.getppid()
    for _ in range(12):
        if pid <= 1:
            break
        try:
            fields = subprocess.run(["ps", "-o", "ppid=,tty=,command=", "-p", str(pid)], capture_output=True, text=True, timeout=2).stdout.split(None, 2)
        except (OSError, subprocess.SubprocessError):
            break
        if len(fields) < 3:
            break
        words = fields[2].split()
        for index, word in enumerate(words[:3]):
            name = Path(word).name.lower()
            agent = AGENT_NAMES.get(name) or next((agent for part, exe, agent in IDE_AGENTS if name == exe and part in word), None)
            if agent:
                tty = "" if fields[1] == "??" else fields[1]
                if name not in AGENT_NAMES:
                    # an IDE's switches are its own, not the agent CLI's (a resumed session gets none of them), and the
                    # folder its hooks run in is its config folder, not the conversation's
                    found = {"pid": pid, "tty": tty, "agent": agent, "launch_args": [], "ide": True}
                else:
                    found = {"pid": pid, "tty": tty, "agent": agent, "launch_args": launch_args(words[index + 1:])}
                # OpenCode's own service is not a helper of the terminal client that may have started it
                started_by = None if agent == "OpenCode" and "serve" in words else agent_above(int(fields[0]))
                if started_by:
                    found["parent_pid"] = started_by
                return found
        pid = int(fields[0])
    return {}


def agent_above(pid: int) -> int | None:
    """The agent that started this one, if any: the nearest agent CLI above it, as when a Claude session runs a studio
    script that runs `claude -p` as a reviewer. None for a session the user opened in a terminal tab, the Claude app or
    an IDE. Matched on the executable's own exact name (Hosts.agentExecutables in the app): the Claude app's executable
    is "Claude" and the Claude Code it runs is "claude", and a node shim that starts the real codex is "node"."""
    for _ in range(24):
        if pid <= 1:
            return None
        try:
            fields = subprocess.run(["ps", "-o", "ppid=,comm=", "-p", str(pid)], capture_output=True, text=True, timeout=2).stdout.strip().split(None, 1)
        except (OSError, subprocess.SubprocessError):
            return None
        if len(fields) < 2 or not fields[0].isdigit():
            return None
        name = Path(fields[1]).name
        if name in AGENT_EXECUTABLES or any(name == exe and part in fields[1] for part, exe, _ in IDE_AGENTS):
            return pid
        pid = int(fields[0])
    return None


def launch_args(words: list[str]) -> list[str]:
    """The switches the agent was started with (e.g. --dangerously-skip-permissions), so resuming its session
    starts it the same way. A flag followed by a value or a prompt is left out, as are flags that pick a session."""
    kept = []
    for index, word in enumerate(words):
        following = words[index + 1] if index + 1 < len(words) else "--"
        if word.startswith("--") and word.split("=", 1)[0] not in SESSION_FLAGS and ("=" in word or following.startswith("-")):
            kept.append(word)
    return kept


def launch_env() -> dict:
    """Experimental feature flags in the agent's environment (this process inherits it)."""
    return {key: value for key, value in os.environ.items() if key.startswith(LAUNCH_ENV_PREFIXES)}


def transcript_title(transcript: str | None) -> str | None:
    try:
        with open(transcript or "", "rb") as handle:
            handle.seek(max(0, os.fstat(handle.fileno()).st_size - TITLE_TAIL_BYTES))
            lines = handle.read().splitlines()
    except OSError:
        return None
    for line in reversed(lines):
        if b'"ai-title"' in line:
            try:
                return json.loads(line).get("aiTitle") or None
            except ValueError:
                continue
    return None


def first_row(path: Path, query: str, key: str) -> dict:
    """One row of another tool's own database, {} when it has none. While that tool holds the file, read-only can fail to
    open it or miss rows, so it is also read as the file stands (immutable)."""
    for mode in ("mode=ro", "immutable=1") if path.exists() else ():
        try:
            with closing(sqlite3.connect(f"file:{path}?{mode}", uri=True, timeout=0.5)) as db:
                db.row_factory = sqlite3.Row
                row = db.execute(query, (key,)).fetchone()
        except sqlite3.Error:
            continue
        if row is not None:
            return dict(row)
    return {}


def gemini_conversation(conversation_id: str) -> dict:
    """What Antigravity's own index knows about a Gemini conversation: its title (named after the first exchange), its
    workspace folder and, for a subagent (which is a conversation of its own), the conversation that spawned it and its
    agent type, from the CLI's index or the IDE's. The IDE sends its hooks no folder, so this is the only place to learn
    it. A subagent's own hooks can run before the index has it; the file its parent keeps for it is there from the start."""
    for path in (GEMINI_SUMMARIES, GEMINI_IDE_SUMMARIES):
        row = first_row(path, "SELECT * FROM conversation_summaries WHERE conversation_id = ?", conversation_id)
        parent, subagent = row.get("parent_conversation_id"), row.get("agent_name")
        if not parent:
            spawned = next(path.parent.glob(f"brain/*/.system_generated/subagents/{glob.escape(conversation_id)}.json"), None)
            if spawned:
                parent = spawned.parents[2].name
                subagent = (read_state(spawned).get("subagentDescriptor") or {}).get("typeName")
        if not row and not parent:
            continue
        found = {"title": row.get("title") or None}
        try:
            uris = json.loads(row.get("workspace_uris") or "[]")
        except ValueError:
            uris = []
        folder = next((unquote(uri[len("file://"):]) for uri in uris if isinstance(uri, str) and uri.startswith("file://")), None)
        if folder and folder != str(Path.home()):  # a conversation outside a project is filed under the home folder
            found["cwd"] = folder
        return found | ({"parent": parent, "subagent": subagent or None} if parent else {})
    return {}


def gemini_title(conversation_id: str) -> str | None:
    return gemini_conversation(conversation_id).get("title")


def spawned_by(session_id: str, agent: str | None) -> tuple[str | None, str | None]:
    """For a subagent that is a conversation of its own, the conversation that spawned it and its agent type, as its tool
    records them: Gemini, Codex and OpenCode. (None, None) for a conversation the user started, and for Claude Code,
    whose subagents run inside their parent's session."""
    if agent == "Gemini":
        known = gemini_conversation(session_id)
        return known.get("parent"), known.get("subagent")
    if agent == "Codex":
        newest = max(CODEX_HOME.glob("state_*.sqlite"), key=lambda path: path.stat().st_mtime, default=None)
        query = ("SELECT edge.parent_thread_id AS parent, thread.agent_role, thread.agent_nickname FROM thread_spawn_edges edge "
                 "LEFT JOIN threads thread ON thread.id = edge.child_thread_id WHERE edge.child_thread_id = ?")
        row = first_row(newest, query, session_id) if newest else {}
        return row.get("parent"), row.get("agent_role") or row.get("agent_nickname")
    if agent == "OpenCode":
        row = first_row(OPENCODE_DB, "SELECT parent_id AS parent, agent FROM session WHERE id = ?", session_id)
        return row.get("parent"), row.get("agent") if row.get("parent") else None
    return None, None


def launched_by(parent_pid: int, besides: str) -> str | None:
    """The session of the agent that started this run: the conversation that agent named in the run's environment, when
    it runs many in one process, else the one session its process runs."""
    try:
        name = Path(subprocess.run(["ps", "-o", "comm=", "-p", str(parent_pid)], capture_output=True, text=True, timeout=2).stdout.strip()).name
    except (OSError, subprocess.SubprocessError):
        name = ""
    named = os.environ.get(CONVERSATION_ENV.get(name, "")) or None
    return named if named and named != besides else session_in(parent_pid, besides=besides)


def top_session(session_id: str, agent: str | None) -> str:
    """The tab at the top of a chain of helpers (a subagent's subagent, or a run a subagent started)."""
    for _ in range(8):
        entry = session(session_id)
        agent = entry.get("agent") or agent
        above = entry.get("parent_session") or spawned_by(session_id, agent)[0]
        if not above or above == session_id:
            break
        session_id = above
    return session_id


def is_helper(entry: dict) -> bool:
    """Whether a session works for another one: a subagent with its own conversation, or a run another agent started."""
    return bool(entry.get("parent_session") or entry.get("parent_pid"))


def remember_session(session_id: str, *, cwd: str | None = None, transcript: str | None = None,
                     prompt: str | None = None, process: dict | None = None, title: str | None = None) -> dict:
    """Record which tab a session lives in. A new session in the same agent process (/clear) keeps the tab's mute."""
    path = state_path("sessions", session_id)
    state = read_state(path)
    process = agent_process() if process is None else process
    update: dict = {"session_id": session_id, "seen_at": time.time(), **process}
    if process.get("pid"):
        update["launch_env"] = launch_env()
        # A subagent, or a run another agent started, is a helper: it belongs to the tab it works for (speech_status, and
        # the app's SessionScan, which folds it into that tab).
        parent_pid = process.get("parent_pid")
        parent, subagent = spawned_by(session_id, process.get("agent"))
        parent = parent or (launched_by(parent_pid, besides=session_id) if parent_pid else None)
        if not parent and state.get("pid") == process["pid"]:  # still what it was, should its tool's database not open now
            parent, subagent = state.get("parent_session"), state.get("subagent")
        update |= {"parent_pid": parent_pid, "parent_session": top_session(parent, process.get("agent")) if parent else None,
                   "subagent": subagent if parent else None}
    if cwd or ("cwd" not in state and not process.get("ide")):  # a conversation outside a project has no folder
        update["cwd"] = cwd or os.getcwd()
    if transcript:
        update["transcript"] = transcript
    title = title or transcript_title(transcript or state.get("transcript"))
    if title:
        update["title"] = title
    if prompt:
        update["last_prompt"] = " ".join(prompt.split())[:160]
        update["prompted_at"] = time.time()
    # A /clear keeps the tab's mute: a terminal tab, or a Claude process (one per session, in the Claude app or an IDE
    # too). Codex in the ChatGPT app, the Antigravity IDE and OpenCode's service run every conversation in one process,
    # so another conversation there is not this tab's earlier self.
    if "quiet" not in state and process.get("pid") and (process.get("tty") or process.get("agent") == "Claude"):
        siblings = [read_state(other) for other in path.parent.glob("*.json") if other != path]
        siblings = [s for s in siblings if s.get("pid") == process["pid"] and s.get("tty") == process.get("tty") and "quiet" in s]
        if siblings:
            update["quiet"] = max(siblings, key=lambda s: s.get("seen_at", 0))["quiet"]
    state |= update
    write_state(path, state)
    return state


def session(session_id: str | None) -> dict:
    return read_state(state_path("sessions", session_id)) if session_id else {}


def session_in(pid: int, besides: str | None = None) -> str | None:
    """The session an agent process is running now: the one it recorded last (a /clear starts a new one in it)."""
    entries = [read_state(path) for path in (home() / "sessions").glob("*.json")]
    entries = [entry for entry in entries if entry.get("pid") == pid and entry.get("session_id") not in {None, besides}]
    return max(entries, key=lambda entry: entry.get("seen_at", 0))["session_id"] if entries else None


def update_session(session_id: str, **values) -> None:
    path = state_path("sessions", session_id)
    write_state(path, read_state(path) | {"session_id": session_id} | values)


def voice_for(session_id: str | None, settings: dict, available: list[str], engine: str = "kokoro") -> str:
    """The voice a tab speaks with in this engine: the one picked for it in the menu bar; otherwise, with voice_per_tab
    on, the first pool voice no other open tab is using, kept for the tab's life (a /clear keeps it). Each engine has its
    own picks, so switching engines and back keeps every tab's voice."""
    main_key, pick_key, auto_key = VOICE_KEYS.get(engine, VOICE_KEYS["kokoro"])
    usable = lambda name: bool(name) and (not available or name in available)  # noqa: E731
    main = settings.get(main_key) if usable(settings.get(main_key)) else (available[0] if available else settings.get(main_key) or "")
    if engine == "qwen" and not usable(settings.get(main_key)) and "ryan" in available:
        main = "ryan"
    entry = session(session_id)
    if usable(entry.get(pick_key)):
        return entry[pick_key]
    if not session_id or not settings.get("voice_per_tab", True):
        return main
    if usable(entry.get(auto_key)):
        return entry[auto_key]
    voice_of = lambda other: other.get(pick_key) or other.get(auto_key)  # noqa: E731
    others = [read_state(path) for path in (home() / "sessions").glob("*.json")]
    others = [other for other in others if other.get("session_id") not in {None, session_id} and pid_alive(other.get("pid"))]
    same_tab = [other for other in others if entry.get("pid") and other.get("pid") == entry.get("pid")]
    inherited = next((voice_of(other) for other in same_tab if usable(voice_of(other))), None)
    taken = {voice_of(other) for other in others if other not in same_tab}
    pool = [main] + [name for name in (QWEN_POOL if engine == "qwen" else VOICE_POOL) if name != main and usable(name)]
    chosen = inherited or next((name for name in pool if name not in taken), main)
    update_session(session_id, **{auto_key: chosen})
    return chosen


def paused_for(item_id: str) -> bool:
    """Whether the user paused this utterance. A pause names one update, so it never holds the next one."""
    control = read_state(home() / "control.json")
    return bool(control.get("paused")) and control.get("id") == item_id


def is_off() -> bool:
    """Whether the user turned Brain Speak off. Without the app the engine plays through afplay, so quitting the app
    alone would not silence it (Ken 2026-12-15: "I used the menu-bar Quit; it still spoke")."""
    return (home() / "off.json").exists()


def turn_off(by: str) -> None:
    write_state(home() / "off.json", {"at": time.time(), "by": by})


def turn_on() -> None:
    (home() / "off.json").unlink(missing_ok=True)


def speech_status(session_id: str | None, subagent: bool = False) -> tuple[bool, str]:
    """Whether this session may speak now. Asked before an update is made and again while it waits and plays, so turning
    Brain Speak off or muting the tab also ends what is playing or waiting.

    A subagent (inside its parent's session, or a conversation of its own as in Gemini, Codex and OpenCode), and a run
    another agent started (a headless `claude -p` or `codex exec`, such as a reviewer a studio script runs), is a helper
    of its parent's tab: muting that tab mutes it, and it stays silent unless the user turned helpers' speech on for the
    tab (Ken 2026-12-16: "suppress/prevent SUBAGENTS from using brain speak unless the user asked for it, and also make
    subagents match the main agent"; muted reviewer runs kept talking)."""
    if is_off():
        return False, "brain-speak-off"
    entry = session(session_id)
    parent = session(entry.get("parent_session"))
    if entry.get("quiet") or parent.get("quiet"):
        return False, "quiet-session"
    if (subagent or is_helper(entry)) and not (parent or entry).get("subagents_speak"):
        return False, "subagent-silent"
    return True, "allowed"


def floor_holders() -> set[str]:
    """The tabs the user is waiting on: prompted within FLOOR_SECONDS and not yet answered (a muted tab never answers, and
    a helper was prompted by its agent, not the user)."""
    now, holders = time.time(), set()
    for path in (home() / "sessions").glob("*.json"):
        entry = read_state(path)
        prompted = entry.get("prompted_at", 0)
        if not entry.get("session_id") or entry.get("quiet") or is_helper(entry):
            continue
        if now - prompted < FLOOR_SECONDS and entry.get("last_spoken_at", 0) < prompted:
            holders.add(entry["session_id"])
    return holders


def must_wait_for_floor(session_id: str | None) -> bool:
    """Whether this update waits because the user is waiting on another tab's answer."""
    holders = floor_holders()
    return bool(holders) and session_id not in holders


def mark_speaker(session_id: str, text: str, subagent: str) -> None:
    """An agent's tool hook saw a subagent call speak with this text: say so before the call reaches the engine, through
    whatever MCP server the session runs (one started before subagent labels would refuse a `subagent` argument)."""
    text = " ".join(str(text or "").split())
    if session_id and text and subagent:
        write_state(state_path("speakers", f"{session_id}\n{text}"), {"subagent": subagent, "at": time.time()})


def take_speaker(session_id: str | None, text: str) -> str | None:
    """The subagent marked as saying this text for this session just now, if one was (the mark is used once)."""
    if not session_id:
        return None
    path = state_path("speakers", f"{session_id}\n{' '.join(text.split())}")
    mark = read_state(path)
    path.unlink(missing_ok=True)
    return mark.get("subagent") if time.time() - mark.get("at", 0) < SPEAKER_MARK_SECONDS else None


def set_quiet(session_id: str, quiet: bool) -> None:
    update_session(session_id, quiet=quiet)


def set_subagents_speak(session_id: str, on: bool) -> str:
    """Let a tab's subagents and the runs it starts speak (the user asked to hear them), or silence them again. Given a
    helper run's own session, it is set on the parent's tab. Returns the tab's session id."""
    tab = session(session_id).get("parent_session") or session_id
    update_session(tab, subagents_speak=on)
    return tab


def pid_alive(pid: object) -> bool:
    try:
        os.kill(int(str(pid)), 0)
        return True
    except PermissionError:
        return True  # it exists, owned by another user
    except (OSError, ValueError):
        return False


def live_claude_sessions() -> set[str]:
    """Session ids in Claude Code's own registry (~/.claude/sessions/<pid>.json) whose process is alive."""
    ids = set()
    for path in (Path.home() / ".claude/sessions").glob("*.json"):
        entry = read_state(path)
        if entry.get("sessionId") and pid_alive(entry.get("pid")):
            ids.add(str(entry["sessionId"]))
    return ids


def age_seconds(path: Path) -> float:
    try:
        return time.time() - path.stat().st_mtime
    except OSError:
        return 0.0


def prune_sessions() -> None:
    """Forget closed tabs (silent ones after an hour, ones that spoke after two days, never more than CLOSED_KEEP),
    helpers an hour after their process ended (they take no closed tab's place), leftover files with no session id, and
    expired duplicate digests. An open session never prompted that turns out to be a subagent is linked to its tab."""
    live, closed = live_claude_sessions(), []
    for path in (home() / "sessions").glob("*.json"):
        entry = read_state(path)
        if not entry.get("session_id"):
            if age_seconds(path) > ORPHAN_KEEP_SECONDS:
                path.unlink(missing_ok=True)
        elif entry["session_id"] in live or pid_alive(entry.get("pid")):
            if not entry.get("prompted_at") and not is_helper(entry):
                parent, subagent = spawned_by(entry["session_id"], entry.get("agent"))
                if parent:
                    update_session(entry["session_id"], parent_session=top_session(parent, entry.get("agent")), subagent=subagent)
        elif is_helper(entry):
            if time.time() - entry.get("seen_at", 0) > SILENT_CLOSED_KEEP_SECONDS:
                path.unlink(missing_ok=True)
        else:
            closed.append((max(entry.get("seen_at", 0), entry.get("last_spoken_at", 0)), bool(entry.get("last_spoken_at")), path))
    closed.sort(reverse=True)
    for index, (active, spoke, path) in enumerate(closed):
        keep = CLOSED_KEEP_SECONDS if spoke else SILENT_CLOSED_KEEP_SECONDS
        if index >= CLOSED_KEEP or time.time() - active > keep:
            path.unlink(missing_ok=True)
    for path in [*(home() / "utterances").glob("*.json"), *(home() / "speakers").glob("*.json")]:
        if age_seconds(path) > DIGEST_KEEP_SECONDS:
            path.unlink(missing_ok=True)


def app_alive() -> bool:
    beat = read_state(home() / "app.json")
    pid = beat.get("pid")
    return bool(pid) and time.time() - beat.get("at", 0) <= APP_HEARTBEAT_SECONDS and pid_alive(pid)

