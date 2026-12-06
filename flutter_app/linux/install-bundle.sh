#!/bin/bash
# Install Meeting Recorder from the downloaded Linux release: run ./install.sh in the unpacked folder.
# It copies the app to ~/.local/opt/meeting-recorder and adds "Meeting Recorder" to the app menu.
# Needs ffmpeg to open .m4a/.mp3 files (Ubuntu/Mint: sudo apt install ffmpeg; Fedora: sudo dnf install ffmpeg-free).
set -e
cd "$(dirname "$0")"
DEST="$HOME/.local/opt/meeting-recorder"
mkdir -p "$HOME/.local/opt" "$HOME/.local/share/applications" "$HOME/.local/share/icons/hicolor/512x512/apps"
rm -rf "$DEST.new" && mkdir "$DEST.new" && cp -r ./* "$DEST.new/" && rm -f "$DEST.new/install.sh"
rm -rf "$DEST" && mv "$DEST.new" "$DEST"
cp "$DEST/data/flutter_assets/assets/icon.png" "$HOME/.local/share/icons/hicolor/512x512/apps/meeting-recorder.png"
cat > "$HOME/.local/share/applications/meeting-recorder.desktop" <<ENTRY
[Desktop Entry]
Type=Application
Name=Meeting Recorder
Comment=Record meetings and get speaker-labelled transcripts, offline
Exec=$DEST/meeting_recorder
Icon=meeting-recorder
Terminal=false
Categories=AudioVideo;Audio;Recorder;
StartupWMClass=com.alexkohanim.meeting_recorder
ENTRY
update-desktop-database "$HOME/.local/share/applications" 2>/dev/null || true
command -v ffmpeg >/dev/null || echo "Tip: install ffmpeg to transcribe .m4a/.mp3 files."
echo "Installed. Open Meeting Recorder from the app menu."
