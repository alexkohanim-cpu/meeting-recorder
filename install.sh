#!/usr/bin/env bash
# Install Meeting Recorder on Linux (Ubuntu, Fedora) or macOS. Run from this folder:  ./install.sh
set -euo pipefail
cd "$(dirname "$0")"
HERE="$(pwd)"

PY=""
for p in python3.13 python3.12 python3.14 python3; do
  if command -v "$p" >/dev/null 2>&1 && "$p" -c 'import sys; sys.exit(sys.version_info < (3, 12))'; then PY="$p"; break; fi
done
if [ -z "$PY" ]; then
  echo "Python 3.12 or newer is needed."
  echo "  Ubuntu: sudo apt install python3 python3-venv     Fedora: sudo dnf install python3"
  echo "  macOS:  install from https://www.python.org/downloads/ (or: brew install python@3.13)"
  exit 1
fi
echo "Using $($PY --version) ($PY)"

if [ ! -x .venv/bin/python ]; then
  if ! "$PY" -m venv .venv; then
    echo "Could not create a Python environment. Ubuntu: sudo apt install python3-venv"; exit 1
  fi
fi
.venv/bin/python -m pip install --quiet --upgrade pip
.venv/bin/python -m pip install --quiet -r requirements.txt
.venv/bin/python setup_models.py

if [ "$(uname)" = "Darwin" ]; then
  APP="$HOME/Applications/Meeting Recorder.app"
  mkdir -p "$APP/Contents/MacOS"
  cat > "$APP/Contents/MacOS/Meeting Recorder" <<SH
#!/bin/bash
exec "$HERE/.venv/bin/python" "$HERE/launch.py"
SH
  chmod +x "$APP/Contents/MacOS/Meeting Recorder"
  cat > "$APP/Contents/Info.plist" <<PL
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Meeting Recorder</string>
  <key>CFBundleIdentifier</key><string>com.alexkohanim.meetingrecorder</string>
  <key>CFBundleExecutable</key><string>Meeting Recorder</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>1.0</string>
  <key>NSMicrophoneUsageDescription</key><string>Meeting Recorder records your meetings to transcribe them on this Mac.</string>
  <key>NSHighResolutionCapable</key><true/>
</dict></plist>
PL
  echo "Added Meeting Recorder to ~/Applications (open it from Launchpad or Spotlight)."
else
  mkdir -p "$HOME/.local/share/applications"
  cat > "$HOME/.local/share/applications/meeting-recorder.desktop" <<DT
[Desktop Entry]
Type=Application
Name=Meeting Recorder
Comment=Record a meeting and get a transcript, offline
Exec="$HERE/.venv/bin/python" "$HERE/launch.py"
Icon=audio-input-microphone
Terminal=false
Categories=AudioVideo;Audio;Recorder;
StartupWMClass=meeting-recorder
DT
  echo "Added Meeting Recorder to the app menu."
fi
echo
.venv/bin/python doctor.py || true
