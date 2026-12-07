# Contributing

Thanks for helping. This file covers setting up, the rules, how a change gets in, and how it
reaches people. If you work with an AI agent, point it at `AGENTS.md` first.

## Setting up (once)

1. **Get the code.** Without write access: fork the repository on GitHub and clone your fork. With
   write access: clone `https://github.com/alexkohanim-cpu/meeting-recorder` directly.
2. **Turn on the privacy hook:** `sh tools/install-hooks.sh` (every clone, every computer).
3. **Flutter** 3.50.2 (`flutter --version`; CI pins this version), plus your platform's toolchain:
   - Windows: Visual Studio 2022 with "Desktop development with C++".
   - macOS: Xcode (and CocoaPods for the iPad build).
   - Linux: `clang cmake ninja-build pkg-config libgtk-3-dev libasound2-dev libpulse-dev`, and
     `ffmpeg` to open .m4a/.mp3 files.
   - Android: Android Studio (or the SDK command-line tools) and Java 17; a phone with USB
     debugging, or an emulator. CI builds the APK and runs the import test on an emulator.
4. `cd flutter_app && flutter pub get && flutter run -d <windows|macos|linux|your phone>`. The first run offers
   **Download models** (about 1.1 GB, once).
5. Optional, for engine work: Python 3.12+ with `pip install -r requirements.txt`, then
   `python setup_models.py` (or point `MEETING_MODELS` at the folder the app downloaded).

Keep experiments away from your real meetings: `MEETING_NOTES_DIR=/some/copy` and
`MEETING_VOICES=/some/other/library` point both apps at other folders.

## Privacy

The repository is public and the app handles other people's voices, so:

- No recordings, transcripts, voice prints, names lists, real names, e-mail addresses,
  home-folder paths or keys in commits, issues or pull requests. Made-up names only in tests and
  examples. Screenshots: use a demo library (`app.py --screenshot ... --demo-recording`, or a
  notes folder of made-up meetings).
- `tools/privacy_check.py` runs in CI and in the pre-commit hook; locally it also blocks the names
  in your own voice library and Names list (they never leave your computer). Put extra private
  words in `~/.config/meeting-recorder/private-words.txt`, one per line.
- A false alarm: add `privacy-ok` to that line with a short reason, and mention it in the PR.
- The app may connect for model downloads and user-enabled cloud sync. Meeting sync requires a
  separate opt-in, even when the voice library already syncs.

## Making a change

1. Open an issue (or comment on one) saying what you plan, so two people do not build the same
   thing. Small fixes can skip this.
2. Branch from `main`: `git switch -c feature/short-name` (or `fix/...`).
3. Make the change with tests. Follow the code's habits: comments say why and name the Python
   function a Dart function mirrors; user-facing text is plain and short.
4. Run the checks:
   ```
   cd flutter_app && flutter analyze && flutter test test/
   flutter test integration_test/import_test.dart -d <your platform>
   cd .. && python3 tools/privacy_check.py
   ```
5. Push and open a pull request to `main`. Fill in the template: what changed, how you checked it,
   which platforms you tried. CI builds and tests on Windows, macOS (+ the iPad build) and Fedora;
   all must be green.
6. The maintainer reviews and merges (squash). Every PR's CI run keeps its builds for two weeks
   under Actions > the run > Artifacts, so anyone can try a change before it is released.

### Changing the engine (words, speakers, names)

The Python app is the reference. A change to how transcripts come out goes in both: the Python
module (`engine.py`, `speakers.py`, `voices.py`, `intros.py`, `tidy.py`, `combine.py`) and its Dart
mirror in `flutter_app/lib/engine/`. Regenerate the shared golden files with the matching
`tests/*_golden.py` script and keep `flutter test` green; that is the proof both sides agree. If a
change is deliberately Flutter-only, write it into `flutter_app/PARITY.md` with the reason. Check
accuracy claims on public meetings (AMI, ICSI) or your own recordings, and report numbers, not
impressions: words right, speakers right, before and after.

### Adding a feature to the app

UI lives in `flutter_app/lib/ui/`, recording in `lib/record/`, file-level work in `lib/engine/`.
Long work runs in a background isolate (`lib/engine/job.dart`) so the window never freezes. New
platform code (Swift, C++) goes under `flutter_app/<platform>/runner` and is reached through a
`MethodChannel` (see `lib/ui/decoder.dart` and its three native sides for the pattern). Add the
feature's row to `flutter_app/PARITY.md` and a line to the README's user guide.

## Getting a change to people (builds and releases)

Merged is not released. When a feature is merged and you want people to have it, ask for a build:
open an issue with the **Build request** template (what is in it, who needs it, anything to check
first). The maintainer bumps the version, tags it, and the Release workflow publishes Windows, Mac
and Linux downloads on the Releases page. The whole cycle, and what is still manual (code signing,
the iPad/iPhone via TestFlight): `docs/RELEASING.md`.

## Where things are

`docs/ARCHITECTURE.md` describes the stack folder by folder, the data files, and known dead ends.
`flutter_app/PARITY.md` tracks what the Flutter app does compared with the Python app.
