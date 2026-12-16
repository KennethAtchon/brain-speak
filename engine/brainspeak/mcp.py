"""Minimal stdio MCP server (newline-delimited JSON-RPC 2.0) exposing one tool: `speak`."""
from __future__ import annotations

import argparse
import json
import sys

from . import cli

PROTOCOL = "2025-06-18"
SPEAK = {
    "name": "speak",
    "description": ("Say a short spoken update out loud on the user's Mac. Use it for meaningful replies and progress, "
                    "one call per update, in plain spoken sentences (no markdown, code or paths). Returns at once. "
                    "An update that arrives while another is playing, or while one is paused, waits its turn and plays "
                    "next; a muted tab is silent, a subagent or a run another agent started is silent unless the user turned "
                    "its tab's helpers on, and a duplicate update is spoken once. Never retry."),
    "inputSchema": {
        "type": "object",
        "properties": {
            "text": {"type": "string", "description": "What to say, written for the ear."},
            "session_id": {"type": "string", "description": "Your conversation id, if you know it; it keeps per-tab mute."},
            "voice": {"type": "string", "description": "Optional voice of the engine in use: Kokoro (af_heart) or Qwen (ryan). Usually leave it out: each tab has its own."},
            "subagent": {"type": "string", "description": "Only when you are a subagent: your agent type (such as Explore). Pass your parent's session_id; the update is labelled as yours, and is silent unless the user asked to hear subagents."},
        },
        "required": ["text"],
    },
}


def handle(message: dict) -> dict | None:
    method, ident = message.get("method"), message.get("id")
    if ident is None:
        return None  # notifications need no answer
    if method == "initialize":
        result = {"protocolVersion": message.get("params", {}).get("protocolVersion", PROTOCOL),
                  "capabilities": {"tools": {}}, "serverInfo": {"name": "brain-speak", "version": "0.1.0"}}
    elif method == "tools/list":
        result = {"tools": [SPEAK]}
    elif method == "tools/call" and message.get("params", {}).get("name") == "speak":
        values = message["params"].get("arguments") or {}
        outcome = cli.cmd_say(argparse.Namespace(text=[str(values.get("text", ""))], session_id=values.get("session_id") or None,
                                                 voice=values.get("voice") or None, tts="auto", background=True, output=None,
                                                 subagent=values.get("subagent") or None))
        result = {"content": [{"type": "text", "text": json.dumps(outcome)}], "isError": outcome.get("status") == "failed"}
    elif method == "ping":
        result = {}
    else:
        return {"jsonrpc": "2.0", "id": ident, "error": {"code": -32601, "message": f"unknown method {method}"}}
    return {"jsonrpc": "2.0", "id": ident, "result": result}


def serve() -> int:
    for line in sys.stdin:
        line = line.strip()
        if not line:
            continue
        try:
            reply = handle(json.loads(line))
        except (ValueError, KeyError, TypeError) as exc:
            reply = {"jsonrpc": "2.0", "id": None, "error": {"code": -32700, "message": str(exc)}}
        if reply is not None:
            sys.stdout.write(json.dumps(reply) + "\n")
            sys.stdout.flush()
    return 0
