# Meeting Recorder

Record a meeting and get a transcript that says who said what, entirely on your own computer.
Nothing is uploaded: speech recognition (NVIDIA Parakeet) and voice recognition (TitaNet) run
locally through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). The app remembers the voices
you name, fills in names in later meetings, and can merge two recordings of one meeting (a laptop
and a phone) into one transcript.

There are two versions of the same app:

- **The Python app** (this folder): Linux, Windows and macOS. Installing and using it is below.
- **The Flutter app** (`flutter_app/`): the same engine ported to Dart, for Linux, Windows, macOS
  and the iPad, without Python. It matches the Python app's transcripts word for word on Linux;
  `flutter_app/PARITY.md` tracks what is ported and what is checked.

**Download and install:** the [Releases page](https://github.com/alexkohanim-cpu/meeting-recorder/releases)
and [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md). **Contribute:** [CONTRIBUTING.md](CONTRIBUTING.md)
(AI agents: [AGENTS.md](AGENTS.md)); how it works: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md);
builds and releases: [docs/RELEASING.md](docs/RELEASING.md).

MIT licensed (see `LICENSE`). Privacy: [PRIVACY.md](PRIVACY.md). The speech models are downloaded separately and have their own
licenses; see *Install notes*.

## Using it

Open **Meeting Recorder** from the desktop or app menu.

**Layout.** Your past meetings are on the left, grouped Today / This week / Earlier, each
with its date, length and number of people, and a status while there is something to know
(Recording, Transcribing 43%, Unfinished). The selected meeting, or the live recording, is on the
right. While you read another meeting, the recording's time and **Stop** stay at the top.

1. Leave **Speakers** on Auto (**People** in the Python app) and turn on **Online call** if it is a Teams or Zoom call, then press
   the red **Record** button (Ctrl+R). The running text is a rough preview. A line starts with a
   name when the voice clearly matches someone in your voice library, and the same person carrying
   on stays in that paragraph; a line without a name means it is not sure yet (a voice it does not
   know, or too little speech). On the author's own named meetings, about half the lines got a name and 99.5%
   of the names agreed with the final transcript. All names, including everyone else's, come with
   the final transcript.
2. Press **Stop and transcribe**. Progress shows while the transcript is written, then the
   meeting opens by itself. You can open other meetings or start another recording meanwhile.
3. In the meeting: click the title to rename it, click a speaker chip to name that person,
   click a timestamp to play the audio from that point.

**Who said what.** Click a speaker's name above a passage to give that passage to someone else in
the meeting, or type a new name. The first choices are **Same as before** and **Same as after**: a
trailing "...but there you go" often lands on the wrong voice, because a second of soft speech
carries too little voice to tell people apart, and it usually belongs to the person just before. To fix only part of a passage (two people in one block, or several
passages in a row), select the words, right-click and choose **Who said these words…**. Each fix
also teaches the voice library. **Redo speakers** starts over and replaces these fixes.

**Short bits ("yeah", "so", "but").** A word or two carries too little voice to tell people apart,
so such scraps used to land on another speaker, or pile up in a "Speaker N" made of nothing else. Two
things now keep them out of the way. A scrap of one or two words in the middle of one person's talk
(within 3 seconds on both sides) goes back to that person when a transcript is written or speakers
are redone; tested on 18 public meetings with known speakers, 77% of these changes were right. A
short reply from someone else that is left over ("Yeah.", "Okay.") is shown inside the passage it
answers, greyed, as *[Name: Yeah.]*, instead of as a passage of its own; click its name to fix who
said it. Copy shows it the same way. For meetings written before this, use the
menu's **Tidy short bits in all meetings**: each meeting keeps its previous transcript as
`transcript-before-tidy.json`, and the message that follows has **Undo**. Unnamed speakers are
numbered by when they first speak, so tidying can renumber them.

**Microphones.** The **Mic** list shows every microphone and updates by itself when you plug one in
or connect headphones. **Auto** (it shows which mic it will use) takes a USB mic if there is one,
else the computer's own; a Bluetooth headset only when you pick it, because a headset mic mostly
hears whoever wears it. Press **Test** to record five seconds: a meter shows the level, the app says
whether it is good, too quiet, too loud or silent, and plays it back. Bluetooth headphones play music
without a microphone, so picking one turns its mic on just for the test or the recording (they sound
like a phone call meanwhile) and gives music quality back when you stop. During a recording you can
pick another mic and the recording carries on; if a mic is unplugged or goes out of range, it
switches to the next best one by itself and tells you. Playback follows the system's sound output,
so headphones that connect while the app is open get the sound.

