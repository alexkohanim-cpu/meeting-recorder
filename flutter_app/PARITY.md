# Flutter app: everything the desktop app does

The Python desktop app (`app.py`, `engine.py`, `speakers.py`, `voices.py`, `tidy.py`, `intros.py`,
`combine.py`, `capture.py`, `library.py`) is the reference. A feature is done when the Flutter app
does it on Linux, Windows, macOS and the iPad (or the row says why a platform differs), and engine
features give the same result as Python on the same meetings (`tool/` checks, `test/` goldens).

Status: ✅ done and checked · 🔎 built, not yet checked on a device · 🔨 in progress · ⬜ not started · ➖ not possible on that platform

## Recording

| Feature | Desktop reference | Status |
| --- | --- | --- |
| Record / Stop and transcribe, Ctrl+R | app.toggle_record, start/stop_recording | ✅ (Linux, integration_test/record_test.dart) |
| Crash-safe audio (header rewritten every 5 s; `audio.wav` the Python app also reads) | capture.Recording (mic.pcm) | ✅ |
| Pause / resume | app.on_pause | 🔎 On Linux Pause closes the microphone: frozen, it kept listening and wrote the pause into the recording at Resume (test/long_recording_test.dart) |
| Microphone list that updates itself; Auto = USB > built-in > Bluetooth | capture.microphones, best_microphone, app.fill_mics | 🔎 |
| Switch mic mid-recording; unplugged mic falls back to the next best | capture.Recording.switch_mic, _run_mic | 🔎 |
| Test mic: 5 s, level meter, verdict (good / too quiet / too loud / silent), plays it back | capture.MicTest, judge_level | 🔎 |
| Bluetooth headset mic (Linux: HFP profile switched on for the recording, restored after) | capture.headset_mic_on, set_card_profile | 🔎 Linux: record/bluetooth.dart, listed as "<name> mic (Bluetooth headset)", music profile back after Stop / switching away / a test, restored at the next start if the app was killed; checked against a fake pactl (test/bluetooth_test.dart), not yet with a real headset |
| "No sound for 15 seconds from <mic>" warning | app.tick | 🔎 |
| Keep the computer awake while recording | capture.KeepAwake | 🔎 |
| Online call: record the computer's own sound too (Linux monitor source, Windows loopback, macOS ScreenCaptureKit; ➖ iPad) | capture._loopback, computer.pcm | ✅ Linux: parecord on @DEFAULT_MONITOR@, mixed into audio.wav while recording (engine.load's sum and clip; test/mix_test.dart), integration_test/online_call_test.dart finds a tone played into a null sink; ⬜ Windows loopback, macOS (the app says only the mic is recorded) |
| People count (0 = Auto) for the speaker grouping | app.build_options | 🔎 |
| Live preview transcript while recording, with live names | capture.preview, _live_names, voices.LiveNames | ✅ engine (77 s recording streamed through both apps: identical lines and names; tool/preview_check.dart); on screen 🔎 |
| Long recordings: a call or another app taking the mic shows on screen and recording goes on after it; a mic stream that dies is reopened; full storage pauses with a message. Android listens on when another app plays sound (a call there records silence, and the silence warning says so) | capture.Recording._run_mic (reopens the mic) | 🔎 unit tests with a made-up mic (test/long_recording_test.dart); a real call not yet tried |
| Live preview gives its memory back at Stop, and rests while the app is in the background (phones, tablets) | capture.preview | ✅ Linux: about 0.3 GB after each of six recordings (3.7 GB after three before). Flutter-only; the transcript does not use the preview |
| Recording screen: state, time, meter and Stop beside the live text (above it on a phone); a strip with time and Stop while another meeting is open | app.py's recording view | Flutter layout ✅ widget tests from a small phone to a desktop, also with doubled text (test/recording_screen_test.dart); on devices 🔎 |
| A recording cut short says so at the next start | app.py marks it Unfinished | Flutter-only card; `recording-log.jsonl` in the meeting folder keeps times and memory use, no words or names, and is not synced |
| iPad: keeps recording with the screen locked or in another app (mixWithOthers), background transcription task | ios/ (Swift) | ✅ background transcription checked on an iPad 2026-12-06 (iPadOS shows progress while in another app); recording in other apps 🔎 |

## Meeting notes and references

