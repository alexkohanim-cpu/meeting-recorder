#!/bin/zsh
# Build and sign the Flutter app for the iPad. Signing needs the login keychain: run it in the
# desktop session (Terminal, or a one-shot LaunchAgent in gui/<uid>), not over plain SSH.
set -e
cd "${0:A:h}/.."
export PATH=$HOME/Developer/flutter/bin:/opt/homebrew/bin:$PATH
flutter build ios --release
echo SIGNED-OK
