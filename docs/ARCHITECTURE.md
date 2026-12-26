# Architecture

## The pipeline

```
record or import  ->  audio (16 kHz mono)  ->  words  ->  voices  ->  speakers  ->  names  ->  transcript
 (mic, computer        audio.wav / .flac      Parakeet    TitaNet     grouping      voice library,
  sound, a file)                              (sherpa-    voice        (Auto or      introductions,
                                              onnx)       prints       People = N)   Names list
```

1. **Audio.** Everything becomes 16 kHz mono 16-bit samples. Recording writes `audio.wav` directly
   (crash-safe). Imports decode with ffmpeg where present (Linux; the same libraries as the Python
   app's PyAV, so the samples are identical), else GStreamer (Linux), Media Foundation (Windows) or
   AVFoundation (macOS, iPad).
2. **Words.** Silero VAD cuts speech into chunks; NVIDIA Parakeet (unified 0.6b, int8, through
   sherpa-onnx) writes words with times. An older Parakeet (TDT 0.6b v2) reads the recording again
   and fills phrases the first one skipped.
3. **Voices.** TitaNet-L turns each run of speech into a 192-number voice print.
4. **Speakers.** Voice prints are grouped into speakers (`speakers.py` / `speakers.dart`): average
   linkage clustering, a "presence" weight so someone only around for a few minutes does not collect
   stray words from the whole meeting, and smoothing. People = Auto guesses the count; a number
   forces it.
5. **Names.** Each speaker's prints are compared with the voice library (people the user named
   before). Introductions ("Hi, I'm Sam") suggest names; the Names list fixes spelling. Short
   scraps ("yeah", "so") are tidied onto the right person. Suggestions show "?" until confirmed;
   only typed or confirmed names teach the library.
6. **Transcript.** `transcript.json` (words, times, speakers, names) and `transcript.md`.

**Add 2nd recording** (`combine.py` / `combine.dart`) lines a second device's recording up with the
first by their loudness patterns (no shared clock needed), corrects clock drift, reads both again
keeping how sure the model is of each word, takes each stretch's words from the device it is surer
of (helped by loudness and word count), and groups speakers with both devices' voice prints plus
"seat" (which device someone was nearer).

## Folders

