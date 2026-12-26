import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'calendar_match.dart';
import 'dates.dart';
import 'library.dart';
import 'meeting_metadata.dart';
import 'meeting_notes.dart';

const _historyKey = 'recorderHistory';

class MeetingHistory {
  const MeetingHistory({
    this.series = '',
    this.completed = const {},
    this.carryovers = const [],
    this.doneOn = const {},
  });

  final String series;
  final Set<String> completed;

  /// The day a line was ticked. Older versions do not write it.
  final Map<String, DateTime> doneOn;

  /// Follow-ups of other meetings that an earlier version of the app linked to this one.
  final List<FollowUpSource> carryovers;

  bool includes(FollowUp item, Iterable<FollowUp> available) =>
      carryovers.any((reference) {
        final source = item.source;
        if (reference.sameFolderAction(source)) return true;
        // A cloud copy can land under a different folder name. Match a relocated copy only
        // if the original folder is absent and the capture time and action identify one copy.
        return reference.sameAction(source) &&
            !available.any((other) => reference.sameFolderAction(other.source)) &&
            available.where((other) => reference.sameAction(other.source)).length ==
                1;
      });
}

class FollowUpSource {
  const FollowUpSource(this.folder, this.started, this.actionId);

  final String folder;
  final DateTime started;
  final String actionId;

  bool sameFolderAction(FollowUpSource other) =>
      folder == other.folder && actionId == other.actionId;

  bool sameAction(FollowUpSource other) =>
      started.isAtSameMomentAs(other.started) && actionId == other.actionId;

  static FollowUpSource? fromJson(Object? value) {
    if (value is! Map ||
        value['folder'] is! String ||
        value['started'] is! String ||
        value['action'] is! String) {
      return null;
    }
    final started = DateTime.tryParse(value['started'] as String);
    if (started == null) return null;
    return FollowUpSource(
      value['folder'] as String,
      started,
      value['action'] as String,
    );
  }
}

/// A line from a meeting's summary about something to do.
class FollowUp {
  /// [people] saves looking at the meeting again for every line of it.
  factory FollowUp(
    Meeting meeting,
    MeetingNoteExcerpt line, {
    bool done = false,
    DateTime? doneOn,
    FollowUpPeople? people,
  }) {
    people ??= FollowUpPeople(meeting);
    final who = people.whoHas(line);
    return FollowUp._(meeting, line, who, who == null ? people.saidBy(line) : null, done, doneOn);
  }
  const FollowUp._(this.meeting, this.line, this.who, this.saidBy, this.done, this.doneOn);

  final Meeting meeting;
  final MeetingNoteExcerpt line;

  /// Who has to do it, by the names of now. Null when nobody can tell; [saidBy] then says who said it.
  final FollowUpPerson? who, saidBy;
  final bool done;

  /// The day it was ticked, when that is known.
  final DateTime? doneOn;

  /// Found by the app: nobody has kept, changed or ticked it yet.
  bool get suggested => !done && !line.approved;
  bool get open => !done && line.approved;

  FollowUpSource get source =>
      FollowUpSource(meeting.id, meeting.started, line.id);
}

MeetingHistory readMeetingHistory(Meeting meeting) =>
    _history(readMeetingMetadata(meeting.folder));

MeetingHistory _history(Map<String, dynamic> metadata) {
  final data = metadata[_historyKey];
  if (data is! Map || data['version'] != 1) return const MeetingHistory();
  final doneOn = data['doneOn'];
  return MeetingHistory(
    series: data['series'] is String ? (data['series'] as String).trim() : '',
    completed:
        (data['completed'] is List ? data['completed'] as List : const [])
            .whereType<String>()
            .toSet(),
    carryovers: [
      for (final entry
          in data['carryovers'] is List ? data['carryovers'] as List : const [])
        if (FollowUpSource.fromJson(entry) case final FollowUpSource source)
          source,
    ],
    doneOn: {
      if (doneOn is Map)
        for (final entry in doneOn.entries)
          if (entry.value is String)
            if (parseDay(entry.value as String) case final DateTime day)
              '${entry.key}': day,
    },
  );
}

