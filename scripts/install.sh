#!/bin/bash
# Build the menu-bar app into ~/Applications/Brain Speak.app and start it at login.
#   BRAIN_SPEAK_MLX_PYTHON=/path/to/python-with-mlx-audio  (optional) Kokoro and Qwen voices; macOS `say` otherwise
#   (bin/brain-speak setup downloads the voices and runs this script)
#   BRAIN_SPEAK_HF_HOME=/path/to/huggingface-cache          (optional) where the voice models live
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$HOME/Applications/Brain Speak.app"
LABEL="dev.brainspeak.menu"
SUPPORT="$HOME/Library/Application Support/Brain Speak"

# SwiftUI's macros (@State) ship with Xcode; the Command Line Tools' Swift 6.4 cannot expand them.
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app ]; then
  export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi
(cd "$ROOT/app" && swift build -c release)
mkdir -p "$APP/Contents/MacOS" "$HOME/Library/LaunchAgents" "$SUPPORT/voice"
cp "$ROOT/app/.build/release/BrainSpeak" "$APP/Contents/MacOS/BrainSpeak"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>$LABEL</string>
  <key>CFBundleName</key><string>Brain Speak</string>
  <key>CFBundleExecutable</key><string>BrainSpeak</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>NSAppleEventsUsageDescription</key><string>Brain Speak brings an agent's terminal tab to the front, resumes closed sessions and types your voice replies into the tab.</string>
  <key>NSMicrophoneUsageDescription</key><string>Brain Speak listens for a few seconds after an update so you can answer the agent by voice.</string>
</dict></plist>
PLIST
# A real signing identity keeps the app's identity across rebuilds, so macOS remembers its microphone and
# automation permissions; ad-hoc signing (the fallback) makes every build a new app that must ask again.
IDENTITY="${BRAIN_SPEAK_SIGN_IDENTITY:-$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ {print $2; exit}')}"
codesign --force --sign "${IDENTITY:--}" "$APP" >/dev/null

python3 - "$SUPPORT/config.json" <<'PY'
import json, os, pathlib, sys
path = pathlib.Path(sys.argv[1])
config = json.loads(path.read_text()) if path.exists() else {}
for key, env in (("mlx_python", "BRAIN_SPEAK_MLX_PYTHON"), ("hf_home", "BRAIN_SPEAK_HF_HOME")):
    if os.environ.get(env):
        config[key] = os.environ[env]
path.write_text(json.dumps(config, indent=2))
PY

cat > "$HOME/Library/LaunchAgents/$LABEL.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key><array><string>/usr/bin/open</string><string>-a</string><string>$APP</string></array>
  <key>RunAtLoad</key><true/>
</dict></plist>
PLIST
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
pkill -x BrainSpeak 2>/dev/null || true
sleep 0.5
launchctl bootstrap "gui/$(id -u)" "$HOME/Library/LaunchAgents/$LABEL.plist"
"$ROOT/bin/brain-speak" status >/dev/null  # records how the app calls the engine
echo "Brain Speak installed: $APP"
echo "Engine: $ROOT/bin/brain-speak   (add it to PATH, or see README for agent setup)"
