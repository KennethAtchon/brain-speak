"""The rules a user relies on: one voice at a time, busy updates saved as skipped (with audio) instead of lost,
quiet tabs silent, duplicates spoken once, twenty updates kept with unheard skipped ones pruned last, closed tabs
forgotten, and afplay taking over when the app is not listening."""
import fcntl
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


def fake_synthesize(text, output, voice, backend="auto"):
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

    def test_speech_while_busy_is_saved_as_skipped_with_its_audio(self):
        state.home().mkdir(parents=True, exist_ok=True)
        with (state.home() / "playback.lock").open("a+") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            result = speech.speak("A second update", "tab-a")
        self.assertEqual(result["reason"], "speech-busy")
        [saved] = history.items()
        self.assertEqual((saved["text"], saved["skipped"], saved["session_id"]), ("A second update", "busy", "tab-a"))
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

    def test_announce_says_the_project_but_saves_the_update_as_written(self):
        state.write_state(state.home() / "settings.json", {"announce": True})
        state.remember_session("tab-f", cwd="/Users/someone/code/music-video", process={})
        speech.speak("The render finished", "tab-f")
        self.assertEqual(self.spoken[-1], "music video: The render finished")
        self.assertEqual(history.items()[0]["text"], "The render finished")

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
        state.update_session("tab-h", conversation_until=time.time() - 1)
        with (state.home() / "playback.lock").open("a+") as busy:
            fcntl.flock(busy, fcntl.LOCK_EX)
            self.assertEqual(speech.speak("A later progress note.", "tab-h")["reason"], "speech-busy")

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
        with mock.patch.object(tts, "kokoro_python", return_value=sys.executable), mock.patch.object(tts, "cold_kokoro") as cold:
            tts.kokoro("Hello", "af_heart", output)
        server.close()
        cold.assert_not_called()
        self.assertTrue(output.exists())

    def test_afplay_plays_when_the_app_does_not_pick_the_request_up(self):
        with mock.patch.object(state, "app_alive", return_value=True), mock.patch.object(speech, "HANDOFF_SECONDS", 0.3):
            result = speech.speak("Nobody is listening", "tab-e")
        self.assertEqual(result["player"], "afplay")
        self.assertEqual(list((state.home() / "requests").glob("*.json")), [])


if __name__ == "__main__":
    unittest.main()
