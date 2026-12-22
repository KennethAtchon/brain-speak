"""brain-speak command line.

  brain-speak say "text" [--session-id ID] [--subagent Explore] [--voice af_heart] [--background] [--output file.m4a]
  brain-speak register [--event session|prompt|stop] < hook-payload.json   (Claude Code / Codex / Gemini hook)
  brain-speak notify < hook-payload.json                               (Claude Code Notification hook)
  brain-speak mark-speaker --session-id ID --subagent NAME --text "…"  (a tool hook: this subagent is about to say this)
  brain-speak quiet|unquiet --session-id ID
  brain-speak subagents on|off --session-id ID                         (let the tab's subagents and helper runs speak; off by default)
  brain-speak off|on                                                   (turn all speech off, stopping what plays now; or back on)
  brain-speak voices | status
  brain-speak setup [--kokoro] [--qwen] [--engine kokoro|qwen] [--yes]  (download voices, build the app, connect agents)
  brain-speak mcp                                                      (stdio MCP server with a `speak` tool)
"""
from __future__ import annotations

import argparse
import json
import os
import re
import subprocess
import sys
from pathlib import Path

from . import history, speech, state, tts

ENGINE_ROOT = Path(__file__).resolve().parents[1]


def engine_command() -> list[str]:
    return [sys.executable, "-m", "brainspeak"]


def voice_list() -> dict:
    """Each engine's voices, Qwen's described, and which engines are downloaded."""
    qwen = tts.voices("qwen")
    return {"voices": tts.voices("kokoro"), "qwen_voices": qwen, "qwen_labels": {name: tts.QWEN_VOICES.get(name, name.title()) for name in qwen},
            "engines": {name: tts.installed(name) for name in tts.ENGINES}}


def write_voice_list() -> None:
    """Give the app the voice lists, so it never runs the engine (or reads the model cache) itself."""
    path = state.home() / "voices.json"
    info = voice_list()
    if state.read_state(path) != info:
        state.write_state(path, info)


def resolve_session(explicit: str | None) -> str | None:
    """An explicit or environment session id; otherwise one per agent process, so tabs stay apart."""
    session_id = explicit or state.caller_session_id()
    if session_id:
        state.remember_session(session_id)
        return session_id
    process = state.agent_process()
    if process.get("pid"):
        session_id = f"{process['agent'].lower()}-{process['pid']}"
        state.remember_session(session_id, process=process)
        return session_id
    return None


def background(arguments: list[str]) -> dict:
    log = state.home() / "speak.log"
    log.parent.mkdir(parents=True, exist_ok=True)
    environment = os.environ | {"PYTHONPATH": str(ENGINE_ROOT)}
    with log.open("ab") as handle:
        subprocess.Popen([*engine_command(), *arguments], stdin=subprocess.DEVNULL, stdout=handle, stderr=subprocess.STDOUT,
                         start_new_session=True, env=environment)
    return {"status": "started", "log": str(log)}


def cmd_say(args: argparse.Namespace) -> dict:
    text = " ".join(args.text or [])
    if args.output:
        return {"status": "completed", "backend": speech.render(text, Path(args.output), voice=args.voice, backend=args.tts), "output": args.output}
    session_id = resolve_session(args.session_id)
    kind, subagent = getattr(args, "kind", None), speech.subagent_label(getattr(args, "subagent", None))
    allowed, reason = state.speech_status(session_id, subagent=bool(subagent))
    if not allowed:
        return {"status": "suppressed", "reason": reason}
    if args.background:
        forward = ["say", text, "--tts", args.tts] + (["--session-id", session_id] if session_id else []) + (["--voice", args.voice] if args.voice else [])
        return background(forward + (["--kind", kind] if kind else []) + (["--subagent", subagent] if subagent else []))
    return speech.speak(text, session_id, voice=args.voice, backend=args.tts, kind=kind, subagent=subagent)


QUIET_PROMPTS = {"quiet this session", "mute this session"}
LOUD_PROMPTS = {"voice on", "resume speech", "unmute this session"}


GEMINI_EVENTS = {"SessionStart": "session", "PreInvocation": "prompt", "Stop": "stop"}
GEMINI_STATUS = {"prompt": "busy", "stop": "idle"}  # the menu bar shows a Gemini tab as Working between the two


