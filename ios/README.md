# Meeting Recorder for iPad

A recorder only: it records the meeting on the iPad, and the computer writes the transcript
with the same engine, voice library and names as every other meeting.

1. Open **Meeting Recorder** on the iPad and press **Record**. It keeps recording with the screen
   locked or another app open. A call or Siri pauses it and it carries on afterwards; plugging in
   or unplugging a microphone carries on with the new one. **Pause** and **Stop** are beside the
   timer.
2. The recording is listed on the left. Tap it to give it a title, listen, share or delete it.
3. To transcribe it, copy its folder (Files › On My iPad › Meeting Recorder › `2026-12-05_143012`)
   into the computer's meeting inbox, `~/Documents/meeting-inbox`, then run `python inbox.py` in
   the meeting-recorder folder (or `python inbox.py --watch` to keep it running). The meeting
   appears in the desktop app as Unfinished and then Ready, with its iPad title and start time.
   **Share the recording** sends a single file named like `Weekly sync Dec 5 at 14-30.wav`;
   dropping that file in the inbox works too, and the date comes from its name.

Each recording is a folder: `audio.wav` (16 kHz mono 16-bit, what the engine uses) and
`meeting.json` (see PLATFORMS.md). The WAV header is rewritten every 5 seconds, so a crash or
a dead battery loses at most those seconds; the next launch repairs the file and lists it.

## Building (on a Mac)

The Xcode project is generated from `project.yml` (`brew install xcodegen`; the generated
`MeetingRecorder.xcodeproj` and `MeetingRecorder/Info.plist` are not committed).

    cd ios && export DEVELOPMENT_TEAM=<your Apple team ID> && xcodegen generate
    # unit tests on a simulator (WAV writer, crash repair, 48 kHz to 16 kHz without drift)
    xcodebuild test -project MeetingRecorder.xcodeproj -scheme MeetingRecorder \
      -destination 'platform=iOS Simulator,name=iPad Pro 13-inch (M5)' -only-testing:MeetingRecorderTests
    # signed build for the iPad: needs the login keychain, so run it in the desktop session
    ./build-signed.sh

Over SSH, `build-signed.sh` fails with `errSecInternalComponent`. Run it as a one-shot LaunchAgent
in the logged-in desktop session (`launchctl bootstrap gui/$(id -u) <plist>` whose program is
this script), which can use the unlocked keychain. Then install with
`xcrun devicectl device install app --device <iPad UDID> .local/device/Build/Products/Release-iphoneos/MeetingRecorder.app`
(with the iPad unlocked and reachable).

The UI test (`MeetingRecorderUITests`) records, pauses, resumes and stops. It needs a working
microphone: the simulator started over SSH cannot open audio input (CoreAudio aborts with an RPC
timeout), so run it on the iPad or in a simulator opened from the Mac's desktop.

Signing: your own Apple team (DEVELOPMENT_TEAM) with automatic signing; change the bundle prefix in
`project.yml` if it is taken. A free account's install lasts 7 days, a paid team's until its profile expires.
