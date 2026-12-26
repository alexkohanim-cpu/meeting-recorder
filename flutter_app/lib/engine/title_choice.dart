// Which calendar event, regular meeting or kind of class a recording was. An event at the same time is
// not enough: people record something else during it. Its people or its subject have to be heard too.
import 'dart:io';
import 'dart:isolate';
import 'dart:math';

import 'bookmarks.dart';
import 'calendar_match.dart';
import 'library.dart';
import 'meeting_metadata.dart';
import 'meeting_notes.dart' show nameKey, readMeetingNotes, refreshSuggestedTitle;
import 'title_hint.dart';

/// A meeting that comes back every week, by the name somebody gave it.
class RegularMeeting {
  const RegularMeeting(this.name, this.weekday, this.minutes);

  final String name;

  /// 1 is Monday (DateTime.monday).
  final int weekday;

  /// When it starts, in minutes after midnight.
  final int minutes;

  Map<String, Object?> toJson() => {'name': name, 'weekday': weekday, 'minutes': minutes};

  static RegularMeeting? fromJson(Object? json) {
    if (json is! Map || json['name'] is! String || (json['name'] as String).trim().isEmpty) return null;
    final day = json['weekday'], minutes = json['minutes'];
    if (day is! int || day < 1 || day > 7 || minutes is! int || minutes < 0 || minutes >= 24 * 60) return null;
    return RegularMeeting((json['name'] as String).trim(), day, minutes);
  }

  bool fits(DateTime started) {
    final local = started.toLocal(), late = local.hour * 60 + local.minute - minutes;
    return local.weekday == weekday && late >= -20 && late <= 40;
  }
}

const _lectureMark = 'Lecture starts';
const _shortest = 180.0; // under three minutes it is a test or a note

// Words of an event's title that many recordings share.
final _common = {
  for (final word in 'about agenda all and assessment brief briefing call canceled cancelled catch chat check class classes cohort '
          'conversation convo daily data day department discuss discussion event first follow for from group hour information kickoff '
          'lab lecture lesson meet meeting meetings month monthly morning new next notes office online part people plan planning practice '
          'prep preparation process program programs project projects question questions quick reminder review room school second session '
          'staff standup start student students sync system systems talk teacher teachers team test the time today topic training '
          'update updates virtual walkthrough week weekly with work workshop zoom teams continued unit module chapter'
      .split(' '))
    _stem(word),
};

String _stem(String word) {
  final cut = word.toLowerCase().replaceFirst(RegExp(r"(?:'s|ing|ers?|ed|es|s|e)$"), '');
  return cut.length >= 3 ? cut : word.toLowerCase();
}

final _word = RegExp(r"[A-Za-z][A-Za-z0-9'+-]*");

/// The words that say what an event is about.
Set<String> _subjectOf(String title) => {
  for (final match in _word.allMatches(title))
    if ((match[0]!.length >= 3 || match[0]!.length == 2 && match[0] == match[0]!.toUpperCase() && match[0] != 'IT') &&
        !_common.contains(_stem(match[0]!)))
      _stem(match[0]!),
};

final _cancelled = RegExp(r'^\s*(?:canceled|cancelled)\b', caseSensitive: false);

/// How long the recording and the event have in common, when that is enough to be the same meeting.
Duration? _shared(CalendarMatchCandidate event, DateTime start, DateTime end) {
  final from = event.start.isAfter(start) ? event.start : start, to = event.end.isBefore(end) ? event.end : end;
  final shared = to.difference(from);
  if (shared <= Duration.zero) return null;
  final half = min(end.difference(start).inSeconds, event.end.difference(event.start).inSeconds) / 2;
  return shared.inMinutes >= 10 || shared.inSeconds >= half ? shared : null;
}

class _Heard {
  _Heard(this.meeting, String? you) : self = you == null ? null : nameKey(you) {
    for (final turn in meeting.turns) {
      for (final match in _word.allMatches('${turn['text']}')) {
        said.update(_stem(match[0]!), (n) => n + 1, ifAbsent: () => 1);
      }
    }
    for (final spk in meeting.speakerOrder) {
      final name = meeting.sureName(spk);
      if (name != null && nameKey(name) != self) others.add(name);
    }
  }

  final Meeting meeting;
  final String? self;
  final said = <String, int>{};

  /// The people whose names are sure, without the person using the app: they are in all of their events.
  final others = <String>{};

  static List<String> _parts(String name) =>
      nameKey(name.contains(',') ? name.split(',').reversed.join(' ') : name).split(' ').where((w) => w.length > 1).toList();

