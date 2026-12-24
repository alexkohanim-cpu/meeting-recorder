// The summary as plain text, ready to paste into an e-mail, a chat or a document. Whoever gets it has
// neither the app nor the recording: no times to jump to, and what nobody confirmed says so.
import 'bookmarks.dart';
import 'dates.dart';
import 'library.dart';
import 'meeting_notes.dart';

/// What the summary screen shows. [done] holds the ids of finished follow-ups and [marks] the notes
/// typed while recording.
String exportMeetingNotes(
  Meeting meeting,
  MeetingNotes notes, {
  Set<String> done = const {},
  List<MeetingBookmark> marks = const [],
}) {
  final people = _who(meeting), length = lengthText(meeting.seconds);
  final lines = <String>[
    meeting.title,
    [
      '${longDate(meeting.started)}, ${hour12(meeting.started)}',
      if (length.isNotEmpty) length,
    ].join(' · '),
    if (people.isNotEmpty) 'People: ${people.join(', ')}',
  ];
  void section(String title, Iterable<String> entries) {
    if (entries.isNotEmpty) lines.addAll(['', title, ...entries]);
  }

  String entry(String text, [Iterable<String> facts = const []]) =>
      '- ${text.replaceAll(RegExp(r'\s+'), ' ').trim()}${facts.isEmpty ? '' : ' (${facts.join(', ')})'}';

  final overview = notes.overview?.trim() ?? '';
  if (overview.isNotEmpty) lines.addAll(['', overview]);

  final (kept, suggested) = sortFollowUps(notes, done);
  final owners = FollowUpPeople(meeting);
  String task(MeetingNoteExcerpt line) {
    final due = line.due, who = owners.whoHas(line), by = who == null ? owners.saidBy(line) : null;
    return entry(who == null ? line.text : '${who.label}: ${line.text}', [
      if (by != null && by.voice == null) 'said by ${by.name}',
      if (done.contains(line.id))
        'done'
      else if (due != null)
        'due ${longDate(due).substring(0, 3)}, ${shortDate(due, year: due.year != meeting.started.year)}',
    ]);
  }

  // "I'll write that down" needs a name. Words typed by hand or written by a model are not a quote.
  String said(MeetingNoteExcerpt line) {
    final quote = line.editedText == null && (notes.model == null || line.summary == null);
    return entry(line.text, [if (quote && people.contains(line.speaker)) line.speaker!]);
  }

  section('Follow-ups', kept.map(task));
  for (final kind in MeetingNoteKind.values) {
    if (kind != MeetingNoteKind.action) section(kind.label, notes.ofKind(kind).map(said));
  }
  section('Possible follow-ups (not confirmed)', suggested.map(task));
  section('Topics', [
    for (final topic in notes.topics)
      entry('${topic.title}${(topic.summary ?? '').isEmpty ? '' : ': ${topic.summary}'}'),
  ]);
  section('Notes', [
    if (notes.personalNotes.trim().isNotEmpty) notes.personalNotes.trim(),
    for (final mark in marks)
      if (mark.note.isNotEmpty) entry(mark.note),
  ]);
  lines.addAll(['', 'This summary was made automatically, so a line can be wrong.']);
  return '${lines.join('\n')}\n';
}

/// The follow-ups someone kept (open ones first, soonest due day first), then those only suggested.
/// On the screen [yours] come before what others have to do.
(List<MeetingNoteExcerpt>, List<MeetingNoteExcerpt>) sortFollowUps(
  MeetingNotes notes,
  Set<String> done, {
  bool Function(MeetingNoteExcerpt line)? yours,
}) {
  final all = notes.ofKind(MeetingNoteKind.action).toList();
  bool first(MeetingNoteExcerpt line) => yours?.call(line) ?? false;
  final kept = [
    for (final (i, line) in all.indexed)
      if (line.approved) (i, line),
  ];
  kept.sort((a, b) {
    final finished = (done.contains(a.$2.id) ? 1 : 0) - (done.contains(b.$2.id) ? 1 : 0);
    if (finished != 0) return finished;
    if (first(a.$2) != first(b.$2)) return first(a.$2) ? -1 : 1;
    final (dueA, dueB) = (a.$2.due, b.$2.due);
    if (dueA != dueB) {
      if (dueA == null) return 1;
      if (dueB == null) return -1;
      return dueA.compareTo(dueB);
    }
    return a.$1 - b.$1;
  });
  return (
    [for (final (_, line) in kept) line],
    [
      for (final own in [true, false])
        for (final line in all)
          if (!line.approved && first(line) == own) line,
    ],
  );
}

/// The people whose names are sure. "Speaker 3" would tell a reader nothing.
Set<String> _who(Meeting meeting) => {
  for (final spk in meeting.speakerOrder)
    if ((meeting.names['$spk'] ?? '').isNotEmpty &&
        (!meeting.guessed.containsKey('$spk') || meeting.automatic.contains('$spk')))
      meeting.names['$spk']!,
};
