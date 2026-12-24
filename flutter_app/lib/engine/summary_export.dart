// The summary as text, to paste into a message or a document.
import 'library.dart';
import 'meeting_notes.dart';

String exportMeetingNotes(Meeting meeting, MeetingNotes notes) {
  final lines = <String>['# ${meeting.title}', ''];
  if (notes.isStale(meeting)) {
    lines.addAll(['Transcript changed since these notes were generated.', '']);
  }
  final highlights = notes.highlights;
  void writeEntry(MeetingNoteExcerpt excerpt, {bool lead = false}) {
    final source = excerpt.hasSource
        ? [excerpt.start, ...excerpt.relatedStarts].map(clock).join(', ')
        : 'source changed';
    final label = lead ? '**${excerpt.kind.label}** · ' : '';
    lines.add('- $label[$source] ${excerpt.text}');
  }

  if (highlights.isNotEmpty) {
    lines.add('## At a glance');
    for (final entry in highlights) {
      writeEntry(entry, lead: true);
    }
    lines.add('');
  }
  for (final kind in MeetingNoteKind.values) {
    final entries = notes.excerpts
        .where(
          (excerpt) => excerpt.kind == kind && !highlights.contains(excerpt),
        )
        .toList();
    if (entries.isEmpty) continue;
    lines.add('## ${kind.label}');
    for (final excerpt in entries) {
      writeEntry(excerpt);
    }
    lines.add('');
  }
  if (notes.personalNotes.trim().isNotEmpty) {
    lines.addAll(['## My notes', notes.personalNotes.trim(), '']);
  }
  return lines.join('\n');
}
