// The quick summary written when a transcript is ready.
import 'dart:io';
import 'dart:isolate';
import 'library.dart';
import 'meeting_notes.dart';

/// Write the quick summary of the meeting in [folder], keeping every hand edit, also ones made while
/// it was being written. A summary that still fits the transcript is left alone when a language model
/// wrote it. False when there was nothing to write.
Future<bool> writeQuickSummary(String folder) async {
  final meeting = readMeeting(Directory(folder));
  if (meeting == null || meeting.turns.isEmpty) return false;
  final before = readMeetingNotes(meeting);
  if (before?.model != null && !before!.isStale(meeting)) return false;
  final template = before?.template ?? MeetingNotesTemplate.general;
  final draft = await Isolate.run(() => generateMeetingNotes(meeting, template: template, previous: before));
  for (var tries = 3;; tries--) {
    final now = readMeeting(Directory(folder));
    if (now == null || now.working != null || draft.isStale(now)) return false;
    final latest = readMeetingNotes(now);
    try {
      saveMeetingNotes(now, keepEdits(draft, latest, now), checkPrevious: true, previous: latest);
      return true;
    } on RecapChanged {
      if (tries == 1) rethrow; // someone keeps typing: what they wrote stays
    }
  }
}