  static bool _same(String a, String b) {
    final x = _parts(a), y = _parts(b);
    if (x.isEmpty || y.isEmpty || x.first != y.first) return false;
    return x.length == 1 || y.length == 1 || x.last == y.last;
  }

  int subject(CalendarMatchCandidate event) {
    final words = _subjectOf(event.title), heard = words.where((w) => (said[w] ?? 0) >= 2).length;
    return heard >= 2 && heard * 2 >= words.length ? heard : 0;
  }

  /// How sure it is that this recording is [event]; 0 when nothing but the time says so.
  int evidence(CalendarMatchCandidate event) {
    final invited = [for (final name in event.people) if (nameKey(name) != self) name];
    final came = others.where((name) => invited.any((p) => _same(name, p))).length;
    final inTitle = others.where((name) {
      final first = _parts(name).firstOrNull;
      return first != null && first.length > 2 && _word.allMatches(event.title).any((w) => w[0]![0] == w[0]![0].toUpperCase() && w[0]!.toLowerCase() == first);
    }).length;
    final subject = this.subject(event);
    // Someone else was there and nobody who was invited: another conversation at that time.
    if (inTitle == 0 && came == 0 && others.isNotEmpty && invited.length >= (self == null ? 2 : 1)) return 0;
    // Without knowing who uses the app, one person in common is perhaps only them.
    final enough = self == null ? came >= 2 : came >= 2 || came * 2 >= others.length;
    // An event for everybody has the people of every conversation.
    final everybody = invited.length > 8 && came < 4;
    final people = came > 0 && enough && !everybody ? came : 0;
    final named = inTitle > 0 && (self != null || others.length > 1 || inTitle > 1) ? inTitle * 2 : 0;
    // Who was invited and came says more than words, which a note about the same call has too.
    return people * 6 + named + min(subject, 3);
  }
}

/// An event's name as a title: without "RE:", dates and what does not fit.
String eventTitle(CalendarMatchCandidate event, [Set<String> heard = const {}]) {
  var title = event.title
      .replaceFirst(RegExp(r'^(?:(?:re|fwd?|aw):\s*)+', caseSensitive: false), '')
      .replaceFirst(RegExp(r'[\s·|,-]*\b\d{1,2}/\d{1,2}(?:/\d{2,4})?\s*$'), '')
      .trim();
  final parts = title.split(RegExp(r'\s+\|\s+'));
  if (parts.length > 1 && title.length > 70) {
    double worth(String part) {
      final words = _subjectOf(part), hits = words.where(heard.contains).length;
      return hits * hits / max(1, words.length);
    }

    parts.sort((a, b) => worth(b).compareTo(worth(a)));
    title = parts.first;
  } else {
    title = parts.join(' · ');
  }
  if (title.length <= 90) return title;
  final cut = title.substring(0, 90), space = cut.lastIndexOf(' ');
  return '${cut.substring(0, space > 40 ? space : 90)}…';
}

final _briefTitle = RegExp(r'\bmorning brief(?:ing)?\b', caseSensitive: false);
final _lectureTitle = RegExp(r'\b(?:lecture|lesson)\b', caseSensitive: false);
final _dot = RegExp(r'\s+[·|:–—-]\s+|:\s+');

/// "IT Lecture · Cards" is the kind "IT Lecture" and the subject "Cards".
(String kind, String? topic) _split(String title) {
  final at = _dot.firstMatch(title);
  if (at == null) return (title, null);
  final rest = title.substring(at.end).trim();
  return (title.substring(0, at.start).trim(), rest.isEmpty || RegExp(r'^week \d+$', caseSensitive: false).hasMatch(rest) ? null : rest);
}

final _briefSaid = RegExp(
  r"\b(?:quick|short|start(?:ing)?|do(?:ing)?|begin|this|today's|our|with|for (?:the|our|today's))\s+(?:(?:the|our|today's|with|quick|short|this)\s+){0,3}morning brief(?:ing)?\b",
  caseSensitive: false,
);
final _moveSaid = RegExp(
  r"\b(?:jump|hop|get|dive|move|step|start|begin|go)(?:ing)?\s+(?:(?:right|straight|back|on|over|into|in|to|with|the|our|this|that|today's)\s+){0,4}(?:lecture|lesson)\b",
  caseSensitive: false,
);
final _notYet = RegExp(
  r"\b(?:later|after(?:wards?)?|before|until|then|tomorrow|yesterday|missed|last|when|if you (?:miss|were)|a (?:little |tiny )?(?:bit|while|minute|moment|second)|\d+ minutes|(?:at|from) \d+|at (?:nine|ten|eleven|one|two))\b",
  caseSensitive: false,
);
final _rightNow = RegExp(r'\b(?:right now|now|immediately|ready to|right away)\b', caseSensitive: false);