| Path | What |
| --- | --- |
| `flutter_app/lib/engine/` | The engine in Dart, no Flutter widgets: audio, pipeline, speakers, voices, naming, tidy, combine, import, model download, numerics (numpy's arithmetic spelled out) |
| `flutter_app/lib/record/` | Recording, microphones, Bluetooth headsets (Linux), the computer's sound (Linux), playback |
| `flutter_app/lib/ui/` | Screens and dialogs; `home.dart` is the main window |
| `flutter_app/<platform>/runner`, `flutter_app/android/app/src/main/kotlin` | Native code per platform (decoders through `meeting_recorder/decode`, the iPad's background task) |
| `flutter_app/test/` | Unit tests; `fixtures/` hold golden files written by the Python side |
| `flutter_app/integration_test/` | Tests inside the running app (importing, recording, online call) |
| `flutter_app/tool/` | Checks against real meetings with the models (run on copies); `demo_library.dart` writes a library of made-up meetings for trying the app |
| `*.py` (root) | The Python app: `app.py` (Qt window), `engine.py`, `speakers.py`, `voices.py`, `intros.py`, `tidy.py`, `combine.py`, `capture.py`, `library.py`, `portable.py` |
| `tests/` | Python tests and the golden-file writers the Dart tests read |
| `ios/` | The earlier native Swift iPad recorder (record and share; superseded by the Flutter iPad app) |
| `tools/` | `privacy_check.py`, `install-hooks.sh` |
| `.github/workflows/` | `flutter-builds.yml` (every push and PR), `release.yml` (tags) |

## Data on the user's device (never in the repo)

| What | Where |
| --- | --- |
| Meetings | `Documents/meeting-notes/<date>_<title>/`: `audio.wav` or `audio.flac`, `meeting.json`, `transcript.json`, `transcript.md`, `voiceprints.npz`; while a check of who said what can be undone also `transcript-before-voice-check.json` and `voiceprints-before-voice-check.npz` |
| Voice library | Linux `~/.local/share/meeting-recorder/voices/`, Windows `%LOCALAPPDATA%\MeetingRecorder\voices`, macOS `~/Library/Application Support/Meeting Recorder/voices`; one folder per person, one file per meeting; `staff-names.json` is the Names list. Can be moved to a synced folder |
| Models | the same data folder's `models/` (`MEETING_MODELS` overrides) |
| Settings | Linux `~/.config/meeting-recorder/`, Windows `%APPDATA%\MeetingRecorder`, macOS with the models |
| Meeting sync | `.meeting-cloud-v1/` in the meetings folder, and `.meeting-cloud.json` in each synced meeting (see below) |

Both apps read and write the same files, so a library made by one opens in the other.

## Who said what, checked again (Flutter only)

`engine/voice_check.dart` holds what a second look at the voices leaves behind. It is all in
`transcript.json`, and apps that do not know it leave it alone:

- `"hand": true` on a word: a person chose or confirmed who said it. Neither the check nor tidying
  moves it.
- `"voiceCheck"`: how many `stretches` and `words` moved; the open `questions` in the order to ask them
  (`first` and `last` word, the `voice` they have, the `likely` ones best first, the `words` at stake,
  `whole` for "is all of this voice ...?"); the `answers`, so that Back works after a restart too; and
  `voices`, one word of each voice. When those no longer fit, an app that does not know about checks has
  told the speakers apart again, and the check does not count any more.

Redo speakers and a second recording look again at once, before anything is saved. A typed name goes to
the voice that has most of its words, and once more after the look (`namesByWords` in `pipeline.dart`):
when one voice turns out to be two people, the name must not stay with the larger part only because it
is larger.

Nothing has to keep the questions up to date: one is open only while all its words still have its
voice and nobody has said whose they are, which is looked up whenever the meeting is read.

Before a check moves anything, `transcript.json` and `voiceprints.npz` are copied beside the originals
(see the table above). Undo puts both back byte for byte while the transcript is as the check left it.
Later it puts back only the speakers: names given since, corrected words and passages somebody moved
stay, and a summary is never touched. Meeting sync sends neither copy, so another device has the
questions but no Undo. The copies go with Undo, with the next check that moves something, and when the
speakers are told apart anew from the sound.

## Summaries by a local model

The quick summary (`engine/meeting_notes.dart`) uses rules and works everywhere. On a computer with
Ollama, `engine/ollama_recap.dart` can write a fuller one. It talks to loopback only, without a proxy
or redirects, and asks `/api/tags` and `/api/show` before every request so that a cloud model is never
sent a transcript. The transcript goes in as numbered records of one voice, in parts of about a quarter of an
hour (4,500 tokens): with more at once a 20B model skims, and finds one corrected mistake of ten. The
words come before the question and the context size never changes, so Ollama keeps the model loaded and
reads each part once. Each part gets two or three questions:

1. What happened.
2. Only in a class: every answer a student gave, right or wrong, with what was said and what is right,
   both copied from the transcript. Asked only for the mistakes, a model finds some in every part, also
   where everybody was right; with a place for the right answers it stops making them up. A mistake
   is kept when both halves were really said, the second one with the first or soon after it.
3. What is left to do. Asked together with the first question, a model hardly looks for it. Most lists
   must have at least one entry here, because left free a model returns the same list empty or full at
   random. That makes it add things that do not matter, so in a class it says of each what it is: a case
   made up for an exercise, a task for the next turn of a game and a question that was answered are left
   out.
   Of what remains, a task or a decision of a class stays only when the words around it speak of another day
   ("on Tuesday", "next week", "after the break"), of homework, or of a message to send. A model takes "I'll do
   leaves for two" for a task whatever it is asked.

When all parts are done, it looks at each note once more, one at a time and with only the few lines around
it: is this still open, or a made-up case, a turn in a game, a joke? With the whole part in front of it, or
with other notes beside it, a 20B model takes a quiz card for a real problem. The question names the answers
to choose from, because a model does not see which ones the form allows. What turns out not to matter is left
out, and a task goes to the one who has it, unless that person said "I'll do it" themselves: the words count
more than the model. The lists are cut to their length only after this.

Every line comes back with a copied quote and record numbers. The app drops a line when fewer than half
of its words were said close to those records (30% is enough when the quote is exact), or when a
number, day or name in it was not said there. The owner of a follow-up is one of the voices in that
part, and the due day comes from the cited words (`due_days.dart`).

The text at the top is written last (`engine/ollama_account.dart`), from the checked lines and a few
facts instead of the transcript: who spoke, how long, what each part was about. The model first picks
three to five main topics, then fills in fields such as `decided`, `tasks`, `stuck` and `unanswered`.
It is only asked for a field when there are lines about it, because otherwise it writes that there was
nothing, or makes something up. Each sentence is checked on its own: most of its words, and every name
and number, must be in the notes; a deadline no note has is cut; what it says of a person must be in a
note of theirs or in their own words. A voice without a name stays "Speaker 2" in the saved text, with
the voice it stands for beside it, and `MeetingNotes.named` puts in the name when it is shown.

`keepEdits` then puts back everything someone changed by hand. `engine/local_recap.dart` is the older
route through a llama.cpp program named in the environment; it is used when no model is chosen.

## Meeting sync

`engine/meeting_sync.dart` keeps the meetings the same on several devices through the person's own
Google Drive. Every file is stored under its checksum, and every version of a meeting is a small list
of files that names the version it came from. Nothing in Drive is changed or removed. What a device
needs for this is in `.meeting-cloud-v1/`:

| | |
| --- | --- |
| `transfer-*` | Files on their way. One that a stopped sync left is removed at the next start or sync: it holds only downloads and copies |
| `swap/` | The folder a received version is replacing. A swap that was stopped is finished or taken back before anything is sent or received |
| `previous-versions/` | The folder as it was before each received change, with what only this device had (voice prints, files sync does not know) |
| `manifests/`, `seen/`, `hashes.json`, `previous-versions.json` | What was read, received, hashed and compared already |

- **A recording is stored once.** Sound in `previous-versions/` goes when the meeting has the same file,
  byte for byte. Both are read at that moment; a remembered checksum is not enough to delete a recording.
  Sound that differs stays, and so does all of it when the meeting is not on this device any more: it may
  be the only copy. What versions up to 0.4.0 left there goes the same way, a few seconds at each sync.
- **A quick summary the app wrote by itself is not sent.** Every device writes the same one, and sending it
  would replace whole meetings everywhere. It goes along with the next change. When a change from another
  device comes first, `.before-summary-<checksum>` in the meeting puts the file back as it was, so that the
  summary does not turn into a second copy of the meeting. A summary by a language model is sent, because a
  phone cannot write one, and so is the quick one when someone chooses it instead.
- **A second computer may share the library** through a program like OneDrive or a network folder, where the
  lock does not always reach. So a transfer is renamed before it is deleted, `swap/` is never deleted with a
  meeting in it, and a received meeting is looked over once more right before it takes its place.

`test/meeting_sync_trouble_test.dart` plays this with devices that are stopped at every step, go offline or
run out of space, and checks that every recording and every edit is still there.

## Who has a follow-up

`engine/follow_up_person.dart` is the only place that says so. The summary, the Follow-ups page, the
list of meetings, filters, counts, the search and copied text all ask it, and get the names the voices
have now. The `owner` saved with a line is from the day the summary was written, when a voice often had
no name yet:

- no `owner`: it is worked out from the words the line came from. "I'll send it" belongs to the voice
  that says it, "Riley, can you send it?" to Riley, "we need to send it" to nobody. Of several
  sentences the one with the words of the line decides: a promise about something else names nobody.
  Neither does one the speaker only quotes ("Pat said, I'll send it") or leaves to someone else ("I'll
  ask the office to send it").
- an `owner` equal to the line's `speaker` is the app's own finding, so it follows that voice by the
  same rules, also on a line someone kept.
- "Speaker 3" is the voice with that number: a language model writes it for a voice without a name.
  Changing such a line saves "Speaker 3" again, not the name on the screen, which can still be corrected.
- any other `owner` on a line nobody has touched is a language model's pick. A clear promise in the
  words comes before it. "Riley Chen?" is a name the app only suggested that day.
- any other `owner` on a line someone kept, changed or added was typed or picked, and counts as it is.
  So **Keep** leaves out a name that the words give anyway. An empty one: someone took the name off.

`ui/you.dart` holds the name of the person using the device. It is one line in the app's settings file,
which no sync sends anywhere.

## Exactness

On Linux the Dart engine gives the same words, times, speakers and names as the Python app, bit for
bit. That needs numpy's exact arithmetic (float32 sums in numpy's pairwise order, OpenBLAS's dot
products, scipy's clustering) spelled out in `numerics.dart`, and golden files written by the Python
side for every step. Windows' and macOS' `exp()` can round the last of 16 digits differently, so
there a 1e-13 difference is allowed in tests. The point of exactness is that every change to the
engine can be measured as a change, not lost in noise.

## Platforms today

| | Record | Computer sound (Online call) | Import m4a/mp3 | Bluetooth headset mic | Status |
| --- | --- | --- | --- | --- | --- |
| Linux | yes | yes (PipeWire/PulseAudio monitor) | ffmpeg or GStreamer | yes (switches the headset to HFP) | daily use |
| Windows | yes | not yet (needs WASAPI loopback) | Media Foundation | Windows switches by itself | CI builds and tests |
| macOS | yes | not yet (needs ScreenCaptureKit; BlackHole works as a mic) | AVFoundation | macOS switches by itself | CI builds and tests |
| iPad | yes (background transcription checked) | no | AVFoundation | the system's | builds; installed by hand so far |
| Android | yes; a foreground service keeps it going with the screen off | no | MediaCodec + a windowed-sinc resampler (`AudioDecode.kt`) | the system's | CI builds the APK and imports on an emulator; not yet tried on a phone |

## Memory

The speech models take 1 to 2 GB while they are loaded, and they belong to the native library, not to
Dart. Two rules follow:

- **Free them before the isolate ends.** `Isolate.kill()` frees nothing native: up to 0.4.0 every
  recording left its live preview's models behind until the app was closed (3.7 GB after three short
  recordings), and so did a stopped transcription. Long work checks a stop flag and frees in `finally`.
- **Ask for the pages back** (`engine/memory.dart`). Without it, Linux kept 3 GB after six recordings
  although everything had been freed.

`recording-log.jsonl` in a meeting's folder has the time, seconds recorded and memory use once a
minute and at every event, so a recording that ends early can be explained afterwards.

## Known dead ends

- Asking gpt-oss in Ollama for `"think": false`: it still thinks, for 4,400 hidden tokens on a
  two-minute meeting, and a length limit then cuts the answer. `"think": "low"` answers right away.
- Pausing a recording on Linux by freezing `parecord` (what the record plugin does): the sound server
  keeps the sound for it and delivers it at Resume, so the pause ends up in the recording.
- Ending the live preview with `Isolate.kill()` after a timeout: on a slow device it hits before the
  models are freed. Set the shared stop flag and let it finish.
- Ranking speech models by plain word error rate against a phone recorder's transcript: those
  transcripts drop words. Count a word as right when two of three other models heard it.
- Whisper turbo, Canary, Qwen3 and others as an accuracy pass: none beat the Parakeets here, and all
  are 2.5 to 4.5 times slower.
- Forcing People = N by default: Auto was slightly better on the meetings measured.
- Joining two voices automatically because both match one known person: it joined different people.
- A speaker-change cost to keep trailing words with the previous speaker: worse on every set; the
  "Same as before" quick pick is the better tool.
- Choosing a second recording's words by the model's confidence alone (mean log-probability per
  stretch): better on AMI ES2004a (WER 0.226 to 0.201), worse on IS1009a (0.218 to 0.238). A
  reading that dropped words is sure of the few it kept; adding the word count (and a little
  loudness) fixed both.
- `np.polyfit` for the clock fit: LAPACK's rounding made Python and Dart differ in the last bit,
  which moved 6 words. Both apps now use the same closed-form least squares.
- A file lock to keep two syncs of one library apart: on Linux and macOS it stops other processes only,
  and a second call in the same app gets it too. `meeting_sync.dart` also names the folders it is using.
  A second computer that shares the folder may not see the lock at all: see "Meeting sync".
