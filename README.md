# Meeting Recorder

Record a meeting and get a transcript that says who said what, entirely on your own computer.
Nothing is uploaded: speech recognition (NVIDIA Parakeet) and voice recognition (TitaNet) run
locally through [sherpa-onnx](https://github.com/k2-fsa/sherpa-onnx). The app remembers the voices
you name, fills in names in later meetings, and can merge two recordings of one meeting (a laptop
and a phone) into one transcript.

There are two versions of the same app:

- **The Python app** (this folder): Linux, Windows and macOS. Installing and using it is below.
- **The Flutter app** (`flutter_app/`): the same engine ported to Dart, for Linux, Windows, macOS
  and the iPad, without Python. It matches the Python app's transcripts word for word on Linux, and
  adds summaries, follow-ups and your own notes; `flutter_app/PARITY.md` tracks what is ported, what
  is checked and what only this app has.

**Download and install:** the [Releases page](https://github.com/alexkohanim-cpu/meeting-recorder/releases)
and [docs/GETTING_STARTED.md](docs/GETTING_STARTED.md). **Contribute:** [CONTRIBUTING.md](CONTRIBUTING.md)
(AI agents: [AGENTS.md](AGENTS.md)); how it works: [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md);
builds and releases: [docs/RELEASING.md](docs/RELEASING.md).

MIT licensed (see `LICENSE`). Privacy: [PRIVACY.md](PRIVACY.md). The speech models are downloaded separately and have their own
licenses; see *Install notes*.

## Using it

Open **Meeting Recorder** from the desktop or app menu. Where the two apps differ, the text says so.
Notes, summaries, follow-ups, **Ask meetings**, **Files & links**, the **…** menu and finding words
inside a transcript are only in the Flutter app.

**Layout.** Your past meetings are on the left under Today, Yesterday, This week, Last week and then
by month (Today / This week / Earlier in the Python app), each with its date, length and people, a line
of its summary (**To do** for yours, a name for someone else's), how many follow-ups are open, and a
status while there is something to know
(Recording, Transcribing 43%, No transcript yet). The selected meeting, or the live recording, is on
the right. While you read another meeting, the recording's time and **Stop** stay at the top.

1. Leave **Speakers** on Auto (**People** in the Python app) and turn on **Online call** if it is a Teams or Zoom call, then press
   the red **Record** button (Ctrl+R). The running text is a rough preview. A line starts with a
   name when the voice clearly matches someone in your voice library, and the same person carrying
   on stays in that paragraph; a line without a name means it is not sure yet (a voice it does not
   know, or too little speech). On the author's own named meetings, about half the lines got a name and 99.5%
   of the names agreed with the final transcript. All names, including everyone else's, come with
   the final transcript.
2. Press **Stop and transcribe**. Progress shows while the transcript is written, then the
   meeting opens by itself. You can open other meetings or start another recording meanwhile.
3. In the meeting: click the title to rename it (in the Flutter app, the pencil beside it). On
   **Transcript**, click a speaker chip to name that person (in the Flutter app, also the name on any
   passage), or a time to play the audio from there.

**Notes while recording.** Type under **My notes** and press Enter or **Add**. Each note keeps the
time you began typing it. **Mark this moment** (Ctrl+M, on a Mac ⌘⇧M) saves a time without words; add
them then or later. Both are in the finished meeting, under **My notes** on its summary.

**Summary.** A finished meeting opens on **Summary**, which is written by itself after the transcript.
Older meetings are brought up to date too: the last two months while the app has nothing else to do,
the others when you open them. It starts with who met, for how long and what about. Below are
follow-ups, decisions, open questions, key points, topics (click one to jump to its place), how long
each person spoke, and **My notes**, a box that saves while you type. Click a line to hear the moment
it was said. The app picks the lines by fixed rules, so it can miss one or pick a wrong one: listen
before you rely on it. It also names untitled recordings from recurring topics and keeps your own
titles. On a computer with [Ollama](https://ollama.com), a language model can tell in a few paragraphs
what happened: see [Real summaries](#real-summaries-by-a-language-model-optional).

The follow-ups it finds are suggestions, with who and by when if that was said. The person comes first:
a name, **Speaker 3** while that voice has none, or **Sam Park?** when the app only suggests it. Tap one
that is not sure to say who it is. Name a voice or correct a wrong name, and its follow-ups change with
it. When nobody can tell who has to do it, the line says who said it. **Keep** the ones that
matter and they get a checkbox; **Remove** the others. The pencil corrects one and keeps it. A kept
line's ⋮ menu rewords or removes it, and **Add** adds your own. What you changed, ticked or removed
stays that way when the summary is written again. **Copy summary** gives plain text for an e-mail: what
happened, who does what, and your notes. Follow-ups nobody kept stand apart there, as not confirmed.
**Summary options**, the button with the sliders across from it, copies every list of the page, or
writes the summary again, also for a check-in, troubleshooting or training.

**Follow-ups of all meetings.** **Follow-ups** under the search box lists what is still open (Overdue,
This week, Later, No date), then Suggested and Done from the last 30 days. Choose a person to see only
theirs; next time the list opens on that person, with **Everyone** beside it. Once the voices have names,
it asks which one is you. Your follow-ups then say **You** and come first, and the list opens on
**Yours**, which also has the open ones nobody has yet; the number on the button counts just those.
Copied text always has the names. **Your name…** in the main menu changes it. Tick what is done, press
**Copy list** for an e-mail, or **Add follow-up**. Click one to open its meeting at that moment. For
meetings that repeat, open **Related meetings** in the meeting's ⋮ menu and give them the same series
name: it lists the earlier ones and what is still open from each.

**The … menu beside a passage** (also a right-click, or a long press) names who is speaking, copies
it, with or without the name and time, adds it to the follow-ups, the decisions or your notes, and
gives it to someone else.
**Correct words** fixes misheard ones; keep the same number of words, so that each still plays at its
own time.

**Who said what.** To give a passage to someone else in the meeting, or to a new name, click the
speaker's name above it. While that voice has no name yet, or one with a **?**, the Flutter app first
asks who it is in the whole meeting: choose **Only this passage was someone else** there, or
**Someone else said this** in the … menu. The first choices are **Same as before** and **Same as
after**: a trailing "...but there you
go" often lands on the wrong voice, because a second of soft speech carries too little voice to tell
people apart, and it usually belongs to the person just before. To fix only part of a passage (two
people in one block, or several passages in a row), choose **Someone else said part of this**, then
click the first and the last word they said (in the Python app, select the words, right-click and
choose **Who said these words…**). Each fix also teaches the voice library. In the Flutter app the
message that follows a new name or a fix has **Undo**. **Redo speakers** starts over. The Flutter app
keeps these fixes with the person you gave them to; the Python app replaces them.

**Check who said what** (Flutter app, in the meeting's ⋮ menu) goes through a finished transcript once
more, now that it is known how everybody in it sounds, and moves passages that landed on the wrong
voice. New recordings get this by themselves. On nine public meetings with known speakers, 98% of the
words were with the right person afterwards, 90% before. It takes about a minute for two and a half
hours. Passages you gave to someone stay where they are, names you typed are kept, and **Undo** puts everything
back. When the app is not sure about a few passages, it asks: it plays each one and you choose who it
was, or skip it.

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
hears whoever wears it. Press **Test mic** (**Test** in the Python app) to record five seconds: a meter
shows the level, the app says
whether it is good, too quiet, too loud or silent, and plays it back. Bluetooth headphones play music
without a microphone, so picking one turns its mic on just for the test or the recording (they sound
like a phone call meanwhile) and gives music quality back when you stop. During a recording you can
pick another mic and the recording carries on; if a mic is unplugged or goes out of range, it
switches to the next best one by itself and tells you. Playback follows the system's sound output,
so headphones that connect while the app is open get the sound.

**Playing back.** Click any word to play from it, or a time to play from the start of that passage.
The word being said is highlighted and the transcript follows along (scroll away to read elsewhere
and it stops following until the highlight is back on screen). In the Flutter app the player is at the
bottom of the meeting, with 10 seconds back or forward and a speed up to 2x. Space plays and pauses,
and the left and right arrow keys move 10 seconds.

**Finding a meeting.** Press Ctrl+K and type (Ctrl+F in the Python app). The search looks in titles,
dates, speaker names, summaries, **My notes** (the box and what you typed while recording) and the
full transcript text, and shows the matching sentence under the meeting. Enter opens the first one at
that sentence, Esc clears the search. With a meeting open, Ctrl+F or the magnifying glass finds words
in its transcript: Enter goes to the next place, Shift+Enter to the one before, Esc closes the search.

**Asking.** Use **Ask meetings** below the search box to ask a question or find what people said.
Answers link to the supporting meeting and timestamp. When the transcripts don't support an answer,
the app shows any related passages for you to check. Summaries and answers are made on the device.

**Files and links.** In **Files & links**, **My notes** has the notes and marked moments with their
times. **Add a note** there saves one at the point you are listening to; each can have a link and
files. **Add or open files** takes PDFs, PNG or JPEG images, and plain-text files for the meeting. They
are copied into the meeting and included if you enable meeting sync.

**Titles from your calendars.** In the Flutter app's ⋮ menu, **Calendars…** takes a calendar file (.ics), a
private or public calendar link, or your Outlook calendar with a Microsoft sign-in. A new recording gets the
name of an event that was on at the time, but only when something else fits too: the people you named in the
recording were invited, or the event's subject was talked about. Naming people later can still find it.
Events that are cancelled, last all day or are marked as free time are left out. For meetings in no calendar, **Add a
weekly meeting** gives them a name by day and time, such as "Garden club · Tents". A morning brief and the lecture after it in
one recording are both in the title, and a bookmark marks where the lecture starts. A title you type always
stays, and recordings from before keep theirs. The app only reads calendars. It keeps the events, the links and the
sign-in on this device, out of sync and out of the meeting files.

**Matching a calendar event.** Open **Files & links**, choose **Match event**, and select an
iCalendar (.ics) file, or an event from the calendars you added. Choose the one that matches the recording time. You can use the event's
title or group it with other occurrences of the same invitation. The app keeps the confirmed
match. It reads the calendar file locally and leaves the calendar itself untouched.

**Voices (recognising people).** On **Transcript**, click a speaker chip and type a name: the app remembers that
voice. Names it knows are listed while you type, in the Flutter app also the people of your other
meetings. In later meetings it fills in the name by itself and marks it with a **?** on the chip, in
the Flutter app also on the passages (in the Python app, hover shows how close the match was). Click the chip and press
**Confirm** if it is right, or type the right name. Only names you type or confirm are learned, so a
wrong guess never teaches it. Every meeting where you name someone teaches it that voice in a new room, mic or mood; name yourself in
several meetings (laptop mic, a Teams call, a phone recording) and you will be picked out reliably.
If the app split one person in two, give both chips the same name. The menu's **Suggest names in all
meetings** looks for every voice the library knows in all your meetings and suggests the name (with
**?**), without regrouping speakers or touching names you typed. **Redo speakers** on one meeting
also applies everything learned since, but sorts its speakers out again. The menu's **Voices…** lists everyone with how many
meetings and minutes taught them, and **Forget** deletes a person.

**Introductions.** When someone says "Hi, I'm Sam, I'm with ..." or "My name is Chuck", that
stretch of speech is used as a sample of their voice: if it clearly matches one unnamed speaker (and
nobody else's introduction matches the same one), that speaker gets the name with **?** (in the
Python app, hovering the chip shows what they said and when). It runs when a transcript is written,
on **Redo speakers**, and with **Suggest names in all meetings**. Names you typed and voice-library
names are never replaced, a made-up example ("say like, I'm Joe Schmo") is skipped, and a misheard first name becomes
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
end of the table, a phone at the other), open the meeting and press **Add 2nd recording…** (**Add
second recording** in the Flutter app's ⋮ menu), then pick the other recording (a phone recorder's
`.zip` download works as it is). The app lines the two up by their sound, so the devices need no
shared clock and can start at different times; then it rewrites the transcript: each stretch's words
come from the device that heard it more clearly (the one the speech model is surer of, helped by which
was louder), and speakers are told apart with both recordings. Typed names stay with their voices,
words you corrected stay as you typed them, the previous transcript is kept as
`transcript-before-combine.json`, and the aligned second recording is saved as `second.flac`. Both
recordings are read again, so it takes about twice as long as transcribing the meeting: do it plugged
in. A recording that does not line up (another meeting) is refused.

Two people can each record with their own computer and speakerphone (for example a Jabra Speak2 75
on its USB dongle) and merge afterwards: one sends their recording, the other adds it. Auto picks a
USB or wireless speakerphone over the computer's own microphone; check that the list says so before a
meeting.

**Same voices on another computer.** The library is a folder of small files (voice prints and
times, never audio): `~/.local/share/meeting-recorder/voices/`, one folder per person, one file per
meeting. **Voices… → Use another folder…** moves it, for example into OneDrive or a Syncthing
folder; point the app on the other computer at the same folder. Two computers never write the same
file, so syncing cannot conflict, and copying the folder by hand merges as well. Colleagues' voice
prints are personal data: keep the folder private, and tell people you use voice recognition.

**Other buttons.** The meeting's ⋮ menu has **Copy transcript**, **Redo speakers** (relabels who said
what, about a minute per hour of meeting; words and typed names are kept), **Add second recording**,
**Open folder** and **Delete meeting** (moves it to the Trash). The Python app has them as buttons,
with **People** beside **Redo speakers**. The main menu, ⋮ beside **Record** (at the top right in the
Python app), has *Transcribe a file…*, *Your name…* (Flutter app), *Voices…*, *Summary settings…* (Flutter
app), *Names list…* and *Open notes folder*.

**If something was interrupted.** A recording whose transcript was never finished shows **No transcript
yet** (**Unfinished** in the Python app). Select it and press **Finish transcript**. If the transcript
fails, the meeting shows the error and **Try again**; the last lines of the engine output are saved as `engine.log` in the folder.

Keys: Ctrl+R record or stop, Ctrl+M mark this moment, Ctrl+K search all meetings, Ctrl+F find in the
open transcript (on a Mac ⌘R, ⌘⇧M, ⌘K and ⌘F). In the Python app: Ctrl+R record or stop, Ctrl+F
search, Ctrl+C copy the transcript.

The app is single-instance: starting it a second time brings the first window forward. The window
size and divider position are remembered in `~/.config/meeting-recorder/state.json`.

Tips

- Tell the room you are recording. California requires everyone's consent for a confidential conversation.
- Leave **People** on Auto. If a meeting shows the wrong number of speakers, set the real number
  and press **Redo speakers**.
- Tick **Online call** for Teams or Zoom, so the other side is recorded too. Headphones avoid an echo.
- Keep the lid open and the laptop near the middle of the table.
- **Transcribe a file…** (main menu) handles recordings from a phone or anywhere else.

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

Press **Sync meetings** above the list, sign in to Google Drive and choose **Turn on meeting sync**.
Use the same account on every device. The app checks on startup, when you return, a few
seconds after edits and every ten minutes while open. **Sync now** checks immediately.
Keep the app open for large transfers. On iPad, leaving the app can suspend a transfer.
Closing a meeting lets pending changes arrive without replacing a transcript mid-edit.

The library shows sync status. Select it for the last check and the most recent upload
and download on this device. Each count is for one transfer pass. An edited title or
summary counts as a meeting update even when the audio already exists in Drive.
A quick summary the app writes by itself does not: every device writes its own, and it goes
along with the next change to the meeting.
Update the app on all your devices: versions up to 0.4 store a meeting's sound once more with every
change that arrives.
A check with no changes keeps the previous transfer history. Turning off sync clears it.

Meeting sync has its own opt-in. It includes existing recordings, meeting details, speaker
labels and transcripts. A meeting removed locally is kept in Drive, and conflicting edits are
shown in separate copies. See [Privacy](PRIVACY.md).

### Real summaries by a language model (optional)

By itself the app can only pick sentences out of a meeting. A language model in
[Ollama](https://ollama.com) on the same computer can tell what happened, the way a colleague would:
who met and what for, what was decided, which mistakes were caught, who does what, what is stuck and
which questions nobody could answer. A summary offers this by itself when it finds a suitable model:
press **Turn on**, and every new meeting gets one. The app then asks whether to write the meetings of
the last two months too, and does it in the background. **Summary settings…** in the main menu has the
same choices. **Use the quick summary** under **Summary options** goes back to the app's own. Phones
and tablets cannot run a model. A meeting recorded there gets its summary on the computer once meeting
sync has brought it, and sync takes the summary back to the phone. Turn this on on one computer only:
two would each write their own.

A voice nobody has named yet is called "Speaker 2" in the text. Name it, and the summary says the name
at once. When you correct names or words, the summary is written again after you leave the meeting.

It takes six or seven minutes for an hour of talk with a graphics card of 8 GB, much longer without
one. The app suggests a model of 8 to 30 GB, such as `gpt-oss:20b`, and that much memory has to be
free. You can keep working meanwhile. A recording comes first: the model stops for it and starts again
afterwards.

The transcript goes to Ollama on this computer and nowhere else, and the app refuses a model that
Ollama would run in its cloud. Every line is checked against the transcript, and left out when too few
of its words were said there, or a name, number or day in it was not. The text at the top is written
from those checked lines and each of its sentences is checked against them. A model can still
misunderstand what was said, so check the audio before relying on a promise or a date. Your edits,
follow-ups, notes and titles are kept.

**With llama.cpp instead.** On Linux or macOS, set `MEETING_LLAMA_COMPLETION` to the absolute path of
a trusted llama.cpp `llama-completion` executable and `MEETING_RECAP_MODEL` to a local
ChatML instruct GGUF. Launch the app with both variables set, leave **Quick summary** chosen under
**Summary settings…**, and press **Write with the local model** on a summary. Tested on Linux with llama.cpp
b13000 and Qwen3-4B-Instruct-2507 Q4_K_M. No model is bundled.

Saved summaries sync with the meeting if you enabled meeting sync.