void setMeetingSeries(Meeting meeting, String series) =>
    _editHistory(meeting, (data) {
      final name = series.trim();
      name.isEmpty ? data.remove('series') : data['series'] = name;
    });

/// Check off or reopen a follow-up. Checking off one the app only suggested keeps it.
void setActionDone(Meeting meeting, String id, bool done) {
  if (meetingBusy(meeting) case final busy?) throw StateError(busy);
  if (done) {
    updateMeetingNote(
      meeting,
      id,
      (entry) => entry.removed ? throw StateError(_changed) : FollowUpPeople(meeting).kept(entry),
    );
  }
  _editHistory(meeting, (data) {
    final ids = {...?data['completed'] as List?};
    final days = {...?data['doneOn'] as Map?};
    if (done ? ids.add(id) : ids.remove(id)) {
      days.remove(id);
      if (done) days[id] = isoDay(DateTime.now());
    }
    ids.isEmpty ? data.remove('completed') : data['completed'] = ids.toList();
    days.isEmpty ? data.remove('doneOn') : data['doneOn'] = days;
  });
}

const _changed = 'This follow-up changed. Open the list again to see it.';

/// Put [next] in place of the line as it was [seen]. Throws a StateError when it changed since.
void replaceFollowUp(Meeting meeting, MeetingNoteExcerpt seen, MeetingNoteExcerpt next) {
  if (meetingBusy(meeting) case final busy?) throw StateError(busy);
  updateMeetingNote(
    meeting,
    seen.id,
    (now) => jsonEncode(now.toJson()) == jsonEncode(seen.toJson())
        ? next
        : throw StateError(_changed),
  );
}

/// Why this meeting's follow-ups cannot be changed now; null when they can.
String? meetingBusy(Meeting meeting) =>
    // The marker of this app's own work is not reported by workingOn, but it counts here.
    workingOn(meeting.folder) != null ||
        File(p.join(meeting.folder, workingFile)).existsSync()
    ? 'This meeting is being transcribed. Try again when it finishes.'
    : readMeetingMetadata(meeting.folder)['finished'] == false
    ? 'This meeting is still being recorded. Try again when it ends.'
    : null;

/// Change the history in one locked step. Whatever a newer version stored next to it stays.
void _editHistory(Meeting meeting, void Function(Map<String, dynamic> data) change) {
  if (meetingBusy(meeting) case final busy?) throw StateError(busy);
  editMeetingMetadata(meeting.folder, (metadata, save) {
    final existing = metadata[_historyKey];
    if (existing != null && (existing is! Map || existing['version'] != 1)) {
      throw StateError('A newer version of the app wrote this. Update the app to change it.');
    }
    // Keep this metadata inside a file version 1 device sync already recognizes.
    final data = {'version': 1, ...?existing as Map?}.cast<String, dynamic>();
    change(data);
    metadata[_historyKey] = data;
    save();
  });
}

String _seriesKey(String value) =>
    value.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ');

/// Two meetings belong together when they have the same [key]. [label] is the name to show.
typedef MeetingSeries = ({String? key, String? label});

/// The name someone gave the series comes before the one from the calendar.
MeetingSeries readMeetingSeries(Meeting meeting) {
  final metadata = readMeetingMetadata(meeting.folder);
  final manual = _history(metadata).series;
  if (manual.isNotEmpty) return (key: 'manual:${_seriesKey(manual)}', label: manual);
  final calendar = calendarLinkIn(metadata);
  final key = calendar?.seriesKey;
  return (key: key == null ? null : 'calendar:$key', label: calendar?.seriesLabel);
}

String? meetingSeriesLabel(Meeting meeting) => readMeetingSeries(meeting).label;

