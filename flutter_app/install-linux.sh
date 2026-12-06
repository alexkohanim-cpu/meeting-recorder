#!/bin/bash
# Build the Flutter app and install it as "Meeting Recorder" in the app menu (and on the Desktop if
# there is a launcher there). Installs to ~/.local/opt/meeting-recorder so rebuilding in the source
# folder never breaks the launcher. Run again after pulling changes.
set -e
cd "$(dirname "$0")"
flutter build linux --release
DEST="$HOME/.local/opt/meeting-recorder"
mkdir -p "$DEST" "$HOME/.local/share/icons/hicolor/512x512/apps" "$HOME/.local/share/applications"
rm -rf "$DEST.new" && cp -r build/linux/x64/release/bundle "$DEST.new"
rm -rf "$DEST" && mv "$DEST.new" "$DEST"
python3 - "$PWD/assets/icon.png" "$HOME/.local/share/icons/hicolor/512x512/apps/meeting-recorder.png" <<'PY'
import sys
from PIL import Image
Image.open(sys.argv[1]).resize((512, 512), Image.LANCZOS).save(sys.argv[2])
PY
ENTRY="[Desktop Entry]
Type=Application
Name=Meeting Recorder
Comment=Record meetings and get speaker-labelled transcripts, offline
Exec=$DEST/meeting_recorder
Icon=meeting-recorder
Terminal=false
Categories=AudioVideo;Audio;Recorder;
StartupWMClass=com.alexkohanim.meeting_recorder"
echo "$ENTRY" > "$HOME/.local/share/applications/meeting-recorder.desktop"
if [ -e "$HOME/Desktop/meeting-recorder.desktop" ]; then
  echo "$ENTRY" > "$HOME/Desktop/meeting-recorder.desktop"
  chmod +x "$HOME/Desktop/meeting-recorder.desktop"
  gio set "$HOME/Desktop/meeting-recorder.desktop" metadata::trusted true 2>/dev/null || true
fi
update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
gtk-update-icon-cache -q "$HOME/.local/share/icons/hicolor" 2>/dev/null || true
echo "Installed: $DEST (menu: Meeting Recorder)"
