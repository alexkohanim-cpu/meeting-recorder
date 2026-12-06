#!/bin/zsh
# Build and sign Meeting Recorder for a real iPad. Signing needs the login keychain, which an
# SSH session cannot use: run this in the Mac's desktop session (Terminal, or launchctl gui/<uid>).
# Set DEVELOPMENT_TEAM to your Apple team ID first.
set -e
cd "$(dirname "$0")"
export PATH=/opt/homebrew/bin:$PATH
[ -n "$DEVELOPMENT_TEAM" ] || { echo "Set DEVELOPMENT_TEAM to your Apple team ID"; exit 1; }
xcodegen generate -q
xcodebuild build -project MeetingRecorder.xcodeproj -scheme MeetingRecorder -configuration Release \
  -destination 'generic/platform=iOS' -derivedDataPath .local/device -allowProvisioningUpdates
codesign --verify --deep --strict .local/device/Build/Products/Release-iphoneos/MeetingRecorder.app
echo SIGNED-OK
