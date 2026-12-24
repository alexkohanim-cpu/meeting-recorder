# Getting started

Meeting Recorder records a meeting (or a game session) and writes a transcript that says who said
what. It runs entirely on your computer: no account, nothing uploaded.

## Install

Download the newest release from
**https://github.com/alexkohanim-cpu/meeting-recorder/releases** (under "Assets").

**Windows** (`...-windows.zip`): unzip it anywhere (for example `Documents\Meeting Recorder`) and
open `meeting_recorder.exe`. Windows may say it "protected your PC" because the app is not signed
yet: click **More info**, then **Run anyway**. Right-click the .exe > Show more options > Send to >
Desktop to get a shortcut.

**Mac** (`...-macos.zip`): unzip it and drag **Meeting Recorder** into Applications. The first time,
macOS refuses to open it because it is not signed yet: open **System Settings > Privacy &
Security**, scroll down to "Meeting Recorder was blocked", and click **Open Anyway**. Allow the
microphone when it asks.

**Linux** (`...-linux-x64.tar.gz`): unpack it and run `./install.sh` in the folder; the app appears
in the menu. Install `ffmpeg` to transcribe phone recordings.

**Android phone or tablet** (`...-android.apk`, Android 8 or newer): open the link on the phone and
download the .apk. Android asks once to allow installing apps from your browser (Settings > Apps >
your browser > Install unknown apps); then tap the downloaded file. Allow the microphone and
notifications when asked: while the notification shows, recording, the model download and
transcribing carry on with the screen off, and the lock screen offers **Stop and transcribe**.
A dropped download continues where it stopped. Long-press a meeting in the list to delete it.
Transcribing an hour of audio on a phone takes a while, so keep the phone plugged in, or record on
the phone and add it to a laptop's recording with **Add second recording** (in the meeting's ⋮ menu).

**iPad or iPhone**: through TestFlight. Ask for an invitation, install Apple's **TestFlight** app,
then open the invitation on the iPhone or iPad. New versions arrive in TestFlight by themselves.

## First run

Press **Download models** at the top of the window (about 1.1 GB, once; it can take a while on slow
internet). You can record meanwhile; the transcript is written when the models are there.

## Recording

1. Set **Speakers** to the number of people talking, or leave it on Auto.
2. Press **Record**, and **Stop and transcribe** at the end. The transcript appears a few minutes later
   (about a tenth of the meeting's length on a recent laptop; plug it in for long ones). While it
   records you can type notes, or press **Mark this moment** (Ctrl+M, on a Mac ⌘⇧M) to find a point
   again.
3. On **Transcript**, click a speaker's name, at the top or on a passage, to name them. The app
   remembers that voice and names them by itself in later sessions. Strong matches backed by two
   earlier named meetings appear automatically. Tap a name to correct it or teach another example.
   A **?** marks a less certain suggestion. Only names you type or explicitly confirm teach the
   library. Voice sync is separate from meeting sync.

**The summary** is written by itself after the transcript: who met and what about, follow-ups,
decisions, open questions, key points and topics. Click a line to hear the moment it was said. The
app picks the lines by fixed rules, so check what matters: **Keep** the suggested follow-ups you
want and **Remove** the others. **Follow-ups** above the list of meetings shows what is still open
from all of them, with who has to do it. Say there which name is yours, and your own come first. On a
computer with Ollama, a language model can tell what happened in a few paragraphs; see the end of the
[README](../README.md#real-summaries-by-a-language-model-optional).

After the first sync, Recorder reuses checked local copies of unchanged meeting manifests.
The cloud still lists every revision, so an edit uploaded late from another device is discoverable.

**Game sessions (5 or so players):** put the computer in the middle of the table, set Speakers to the
number of players plus the game master, and name everyone in the first session. In-character
voices are harder than normal speech; correcting a few names after the first sessions teaches the
app quickly. A second device on the other side of the table helps: record on both, then open the
meeting and press **Add second recording** to combine them.

**Online sessions (Discord, Zoom, Teams):** tick **Online call** to record the other side too. On
Linux this works today; on Windows and Mac it is not built yet, so record in person, or use the
call app's own recording and **Transcribe a file...**.

**Recordings from elsewhere** (a phone, Otter, Zoom): menu > **Transcribe a file...** and pick the
.m4a, .mp3, .wav or a phone recorder's .zip download. From Otter, export the audio of a
conversation and import that file.

**Names list:** menu > **Names list...** and add a list of the people you meet with (a text file
with one name per line, or a Teams or Zoom attendance report). Names heard in introductions ("Hi,
I'm Jordan") are then spelled right.

## Good to know

- Tell people you are recording, and that the app recognises voices. Some places require everyone's
  consent.
- **Finding something:** Ctrl+K searches the names, summaries and words of all meetings, Ctrl+F the
  transcript you have open (⌘K and ⌘F on a Mac). The **…** beside a passage names who is speaking,
  corrects it, gives it to someone else or adds it to the follow-ups.
- On a phone or iPad, the app keeps meetings in its own storage. **Share transcript**, or **Share
  transcript and recording**, in a meeting's ⋮ menu sends it to Gmail, Drive, Files or any other app.
  **Share** on the summary sends the summary.
- **Your voices on another device:** Voices... > **Export...** makes one small file of everyone you
  have named (voice prints, never audio); on the other device, Voices... > **Import...** adds them.
  Importing only adds: nothing already on that device is replaced. On computers, a voice library
  folder inside OneDrive or Google Drive (Voices... > Use another folder...) keeps them in step.
- Meetings are folders in `Documents/meeting-notes`. Voices and models stay in the app's own folder
  (menu > Voices... shows where; it can live in a synced folder to share voices between your
  computers).
- Problems or ideas: open an issue at https://github.com/alexkohanim-cpu/meeting-recorder/issues
  (do not attach recordings or real transcripts; describe what happened instead).
