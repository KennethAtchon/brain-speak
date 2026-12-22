"""The rules a user relies on: one voice at a time, every update waits its turn and only a mute silences, a pause
holds one update and never the next, quiet tabs silent, duplicates spoken once, twenty updates kept with unheard
skipped ones pruned last, closed tabs forgotten, and afplay taking over when the app quits."""
import argparse
import fcntl
import io
import json
import os
import socket
import sys
import tempfile
import threading
import time
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from brainspeak import cli, history, speech, state, tts  # noqa: E402

DEAD_PID = 999_999
REAL_AGENT_PROCESS = state.agent_process  # setUp replaces it, so tabs in these tests never find the real agent


def fake_synthesize(text, output, voice, backend="auto", **_):
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(b"RIFF")
    return "test"


class SpeechRules(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.env = mock.patch.dict(os.environ, {"BRAIN_SPEAK_HOME": self.home.name})
        self.env.start()
        self.spoken = []
        self.patches = [
            mock.patch.object(tts, "synthesize", side_effect=lambda text, *rest, **kw: self.spoken.append(text) or fake_synthesize(text, *rest, **kw)),
            mock.patch.object(state, "agent_process", return_value={}),
            mock.patch.object(state, "live_claude_sessions", return_value=set()),
            mock.patch.object(speech, "play_with_afplay", return_value={"status": "completed", "player": "afplay"}),
        ]
        for patch in self.patches:
            patch.start()

    def tearDown(self):
        for patch in self.patches:
            patch.stop()
        self.env.stop()
        self.home.cleanup()

    def test_an_update_waits_for_the_speaker_and_plays_when_it_is_free(self):
        state.home().mkdir(parents=True, exist_ok=True)
        held = (state.home() / "playback.lock").open("a+")
        fcntl.flock(held, fcntl.LOCK_EX)
        threading.Timer(0.5, held.close).start()
        self.assertEqual(speech.speak("A second update", "tab-a")["status"], "completed")

    def test_an_update_that_waits_too_long_is_saved_for_later_with_its_audio(self):
        state.home().mkdir(parents=True, exist_ok=True)
        with (state.home() / "playback.lock").open("a+") as held, mock.patch.object(speech, "TURN_WAIT_SECONDS", 0.3):
            fcntl.flock(held, fcntl.LOCK_EX)
            result = speech.speak("A second update", "tab-a")
        self.assertEqual(result["reason"], "speech-busy")
        [saved] = history.items()
        self.assertEqual((saved["text"], saved["skipped"], saved["session_id"]), ("A second update", "waited", "tab-a"))
        self.assertTrue(Path(saved["wav"]).exists())
        self.assertTrue(history.unheard(saved))

    def test_quiet_tabs_stay_silent_and_duplicates_play_once(self):
        state.set_quiet("muted", True)
        self.assertEqual(speech.speak("Hello", "muted")["reason"], "quiet-session")
        self.assertEqual(history.items(), [])
        self.assertEqual(speech.speak("Build passed", "tab-b")["status"], "completed")
        self.assertEqual(speech.speak("Build  passed", "tab-b")["reason"], "duplicate-update")
        self.assertEqual(speech.speak("Build passed", "tab-c")["status"], "completed")

    def test_twenty_updates_are_kept_and_unheard_skipped_ones_go_last(self):
        history.save({"id": "0-skipped", "text": "Missed it", "skipped": "busy", "created_at": 1, "wav": ""})
        history.save({"id": "0-heard", "text": "Heard it", "skipped": "busy", "heard_at": 5, "created_at": 2, "wav": ""})
        for index in range(25):
            speech.speak(f"Update {index}", "tab-d")
        kept = history.items()
        self.assertEqual(len(kept), history.HISTORY_KEEP)
        self.assertEqual(kept[-1]["text"], "Missed it")
        self.assertEqual(kept[0]["text"], "Update 24")
        self.assertNotIn("Heard it", [item["text"] for item in kept])
        self.assertEqual(len(list(history.folder().glob("*.wav"))), history.HISTORY_KEEP - 1)

    def test_a_new_update_is_kept_when_twenty_unheard_ones_fill_the_history(self):
        for index in range(history.HISTORY_KEEP):
            history.save({"id": f"0-missed-{index:02d}", "text": f"Missed {index}", "skipped": "busy", "created_at": index + 1, "wav": ""})
        speech.speak("Fresh update", "tab-g")
        texts = [item["text"] for item in history.items()]
        self.assertEqual(texts[0], "Fresh update")
        self.assertEqual(len(texts), history.HISTORY_KEEP)
        self.assertNotIn("Missed 0", texts)

    def test_a_paused_update_gives_the_speaker_to_the_next_and_stays_in_history(self):
        requests = state.home() / "requests"

        def app_pauses_what_it_is_handed():
            deadline = time.monotonic() + 5
            while time.monotonic() < deadline:
                for request in requests.glob("*.json"):
                    item = json.loads(request.read_text())
                    request.unlink()
                    paused = item["text"].startswith("Pause me")
                    state.write_state(state.home() / "playback.json", {"id": item["id"], "status": "paused" if paused else "finished", "player": "app"})
                time.sleep(0.05)

        for index in range(history.HISTORY_KEEP):
            history.save({"id": f"0-missed-{index:02d}", "text": f"Missed {index}", "skipped": "busy", "created_at": index + 1, "wav": ""})
        with mock.patch.object(state, "app_alive", return_value=True):
            threading.Thread(target=app_pauses_what_it_is_handed, daemon=True).start()
            first = speech.speak("Pause me halfway, please.", "tab-i")
            second = speech.speak("The next update still plays.", "tab-i")
        self.assertEqual(first["status"], "paused")
        self.assertEqual(second["status"], "completed")
        self.assertIn("Pause me halfway, please.", [item["text"] for item in history.items()])

    def test_a_pause_holds_only_the_update_it_names(self):
        state.write_state(state.home() / "control.json", {"paused": True, "id": "first"})
        self.assertTrue(state.paused_for("first"))
        self.assertFalse(state.paused_for("next"))
        state.write_state(state.home() / "control.json", {"paused": True})
        self.assertFalse(state.paused_for("first"))

    def test_announce_says_the_project_but_saves_the_update_as_written(self):
        state.write_state(state.home() / "settings.json", {"announce": True})
        state.remember_session("tab-f", cwd="/Users/someone/code/music-video", process={})
        speech.speak("The render finished", "tab-f")
        self.assertEqual(self.spoken[-1], "music video: The render finished")
        self.assertEqual(history.items()[0]["text"], "The render finished")

    def test_a_subagent_speaks_in_its_parents_tab_and_its_update_is_labelled(self):
        state.remember_session("tab-s", cwd="/Users/someone/code/azelify", process={})
        self.assertEqual(speech.speak("Found three callers", "tab-s", subagent="Explore"), {"status": "suppressed", "reason": "subagent-silent"})
        self.assertEqual(self.spoken, [], "silent until the user asks to hear subagents")
        state.set_subagents_speak("tab-s", True)
        speech.speak("Found three callers", "tab-s", subagent="  Explore ")
        saved = history.items()[0]
        self.assertEqual((saved["session_id"], saved["subagent"], saved["text"]), ("tab-s", "Explore", "Found three callers"))
        self.assertEqual(self.spoken[-1], "Found three callers", "said as written while announce is off")
        state.write_state(state.home() / "settings.json", {"announce": True})
        speech.speak("Done reading", "tab-s", subagent="Explore")
        self.assertEqual(self.spoken[-1], "azelify, Explore subagent: Done reading")
        speech.speak("The main answer", "tab-s")
        self.assertNotIn("subagent", history.items()[0])

    def test_a_hooks_mark_labels_the_subagents_update_once(self):
        state.remember_session("tab-m", cwd="/x/azelify", process={})
        state.set_subagents_speak("tab-m", True)
        state.mark_speaker("tab-m", "Found  three callers", "Explore")
        speech.speak("Found three callers", "tab-m")
        self.assertEqual(history.items()[0]["subagent"], "Explore")
        speech.speak("Something else", "tab-m")
        self.assertNotIn("subagent", history.items()[0])
        state.mark_speaker("tab-m", "Old news", "Explore")
        path = state.state_path("speakers", "tab-m\nOld news")
        state.write_state(path, state.read_state(path) | {"at": time.time() - 600})
        speech.speak("Old news", "tab-m")
        self.assertNotIn("subagent", history.items()[0], "a stale mark is ignored")
        with mock.patch.object(sys, "stdout", io.StringIO()):
            cli.main(["mark-speaker", "--session-id", "tab-m", "--subagent", "explore", "--text", "From OpenCode"])
        speech.speak("From OpenCode", "tab-m")
        self.assertEqual(history.items()[0]["subagent"], "explore")

    def test_a_run_another_agent_started_follows_its_parents_tab(self):
        """Ken 2026-12-16: "i muted main agent and subagent is still yapping". Reviewer runs a studio script started as
        `claude -p` from a muted tab were sessions of their own; they now follow that tab and stay silent unless asked."""
        tree = {  # pid: (ppid, executable)
            300: (200, "/Users/k/Library/Application Support/Claude/claude-code/claude.app/Contents/MacOS/claude"),
            200: (150, "/bin/zsh"), 150: (100, "/opt/homebrew/bin/bun"),
            100: (90, "/Users/k/Library/Application Support/Claude/claude-code/claude.app/Contents/MacOS/claude"),
            90: (80, "/Applications/Claude.app/Contents/Helpers/disclaimer"), 80: (1, "/Applications/Claude.app/Contents/MacOS/Claude"),
            60: (50, "/opt/homebrew/bin/codex"), 50: (40, "/opt/homebrew/bin/node"), 40: (1, "/bin/zsh"),
        }
        def ps(command, **_):
            ppid, exe = tree.get(int(command[-1]), (0, ""))
            return mock.Mock(stdout=f"{ppid} {exe}\n" if exe else "")
        with mock.patch.object(state.subprocess, "run", side_effect=ps):
            self.assertEqual(state.agent_above(200), 100, "the Claude session that ran the script")
            self.assertIsNone(state.agent_above(90), "the Claude app itself is not an agent")
            self.assertIsNone(state.agent_above(50), "nor is the node shim that starts the real codex")
        state.write_state(state.home() / "settings.json", {"announce": True})
        state.remember_session("main", cwd="/x/humanmanual", process={"pid": 100, "tty": "", "agent": "Claude"})
        state.remember_session("critic", cwd="/tmp/critic", process={"pid": 300, "tty": "", "agent": "Claude", "parent_pid": 100})
        self.assertEqual(state.session("critic")["parent_session"], "main")
        self.assertEqual(speech.speak("I'd reject this cut", "critic"), {"status": "suppressed", "reason": "subagent-silent"})
        with mock.patch.object(sys, "stdout", io.StringIO()):
            cli.main(["subagents", "on", "--session-id", "critic"])
        self.assertTrue(state.session("main")["subagents_speak"], "set on the parent's tab")
        speech.speak("I'd reject this cut", "critic")
        saved = history.items()[0]
        self.assertEqual((saved["session_id"], saved["subagent"]), ("main", "Claude"))
        self.assertEqual(self.spoken[-1], "humanmanual, Claude subagent: I'd reject this cut")
        self.assertNotIn("last_spoken_at", state.session("main"), "a helper's update is not the tab's answer")
        state.set_quiet("main", True)
        self.assertEqual(speech.speak("Another note", "critic"), {"status": "suppressed", "reason": "quiet-session"})
        self.assertEqual(speech.speak("A note", "main", subagent="Explore"), {"status": "suppressed", "reason": "quiet-session"})
        state.set_quiet("main", False)
        self.assertEqual(speech.speak("The main answer", "main")["status"], "completed", "the tab itself speaks as before")

    def test_a_subagent_with_its_own_conversation_belongs_to_the_tab_that_spawned_it(self):
        """Ken 2026-12-21: "subagents like for gemini are shown as actual agents u can disable on the screen". Antigravity
        runs a subagent as a conversation of its own, with its own hooks, so four auditors were four more tabs."""
        home, sqlite = Path(self.home.name), __import__("sqlite3")
        with sqlite.connect(home / "index.db") as db:
            db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT, agent_name TEXT, parent_conversation_id TEXT)")
            db.executemany("INSERT INTO conversation_summaries VALUES (?, ?, '', ?, ?)",
                           [("asked", "Review the plan", "", ""), ("auditor", "", "helium-auditor", "asked"), ("deeper", "", "research", "auditor")])
        spawned = home / "brain/asked/.system_generated/subagents/too-new.json"
        spawned.parent.mkdir(parents=True)
        spawned.write_text(json.dumps({"subagentDescriptor": {"typeName": "scout"}}))
        with sqlite.connect(home / "state_5.sqlite") as db:
            db.execute("CREATE TABLE threads (id TEXT, agent_role TEXT, agent_nickname TEXT)")
            db.execute("CREATE TABLE thread_spawn_edges (parent_thread_id TEXT, child_thread_id TEXT)")
            db.execute("INSERT INTO threads VALUES ('child', NULL, 'Curie')")
            db.execute("INSERT INTO thread_spawn_edges VALUES ('thread', 'child')")
        with sqlite.connect(home / "opencode.db") as db:
            db.execute("CREATE TABLE session (id TEXT, parent_id TEXT, agent TEXT)")
            db.executemany("INSERT INTO session VALUES (?, ?, ?)", [("ses_main", None, "build"), ("ses_child", "ses_main", "explore")])
        gemini = {"pid": os.getpid(), "tty": "", "agent": "Gemini", "ide": True}
        with mock.patch.object(state, "GEMINI_SUMMARIES", home / "index.db"), mock.patch.object(state, "GEMINI_IDE_SUMMARIES", home / "absent/x.db"), \
                mock.patch.object(state, "CODEX_HOME", home), mock.patch.object(state, "OPENCODE_DB", home / "opencode.db"):
            self.assertEqual(state.spawned_by("child", "Codex"), ("thread", "Curie"))
            self.assertEqual(state.spawned_by("thread", "Codex"), (None, None))
            self.assertEqual(state.spawned_by("ses_child", "OpenCode"), ("ses_main", "explore"))
            self.assertEqual(state.spawned_by("ses_main", "OpenCode"), (None, None))
            for conversation in ("asked", "auditor", "deeper", "too-new"):
                state.remember_session(conversation, process=gemini)
            state.update_session("older", pid=os.getpid(), agent="Gemini")  # recorded before its parent was looked up
            with mock.patch.object(state, "spawned_by", return_value=("asked", "helium-auditor")):
                state.update_session("asked", prompted_at=1)
                state.prune_sessions()
        linked = {name: (state.session(name).get("parent_session"), state.session(name).get("subagent"))
                  for name in ("asked", "auditor", "deeper", "too-new", "older")}
        self.assertEqual(linked, {"asked": (None, None), "auditor": ("asked", "helium-auditor"), "deeper": ("asked", "research"),
                                  "too-new": ("asked", "scout"), "older": ("asked", "helium-auditor")})
        state.remember_session("auditor", process=gemini)
        self.assertEqual(state.session("auditor")["parent_session"], "asked", "kept while Antigravity's index cannot be read")
        self.assertEqual(speech.speak("Audit done", "auditor"), {"status": "suppressed", "reason": "subagent-silent"})
        with mock.patch.object(sys, "stdin", io.StringIO(json.dumps({"session_id": "auditor"}))):
            told = cli.cmd_register(argparse.Namespace(event="session", remind=True))
        self.assertIn("do not call the `speak` tool", told["hookSpecificOutput"]["additionalContext"])
        state.set_subagents_speak("auditor", True)
        speech.speak("Audit done", "auditor")
        self.assertEqual((history.items()[0]["session_id"], history.items()[0]["subagent"]), ("asked", "helium-auditor"))
        state.set_quiet("asked", True)
        self.assertEqual(speech.speak("Audit again", "auditor"), {"status": "suppressed", "reason": "quiet-session"})

    def test_a_run_started_from_an_app_with_many_conversations_belongs_to_the_one_that_started_it(self):
        for name, folder in (("asked", 1), ("later", 2)):
            state.update_session(name, pid=100, agent="Gemini", seen_at=folder)
        with mock.patch.object(state.subprocess, "run", return_value=mock.Mock(stdout="/Applications/Antigravity.app/x/language_server\n")), \
                mock.patch.dict(os.environ, {"ANTIGRAVITY_ROOT_CONVERSATION_ID": "asked"}):
            state.remember_session("worker", prompt="build it", process={"pid": 300, "tty": "", "agent": "Claude", "parent_pid": 100})
        self.assertEqual(state.session("worker")["parent_session"], "asked", "not the conversation seen last")
        self.assertEqual(state.floor_holders(), set(), "its agent prompted it, so no tab waits for its answer")

    def test_helpers_take_no_closed_tabs_place(self):
        now = time.time()
        for index in range(state.CLOSED_KEEP + 3):
            state.update_session(f"run-{index}", pid=DEAD_PID, seen_at=now - 60, parent_session="tab")
        state.update_session("old-run", pid=DEAD_PID, seen_at=now - 2 * 3600, parent_pid=DEAD_PID)
        state.update_session("closed-tab", pid=DEAD_PID, seen_at=now - 3000)
        state.prune_sessions()
        self.assertEqual(state.session("closed-tab")["session_id"], "closed-tab")
        self.assertEqual(state.session("old-run"), {})

    def test_the_say_command_passes_the_subagent_on(self):
        with mock.patch.object(speech, "speak", return_value={"status": "completed"}) as speak, \
                mock.patch.object(cli, "background", return_value={"status": "started"}) as background, \
                mock.patch.object(sys, "stdout", io.StringIO()):
            self.assertEqual(cli.cmd_say(argparse.Namespace(text=["hello"], session_id="tab-c", subagent="Explore", output=None,
                                                            voice=None, tts="auto", background=True)),
                             {"status": "suppressed", "reason": "subagent-silent"})
            background.assert_not_called()
            cli.main(["subagents", "on", "--session-id", "tab-c"])
            cli.main(["say", "hello", "--session-id", "tab-c", "--subagent", "Explore"])
            self.assertEqual(speak.call_args.kwargs["subagent"], "Explore")
            cli.main(["say", "hello", "--session-id", "tab-c", "--subagent", "Explore", "--background"])
            self.assertEqual(background.call_args.args[0][-2:], ["--subagent", "Explore"])

    def test_an_opencode_prompt_registers_its_tab_with_the_sessions_title(self):
        payload = {"session_id": "ses_abc", "cwd": "/x/marketing-studio", "prompt": "make the loop", "title": "Frame Chaos loop"}
        with mock.patch.object(sys, "stdin", io.StringIO(json.dumps(payload))):
            self.assertEqual(cli.cmd_register(argparse.Namespace(event="prompt", remind=False)), {})
        entry = state.session("ses_abc")
        self.assertEqual((entry["cwd"], entry["title"], entry["last_prompt"]), ("/x/marketing-studio", "Frame Chaos loop", "make the loop"))
        self.assertIn("ses_abc", state.floor_holders(), "the prompted tab has the floor")

    def test_closed_tabs_are_forgotten_and_open_ones_kept(self):
        now = time.time()
        sessions = {
            "open": {"pid": os.getpid(), "seen_at": now - 10 * 86400},
            "closed-spoke-today": {"pid": DEAD_PID, "seen_at": now - 3600, "last_spoken_at": now - 3600},
            "closed-spoke-last-week": {"pid": DEAD_PID, "seen_at": now - 7 * 86400, "last_spoken_at": now - 7 * 86400},
            "closed-silent": {"pid": DEAD_PID, "seen_at": now - 2 * 3600},
        }
        for session_id, values in sessions.items():
            state.update_session(session_id, **values)
        orphan = state.home() / "sessions" / "orphan.json"
        orphan.write_text(json.dumps({"attempted": True}))
        os.utime(orphan, (now - 2 * 86400, now - 2 * 86400))
        state.prune_sessions()
        left = sorted(state.read_state(path).get("session_id") for path in (state.home() / "sessions").glob("*.json"))
        self.assertEqual(left, ["closed-spoke-today", "open"])

    def test_a_resumed_session_keeps_its_switches_but_not_its_session_or_prompt(self):
        words = ["--dangerously-skip-permissions", "--model", "opus", "--resume", "abc", "--verbose", "fix the bug"]
        self.assertEqual(state.launch_args(words), ["--dangerously-skip-permissions"])
        self.assertEqual(state.launch_args(["--permission-mode=auto", "--continue"]), ["--permission-mode=auto"])
        self.assertEqual(state.launch_args(["--dangerously-skip-permissions", "--conversation=abc", "--new-project"]),
                         ["--dangerously-skip-permissions"])

    def test_a_gemini_tab_registers_through_its_own_hooks_and_shows_working_until_it_stops(self):
        def hook(name, **fields):
            payload = {"conversationId": "conv-1", "workspacePaths": ["/x/azelify"], "cwd": "/x/azelify",
                       "hookEventName": name, "lastUserInput": "fix the rig", **fields}
            with mock.patch.object(sys, "stdin", io.StringIO(json.dumps(payload))), \
                    mock.patch.object(state, "GEMINI_SUMMARIES", Path(self.home.name) / "absent.db"):
                return cli.cmd_register(argparse.Namespace(event="session", remind=True))

        started = hook("SessionStart")
        self.assertIn("conv-1", started["injectSteps"][0]["systemMessage"]["systemMessage"])
        self.assertEqual(hook("PreInvocation", invocationNum=0), {})
        self.assertEqual((state.session("conv-1")["status"], state.session("conv-1")["last_prompt"]), ("busy", "fix the rig"))
        self.assertEqual(hook("PreInvocation", invocationNum=1, lastUserInput="quiet this session"), {})
        self.assertNotIn("quiet", state.session("conv-1"), "a later model call of the same turn is not a new prompt")
        self.assertEqual(hook("Stop", terminationReason="NO_TOOL_CALL"), {})
        self.assertEqual(state.session("conv-1")["status"], "idle")
        muted = hook("PreInvocation", invocationNum=0, lastUserInput="quiet this session")
        self.assertIn("do not speak", muted["injectSteps"][0]["systemMessage"]["systemMessage"])
        unmuted = hook("PreInvocation", invocationNum=0, lastUserInput="Voice on.")
        self.assertFalse(state.session("conv-1")["quiet"])
        self.assertNotIn("do not speak", unmuted["injectSteps"][0]["systemMessage"]["systemMessage"])

    def test_sessions_open_in_an_app_are_named_and_keep_their_own_mute(self):
        """Ken 2026-12-15: "fix brain speak to work with ides too not just the terminal". The Antigravity IDE runs Gemini
        in its language server and names no folder in its hooks; Codex in the ChatGPT app runs every thread in one process."""
        ide = "/Applications/Antigravity.app/Contents/Resources/bin/language_server --standalone --override_ide_name antigravity"
        with mock.patch.object(state.subprocess, "run", return_value=mock.Mock(stdout=f"17585 ?? {ide}\n")):
            ide_process = REAL_AGENT_PROCESS(4242)
        self.assertEqual(ide_process, {"pid": 4242, "tty": "", "agent": "Gemini", "launch_args": [], "ide": True})
        state.remember_session("conv-outside-a-project", process=ide_process)
        self.assertNotIn("cwd", state.session("conv-outside-a-project"), "not the IDE's config folder its hooks run in")
        index = Path(self.home.name) / "ide.db"
        with __import__("sqlite3").connect(index) as db:
            db.execute("CREATE TABLE conversation_summaries (conversation_id TEXT, title TEXT, workspace_uris TEXT)")
            db.execute("INSERT INTO conversation_summaries VALUES ('conv-ide', 'Fix the rig', '[\"file:///x/my%20game\"]')")
        with mock.patch.object(state, "GEMINI_SUMMARIES", Path(self.home.name) / "absent.db"), \
                mock.patch.object(state, "GEMINI_IDE_SUMMARIES", index):
            self.assertEqual(state.gemini_conversation("conv-ide"), {"title": "Fix the rig", "cwd": "/x/my game"})
        state.remember_session("thread-1", process={"pid": 4243, "tty": "", "agent": "Codex"})
        state.set_quiet("thread-1", True)
        state.remember_session("thread-2", process={"pid": 4243, "tty": "", "agent": "Codex"})
        self.assertNotIn("quiet", state.session("thread-2"), "another thread in the app's one process is not a /clear")
        state.remember_session("claude-1", process={"pid": 4244, "tty": "", "agent": "Claude"})
        state.set_quiet("claude-1", True)
        state.remember_session("claude-after-clear", process={"pid": 4244, "tty": "", "agent": "Claude"})
        self.assertTrue(state.session("claude-after-clear")["quiet"], "a Claude in the Claude app is one process per tab")

    def test_open_tabs_get_different_voices_and_a_cleared_tab_keeps_its_own(self):
        settings = {"voice": "af_heart", "voice_per_tab": True}
        state.update_session("tab-1", pid=os.getpid())
        state.update_session("tab-2", pid=os.getppid())
        first, second = state.voice_for("tab-1", settings, []), state.voice_for("tab-2", settings, [])
        self.assertEqual(first, "af_heart")
        self.assertNotEqual(first, second)
        state.update_session("tab-1-after-clear", pid=os.getpid())
        self.assertEqual(state.voice_for("tab-1-after-clear", settings, []), "af_heart")
        self.assertEqual(state.voice_for("tab-2", {"voice": "af_heart", "voice_per_tab": False}, []), "af_heart")

    def test_with_qwen_each_tab_gets_its_own_qwen_voice_and_its_kokoro_voice_is_kept_for_later(self):
        qwen = ["aiden", "dylan", "ryan", "serena", "vivian"]
        settings = {"voice": "af_heart", "qwen_voice": "ryan", "engine": "qwen", "voice_per_tab": True}
        state.update_session("tab-1", pid=os.getpid(), voice="bm_george")  # picked in Kokoro
        state.update_session("tab-2", pid=os.getppid())
        first, second = state.voice_for("tab-1", settings, qwen, "qwen"), state.voice_for("tab-2", settings, qwen, "qwen")
        self.assertEqual(first, "ryan")
        self.assertIn(second, qwen)
        self.assertNotEqual(first, second)
        self.assertEqual(state.voice_for("tab-1", settings, [], "kokoro"), "bm_george", "the Kokoro pick survives Qwen")
        state.update_session("tab-2", qwen_voice="serena")  # picked in the menu bar with Qwen on
        self.assertEqual(state.voice_for("tab-2", settings, qwen, "qwen"), "serena")
        self.assertEqual(speech.engine_voice("tab-2", settings, "qwen", "af_heart"), "serena", "a Kokoro voice asked of Qwen is ignored")

    def test_a_qwen_update_streams_to_the_app_and_its_saved_copy_is_the_whole_wav(self):
        """A stand-in for the warm Qwen server: it writes the first audio, says so, finishes the WAV, then says done."""
        state.home().mkdir(parents=True, exist_ok=True)
        model = Path(self.home.name) / "qwen-model"
        model.mkdir()
        (model / "config.json").write_text(json.dumps({"talker_config": {"spk_id": {"ryan": 1, "vivian": 2}}}))
        (model / "model.safetensors").write_bytes(b"x")
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(str(tts.socket_path("qwen")))
        server.listen(1)
        seen = {}

        def warm_qwen():
            while True:
                connection, _ = server.accept()
                ask = json.loads(connection.makefile().readline())
                if not ask.get("ping"):
                    break
                connection.sendall(b'{"ok": true}\n')
                connection.close()
            seen.update(ask)
            Path(ask["stream"]).write_bytes(b"\0" * 4800)
            connection.sendall(b'{"streaming": true, "sample_rate": 24000}\n')
            time.sleep(0.3)
            Path(ask["output"]).write_bytes(b"RIFF")
            Path(ask["stream"] + ".end").touch()
            connection.sendall(b'{"ok": true}\n')
            connection.close()

        threading.Thread(target=warm_qwen, daemon=True).start()
        handed = []
        requests = state.home() / "requests"

        def app():
            for _ in range(100):
                for request in requests.glob("*.json"):
                    item = json.loads(request.read_text())
                    request.unlink()
                    handed.append(item | {"pcm_on_disk": Path(item["stream"]).exists()})
                    state.write_state(state.home() / "playback.json", {"id": item["id"], "status": "finished", "player": "app"})
                    return
                time.sleep(0.05)

        threading.Thread(target=app, daemon=True).start()
        state.write_state(state.home() / "settings.json", {"engine": "qwen", "qwen_style": "Calm and friendly."})
        with mock.patch.dict(os.environ, {"BRAIN_SPEAK_QWEN_MODEL": str(model)}), mock.patch.object(tts, "mlx_python", return_value=sys.executable), \
                mock.patch.object(state, "app_alive", return_value=True):
            result = speech.speak("Streaming now", "tab-q")
            listed = cli.voice_list()
        server.close()
        self.assertEqual((result["status"], result["backend"]), ("completed", "qwen"))
        self.assertEqual(self.spoken, [], "a streamed update is never made a second time")
        self.assertEqual((seen["voice"], seen["lang_code"], seen["instruct"]), ("ryan", "english", "Calm and friendly."))
        self.assertTrue(handed and handed[0]["pcm_on_disk"] and handed[0]["sample_rate"] == 24000)
        saved = history.read(result["id"])
        self.assertNotIn("stream", saved)
        self.assertFalse(Path(handed[0]["stream"]).exists(), "the stream's files go once the WAV is saved")
        self.assertEqual((listed["qwen_voices"], listed["engines"]["qwen"]), (["ryan", "vivian"], True))

    def test_an_approval_waits_for_the_speaker_and_is_never_a_duplicate(self):
        state.home().mkdir(parents=True, exist_ok=True)
        held = (state.home() / "playback.lock").open("a+")
        fcntl.flock(held, fcntl.LOCK_EX)
        threading.Timer(0.5, held.close).start()
        result = speech.speak("azelify needs your permission to use Bash.", "tab-g", kind="approval")
        self.assertEqual(result["status"], "completed")
        self.assertEqual(speech.speak("azelify needs your permission to use Bash.", "tab-g", kind="approval")["status"], "completed")
        self.assertEqual(history.items()[0]["kind"], "approval")
        self.assertEqual(cli.approval_text("Claude needs your permission to use Bash", "/x/music-video"),
                         "music video needs your permission to use Bash.")
        self.assertEqual(cli.approval_text("Claude Code needs your input", "/x/app"), "app needs your input.")

    def test_the_answer_to_a_voice_reply_waits_for_the_speaker(self):
        state.update_session("tab-h", conversation_until=time.time() + 60)
        state.home().mkdir(parents=True, exist_ok=True)
        held = (state.home() / "playback.lock").open("a+")
        fcntl.flock(held, fcntl.LOCK_EX)
        threading.Timer(0.5, held.close).start()
        self.assertEqual(speech.speak("Here is the answer you asked for.", "tab-h")["status"], "completed")
        self.assertEqual(history.items()[0]["kind"], "answer")

    def fake_app(self, holding=lambda: False, seconds=6):
        """Plays (finishes at once) each request it is handed, unless `holding()`; returns the texts in play order."""
        played, requests = [], state.home() / "requests"

        def run():
            deadline = time.monotonic() + seconds
            while time.monotonic() < deadline:
                for request in sorted(requests.glob("*.json")):
                    if holding():
                        break
                    try:
                        item = json.loads(request.read_text())
                        request.unlink()  # the app claims a request by deleting it
                    except (FileNotFoundError, ValueError):
                        continue
                    played.append(item["text"])
                    state.write_state(state.home() / "playback.json", {"id": item["id"], "status": "finished", "player": "app"})
                time.sleep(0.05)

        threading.Thread(target=run, daemon=True).start()
        return played

    def test_the_tab_the_user_just_prompted_speaks_before_the_others(self):
        state.remember_session("talking-to", prompt="what broke?", process={})
        played, results = self.fake_app(), {}
        with mock.patch.object(state, "app_alive", return_value=True):
            other = threading.Thread(target=lambda: results.update(other=speech.speak("Another tab's update", "other-tab")))
            other.start()
            time.sleep(0.6)
            self.assertEqual(played, [], "another tab waits while the user waits on an answer")
            results["answer"] = speech.speak("The answer you asked for", "talking-to")
            other.join(5)
        self.assertEqual(played, ["The answer you asked for", "Another tab's update"])
        self.assertEqual((results["answer"]["status"], results["other"]["status"]), ("completed", "completed"))

    def test_an_update_waiting_in_the_app_steps_back_for_the_prompted_tab(self):
        hold = threading.Event()
        hold.set()
        played, results = self.fake_app(holding=hold.is_set), {}
        with mock.patch.object(state, "app_alive", return_value=True):
            other = threading.Thread(target=lambda: results.update(other=speech.speak("Held by the microphone", "other-tab")))
            other.start()
            time.sleep(0.5)
            self.assertEqual(len(list((state.home() / "requests").glob("*.json"))), 1)
            state.remember_session("talking-to", prompt="and the fix?", process={})
            answer = threading.Thread(target=lambda: results.update(answer=speech.speak("Here is the fix", "talking-to")))
            answer.start()
            time.sleep(0.8)
            hold.clear()  # the user stopped talking
            answer.join(5)
            other.join(5)
        self.assertEqual(played, ["Here is the fix", "Held by the microphone"])
        self.assertEqual(len([item for item in history.items() if item["text"] == "Held by the microphone"]), 1, "saved once")

    def test_the_floor_ends_when_its_time_is_up_or_the_prompted_tab_is_muted(self):
        state.remember_session("never-answers", prompt="go", process={})
        played = self.fake_app()
        with mock.patch.object(state, "app_alive", return_value=True), mock.patch.object(state, "FLOOR_SECONDS", 0.5):
            self.assertEqual(speech.speak("After the floor", "other-tab")["status"], "completed")
        self.assertEqual(played, ["After the floor"])
        state.update_session("never-answers", last_spoken_at=time.time())
        self.assertFalse(state.must_wait_for_floor("other-tab"), "an answer ends the floor")
        state.remember_session("muted-tab", prompt="go", process={})
        state.set_quiet("muted-tab", True)
        self.assertFalse(state.must_wait_for_floor("other-tab"))

    def test_a_running_warm_kokoro_is_used_instead_of_loading_the_model(self):
        state.home().mkdir(parents=True, exist_ok=True)
        server = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        server.bind(str(state.home() / tts.WARM_SOCKET))
        server.listen(1)

        def answer():
            connection, _ = server.accept()
            request = json.loads(connection.makefile().readline())
            Path(request["output"]).write_bytes(b"RIFF")
            connection.sendall(b'{"ok": true}\n')
            connection.close()

        threading.Thread(target=answer).start()
        output = state.home() / "warm.wav"
        with mock.patch.object(tts, "mlx_python", return_value=sys.executable), mock.patch.object(tts, "cold") as cold:
            tts.kokoro("Hello", "af_heart", output)
        server.close()
        cold.assert_not_called()
        self.assertTrue(output.exists())

    def test_an_update_waits_while_the_app_holds_it_and_afplay_plays_only_when_the_app_quits(self):
        requests = state.home() / "requests"

        def app_takes_it_late():
            time.sleep(0.6)
            for request in requests.glob("*.json"):
                item = json.loads(request.read_text())
                request.unlink()
                state.write_state(state.home() / "playback.json", {"id": item["id"], "status": "finished", "player": "app"})

        with mock.patch.object(state, "app_alive", return_value=True):
            threading.Thread(target=app_takes_it_late, daemon=True).start()
            held = speech.speak("Held a moment, then played", "tab-e")
        self.assertEqual((held["status"], held["player"]), ("completed", "app"))
        with mock.patch.object(state, "app_alive", side_effect=[True, False, False]):
            result = speech.speak("Nobody is listening", "tab-e")
        self.assertEqual(result["player"], "afplay")
        self.assertEqual(list(requests.glob("*.json")), [])

    def test_turned_off_nothing_speaks_and_afplay_never_takes_over_from_the_quit_app(self):
        """Ken 2026-12-15: quitting the menu-bar app (which turns Brain Speak off) left the engine speaking through
        afplay, both the updates already waiting and later ones."""
        requests = state.home() / "requests"

        def app_quits():
            time.sleep(0.5)
            state.turn_off("app-quit")  # the app writes off.json as it quits, before its heartbeat goes stale

        with mock.patch.object(state, "app_alive", side_effect=lambda: not state.is_off()):
            threading.Thread(target=app_quits, daemon=True).start()
            waiting = speech.speak("Handed to the app, which quits before playing it", "tab-f")
        self.assertEqual((waiting["status"], waiting["reason"]), ("suppressed", "brain-speak-off"))
        self.assertEqual(list(requests.glob("*.json")), [])
        speech.play_with_afplay.assert_not_called()
        later = speech.speak("A later update", "tab-f")
        self.assertEqual((later["status"], later["reason"]), ("suppressed", "brain-speak-off"))
        self.assertEqual(len(history.items()), 1)  # the later one is not even made
        state.turn_on()
        self.assertEqual(speech.speak("Back on", "tab-f")["status"], "completed")

    def test_an_update_waiting_for_the_speaker_gives_up_when_brain_speak_is_turned_off(self):
        state.home().mkdir(parents=True, exist_ok=True)
        with (state.home() / "playback.lock").open("a+") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            threading.Timer(0.4, state.turn_off, args=("cli",)).start()
            started = time.monotonic()
            result = speech.speak("Waiting behind another update", "tab-g")
        self.assertLess(time.monotonic() - started, 3)
        self.assertEqual((result["status"], result["reason"]), ("suppressed", "brain-speak-off"))
        self.assertEqual(history.items(), [])  # not saved as skipped: off silences like a mute

    def test_turning_brain_speak_off_stops_the_afplay_playing_now(self):
        self.patches[-1].stop()  # play_with_afplay for real (only that patch: the others keep the real state folder out)
        self.patches.pop()
        player = Path(self.home.name) / "fake-afplay"
        player.write_text("#!/bin/sh\nexec sleep 30\n")
        player.chmod(0o755)
        wav = Path(self.home.name) / "update.wav"
        wav.write_bytes(b"RIFF")
        item = {"id": "20261215-000000-abcdef", "session_id": "tab-h", "wav": str(wav), "duration": 20.0}
        threading.Timer(0.5, state.turn_off, args=("app-quit",)).start()
        with mock.patch.object(speech.shutil, "which", return_value=str(player)):
            started = time.monotonic()
            result = speech.play_with_afplay(item, 60)
        self.assertLess(time.monotonic() - started, 3)
        self.assertEqual((result["status"], result["reason"]), ("cancelled", "brain-speak-off"))
        self.assertEqual(state.read_state(state.home() / "playback.json")["status"], "finished")

    def test_the_off_and_on_commands_and_what_agents_are_told(self):
        with mock.patch("sys.stdout", new_callable=io.StringIO):
            cli.main(["off"])
            self.assertTrue(state.is_off())
            self.assertFalse(cli.cmd_status(argparse.Namespace())["on"])
            said = cli.cmd_say(argparse.Namespace(text=["Hello"], session_id="tab-i", voice=None, tts="auto", background=True,
                                                   output=None, subagent=None))
            self.assertEqual(said, {"status": "suppressed", "reason": "brain-speak-off"})
            with mock.patch("sys.stdin", io.StringIO(json.dumps({"session_id": "tab-i", "cwd": "/tmp"}))):
                note = cli.cmd_register(argparse.Namespace(event="session", remind=True))
            self.assertIn("turned off", note["hookSpecificOutput"]["additionalContext"])
            cli.main(["on"])
        self.assertFalse(state.is_off())

    def test_the_warm_voice_server_exits_once_brain_speak_is_turned_off(self):
        from brainspeak import voice_server
        fake = mock.MagicMock()
        modules = {"mlx_audio": fake, "mlx_audio.tts": fake, "mlx_audio.tts.utils": fake}
        sock = state.home() / tts.WARM_SOCKET
        state.turn_off("app-quit")
        with mock.patch.dict(sys.modules, modules), mock.patch.object(voice_server, "OFF_CHECK_SECONDS", 0.2):
            started = time.monotonic()
            self.assertEqual(voice_server.serve(sock, "kokoro", "model"), 0)
        self.assertLess(time.monotonic() - started, 3)
        self.assertFalse(sock.exists())


if __name__ == "__main__":
    unittest.main()