| Feature | Desktop reference | Status |
| --- | --- | --- |
| Automatic topic titles, outcome summaries, linked evidence, recap templates and export | Flutter meeting notes UI | Flutter-only. Uses the saved transcript; no change to speech recognition. |
| Timestamped bookmarks and document links | Flutter recording and playback UI | Flutter-only. Uses the existing audio timeline. |
| Series, follow-up history, and passage search across meetings | Flutter library UI | Flutter-only. Stores optional metadata in the existing meeting sync format. |
| Spelling corrections with original word timings | Flutter transcript editor | Flutter-only. Saves the shared transcript format and keeps an original backup. |
| Calendar matching from local iCalendar invitations | Flutter calendar matching | Flutter-only. Confirm each match and optionally use the calendar title or recurring series. |
| Attached documents and images, optionally linked to bookmarks | Flutter attachments | Flutter-only. Uses checksum-addressed blobs compatible with version 1 meeting sync. |
| Answers citing passages across meetings | Flutter reference search | Flutter-only. Summarizes evidence on the device and shows related passages when an answer is unresolved. |

## Transcribing

| Feature | Desktop reference | Status |
| --- | --- | --- |
| Words: Parakeet unified, identical words to Python | engine.read_words, chunks, normalize | ✅ |
| Second pass with Parakeet v2 fills skipped phrases | engine.fill_gaps | ✅ (60-min meeting: 7,514/7,514 words, times bit-identical, 7,514/7,514 same speaker as Python; tool/process_check.dart) |
| Who said what: voice prints per run, grouping, presence weighting, smoothing | speakers.py, engine.tell_apart | ✅ engine (100% same speaker per word as Python on 77 s, 60 min and 108 min; tool/speakers_check.dart); wired into transcription |
| Short bits go back to the person talking around them | tidy.tidy_moves, engine.tidy_words | ✅ engine (identical to Python on 22 meetings; tool/naming_check.dart) |
| Voice library suggests names ("?" with score) | voices.voices_in, recognize, engine.with_guesses | ✅ engine (identical suggestions and scores) |
| Introductions ("I'm Sam") anchor a name; names-list spelling | intros.py, engine.apply_intros, introduce | ✅ engine |
| transcript.md with asides [Name: Yeah.] | engine.render, tidy.layout | ✅ engine (byte-identical) |
| Redo speakers (with People), keeping words and typed names | engine.respeak | ✅ engine (a real 1-hour meeting: transcript.json and transcript.md identical to Python, voice print arrays identical; tool/respeak_check.dart); button in the meeting view 🔎 |
| Unfinished → Finish transcript; failure shows the error, Try again, engine.log | app.show_error, retry | 🔎 |
| Transcribe a file (zip, m4a, mp3, wav, flac, ogg, opus, aac, webm, mp4) | engine.import_file, decode_audio | ✅ Linux: ffmpeg gives samples identical to PyAV (78,505,984 samples of an 82-min Pixel Recorder .zip; tool/import_check.dart), GStreamer when there is no ffmpeg; several files at once; a Pixel .zip's recording (the desktop's import cannot open a .zip). 🔎 Windows (Media Foundation), macOS and iPad (AVFoundation): integration_test/import_test.dart with MEETING_DECODER=system |
| Add 2nd recording of the same meeting (align, fuse words, seat prints) | combine.py, engine.combine | ✅ engine steps on a real 72-min meeting recorded on a phone and a laptop: lag and rate identical, warp bit-identical, frame choice identical, seat prints bit-identical, 13,558/13,558 words same speaker. The whole run with the models on the same meeting: transcript.json (13,571 words, times, speakers, all 7 names) and transcript.md identical, voice print arrays identical (the .npz files differ only in deflate bytes: Dart ships Chromium's zlib). Button 🔎. Writes second.wav (Python: second.flac; nothing reads it) |

## Library and transcript

| Feature | Desktop reference | Status |
| --- | --- | --- |
| Meetings grouped Today / This week / Earlier, status pills | library.group_of, app.rebuild_list | ✅ |
| Search titles, dates, names and words, with the matching sentence shown | library.SearchIndex, MeetingRow.set_snippet | 🔎 |
| Rename the meeting (click the title) | app.commit_title | 🔎 |
| Speaker chips: name a speaker, Confirm a "?" suggestion, tooltip with score and introduction quote | app.fill_chips, rename_popup, rename_speaker | 🔎 |
| Click a passage's name: give it to someone else, Same as before / Same as after, type a new name | app.speaker_picker, move_words | 🔎 |
| Select words, right-click, Who said these words… | app.pick_speaker_for_selection | 🔎 (right-click the first and the last word) |
| Each fix teaches the voice library | voices.learn, app.learn_voices | 🔎 |
| Playback: play from a passage's time, click any word to play from it | app.play_from, on_transcript_click | ✅ (Linux) |
| Word highlight while playing, transcript follows until you scroll away | app.light_word, on_screen | 🔎 |
| Seek bar, playback follows the system's output device | Player | 🔎 (seek bar; following a newly connected output not yet) |
| Copy (Ctrl+C) | app.copy_transcript | 🔎 |
| Voices… > Export / Import: the library as one zip, merged on import (adds only; the Names list is merged) | (Flutter only so far) | ✅ round trip of a real 21-person library byte for byte (tool/voice_export_check.dart) |
| Share (phones, iPad): transcript as text + .md, optionally the recording, to the share sheet | (Flutter only: the desktop has Open folder) | 🔨 to try on the Pixel |
| Delete (to the Trash), Open folder | app.delete_meeting, open_notes | 🔎 |
| Suggest names in all meetings | engine.suggest, app.suggest_all | 🔎 (engine ✅) |
| Tidy short bits in all meetings (backup + Undo) | engine.tidy_meeting, app.tidy_all, undo_tidy | 🔎 (engine ✅) |
| Voices…: people with meetings and minutes, Forget, Use another folder… | voices.people, forget, set_library_dir | 🔎 |
| Names list (staff-names.json: spelling, name completion when typing); Names list… imports a plain list, roster or Teams/Zoom attendance report | voices.staff_names, parse_names, app.show_names, app.name_completer | ✅ parse_names identical on test/names_list_test.dart; dialog 🔎 |
| Single instance, remembered window size | app.single_instance, save_state | ⬜ |
| Ctrl+F search | app.focus_search | 🔎 |

## Platforms

| Platform | Build | Status |
| --- | --- | --- |
| Linux Mint (this laptop) | `flutter build linux` | ✅ builds and runs |
| Fedora | same build; .github/workflows/flutter-builds.yml (fedora container: build, tests, imports in the app, bundle) | ✅ builds, tests and imports pass in CI (2026-12-06) |
| macOS | `flutter build macos`; the workflow's macOS job (run by hand) | ✅ builds |
| iPad | `flutter build ios` on a Mac with your team in ios/Flutter/Signing.xcconfig | ✅ installed and used |
| Windows | .github/workflows/flutter-builds.yml (windows-latest: build, tests, Media Foundation import in the app, the build as an artifact) | 🔨 |
| Android | `flutter build apk`; CI builds it and imports on an emulator; release APK signed with the project key | 🔨 not yet tried on a phone |
| Installers (deb, rpm, dmg, Windows installer) | | ⬜ zips and an APK on the Releases page instead |
| Model download on first run | lib/engine/model_download.dart (setup_models.py) | ✅ checked byte for byte against setup_models.py's files |

Bit-for-bit matching with the Python app holds on Linux, where Dart and numpy share the system math
library. Windows' (and likely macOS') `exp()` can round the last of 16 digits differently, so speaker
scores there can differ from Python's in that digit; the tests allow exactly that much off Linux. The
Windows and macOS decoders also resample differently from ffmpeg (see engine/import.dart).