/// [known] by folder, as the list read it off the UI thread; the file of any other meeting is read here.
List<Meeting> previousSeriesMeetings(
  Meeting current,
  Iterable<Meeting> meetings, {
  Map<String, MeetingSeries> known = const {},
}) {
  final target = readMeetingSeries(current).key;
  if (target == null) return [];
  return meetings
      .where(
        (meeting) =>
            meeting.folder != current.folder &&
            meeting.started.isBefore(current.started) &&
            (known[meeting.folder] ?? readMeetingSeries(meeting)).key == target,
      )
      .toList()
    ..sort((left, right) => right.started.compareTo(left.started));
}

/// The series names in use, for picking one instead of typing it again.
List<String> meetingSeriesNames(
  Iterable<Meeting> meetings, {
  Map<String, MeetingSeries> known = const {},
}) {
  final names = <String, String>{};
  for (final meeting in meetings) {
    final label = (known[meeting.folder] ?? readMeetingSeries(meeting)).label?.trim() ?? '';
    if (label.isNotEmpty) names.putIfAbsent(_seriesKey(label), () => label);
  }
  return names.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// One meeting's follow-ups in the order of the summary, without the removed ones.
List<FollowUp> readFollowUps(Meeting meeting, [FollowUpPeople? people]) {
  // One read of the file for both: a list over all meetings asks this of every one of them.
  final metadata = readMeetingMetadata(meeting.folder);
  final history = _history(metadata);
  people ??= FollowUpPeople(meeting);
  return [
    for (final line
        in _notes(metadata)?.named(meeting).ofKind(MeetingNoteKind.action) ??
            const <MeetingNoteExcerpt>[])
      FollowUp(
        meeting,
        line,
        done: history.completed.contains(line.id),
        doneOn: history.doneOn[line.id],
        people: people,
      ),
  ];
}

MeetingNotes? _notes(Map<String, dynamic> metadata) {
  try {
    return notesIn(metadata);
  } catch (_) {
    return null; // none yet, or a format this version cannot read
  }
}

/// How many open follow-ups are [yours], how many nobody has yet (they can be yours as well), and how
/// many somebody else has.
typedef FollowUpCount = ({int yours, int unnamed, int others});

/// [open]: who has each of them. [you]: the name of the person using this device.
FollowUpCount countFollowUps(Iterable<FollowUpPerson?> open, String you) {
  var yours = 0, unnamed = 0, others = 0;
  for (final who in open) {
    if (who == null || who.mayBeYou(you)) {
      unnamed++;
    } else if (who.isSame(you)) {
      yours++;
    } else {
      others++;
    }
  }
  return (yours: yours, unnamed: unnamed, others: others);
}

enum FollowUpGroup {
  overdue('Overdue'),
  thisWeek('This week'),
  later('Later'),
  noDate('No date'),
  unnamed('No name yet'),
  suggested('Suggested'),
  done('Done');

  const FollowUpGroup(this.label);
  final String label;
}

/// How long a suggestion nobody kept, and a finished follow-up, stay on the list.
const followUpDays = 30;

/// Making a local date asks the system for the time zone, on Linux with a look at the disk. For the
/// lines of a whole library that took longer than a frame, so the days are worked out once per [today].
({DateTime today, DateTime start, DateTime oldest, DateTime monday})? _days;

/// The group [item] is listed under, or null when it is too old to list. The week ends on Sunday.
FollowUpGroup? followUpGroup(FollowUp item, DateTime today) {
  var days = _days;
  if (days == null || days.today != today) {
    final start = DateTime(today.year, today.month, today.day);
    days = _days = (
      today: today,
      start: start,
      oldest: DateTime(start.year, start.month, start.day - followUpDays),
      monday: DateTime(start.year, start.month, start.day + 8 - start.weekday),
    );
  }
  if (item.done || item.suggested) {
    final since = item.done
        ? item.doneOn ?? item.meeting.started
        : item.meeting.started;
    if (since.isBefore(days.oldest)) return null;
    return item.done ? FollowUpGroup.done : FollowUpGroup.suggested;
  }
  final due = item.line.due;
  if (due == null) return FollowUpGroup.noDate;
  if (due.isBefore(days.start)) return FollowUpGroup.overdue;
  return due.isBefore(days.monday) ? FollowUpGroup.thisWeek : FollowUpGroup.later;
}

/// [items] by group, in the order to work through them. [owner] and [text] narrow the list; with
/// [unnamed], open ones nobody has yet stay on it, in a group of their own.
Map<FollowUpGroup, List<FollowUp>> groupFollowUps(
  Iterable<FollowUp> items,
  DateTime today, {
  String? owner,
  bool unnamed = false,
  String text = '',
}) {
  final words = text.toLowerCase().split(RegExp(r'\s+'))..remove('');
  final groups = {
    for (final group in FollowUpGroup.values) group: <FollowUp>[],
  };
  for (final item in items) {
    final aside = unnamed && item.open && (item.who?.mayBeYou(owner) ?? true);
    if (owner != null && !aside && !(item.who?.isSame(owner) ?? false)) continue;
    if (words.isNotEmpty) {
      final all = '${item.line.text} ${item.who?.name ?? ''} ${item.meeting.title}'
          .toLowerCase();
      if (!words.every(all.contains)) continue;
    }
    groups[aside ? FollowUpGroup.unnamed : followUpGroup(item, today)]?.add(item);
  }
  int newest(FollowUp a, FollowUp b) {
    final byMeeting = b.meeting.started.compareTo(a.meeting.started);
    if (byMeeting != 0) return byMeeting;
    // Conflict copies start at the same time: keep each copy's lines together.
    final byFolder = a.meeting.folder.compareTo(b.meeting.folder);
    return byFolder == 0 ? a.line.start.compareTo(b.line.start) : byFolder;
  }

  final someday = DateTime.utc(9999);
  for (final MapEntry(key: group, value: list) in groups.entries) {
    DateTime finished(FollowUp item) => item.doneOn ?? item.meeting.started;
    list.sort((a, b) {
      final first = switch (group) {
        FollowUpGroup.done => finished(b).compareTo(finished(a)),
        FollowUpGroup.suggested => 0,
        // Of the ones nobody has yet, those with a due day come first.
        _ => (a.line.due ?? someday).compareTo(b.line.due ?? someday),
      };
      return first == 0 ? newest(a, b) : first;
    });
  }
  return groups;
}

/// Everyone who has a follow-up in [items], by name. "Speaker 3" is someone else in every meeting.
List<String> followUpOwners(Iterable<FollowUp> items) {
  final names = <String, String>{};
  final alone = <String, List<FollowUpPerson>>{}; // only a first name
  for (final item in items) {
    final who = item.who;
    if (who == null || !who.named) continue;
    final key = nameKey(who.name);
    // Of "sam park" and "Sam Park" show the one with capitals, which sorts first.
    names.update(
      key,
      (other) => who.name.compareTo(other) < 0 ? who.name : other,
      ifAbsent: () => who.name,
    );
    if (!key.contains(' ')) (alone[key] ??= []).add(who);
  }
  // "Sam" is not one more person when it can only be Sam Park.
  final full = [
    for (final MapEntry(:key, :value) in names.entries)
      if (key.contains(' ')) value,
  ];
  for (final MapEntry(:key, value: people) in alone.entries) {
    if (people.every((who) => full.where(who.isSame).length == 1)) names.remove(key);
  }
  return names.values.toList()
    ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
}

/// The list to paste in an e-mail: each person's follow-ups with the day they are due.
/// Days are dates, not "tomorrow": the reader may open it later.
String followUpsText(Iterable<FollowUp> items, DateTime today) {
  final start = DateTime(today.year, today.month, today.day);
  String line(FollowUp item) {
    final due = item.line.due, by = item.saidBy;
    final facts = [
      if (by != null && by.voice == null) 'said by ${by.name}',
      if (due != null)
        '${due.isBefore(start) ? 'was due' : 'due'} ${longDate(due).substring(0, 3)}, ${shortDate(due, year: due.year != today.year)}',
    ];
    final text = item.line.text.replaceAll(RegExp(r'\s+'), ' ').trim();
    return '- $text${facts.isEmpty ? '' : ' (${facts.join(', ')})'}';
  }

  final names = followUpOwners(items);
  String title(FollowUp item, FollowUpPerson who) {
    // "Speaker 3" alone would be someone else in the next meeting.
    if (!who.named) return '${who.name} in ${item.meeting.title}, ${shortDate(item.meeting.started)}';
    final same = names.where((name) => nameKey(name) == nameKey(who.name));
    final name = same.firstOrNull ?? names.firstWhere(who.isSame);
    return who.guess ? '$name?' : name;
  }

  final sections = {
    for (final name in names) ...{name: <FollowUp>[], '$name?': <FollowUp>[]},
  };
  final unowned = <FollowUp>[];
  for (final item in items) {
    final who = item.who;
    (who == null ? unowned : sections[title(item, who)] ??= []).add(item);
  }
  return [
    'Follow-ups',
    for (final MapEntry(key: name, value: own) in [...sections.entries, MapEntry('No owner', unowned)])
      if (own.isNotEmpty) '$name\n${own.map(line).join('\n')}',
  ].join('\n\n');
}

class TranscriptReference {
  const TranscriptReference(this.meeting, this.start, this.speaker, this.quote);

  final Meeting meeting;
  final double start;
  final String speaker;
  final String quote;
}

final _word = RegExp(r'[\p{L}\p{N}]+', unicode: true);
const _questionWords = {
  'a',
  'an',
  'and',
  'are',
  'about',
  'at',
  'be',
  'could',
  'did',
  'do',
  'does',
  'for',
  'from',
  'had',
  'has',
  'have',
  'how',
  'i',
  'in',
  'is',
  'it',
  'me',
  'of',
  'on',
  'or',
  'our',
  'said',
  'say',
  'show',
  'that',
  'the',
  'this',
  'to',
  'was',
  'we',
  'were',
  'what',
  'when',
  'where',
  'which',
  'who',
  'will',
  'with',
  'would',
  'you',
};

Set<String> _terms(String text) => {
  for (final word in _word.allMatches(text.toLowerCase()))
    if (!_questionWords.contains(word[0])) word[0]!,
};

/// Return transcript evidence in relevance order. Each quote is an original turn and lands
/// at the turn's actual audio offset. No result infers a date, speaker identity, or decision.
List<TranscriptReference> findTranscriptReferences(
  Iterable<Meeting> meetings,
  String question, {
  int limit = 25,
}) {
  final requested = _terms(question);
  if (requested.isEmpty || limit <= 0) return [];
  final hits = <(TranscriptReference, int)>[];
  for (final meeting in meetings) {
    for (final turn in meeting.turns) {
      final quote = turn['text'];
      final start = turn['start'];
      final speaker = turn['spk'];
      if (quote is! String ||
          start is! num ||
          !start.isFinite ||
          start < 0 ||
          speaker is! num) {
        continue;
      }
      // Prefer evidence with several matching terms over passages containing just one.
      final speakerId = speaker.toInt();
      final name = meeting.nameOf(speakerId);
      final confirmedName = meeting.guessed.containsKey('$speakerId')
          ? null
          : meeting.names['$speakerId'];
      final words = _terms(quote);
      final matched = words.intersection(requested).length;
      final nameMatch = confirmedName == null
          ? <String>{}
          : (_terms(confirmedName).intersection(requested)..removeAll(words));
      final score = matched * 2 + nameMatch.length;
      if (score == 0) continue;
      final label = meeting.guessed.containsKey('$speakerId')
          ? '$name (unconfirmed)'
          : name;
      hits.add((
        TranscriptReference(meeting, start.toDouble(), label, quote),
        score,
      ));
    }
  }
  hits.sort((left, right) {
    final relevance = right.$2.compareTo(left.$2);
    if (relevance != 0) return relevance;
    final date = right.$1.meeting.started.compareTo(left.$1.meeting.started);
    return date == 0 ? left.$1.start.compareTo(right.$1.start) : date;
  });
  return hits.take(limit).map((entry) => entry.$1).toList();
}