/// When a morning brief was announced, and when the class clearly moved on into the lecture.
({double? brief, double? lecture}) _announced(Meeting meeting) {
  List<List<Map<String, dynamic>>>? words;
  double at(int i, int offset) {
    final turn = meeting.turns[i], text = turn['text'] as String, start = (turn['start'] as num).toDouble();
    words ??= meeting.passageWords();
    final n = ' '.allMatches(text.substring(0, offset)).length;
    if (i < words!.length && n < words![i].length && words![i][n]['t'] is num) return (words![i][n]['t'] as num).toDouble();
    return start + ((turn['end'] as num? ?? start) - start) * offset / max(1, text.length);
  }

  final length = meeting.seconds ?? 0;
  double? brief, lecture;
  for (final (i, turn) in meeting.turns.indexed) {
    final start = turn['start'], raw = turn['text'];
    if (start is! num || raw is! String || start > 50 * 60) continue;
    final text = raw.replaceAll('’', "'");
    if (brief == null) {
      for (final said in _briefSaid.allMatches(text)) {
        final when = at(i, said.start);
        if (when <= 20 * 60) brief = when;
        break;
      }
    }
    if (lecture != null) continue;
    for (final said in _moveSaid.allMatches(text)) {
      final around = text.substring(max(0, said.start - 45), min(text.length, said.end + 25));
      if (_notYet.hasMatch(around) && !_rightNow.hasMatch(around)) continue;
      final when = at(i, said.start);
      // At the very start there was no brief; at the very end there is no lecture.
      if (when < 120 || when > 50 * 60 || length - when < 600) continue;
      lecture = when;
      break;
    }
  }
  return (brief: brief, lecture: lecture);
}

/// One person teaching a group, not two people talking about teaching.
bool _isClass(Meeting meeting) {
  final talk = meeting.talk.values.toList()..sort((a, b) => b.compareTo(a));
  final all = talk.fold(0.0, (a, b) => a + b);
  return talk.length >= 3 && all > 0 && talk.first / all >= .6 && talk[1] / all < .2;
}

/// "IT" of the "IT Lecture" and "IT Morning Brief" in the calendar around that day.
String _course(Iterable<CalendarMatchCandidate> events, DateTime start) {
  final counts = <String, int>{};
  for (final event in events) {
    if (event.start.difference(start).abs() > const Duration(days: 60)) continue;
    final lead = RegExp(r'^(\S{1,12}(?: \S{1,12})?)\s+(?:morning brief|lecture)\b', caseSensitive: false).firstMatch(event.title)?[1];
    if (lead != null) counts.update(lead, (n) => n + 1, ifAbsent: () => 1);
  }
  if (counts.isEmpty) return '';
  return '${counts.entries.reduce((a, b) => b.value > a.value ? b : a).key} ';
}

