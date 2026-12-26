# Privacy

Meeting Recorder is a free, open-source app (MIT license) made by Alex Kohanim as a personal
project. It is built so that your recordings stay yours.

## What the app collects

Nothing. The app has no account, no analytics, no tracking and no server of its own. It sends no
data to its author or anyone else.

## What stays on your device

Recordings, transcripts, summaries, the notes and names you type, the voice library (voice prints: a
few numbers per person, never audio), the Names list and settings are stored on the device that made
them unless you opt into cloud sync. Speech recognition, speaker recognition and the quick summary run
on the device. If you tell the app which name is yours, that stays in this device's settings and is
never synced.

Services you turned on for the whole device can still copy the app's files: a backup (iCloud, Google, a
backup program), and on a computer anything that keeps your Documents folder in its cloud, such as
iCloud Drive on a Mac, because meetings are in `Documents/meeting-notes`. You change that in the
settings of the device or the service.

## The one-time model download

On first use the app downloads its speech models from the sherpa-onnx project's public releases on
GitHub. That download sends nothing about you beyond what any download does (your IP address to
GitHub).

## Google Drive (optional)

If you choose Voices… > Google Drive > Sign in, the app keeps your voice library in a "Meeting
Recorder" folder in **your own** Google Drive, so your devices share it. It asks Google only for the
`drive.file` permission: it can see and change only the files it created there, nothing else in your
Drive. It also reads your e-mail address, to show which account is signed in. The sign-in stays on
your device; Sign out removes it. Your Drive files are covered by Google's own privacy policy. The
app's use of information received from Google APIs adheres to the
[Google API Services User Data Policy](https://developers.google.com/terms/api-services-user-data-policy),
including the Limited Use requirements.

## OneDrive (optional)

If you choose Voices… > Sync > OneDrive instead, the app keeps your voice library in its own folder
("Local Meeting Recorder" under Apps) in **your own** OneDrive. It asks Microsoft for
`Files.ReadWrite.AppFolder`, so it can see and change only that folder, and for your basic profile
(`User.Read`), to show which account is signed in. The sign-in stays on your device; Sign out removes
it. Your files there are covered by Microsoft's own privacy statement. The app puts
only voices there, never meetings.

## Meeting sync (optional)

Under **Sync meetings** (the button above your meetings, or in **More** while there are none), sign
into your Google account and explicitly turn on meeting sync on each device. The app transfers recordings, meeting metadata and transcripts (including speaker
names and edits) to an app-created folder in your Drive using the same file-scoped permission.
It retains cloud revisions and preserves separate copies of conflicting edits. Syncing meetings
is optional even when the voice library already syncs. Turning it off stops future transfers
and keeps existing copies. To remove cloud copies, delete the Meeting Recorder Meetings folder
from Drive while meeting sync is off on all devices.

When a change from another device replaces a meeting, the version that was here stays on this device,
in the folder `.meeting-cloud-v1/previous-versions` inside your meetings folder: its transcript,
summary, notes, attached files and voice prints. Its recording stays there only when the meeting no
longer has the same one. The app never sends these earlier versions, and deleting the meeting does not
delete them. On a computer you can delete that folder yourself.

## Sharing

The app shares something only when you ask it to (Share, Export, Copy), and only with the app or
person you choose.

## Other people's voices

Voice prints are personal data, and in some places biometric data. Tell people when you record and
when you use voice recognition, and get their consent where the law requires it.

## Contact

Questions: open an issue at https://github.com/alexkohanim-cpu/meeting-recorder/issues.

Last updated: December 23, 2026.

### Optional desktop recap model

When configured and no Ollama model is chosen, **Write with the local model** passes transcript
text and speaker labels to the local executable you selected via standard input. Use only an executable
you trust. The app requests offline inference, does not send audio, and does not
fall back to a hosted service. Generated notes are part of the meeting metadata
and follow the same optional sync settings.

### Summaries by a model in Ollama (optional)

In **Summary settings**, on a computer, you can pick a language model you already have in Ollama.
This is off until you choose one. To offer it, the app asks Ollama on the same computer which models
it has when you open a summary or these settings; that request says nothing about your meetings.

With a model chosen, the app sends the transcript and the names it is sure of to Ollama on the same
computer (`127.0.0.1` or `::1`) and to no other address: when you ask for a summary and, if you turned
that on, after every transcript, for a meeting without one that you open, and after you corrected names
or words. It ignores an Ollama address on another computer. Before each request
it checks with Ollama that the model runs on this computer, and refuses one that Ollama would run in
its cloud. The app never sends audio to Ollama.

Ollama is a separate program with its own settings, and the app trusts what answers at that address.
The finished summary is saved with the meeting and follows the same meeting sync setting.