## Seen in both apps (the Python is the reference; not changed)

- combine.align measures about half of a synthetic 0.02 % clock drift (Python and Dart give the same
  numbers; test/combine_test.dart). Real meetings drift far less (0.002 % in the one measured), so the error stays
  within a frame or two there.
- Two unrelated recordings can pass MIN_CONFIDENCE (0.3) when the best match overlaps only ~30 s:
  0.384 on two synthetic 12-minute recordings. A longer minimum overlap would change both apps.

Meeting library sync is Flutter-only. It transfers files through an explicitly authorized Google
Drive folder and does not change the Python reference transcription engine.

### Automatic voice labels (Flutter only)

The installed app can use a recurring voice without asking for confirmation. This is a presentation and recap policy on top of the unchanged Python-compatible scores. A match needs 30 seconds over three stretches, two other confirmed meetings with similarity at least 0.78 each, a top-two mean of 0.84 and a 0.12 lead over alternatives, including speakers already named. These are similarity thresholds, not calibrated probabilities. The optional automaticNames field is additive. The guessed score remains so older clients and both learning paths cannot treat predictions as human training data. A correction clears the automatic label.

The optional desktop language model runs after transcription in the Flutter
summary view. It only generates recap metadata. It does not alter engine
output, audio, speaker identification or the Python reference transcript.
