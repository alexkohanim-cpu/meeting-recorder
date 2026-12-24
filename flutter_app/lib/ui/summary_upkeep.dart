import 'package:flutter/foundation.dart';

import '../engine/library.dart';
import '../engine/meeting_notes.dart';

typedef QuickSummaryJob = (Meeting, MeetingNotesTemplate, MeetingNotes?);

MeetingNotes quickSummary(QuickSummaryJob job) =>
    generateMeetingNotes(job.$1, template: job.$2, previous: job.$3);

/// Null for one that failed: the others still get theirs.
List<MeetingNotes?> _quickSummaries(List<QuickSummaryJob> jobs) => [
  for (final job in jobs)
    () {
      try {
        return quickSummary(job);
      } catch (_) {
        return null;
      }
    }(),
];

/// Starting an isolate and warming it up takes as long as a summary, so each one writes a few.
const _together = 5;

/// Bring recent quick summaries that are missing, or that an earlier version of the app wrote, up to
/// date, so the list and the follow-ups are useful without opening every meeting. Hand edits stay.
/// A few at a time, newest first, and only while [idle]. [meetings] is newest first. [onDone] gets each
/// one that needs no second look, also when it could not be saved. Returns how many changed.
///
/// Two devices doing this write the same bytes, so meeting sync sees one version, not a conflict.
Future<int> refreshQuickSummaries(
  Iterable<Meeting> meetings, {
  required bool Function() idle,
  DateTime? now,
  Duration within = const Duration(days: 60),
  void Function(Meeting)? onDone,
}) async {
  final since = (now ?? DateTime.now()).subtract(within);
  final left = meetings.iterator;
  var changed = 0;
  for (var more = true; more;) {
    final jobs = <QuickSummaryJob>[];
    while (jobs.length < _together && (more = left.moveNext())) {
      final meeting = left.current;
      if (meeting.working != null) continue;
      if (!idle()) return changed;
      final notes = meeting.started.isBefore(since) ? null : readMeetingNotes(meeting);
      if (meeting.started.isBefore(since) || !needsQuickSummary(meeting, notes)) {
        onDone?.call(meeting);
        continue;
      }
      jobs.add((meeting, notes?.template ?? MeetingNotesTemplate.general, notes));
    }
    if (jobs.isEmpty) break;
    final written = await compute(_quickSummaries, jobs)
        .catchError((_) => List<MeetingNotes?>.filled(jobs.length, null));
    for (final (i, (meeting, _, _)) in jobs.indexed) {
      if (i > 0) await Future<void>.delayed(Duration.zero); // a frame, or a click, comes before the next file
      if (!idle()) return changed;
      try {
        if (workingOn(meeting.folder) != null) continue;
        if (!needsQuickSummary(meeting, readMeetingNotes(meeting))) continue; // written meanwhile, on its own page
        if (written[i] case final notes?) {
          putMeetingNotes(meeting, notes, automatic: true);
          changed++;
        }
        onDone?.call(meeting);
      } catch (error) {
        onDone?.call(meeting);
        // Notes a newer version wrote, or a folder that cannot be written: leave that meeting alone.
        debugPrint('Summary left as it was: ${error.runtimeType}');
      }
    }
  }
  return changed;
}