**Playing back.** Click any word to play from it, or a time to play from the start of that passage.
The word being said is highlighted and the transcript follows along (scroll away to read elsewhere
and it stops following until the highlight is back on screen).

**Finding a meeting.** Press Ctrl+F and type. The search looks in titles, dates, speaker names
and the full transcript text, and shows the matching sentence under the meeting.

**Taking notes and following up.** Open a meeting to see **Summary**, or switch to **Transcript**
to read the exact words. The app names untitled recordings from recurring topics and keeps
your own titles. **At a glance** leads with outcomes, context and commitments where the
transcript supports them. Recommendations and deferred items stay separate from decisions.
Tap a timestamp to check the audio, or expand **Original wording** to see the source.
Use **Update summary** on an older meeting to apply the new rules. The app keeps your edits
and personal notes. Select **Track follow-up** to include a commitment in the series history.
**Series & follow-ups** groups
recurring meetings and brings forward reviewed actions with links to the earlier conversation.
Use **Ask meetings** below the library search box to ask a question or find what people said. Answers
link to the supporting meeting and timestamp. When the transcripts don't support an answer,
the app shows any related passages for you to check. Notes and answers run on the device.

**Keeping a reference.** Add a bookmark while recording or during playback. Give it a label
and add a note, document link, or attached file so you can find the moment later. In **Files & links**, open
**Attachments** to add PDFs, PNG or JPEG images, and plain-text files to a meeting. Attached
files are copied into the meeting and included if you enable meeting sync. The pencil beside a transcript
passage lets you correct a misheard word or spelling while keeping the original audio timing.

**Matching a calendar event.** Open **Files & links**, choose **Match event**, and select an
iCalendar (.ics) file. Choose the event that matches the recording time. You can use the event's
title or group it with other occurrences of the same invitation. The app keeps the confirmed
match. It reads the calendar file locally and leaves the calendar itself untouched.

**Voices (recognising people).** On **Transcript**, click a speaker chip and type a name: the app remembers that
voice. In later meetings it fills in the name by itself and marks it with a **?** on the chip
(hover shows how close the match was). Click the chip and press **Confirm** if it is right, or type
the right name. Only names you type or confirm are learned, so a wrong guess never teaches it. Every
meeting where you name someone teaches it that voice in a new room, mic or mood; name yourself in
several meetings (laptop mic, a Teams call, a phone recording) and you will be picked out reliably.
If the app split one person in two, give both chips the same name. The menu's **Suggest names in all
meetings** looks for every voice the library knows in all your meetings and suggests the name (with
**?**), without regrouping speakers or touching names you typed. **Redo speakers** on one meeting
also applies everything learned since, but sorts its speakers out again. The menu's **Voices…** lists everyone with how many
meetings and minutes taught them, and **Forget** deletes a person.