def hook_event(payload: dict, event: str) -> dict:
    """One shape for every agent's hook payload. Claude Code, Codex and the OpenCode plugin send snake_case keys (the
    plugin adds the session's `title`). Antigravity (Gemini) sends camelCase with the event's own name, and fires
    PreInvocation before every model call of a turn (invocationNum 0 is the user's prompt), so only that first call
    counts as a prompt."""
    if "conversationId" not in payload:
        return {"session_id": str(payload.get("session_id") or ""), "event": event, "cwd": payload.get("cwd"),
                "transcript": payload.get("transcript_path"), "prompt": payload.get("prompt") if event == "prompt" else None,
                "title": str(payload.get("title") or "").strip() or None, "gemini": False, "repeat": False}
    event = GEMINI_EVENTS.get(str(payload.get("hookEventName")), event)
    workspaces = payload.get("workspacePaths") or []
    repeat = event == "prompt" and payload.get("invocationNum", 0) != 0
    return {"session_id": str(payload.get("conversationId") or ""), "event": event,
            "cwd": payload.get("cwd") or (workspaces[0] if workspaces else None), "transcript": None,
            "prompt": payload.get("lastUserInput") if event == "prompt" else None, "title": None, "gemini": True, "repeat": repeat}


def cmd_register(args: argparse.Namespace) -> dict:
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return {}
    hook = hook_event(payload, args.event) if isinstance(payload, dict) else {}
    session_id = hook.get("session_id")
    if not session_id or hook["repeat"]:
        return {}
    prompt = hook["prompt"]
    was_quiet = bool(state.session(session_id).get("quiet"))
    known = state.gemini_conversation(session_id) if hook["gemini"] else {}  # the Antigravity IDE's hooks name no folder
    state.remember_session(session_id, cwd=hook["cwd"] or known.get("cwd"), transcript=hook["transcript"], prompt=prompt,
                           title=known.get("title") if hook["gemini"] else hook["title"])
    if hook["gemini"] and hook["event"] in GEMINI_STATUS:
        state.update_session(session_id, status=GEMINI_STATUS[hook["event"]])
    spoken = str(prompt or "").strip().lower().rstrip(".!")
    if spoken in QUIET_PROMPTS | LOUD_PROMPTS:
        state.set_quiet(session_id, spoken in QUIET_PROMPTS)
    if not args.remind or hook["event"] not in {"session", "prompt"}:
        return {}
    quiet = bool(state.session(session_id).get("quiet"))
    if state.is_off():
        note = "Brain Speak is turned off; do not call the `speak` tool."
    elif state.speech_status(session_id)[1] == "subagent-silent":
        note = "You are working for another agent, so Brain Speak is off for you: reply in text only and do not call the `speak` tool."
    else:
        note = (f"Brain Speak: call the `speak` tool with a short spoken version of meaningful replies and progress "
                f"(session_id {session_id}). Do not retry busy or duplicate suppression."
                + (" This session is quiet; do not speak." if quiet else ""))
    if hook["gemini"]:
        # Antigravity keeps an injected system message for the rest of the conversation, so Gemini is told once at
        # the start and again only when a prompt mutes or unmutes its tab.
        if hook["event"] == "prompt" and quiet == was_quiet:
            return {}
        return {"injectSteps": [{"systemMessage": {"systemMessage": note}}]}
    event = "SessionStart" if hook["event"] == "session" else "UserPromptSubmit"
    return {"hookSpecificOutput": {"hookEventName": event, "additionalContext": note}}


APPROVAL_NOTIFICATIONS = {"permission_prompt", "elicitation_dialog"}


def approval_text(message: str, cwd: str | None) -> str:
    """"Claude needs your permission to use Bash" said as "azelify needs your permission to use Bash." """
    project = Path(cwd or "").name.replace("-", " ").replace("_", " ").strip() or "An agent"
    sentence = re.sub(r"^Claude( Code)?\b", project, " ".join(message.split())) or f"{project} is waiting for you"
    return sentence if sentence.endswith((".", "!", "?")) else sentence + "."


def cmd_notify(_: argparse.Namespace) -> dict:
    """Claude Code's Notification hook: say out loud that a tab is waiting for the user's approval or input."""
    try:
        payload = json.load(sys.stdin)
    except ValueError:
        return {}
    if not isinstance(payload, dict) or not payload.get("session_id"):
        return {}
    message = str(payload.get("message") or "")
    kind = payload.get("notification_type") or ("permission_prompt" if "permission" in message.lower() else "")
    if kind not in APPROVAL_NOTIFICATIONS:
        return {}
    session_id = str(payload["session_id"])
    state.remember_session(session_id, cwd=payload.get("cwd"), transcript=payload.get("transcript_path"))
    if not state.speech_status(session_id)[0]:
        return {}
    return background(["say", approval_text(message, payload.get("cwd")), "--session-id", session_id, "--kind", "approval"])