/// What [meeting] was, or null when nothing says so. [you] is the name of the person using the app.
TitleHint? chooseTitle(
  Meeting meeting, {
  Iterable<CalendarMatchCandidate> events = const [],
  Iterable<RegularMeeting> regular = const [],
  String? you,
}) {
  final seconds = meeting.seconds ?? 0;
  if (meeting.turns.isEmpty || seconds < 30) return null;
  final start = calendarCaptureTime(meeting).instant, end = start.add(Duration(seconds: seconds.round()));
  final now = [
    for (final event in events)
      if (!event.free && !_cancelled.hasMatch(event.title))
        if (_shared(event, start, end) case final shared?) (event, shared),
  ];
  final heard = _Heard(meeting, you);
  final sure = [
    for (final (event, shared) in now)
      if (!_briefTitle.hasMatch(event.title))
        if (heard.evidence(event) case final n when n > 0) (event, shared, n),
  ]..sort((a, b) {
      final more = b.$3.compareTo(a.$3);
      return more != 0 ? more : b.$2.compareTo(a.$2);
    });
  final found = sure.firstOrNull?.$1;
  final announced = seconds >= _shortest && _isClass(meeting) ? _announced(meeting) : (brief: null, lecture: null);
  // The brief can be going on for a few minutes only, before the lecture's own time.
  final brief = events.where((event) {
    if (event.free || _cancelled.hasMatch(event.title) || !_briefTitle.hasMatch(event.title)) return false;
    final from = event.start.isAfter(start) ? event.start : start, to = event.end.isBefore(end) ? event.end : end;
    return to.difference(from).inMinutes >= 5;
  }).firstOrNull;

  if (found != null) {
    final title = eventTitle(found, {for (final e in heard.said.entries) if (e.value >= 2) e.key});
    if (_lectureTitle.hasMatch(title)) {
      final (kind, topic) = _split(title);
      if (brief != null && brief.start.isBefore(found.start) || announced.brief != null && announced.lecture != null) {
        final lead = brief != null ? _split(eventTitle(brief)).$1 : '${_course(events, start)}Morning Brief';
        final planned = found.start.difference(start).inSeconds.toDouble();
        final from = announced.lecture ?? (planned >= 120 && seconds - planned >= 600 ? planned : null);
        final part = topic == null ? kind : _lectureTitle.firstMatch(kind)?[0] ?? 'Lecture';
        return TitleHint(lead: '$lead + $part', topic: topic, from: from, event: found.uidHash);
      }
      return topic == null ? TitleHint(lead: kind, event: found.uidHash) : TitleHint(title: title, event: found.uidHash);
    }
    // The name of a series is the same every time: the subject tells them apart.
    return found.seriesLabel != null
        ? TitleHint(lead: title, event: found.uidHash)
        : TitleHint(title: title, event: found.uidHash);
  }
  if (seconds < _shortest) return null;
  if (regular.where((r) => r.fits(start)).firstOrNull case final weekly?) return TitleHint(lead: weekly.name);
  if (!_isClass(meeting)) return null;

  final course = _course(events, start);
  if (announced.brief != null) {
    if (announced.lecture != null && announced.lecture! > announced.brief!) {
      return TitleHint(lead: '${course}Morning Brief + Lecture', from: announced.lecture);
    }
    // A long one was more than a brief, but nothing says what.
    return seconds <= 45 * 60 ? TitleHint(lead: '${course}Morning Brief') : null;
  }
  final lectures = meeting.turns.where((t) => _lectureTitle.hasMatch('${t['text']}')).length;
  return lectures >= 3 && seconds >= 15 * 60 ? TitleHint(lead: '${course}Lecture') : null;
}

/// The events at the time of [meeting] that may be it, for a person to choose from.
List<CalendarMatchCandidate> eventsAt(Meeting meeting, Iterable<CalendarMatchCandidate> events) {
  final instant = calendarCaptureTime(meeting).instant;
  return sortedCandidates(events.where((e) => isNearby(e, instant) && !_cancelled.hasMatch(e.title)), instant);
}

/// Give the meeting in [folder] the app's title from what is known now. [fresh] for a transcript that was
/// just made; any other meeting is only looked at again when it got its title this way, so older
/// recordings keep theirs. A title somebody typed always wins (readMeeting). True when it changed.
bool updateTitle(
  Meeting meeting, {
  required bool fresh,
  Iterable<CalendarMatchCandidate> events = const [],
  Iterable<RegularMeeting> regular = const [],
  String? you,
}) {
  final before = readMeetingMetadata(meeting.folder)[titleHintKey];
  if (before == null ? !fresh : before is! Map || before['version'] != 1) return false;
  var hint = chooseTitle(meeting, events: events, regular: regular, you: you);
  final known = TitleHint.fromJson(before);
  // This device may not have the calendar it came from, or no longer.
  if (known?.event != null && hint?.event == null) hint = known;
  final from = hint?.from, marked = before is Map && before['marked'] == true;
  final next = {...(hint ?? const TitleHint()).toJson(), if (marked || from != null) 'marked': true};
  final changed = editMeetingMetadata(meeting.folder, (metadata, save) {
    final now = metadata[titleHintKey];
    if (now is Map && now.length == next.length && next.entries.every((e) => now[e.key] == e.value)) return false;
    metadata[titleHintKey] = next;
    refreshSuggestedTitle(metadata);
    save();
    return true;
  });
  // Once only: somebody who removes the mark does not get it again.
  if (from != null && !marked) addMeetingBookmark(meeting.folder, from, note: _lectureMark);
  return changed;
}

/// [updateTitle] on another thread, for the meeting as it is now.
Future<bool> nameFolder(
  String folder, {
  required bool fresh,
  required List<CalendarMatchCandidate> events,
  required List<RegularMeeting> regular,
  String? you,
}) => Isolate.run(() {
  final meeting = readMeeting(Directory(folder));
  if (meeting == null || meeting.working != null) return false;
  // A summary from before means that the recording had its title already.
  return updateTitle(meeting, fresh: fresh && readMeetingNotes(meeting) == null, events: events, regular: regular, you: you);
});
