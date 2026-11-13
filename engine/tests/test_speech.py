"""The rules a user relies on: one voice at a time, busy updates dropped (and counted), quiet tabs silent,
duplicates spoken once, the last three kept for replay, and afplay taking over when the app is not listening."""
import fcntl
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from brainspeak import speech, state, tts  # noqa: E402


def fake_synthesize(text, output, voice, backend="auto"):
    output.parent.mkdir(parents=True, exist_ok=True)
    output.write_bytes(b"RIFF")
    return "test"


class SpeechRules(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.env = mock.patch.dict(os.environ, {"BRAIN_SPEAK_HOME": self.home.name})
        self.env.start()
        self.patches = [
            mock.patch.object(tts, "synthesize", side_effect=fake_synthesize),
            mock.patch.object(state, "agent_process", return_value={}),
            mock.patch.object(speech, "play_with_afplay", return_value={"status": "completed", "player": "afplay"}),
        ]
        for patch in self.patches:
            patch.start()

    def tearDown(self):
        for patch in self.patches:
            patch.stop()
        self.env.stop()
        self.home.cleanup()

    def test_speech_while_busy_is_dropped_and_counted_for_the_tab(self):
        state.home().mkdir(parents=True, exist_ok=True)
        with (state.home() / "playback.lock").open("a+") as held:
            fcntl.flock(held, fcntl.LOCK_EX)
            result = speech.speak("A second update", "tab-a")
        self.assertEqual(result["reason"], "speech-busy")
        self.assertEqual([item["text"] for item in state.session("tab-a")["skipped"]], ["A second update"])
        self.assertEqual(state.recent_items(), [])

    def test_quiet_tabs_stay_silent_and_duplicates_play_once(self):
        state.set_quiet("muted", True)
        self.assertEqual(speech.speak("Hello", "muted")["reason"], "quiet-session")
        self.assertEqual(speech.speak("Build passed", "tab-b")["status"], "completed")
        self.assertEqual(speech.speak("Build  passed", "tab-b")["reason"], "duplicate-update")
        self.assertEqual(speech.speak("Build passed", "tab-c")["status"], "completed")

    def test_only_the_last_three_updates_are_kept_for_replay(self):
        for index in range(5):
            speech.speak(f"Update {index}", "tab-d")
        kept = state.recent_items()
        self.assertEqual([item["text"] for item in kept], ["Update 4", "Update 3", "Update 2"])
        self.assertEqual(len(list(state.recent_folder().glob("*.wav"))), 3)

    def test_afplay_plays_when_the_app_does_not_pick_the_request_up(self):
        with mock.patch.object(state, "app_alive", return_value=True), mock.patch.object(speech, "HANDOFF_SECONDS", 0.3):
            result = speech.speak("Nobody is listening", "tab-e")
        self.assertEqual(result["player"], "afplay")
        self.assertEqual(list((state.home() / "requests").glob("*.json")), [])


if __name__ == "__main__":
    unittest.main()
