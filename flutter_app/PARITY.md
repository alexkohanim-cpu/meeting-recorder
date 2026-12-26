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
| Microphone list that updates itself; Auto = USB > built-in > Bluetooth | capture.microphones, best_microphone, app.fill_mics | 🔎 Flutter also asks the system how each mic is connected (record's InputDevice.type: Windows device path, macOS transport), which Python's soundcard cannot; both fall back to names, and both treat "jabra"/"speakerphone" as USB (test/mics_test.dart, tests/test_mic_kind.py) |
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
| Recording screen: state, time, meter and Stop above the live text and your notes; a strip with time and Stop while another meeting is open | app.py's recording view | Flutter layout ✅ widget tests from a small phone to a desktop, also with doubled text (test/recording_screen_test.dart, live_notes_test.dart); on devices 🔎 |
| Notes typed while recording, Mark this moment (Ctrl+M; ⌘⇧M on a Mac) | (Flutter only) | Kept as the meeting's bookmarks, so 0.3 and 0.4 show them too. A note has the time typing began; what is being typed is saved every two seconds, so a crash loses little (test/live_notes_test.dart); on devices 🔎 |
| A recording cut short says so at the next start | app.py marks it Unfinished | Flutter-only card; `recording-log.jsonl` in the meeting folder keeps times and memory use, no words or names, and is not synced |
| iPad: keeps recording with the screen locked or in another app (mixWithOthers), background transcription task | ios/ (Swift) | ✅ background transcription checked on an iPad 2026-12-06 (iPadOS shows progress while in another app); recording in other apps 🔎 |

## Meeting notes and references

The Python app has none of this. It all works from the finished transcript, so words, speakers and
names still come out the same in both apps.

| Feature | Desktop reference | Status |
| --- | --- | --- |
| Quick summary written by itself after the transcript: who met, for how long and what about; follow-ups with owner and due day, decisions, open questions, key points, topics, time per speaker, title; copied as plain text | Flutter meeting notes UI | Flutter-only: rules over the saved transcript (`engine/meeting_notes.dart`, `recap_outcomes.dart`, `meeting_outline.dart`, `due_days.dart`), no change to speech recognition. Each line plays the moment it was said; follow-ups are suggestions until someone keeps them, and start with who has to do it by the name that voice has now (not the speaker when they only quote a promise or leave it to someone else), else say who said it (`engine/follow_up_person.dart`, test/follow_up_person_test.dart, follow_up_tile_test.dart). Summaries by an earlier version are written again, up to 60 days back while the app is idle and otherwise when opened. What someone edited, ticked, added or removed stays (test/summary_rules_test.dart, keep_edits_test.dart, summary_upkeep_test.dart, summary_screen_test.dart) |
| Summary by a language model already in Ollama on this computer: what happened in a few paragraphs, then the lists; after every meeting, also one that sync brought from a phone, for older ones on request, and again after names or words were corrected | Flutter summary view | Flutter-only and optional; computers only. Talks to 127.0.0.1 and refuses cloud models. A line is dropped when too few of its words, or a number, day or name in it, were not said where it points; the paragraphs are written from those lines and checked against them (`engine/ollama_account.dart`). Voices without a name are filled in when somebody names them. Never during a recording (test/ollama_recap_test.dart, summary_queue_test.dart, against a made-up Ollama). The llama.cpp route (`MEETING_LLAMA_COMPLETION`, Linux and macOS) is used when no model is chosen |
| My notes: marked moments and notes with their time, links and files; a box on the summary that saves while typing | Flutter recording and playback UI | Flutter-only. Uses the existing audio timeline. |
| Follow-ups of all meetings by due day and person, your own first; Related meetings: a series and what is still open from its earlier meetings | Flutter library UI | Flutter-only. Stores optional metadata in the existing meeting sync format. It asks once which name is yours and keeps the answer in this device's settings, so what others have to do is not in your list or number (test/home_page_test.dart). Follow-ups an earlier version carried into a meeting are still listed there (test/follow_ups_test.dart, meeting_history_test.dart). |
| The "…" menu on a passage: copy with name and time, add to follow-ups, decisions or my notes, correct words with the original timings | Flutter transcript editor | Flutter-only. Corrections save the shared transcript format and keep an original backup (test/transcript_test.dart). |
| Calendar matching from local iCalendar invitations | Flutter calendar matching | Flutter-only. Confirm each match and optionally use the calendar title or recurring series. |
| Titles from calendars, weekly meetings, and a morning brief with its lecture | Flutter suggested titles | Flutter-only: it decides only the app's own title, from the finished transcript (`engine/title_choice.dart`, `title_hint.dart`), so words, speakers and names do not change. Calendars are read by `sync/calendars.dart` and `sync/outlook_calendar.dart` (test/calendar_titles_test.dart, calendars_test.dart). |
| Attached documents and images, optionally linked to a note | Flutter attachments | Flutter-only. Uses checksum-addressed blobs compatible with version 1 meeting sync. |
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
| Unfinished ("No transcript yet" in the Flutter list) → Finish transcript; failure shows the error, Try again, engine.log | app.show_error, retry | 🔎 |
| Transcribe a file (zip, m4a, mp3, wav, flac, ogg, opus, aac, webm, mp4) | engine.import_file, decode_audio | ✅ Linux: ffmpeg gives samples identical to PyAV (78,505,984 samples of an 82-min Pixel Recorder .zip; tool/import_check.dart), GStreamer when there is no ffmpeg; several files at once; a Pixel .zip's recording (the desktop's import cannot open a .zip). 🔎 Windows (Media Foundation), macOS and iPad (AVFoundation): integration_test/import_test.dart with MEETING_DECODER=system |
| Add 2nd recording of the same meeting (align, fuse words, seat prints) | combine.py, engine.combine | ✅ engine steps on a real 72-min meeting recorded on a phone and a laptop: lag and rate identical, warp bit-identical, frame choice identical, seat prints bit-identical, 13,558/13,558 words same speaker. The whole run with the models on the same meeting: transcript.json (13,571 words, times, speakers, all 7 names) and transcript.md identical, voice print arrays identical (the .npz files differ only in deflate bytes: Dart ships Chromium's zlib). Button 🔎. Writes second.wav (Python: second.flac; nothing reads it). Words by fuse_stretches since 2026-12-10 (token log-probabilities read from the C result, as Python's ys_log_probs): two real speakerphone recordings (88 s) merged by both apps gave identical transcript.json words, times and speakers (180/180) and transcript.md; the 72-min meeting was not re-run |

