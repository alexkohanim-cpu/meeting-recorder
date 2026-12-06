# Platforms

| Platform | Code | Records | Transcribes, names voices |
| --- | --- | --- | --- |
| Linux, Windows, macOS | Python + Qt (`app.py`, `engine.py`, ...) | yes | yes |
| iPad | Swift (`ios/`) | yes | no: the computer does it (`inbox.py`) |

Two codebases, not four: the desktop systems share the Python app, with system differences kept
in `capture.py`, `portable.py` and the install scripts. The iPad app shares no code; it shares
the **files** below, so a change to them is made on both sides together.

The engine runs sherpa-onnx models (Parakeet, TitaNet, Silero), and sherpa-onnx builds for iOS,
so transcribing on the iPad later can use the same model files and produce voice prints the
same library accepts. That is a port of the Python around the models, not new models.

## Shared files

**A recording from the iPad**: a folder named `YYYY-MM-DD_HHMMSS` holding

- `audio.wav`: 16 kHz, mono, 16-bit PCM.
- `meeting.json`:

  | key | meaning |
  | --- | --- |
  | `format` | `"meeting-recorder.recording"` |
  | `format_version` | `1`; bump it when a key changes meaning, and teach `inbox.py` first |
  | `title` | what the person typed, may be empty |
  | `started` | local wall-clock start, `2026-12-05T14:30:12`, no offset (the desktop compares naive local times) |
  | `started_utc` | the same moment in UTC with `Z` |
  | `seconds` | length |
  | `finished` | `false` while recording; `inbox.py` takes only finished recordings |
  | `device`, `app_version` | where it came from |

**A meeting on the desktop** (`~/Documents/meeting-notes/<folder>/`): `audio.flac` (16 kHz mono),
`meeting.json` (`started`, and for imports `source`, `title`), `transcript.json`.

**Voice library**: one folder per person, one JSON print file per meeting, `model` names the
voice model (`titanet-large`); prints from another model are ignored. `staff-names.json` beside it.

## Versions

One version number for the project. The iPad's `MARKETING_VERSION` in `ios/project.yml` matches
the desktop release it was tested with; `CURRENT_PROJECT_VERSION` counts iPad builds.