def cmd_status(_: argparse.Namespace) -> dict:
    saved = history.items()
    return {"home": str(state.home()), "on": not state.is_off(), "app_running": state.app_alive(), "settings": state.settings(),
            "engine": tts.engine(), "installed": {name: tts.installed(name) for name in tts.ENGINES},
            "mlx_python": tts.mlx_python(), "voices": len(tts.voices(tts.engine())),
            "unheard": sum(history.unheard(item) for item in saved),
            "recent": [{"text": item["text"][:80], "duration": round(item.get("duration", 0), 1), "skipped": item.get("skipped")}
                       for item in saved[:5]]}


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(prog="brain-speak", description="One local voice for many AI coding agents.")
    sub = parser.add_subparsers(dest="command", required=True)
    say = sub.add_parser("say", help="speak text (or write it to --output)")
    say.add_argument("text", nargs="*")
    say.add_argument("--text", dest="text_flag")
    say.add_argument("--session-id")
    say.add_argument("--voice")
    say.add_argument("--tts", choices=("auto", "kokoro", "qwen", "say"), default="auto")
    say.add_argument("--background", action="store_true", help="return at once; speech plays in a detached process")
    say.add_argument("--output", help="write .wav/.m4a/.mp4 and play nothing")
    say.add_argument("--kind", choices=("approval",), help="an agent waiting for the user: waits for the speaker, never skipped as a duplicate")
    say.add_argument("--subagent", help="the speaker is this subagent of the session (its agent type, such as Explore): same tab, labelled")
    register = sub.add_parser("register", help="hook: record the session's tab, folder and title from a JSON payload on stdin")
    register.add_argument("--event", choices=("session", "prompt", "stop"), default="session")
    register.add_argument("--remind", action="store_true", help="also return context telling the model to use the speak tool")
    for name in ("quiet", "unquiet"):
        sub.add_parser(name).add_argument("--session-id", required=True)
    helpers = sub.add_parser("subagents", help="let a tab's subagents and the runs it starts speak (the user asked to hear them), or silence them; off by default")
    helpers.add_argument("switch", choices=("on", "off"))
    helpers.add_argument("--session-id", required=True, help="the tab's session (a helper run's own id names its parent's tab)")
    sub.add_parser("off", help="turn Brain Speak off: nothing speaks, and what is playing or waiting stops (as quitting the app does)")
    sub.add_parser("on", help="turn Brain Speak back on (as opening the app does)")
    sub.add_parser("notify", help="hook: speak a Claude Code Notification (approval or input needed) from a JSON payload on stdin")
    mark = sub.add_parser("mark-speaker", help="hook: the session's subagent NAME is about to say TEXT, so its update is labelled")
    mark.add_argument("--session-id", required=True)
    mark.add_argument("--subagent", required=True)
    mark.add_argument("--text", required=True)
    sub.add_parser("voices", help="each engine's voices in the local models")
    sub.add_parser("status")
    from . import setup
    setup.add_parser(sub)
    sub.add_parser("mcp", help="run the stdio MCP server")
    args = parser.parse_args(argv)
    write_voice_list()
    if args.command == "say":
        if args.text_flag:
            args.text = [args.text_flag]
        result = cmd_say(args)
    elif args.command == "register":
        result = cmd_register(args)
    elif args.command in {"quiet", "unquiet"}:
        state.set_quiet(args.session_id, args.command == "quiet")
        result = {"session_id": args.session_id, "quiet": args.command == "quiet"}
    elif args.command == "subagents":
        tab = state.set_subagents_speak(args.session_id, args.switch == "on")
        result = {"session_id": tab, "subagents_speak": args.switch == "on"}
    elif args.command in {"off", "on"}:
        state.turn_off("cli") if args.command == "off" else state.turn_on()
        result = {"on": args.command == "on"}
    elif args.command == "notify":
        result = cmd_notify(args)
    elif args.command == "mark-speaker":
        state.mark_speaker(args.session_id, args.text, speech.subagent_label(args.subagent) or "")
        result = {"session_id": args.session_id, "marked": True}
    elif args.command == "voices":
        result = {"engine": tts.engine()} | voice_list()
    elif args.command == "setup":
        return setup.run(args)
    elif args.command == "status":
        result = cmd_status(args)
    else:
        from . import mcp
        return mcp.serve()
    print(json.dumps(result))
    return 1 if result.get("status") == "failed" else 0