**Introductions.** When someone says "Hi, I'm Sam, I'm with ..." or "My name is Chuck", that
stretch of speech is used as a sample of their voice: if it clearly matches one unnamed speaker (and
nobody else's introduction matches the same one), that speaker gets the name with **?**, and hovering
the chip shows what they said and when. It runs when a transcript is written, on **Redo speakers**,
and with **Suggest names in all meetings**. Names you typed and voice-library names are never
replaced, a made-up example ("say like, I'm Joe Schmo") is skipped, and a misheard first name becomes
a library name only when the voice matches too. Confirm it like any suggestion and the library learns
the voice.

**Names list.** The menu's **Names list…** holds the full names of the people in your meetings: add
a plain list (one name per line), a class or staff roster, or a Teams or Zoom attendance report
(`.txt` or `.csv`; a "Name" column, or "First name" and "Last name", is found by itself). The list
stays on your computer, in `staff-names.json` in the voice library folder, so it syncs with the
voices. Introductions use it for spelling:
"Jordan Lea" becomes "Jordan Lee" and "I'm Jordan" becomes "Jordan Lee" when exactly one colleague fits; two people with the same first name
stay as heard, and a colleague the voice library knows is not used when the voice is clearly someone
else. Typing a name also offers these names. Remove people who have left, or **Clear all** and import a fresh list.

**Two devices, one transcript.** If a second device recorded the same meeting (the laptop at one
end of the table, a phone at the other), open the meeting and press **Add second recording**, then pick
the other recording (a phone recorder's `.zip` download works as it is). The app lines the two up by
their sound, so the devices need no shared clock and can start at different times; then it rewrites
the transcript: each stretch's words come from the device that heard it louder, and speakers are told
apart with both recordings. Typed names stay with their voices, the previous transcript is kept as
`transcript-before-combine.json`, and the aligned second recording is saved as `second.flac`. It takes
about as long as transcribing the meeting, so do it plugged in. A recording that does not line up
(another meeting) is refused.

**Same voices on another computer.** The library is a folder of small files (voice prints and
times, never audio): `~/.local/share/meeting-recorder/voices/`, one folder per person, one file per
meeting. **Voices… → Use another folder…** moves it, for example into OneDrive or a Syncthing
folder; point the app on the other computer at the same folder. Two computers never write the same
file, so syncing cannot conflict, and copying the folder by hand merges as well. Colleagues' voice
prints are personal data: keep the folder private, and tell people you use voice recognition.

**Other buttons.** Copy (the transcript; also Ctrl+C when nothing is selected), **People** with **Redo
speakers** (relabels who said what, about a minute per hour of meeting; words and typed names are
kept), Open folder, Delete (moves the
meeting to the Trash). The menu at the top right has *Transcribe a file…*, *Voices…*, *Names list…*, *Open notes folder* and *About*.

**If something was interrupted.** A recording whose transcript was never finished shows as
**Unfinished**. Select it and press **Finish transcript**. If the transcript fails, the meeting shows
the error and **Try again**; the last lines of the engine output are saved as `engine.log` in the folder.

Keys: Ctrl+F search, Ctrl+R record or stop, Ctrl+C copy the transcript.

The app is single-instance: starting it a second time brings the first window forward. The window
size and divider position are remembered in `~/.config/meeting-recorder/state.json`.

Tips

- Tell the room you are recording. California requires everyone's consent for a confidential conversation.
- Leave **People** on Auto. If a meeting shows the wrong number of speakers, set the real number
  and press **Redo speakers**.
- Tick **Online call** for Teams or Zoom, so the other side is recorded too. Headphones avoid an echo.
- Keep the lid open and the laptop near the middle of the table.
- **Transcribe a file…** (top-right menu) handles recordings from a phone or anywhere else.

Each meeting is a folder in `~/Documents/meeting-notes/` holding `audio.flac`,
`transcript.md` and `transcript.json`. Nothing is uploaded.

If the app or computer dies mid-meeting, the audio is still in the folder: select the meeting and
press **Finish transcript**, or from this folder run

    .venv/bin/python engine.py ~/Documents/meeting-notes/<folder>                (Linux, macOS)
    .venv\Scripts\python.exe engine.py %USERPROFILE%\Documents\meeting-notes\<folder>   (Windows)

## Installing on another computer

Runs on Linux (Ubuntu 22.04+, Fedora), Windows 10/11 and macOS, with Python 3.12 to 3.14. Copy or
clone this folder to the computer (anywhere, for example `Documents/Projects/meeting-recorder`), then:

| System | Do this once | Then start it from |
|---|---|---|
| Ubuntu | `sudo apt install python3-venv libxcb-cursor0`, then `./install.sh` | the app menu: Meeting Recorder |
| Fedora | `sudo dnf install python3 xcb-util-cursor`, then `./install.sh` | the app menu: Meeting Recorder |
| macOS | Python from python.org (or `brew install python@3.13`), then `./install.sh` in Terminal | Launchpad / Spotlight: Meeting Recorder |
| Windows | Python from python.org (tick *Add python.exe to PATH*), then right-click `install.ps1` > *Run with PowerShell* | Start menu or desktop: Meeting Recorder |

The installer makes a private Python environment (`.venv`), installs the packages in
`requirements.txt`, fetches the speech models (about 1.1 GB, once) and ends with `doctor.py`, which
lists anything still missing with the command that fixes it. Run `python doctor.py --record` any
time to test the microphone. To skip the download, copy the models from a computer that has them:
`python setup_models.py --from <that computer's model folder>`.

**Same meetings and voices everywhere.** Meetings are in `Documents/meeting-notes` on every system.
The voice library can live in a synced folder (Voices… > Use another folder…) so every computer
recognises the same people; see *Same voices on another computer* above.

**System differences.**

- *Online call* records the computer's own sound on Linux and Windows. macOS cannot do that by
  itself: install [BlackHole](https://existential.audio/blackhole/) and pick it as the
  microphone (or a Multi-Output device that includes it) to record calls.
- macOS asks for microphone permission the first time you press Record; allow it. If it never
  asks, open the app from Terminal once (`.venv/bin/python launch.py`) and allow Terminal.
- On a Linux X11 desktop the window needs `libxcb-cursor` (see the table). Until it is installed the
  launcher opens the older GTK window instead (Linux only), so nothing stops working.

| | Linux | Windows | macOS |
|---|---|---|---|
| Models and voices | `~/.local/share/meeting-recorder` | `%LOCALAPPDATA%\MeetingRecorder` | `~/Library/Application Support/Meeting Recorder` |
| Settings | `~/.config/meeting-recorder` | `%APPDATA%\MeetingRecorder` | as models |

## Install notes

Speech models (from the sherpa-onnx releases; `setup_models.py` lists them): Parakeet unified en
0.6b, with a second pass by TDT 0.6b v2 filling any phrases it skipped (`MEETING_FILL=0` turns that
off, and `MEETING_ASR=parakeet-tdt-0.6b-v2` goes back to the earlier model alone), Silero VAD and
NeMo TitaNet-L. `speakers.py` groups the voices. `MEETING_MODELS`, `MEETING_DATA` and
`MEETING_NOTES_DIR` move the folders. `faster-whisper` is optional (only `engine.py --improve`).

## Developer notes

- `launch.py` starts the app on every system. `app.py` is the Qt window (PySide6); `app_gtk.py` is
  the earlier GTK window, kept as the Linux fallback. `capture.py` records (soundcard), `portable.py`
  holds the per-system folders, locks and dates, `library.py` lists meetings (metadata cached in the
  cache folder) and builds the export text. `engine.py` runs as a separate process; the app reads
  its `PROGRESS`, `SUGGESTED` and `DONE` lines.
- The UI adds a `title` key to `transcript.json`; every other key is left alone.
- Debug flags: `app.py --screenshot out.png [--select N] [--search TEXT] [--demo-recording]`
  renders the window to a PNG and exits (add `QT_QPA_PLATFORM=offscreen` to keep it off screen).
  `MEETING_NOTES_DIR=<dir>` points the app at another notes folder (use a copy when testing).
  `MEETING_ENGINE_CMD="<cmd>"` swaps the engine for a fake one; `MEETING_NON_UNIQUE=1` allows a
  second window; `MEETING_SILENT_PLAYER=1` mutes playback.

## License

MIT; see `LICENSE`. The speech and voice models are not part of this repository: `setup_models.py`
downloads them from the sherpa-onnx releases, and each keeps its own license: see each model's card
(NVIDIA NeMo Parakeet and TitaNet, Silero VAD) before redistributing a model.

### Sync meetings across devices

Open **More → Sync meetings**, sign in to Google Drive and choose **Turn on meeting sync**.
Use the same account on every device. The app checks on startup, when you return, a few
seconds after edits and every ten minutes while open. **Sync now** checks immediately.
Keep the app open for large transfers. On iPad, leaving the app can suspend a transfer.
Closing a meeting lets pending changes arrive without replacing a transcript mid-edit.

The library shows sync status. Select it for the last check and the most recent upload
and download on this device. Each count is for one transfer pass. An edited title or
summary counts as a meeting update even when the audio already exists in Drive.
A check with no changes keeps the previous transfer history. Turning off sync clears it.

Meeting sync has its own opt-in. It includes existing recordings, meeting details, speaker
labels and transcripts. A meeting removed locally is kept in Drive, and conflicting edits are
shown in separate copies. See [Privacy](PRIVACY.md).

### Optional local language model for recaps

On Linux or macOS, set `MEETING_LLAMA_COMPLETION` to the absolute path of a trusted
llama.cpp `llama-completion` executable and `MEETING_RECAP_MODEL` to a local
ChatML instruct GGUF. Launch the app with both variables set. Tested on Linux
with llama.cpp b13000 and Qwen3-4B-Instruct-2507 Q4_K_M. No model is bundled.
Choose **Summarize on device** on a finished transcript. Stay on that meeting
while it runs. Longer meetings run in sections and can take several minutes.
Cancel leaves the previous recap intact. **Quick summary** uses the built-in rules.

The model receives transcript text and confirmed speaker labels over standard
input. It runs offline. Timestamps link to the cited passages. Check the audio
before relying on a commitment or date, since a model can misinterpret a passage.
Tracked follow-ups, edited notes, personal notes and manual titles are preserved.
Saved summaries sync with the meeting if you enabled meeting sync.
