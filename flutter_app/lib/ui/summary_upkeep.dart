import 'package:flutter/foundation.dart';

import '../engine/library.dart';
import '../engine/meeting_notes.dart';

MeetingNotes quickSummary((Meeting, MeetingNotesTemplate, MeetingNotes?) job) =>
    generateMeetingNotes(job.$1, template: job.$2, previous: job.$3);

/// Bring recent quick summaries that are missing, or that an earlier version of the app wrote, up to
/// date, so the list and the follow-ups are useful without opening every meeting. Hand edits stay.
/// One at a time, newest first, and only while [idle]. [meetings] is newest first. Returns how many
/// changed.
///
/// Two devices doing this write the same bytes, so meeting sync sees one version, not a conflict.
Future<int> refreshQuickSummaries(
  Iterable<Meeting> meetings, {
  required bool Function() idle,
  DateTime? now,
  Duration within = const Duration(days: 60),
}) async {
  final since = (now ?? DateTime.now()).subtract(within);
  var changed = 0;
  for (final meeting in meetings) {
    if (meeting.started.isBefore(since)) break;
    if (meeting.turns.isEmpty || meeting.working != null) continue;
    final notes = readMeetingNotes(meeting);
    if (notes != null && (notes.model != null || notes.revision >= quickSummaryRevision)) continue;
    if (!idle()) break;
    try {
      final written = await compute(quickSummary, (meeting, notes?.template ?? MeetingNotesTemplate.general, notes));
      if (!idle()) break;
      if (workingOn(meeting.folder) != null) continue;
      putMeetingNotes(meeting, written);
      changed++;
    } catch (error) {
      // Notes a newer version wrote, or a folder that cannot be written: leave that meeting alone.
      debugPrint('Summary left as it was: ${error.runtimeType}');
    }
  }
  return changed;
}