## Library and transcript

| Feature | Desktop reference | Status |
| --- | --- | --- |
| Meetings under headings, with a status only while there is something to know | library.group_of (Today / This week / Earlier), app.rebuild_list | ✅ Flutter-only: Today, Yesterday, This week, Last week, then months, because Earlier put months of meetings in one heap; a summary line ("To do" only for your own follow-up, else who has it) and the open follow-ups in each row (test/library_list_test.dart) |
| Search titles, dates, names and words, with the matching sentence shown | library.SearchIndex, MeetingRow.set_snippet | 🔎 Flutter-only: also summaries, the My notes box and the notes typed while recording; Enter or a click opens the meeting at that sentence (test/library_list_test.dart, home_page_test.dart) |
| Find words in the open transcript: count, next, previous | (Flutter only) | Widget tests (test/transcript_test.dart); on devices 🔎 |
| Rename the meeting (click the title; the pencil beside it in the Flutter app) | app.commit_title | 🔎 |
| Speaker chips: name a speaker, Confirm a "?" suggestion, tooltip with score and introduction quote | app.fill_chips, rename_popup, rename_speaker | 🔎 Flutter: a click shows their longest passages to listen to; the score and the introduction quote are not shown yet. Flutter-only: also from any passage (its name, or "…" > Name Speaker 3), likely names one tap away, and Undo (test/name_speakers_test.dart) |
| Give a passage to someone else, Same as before / Same as after, type a new name | app.speaker_picker, move_words (click the passage's name) | 🔎 Flutter: click the passage's name once the voice has a sure one, else "…" > Someone else said this; Undo (test/name_speakers_test.dart) |
| Give only some words to someone else | app.pick_speaker_for_selection (select, right-click, Who said these words…) | 🔎 Flutter: "…" > Someone else said part of this, then click the first and the last word |
| Each fix teaches the voice library | voices.learn, app.learn_voices | 🔎 |
| Playback: play from a passage's time, click any word to play from it | app.play_from, on_transcript_click | ✅ (Linux) |
| Word highlight while playing, transcript follows until you scroll away | app.light_word, on_screen | 🔎 |
| Seek bar, playback follows the system's output device | Player | 🔎 (seek bar; following a newly connected output not yet). Flutter-only: at the bottom of every page of a meeting, 10 seconds back or forward, speed up to 2x, Space and the arrow keys (test/transcript_test.dart) |
| Copy (Ctrl+C) | app.copy_transcript | 🔎 Flutter: Copy transcript in the meeting's menu; no Ctrl+C yet |
| Voices… > Export / Import: the library as one zip, merged on import (adds only; the Names list is merged) | (Flutter only so far) | ✅ round trip of a real 21-person library byte for byte (tool/voice_export_check.dart) |
| Share (phones, iPad): transcript as text + .md, optionally the recording, to the share sheet | (Flutter only: the desktop has Open folder) | 🔨 to try on the Pixel |
| Delete (to the Trash), Open folder | app.delete_meeting, open_notes | 🔎 |
| Suggest names in all meetings | engine.suggest, app.suggest_all | 🔎 (engine ✅) |
| Tidy short bits in all meetings (backup + Undo) | engine.tidy_meeting, app.tidy_all, undo_tidy | 🔎 (engine ✅) |
| Voices…: people with meetings and minutes, Forget, Use another folder… | voices.people, forget, set_library_dir | 🔎 |
| Names list (staff-names.json: spelling, name completion when typing); Names list… imports a plain list, roster or Teams/Zoom attendance report | voices.staff_names, parse_names, app.show_names, app.name_completer | ✅ parse_names identical on test/names_list_test.dart; dialog 🔎. Flutter-only: the people of other meetings complete too (test/name_speakers_test.dart) |
| Single instance, remembered window size | app.single_instance, save_state | ⬜ |
| Ctrl+F search | app.focus_search | 🔎 Flutter: Ctrl+K searches all meetings; Ctrl+F the open transcript, or all meetings when none is open |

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

The installed app can use a recurring voice without asking for confirmation. This is a presentation and recap policy on top of the unchanged Python-compatible scores. A match needs 30 seconds over three stretches, two other confirmed meetings with similarity at least 0.78 each, a top-two mean of 0.84 and a 0.12 lead over alternatives, including speakers already named. These are similarity thresholds, not calibrated probabilities. The optional automaticNames field is additive. The guessed score remains so older clients and both learning paths cannot treat predictions as human training data. Naming a voice clears its automatic label. Giving a passage to someone else leaves the labels of the voices that still have words, so one correction does not turn every name of the meeting into a suggestion; `reassign` itself clears them all, as in Python, and the app puts them back (`giveWords`).

### Checking who said what (Flutter only)

A second look at the voices of a finished transcript, with questions for somebody who was there. The Python engine gets none and keeps its own listening window. What it leaves in `transcript.json` is additive (docs/ARCHITECTURE.md, "Who said what, checked again"): Python keeps `voiceCheck` and the `hand` marks on words and acts on neither, so tidying, Redo speakers or a correction there can move a marked word. Short bits a person gave to someone stay there when the Flutter app tidies; adding a second recording drops the marks, because everybody is told apart anew.

The optional language models (Ollama or llama.cpp) run after transcription, on computers only. They
write only the summary in the meeting's metadata. They do not alter engine output, audio, speaker
identification or the Python reference transcript.
