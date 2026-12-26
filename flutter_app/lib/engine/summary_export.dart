// The summary as plain text, ready to paste into an e-mail, a chat or a document. Whoever gets it has
// neither the app nor the recording: what happened in sentences first, then who does what. No times to
// jump to, no sentences picked out of the talk, and what nobody confirmed says so.
import 'bookmarks.dart';
import 'dates.dart';
import 'library.dart';
import 'meeting_notes.dart';

/// What happened and who does what. [done] holds the ids of finished follow-ups and [marks] the notes
/// typed while recording. With [everything] also each list of the summary screen, in the order it has there.
String exportMeetingNotes(
  Meeting meeting,
  MeetingNotes notes, {
  Set<String> done = const {},
  List<MeetingBookmark> marks = const [],
  bool everything = false,
}) {
  final people = _who(meeting), length = lengthText(meeting.seconds);
  final account = notes.overview?.trim() ?? '';
  final lines = <String>[
    meeting.title,
    [
      '${longDate(meeting.started)}, ${hour12(meeting.started)}',
      if (length.isNotEmpty) length,
    ].join(' · '),
    if (people.isNotEmpty && (everything || account.isEmpty)) 'People: ${people.join(', ')}',
  ];
  void section(String title, Iterable<String> entries) {
    if (entries.isNotEmpty) lines.addAll(['', title, ...entries]);
  }

  String entry(String text, [Iterable<String> facts = const []]) =>
      '- ${text.replaceAll(RegExp(r'\s+'), ' ').trim()}${facts.isEmpty ? '' : ' (${facts.join(', ')})'}';

  final opening = account.isEmpty ? openingText(meeting, notes) : account;
  if (opening.isNotEmpty) lines.addAll(['', opening]);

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
  // The account already says what was decided and what is open. A key point the app picked by itself is
  // a sentence out of the middle of a talk: on paper nobody can tell what it was about.
  for (final kind in MeetingNoteKind.values) {
    if (kind == MeetingNoteKind.action) continue;
    final own = notes.ofKind(kind).where((line) => line.touched);
    final all = everything || account.isEmpty && kind != MeetingNoteKind.overview;
    section(notes.heading(kind), (all ? notes.ofKind(kind) : own).map(said));
  }
  section(
    kept.isEmpty ? 'Follow-ups (not confirmed)' : 'Possible follow-ups (not confirmed)',
    suggested.map(task),
  );
  if (everything) {
    section('Topics', [
      for (final topic in notes.topics)
        entry('${topic.title}${(topic.summary ?? '').isEmpty ? '' : ': ${topic.summary}'}'),
    ]);
  }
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

/// What the app can say by itself in plain sentences, where no language model wrote an account: who
/// talked, for how long and what about. Made when it is shown, so it always has today's names.
String openingText(Meeting meeting, MeetingNotes notes) {
  final talk = meeting.talk;
  final voices = [for (final spk in meeting.speakerOrder) if (!meeting.isBrief(spk, talk)) spk];
  if (voices.isEmpty) return '';
  final sure = _who(meeting);
  final time = <String, double>{};
  var all = 0.0, unnamed = 0;
  final counted = <String>{};
  for (final spk in voices) {
    final seconds = talk[spk] ?? 0, name = meeting.names['$spk'];
    all += seconds;
    if (name != null && sure.contains(name)) {
      time.update(name, (s) => s + seconds, ifAbsent: () => seconds);
      counted.add(name);
    } else {
      unnamed++;
    }
  }
  final names = time.keys.toList()..sort((a, b) => time[b]!.compareTo(time[a]!));
  final many = names.length + unnamed, length = _inWords(meeting.seconds ?? 0);
  final shown = names.length > 6 ? names.sublist(0, 5) : names;
  final others = many - shown.length;
  final who = shown.isEmpty
      ? (many == 1 ? 'One person' : '$many people')
      : _and([...shown, if (others > 0) '$others ${others == 1 ? 'other' : 'others'}']);
  final lasting = length.isEmpty ? '' : ' for $length';
  final first = switch (many) {
    1 => '$who spoke$lasting.',
    2 => '$who talked$lasting.',
    _ => '$who met$lasting.',
  };
  final lead = names.isEmpty || many < 3 ? 0.0 : time[names.first]! / all;
  final topics = [for (final topic in notes.topics.take(6)) _inside(topic.title)];
  if (topics.isEmpty) {
    topics.addAll([for (final part in (notes.suggestedTitle ?? '').split(' · ')) if (part.trim().isNotEmpty) _inside(part.trim())]);
  }
  return [
    first,
    if (lead >= .6) '${names.first} did most of the talking.',
    if (topics.isNotEmpty) '${many == 1 ? 'It was' : 'They talked'} about ${_and(topics)}.',
  ].join(' ');
}

/// "1 hour 5 minutes", and "37 seconds" for a short one.
String _inWords(double seconds) {
  final minutes = (seconds / 60).round();
  if (seconds.round() < 1) return '';
  String some(int n, String what) => '$n $what${n == 1 ? '' : 's'}';
  if (seconds.round() < 60) return some(seconds.round(), 'second');
  return [if (minutes >= 60) some(minutes ~/ 60, 'hour'), if (minutes % 60 > 0) some(minutes % 60, 'minute')].join(' ');
}

String _and(List<String> parts) =>
    parts.length < 2 ? parts.join() : '${parts.sublist(0, parts.length - 1).join(', ')} and ${parts.last}';

/// A heading in the middle of a sentence: "Boot devices" becomes "boot devices", "TCP port" stays.
String _inside(String title) =>
    title.length > 1 && title[1] == title[1].toLowerCase() && !RegExp(r'^\S*[A-Z0-9]\S*\b.* [A-Z]').hasMatch(title.substring(1))
    ? title[0].toLowerCase() + title.substring(1)
    : title;
