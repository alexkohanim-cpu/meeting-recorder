# Working on Meeting Recorder (for AI agents and the people driving them)

Read this first, then `CONTRIBUTING.md`. Claude Code reads it through `CLAUDE.md`; Codex, Cursor and
others read this file directly. Keep rules here, not in tool-specific files, so they cannot drift.

## What this is

An offline meeting recorder: record (or import) audio, get a transcript with who said what, learn
voices so names fill in by themselves. Recordings stay local unless you enable cloud sync. Two apps share one engine design:

- `flutter_app/`: **the app people install** (Windows, macOS, Linux, iPad). Dart + Flutter.
- the Python app (repo root: `app.py`, `engine.py`, `speakers.py`, ...): **the reference engine**.
  The Dart engine reproduces it number for number on Linux (`flutter_app/PARITY.md`).

The whole stack, folder by folder: `docs/ARCHITECTURE.md`. Releases: `docs/RELEASING.md`.

## Rules that are not negotiable

1. **Privacy. This repository is public.** Never commit recordings, transcripts, voice prints,
   names lists, real people's names, e-mail addresses, home-folder paths or keys. Test data is made
   up ("Jordan Lee", "Sam Park", "Riley Chen"). `tools/privacy_check.py` enforces it in CI and in the
   pre-commit hook (`sh tools/install-hooks.sh` once per clone); on the developer's computer it also
   blocks every name in their own voice library and Names list. Never bypass the hook
   (`--no-verify`) and never weaken the check to make a commit pass: change the commit.
2. **Local by default.** Network access is limited to model downloads and explicitly enabled
   voice or meeting sync to the user's own cloud account, and reading the calendars the user added
   (links are secrets: never in logs, errors, meeting files or sync). No analytics, telemetry or cloud transcription.
3. **Engine parity.** Changing how words, speakers or names come out means changing the Python
   reference and the Dart port together, with tests on both sides showing the same result (see
   "Changing the engine" in `CONTRIBUTING.md`), or recording the change as Flutter-only in
   `flutter_app/PARITY.md` with the reason. UI-only changes need no Python side.
4. **Never lose a recording.** Audio is written crash-safe (`wav_writer.dart` rewrites the header
   every few seconds); a meeting folder is only ever moved to the Trash, never deleted outright;
   transcripts are rewritten with a `transcript-before-*.json` copy when a step could go wrong.
5. **`main` only moves through pull requests with green CI.** Work on a branch, open a PR, let the
   maintainer (Alex Kohanim) merge. Do not push to `main`, force-push, or tag releases yourself
   unless the maintainer asked for it in so many words.

## Before you say a change is done

```
cd flutter_app
flutter analyze                       # no issues
flutter test test/                    # unit tests, including Python-parity goldens
flutter test integration_test/import_test.dart -d <linux|windows|macos>   # import inside the app
cd .. && python3 tools/privacy_check.py
```

For engine changes also run the Python side (`python -m pytest tests/test_names_list.py`,
`python tests/test_exact_engine.py`, and the matching `tests/*_golden.py` to regenerate goldens) and, when you have the
models, the real-meeting checks in `flutter_app/tool/` on a copy of a meeting (never the original).
Say exactly what you ran and what you did not (no models, no Mac, no Bluetooth headset). Claims
like "works on Windows" need the Windows CI job or a Windows machine behind them.

## Practical notes

- The machine may be a laptop: run one heavy job at a time (a build, a full test run or a
  transcription of an hour of audio uses several GB of memory and all cores).
- The speech models are about 1.1 GB and live outside the repo (the app downloads them; the Python
  app's `setup_models.py` does the same). Never commit them.
- Use copies of meetings for experiments (`MEETING_NOTES_DIR`, `MEETING_VOICES` point the apps at
  other folders). Never run experiments on someone's real notes folder or voice library.
- Comments explain *why* and point at the Python function a Dart function mirrors
  (`// engine.import_file in Dart: ...`). Keep that habit: it is how parity stays checkable.
- When something you tried fails for a reason the next person would hit too, add it to
  `docs/ARCHITECTURE.md` under "Known dead ends".
