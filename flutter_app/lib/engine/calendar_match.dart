import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:firstfloor_calendar/firstfloor_calendar.dart';
import 'package:path/path.dart' as p;
import 'package:timezone/data/latest.dart' as tz_data;
import 'package:timezone/timezone.dart' as tz;

import 'library.dart';
import 'meeting_metadata.dart';

const maxCalendarMatchBytes = 4 * 1024 * 1024;
const _calendarKey = 'recorderCalendar';
const _nearby = Duration(minutes: 45);
const _maximumEventDuration = Duration(days: 1);
const _supportedWindowsZones = {'Pacific Standard Time': 'America/Los_Angeles'};
const _timeProperties = {
  'DTSTART',
  'DTEND',
  'RECURRENCE-ID',
  'EXDATE',
  'RDATE',
};
const _subdaily = {
  RecurrenceFrequency.hourly,
  RecurrenceFrequency.minutely,
  RecurrenceFrequency.secondly,
};

class CalendarCaptureTime {
  const CalendarCaptureTime(this.instant, {required this.estimated});

  final DateTime instant;
  final bool estimated;
}

CalendarCaptureTime calendarCaptureTime(Meeting meeting) {
  final value = readMeetingMetadata(meeting.folder)['started_utc'];
  final absolute = value is String && value.endsWith('Z')
      ? DateTime.tryParse(value)
      : null;
  return CalendarCaptureTime(
    absolute ?? meeting.started.toUtc(),
    estimated: absolute == null,
  );
}

class CalendarMatchCandidate {
  const CalendarMatchCandidate({
    required this.uidHash,
    required this.title,
    required this.start,
    required this.end,
    required this.originalStart,
    required this.seriesLabel,
    this.floating = false,
  });

  final String uidHash;
  final String title;
  final DateTime start;
  final DateTime end;
  final DateTime originalStart;
  final String? seriesLabel;
  final bool floating;
}

final _spokenIntro = RegExp(
  r"\b(?:today(?:'s)?|this is|our (?:topic|lecture|morning brief)|"
  r"we are (?:doing|starting|covering)|we're (?:doing|starting|covering)|"
  r"welcome to|let's start|we'll (?:cover|start with|be doing)|the lecture (?:is|today))\b",
);
final _spokenWords = RegExp(r'[a-z][a-z0-9]+');
const _calendarGenericWords = {
  'it',
  'lecture',
  'lesson',
  'week',
  'cohort',
  'cohorts',
  'continued',
  'and',
  'with',
  'for',
  'the',
};

/// Use a spoken opening as optional evidence for a calendar suggestion.
bool matchesSpokenIntroduction(
  Meeting meeting,
  CalendarMatchCandidate candidate,
) {
  Set<String> terms(String text) => {
    for (final match in _spokenWords.allMatches(text))
      if (!_calendarGenericWords.contains(match[0]!)) match[0]!,
  };

  final title = candidate.title.toLowerCase();
  final isBrief = title.contains('morning brief');
  final topic = terms(title);
  if (!isBrief && topic.length < 2) return false;
  final minimumMatches = topic.length < 4 ? 2 : (topic.length + 1) ~/ 2;
  for (final turn in meeting.turns) {
    final start = turn['start'];
    final raw = turn['text'];
    if (start is! num || start < 0 || start > 120 || raw is! String) continue;
    final text = raw
        .substring(0, raw.length.clamp(0, 480))
        .toLowerCase()
        .replaceAll('’', "'");
    for (final cue in _spokenIntro.allMatches(text)) {
      final nearby = text.substring(
        cue.start,
        (cue.end + 100).clamp(0, text.length),
      );
      if (isBrief
          ? nearby.contains('morning brief')
          : terms(nearby).intersection(topic).length >= minimumMatches) {
        return true;
      }
    }
  }
  return false;
}

class CalendarMatches {
  const CalendarMatches(this.candidates, this.skippedGroups);

  final List<CalendarMatchCandidate> candidates;
  final int skippedGroups;
}

class CalendarMeetingLink {
  const CalendarMeetingLink({
    required this.uidHash,
    required this.title,
    required this.occurrenceStart,
    required this.originalStart,
    this.seriesLabel,
  });

  final String uidHash;
  final String title;
  final DateTime occurrenceStart;
  final DateTime originalStart;
  final String? seriesLabel;

  String? get seriesKey => seriesLabel == null ? null : uidHash;
}

CalendarMeetingLink? readCalendarLink(Meeting meeting) =>
    calendarLinkIn(readMeetingMetadata(meeting.folder));

CalendarMeetingLink? calendarLinkIn(Map<String, dynamic> metadata) {
  final data = metadata[_calendarKey];
  if (data is! Map ||
      data['version'] != 1 ||
      data['uid'] is! String ||
      data['title'] is! String ||
      data['start'] is! String ||
      data['originalStart'] is! String) {
    return null;
  }
  final start = DateTime.tryParse(data['start'] as String);
  final original = DateTime.tryParse(data['originalStart'] as String);
  if (start == null || original == null || !start.isUtc || !original.isUtc) {
    return null;
  }
  return CalendarMeetingLink(
    uidHash: data['uid'] as String,
    title: data['title'] as String,
    occurrenceStart: start,
    originalStart: original,
    seriesLabel: data['series'] is String ? data['series'] as String : null,
  );
}

/// Only the confirmed match is saved. The calendar file and its participants,
/// organizer, links, descriptions and other events stay out of meeting sync.
void saveCalendarLink(
  Meeting meeting,
  CalendarMatchCandidate candidate, {
  required bool useSeries,
}) {
  _checkEditable(meeting);
  writeMeetingMetadataValue(meeting.folder, _calendarKey, {
    'version': 1,
    'uid': candidate.uidHash,
    'title': candidate.title,
    'start': candidate.start.toUtc().toIso8601String(),
    'originalStart': candidate.originalStart.toUtc().toIso8601String(),
    if (useSeries && candidate.seriesLabel != null)
      'series': candidate.seriesLabel,
  });
}

void removeCalendarLink(Meeting meeting) {
  _checkEditable(meeting);
  writeMeetingMetadataValue(meeting.folder, _calendarKey, null);
}

void useCalendarEventTitle(Meeting meeting, CalendarMeetingLink link) {
  _checkEditable(meeting);
  final current = readCalendarLink(meeting);
  if (current == null ||
      current.uidHash != link.uidHash ||
      current.occurrenceStart != link.occurrenceStart ||
      current.title != link.title) {
    throw StateError('Reopen the calendar match before applying its title.');
  }
  setTitle(meeting, current.title);
}

void _checkEditable(Meeting meeting) {
  final data = readMeetingMetadata(meeting.folder);
  final marker = File(p.join(meeting.folder, workingFile));
  if (data['finished'] == false ||
      workingOn(meeting.folder) != null ||
      marker.existsSync()) {
    throw StateError(
      'Finish updating this meeting before changing its calendar link.',
    );
  }
  final existing = data[_calendarKey];
  if (existing != null && (existing is! Map || existing['version'] != 1)) {
    throw StateError('This device cannot edit that calendar link format.');
  }
}

CalendarMatches matchCalendar(String ics, DateTime capture) {
  if (ics.length > maxCalendarMatchBytes) {
    throw const FormatException('The calendar file is too large.');
  }
  tz_data.initializeTimeZones();
  final document = DocumentParser().parse(
    ics.startsWith('\ufeff') ? ics.substring(1) : ics,
  );
  final groups = <String, List<CalendarDocumentComponent>>{};
  var skipped = 0;
  for (final event in document.componentsNamed('VEVENT')) {
    final uid = event.value('UID');
    if (uid == null || uid.trim().isEmpty) {
      skipped++;
    } else {
      (groups[uid] ??= []).add(event);
    }
  }
  final candidates = <CalendarMatchCandidate>[];
  final instant = capture.toUtc();
  for (final group in groups.entries) {
    try {
      candidates.addAll(_matchesForGroup(group.key, group.value, instant));
    } on Exception {
      skipped++;
    } on ArgumentError {
      skipped++;
    } on StateError {
      skipped++;
    }
  }
  candidates.sort((left, right) {
    final contained = _contains(
      right,
      instant,
    ).compareTo(_contains(left, instant));
    if (contained != 0) return contained;
    final distance = left.start
        .difference(instant)
        .abs()
        .compareTo(right.start.difference(instant).abs());
    if (distance != 0) return distance;
    final title = left.title.compareTo(right.title);
    return title == 0 ? left.uidHash.compareTo(right.uidHash) : title;
  });
  return CalendarMatches(candidates, skipped);
}

int _contains(CalendarMatchCandidate event, DateTime instant) =>
    !instant.isBefore(event.start) && instant.isBefore(event.end) ? 1 : 0;

List<CalendarMatchCandidate> _matchesForGroup(
  String uid,
  List<CalendarDocumentComponent> group,
  DateTime capture,
) {
  final normalized = group.map(_normalizeZones).toList();
  final master = _latest(
    normalized.where((entry) => entry.value('RECURRENCE-ID') == null),
  );
  final detachedGroups = <DateTime, List<CalendarDocumentComponent>>{};
  for (final entry in normalized) {
    final instance = entry.propertiesNamed('RECURRENCE-ID').firstOrNull;
    if (instance == null) continue;
    if (instance.parameters.containsKey('RANGE')) {
      throw const FormatException(
        'An unsupported change affects later occurrences.',
      );
    }
    (detachedGroups[_instant(parseCalDateTime(instance))] ??= []).add(entry);
  }
  if (master?.value('STATUS')?.toUpperCase() == EventStatusNames.cancelled) {
    return [];
  }
  final parser = CalendarParser();
  final base = master == null
      ? null
      : parser.parseComponent<EventComponent>(master);
  final uidHash = sha256.convert(utf8.encode(uid)).toString();
  final baseStart = base?.dtstart;
  final extraDates = base?.rdates ?? const <RecurrenceDateTime>[];
  if (_subdaily.contains(base?.rrule?.freq) ||
      extraDates.any((extra) => extra.isPeriod)) {
    throw const FormatException('An unsupported recurrence rule was skipped.');
  }
  final masterLabel = _cleanTitle(base?.summary);
  final recurring = base?.isRecurring == true || detachedGroups.isNotEmpty;
  final result = <CalendarMatchCandidate>[];

  void include(EventComponent event, CalDateTime date, DateTime original) {
    final title = _cleanTitle(event.summary) ?? masterLabel;
    if (title == null) return;
    final start = _instant(date);
    final scheduled = event.dtstart;
    final initialEnd = event.effectiveEnd;
    final duration = scheduled != null && initialEnd != null
        ? _instant(initialEnd).difference(_instant(scheduled))
        : Duration.zero;
    if (duration.isNegative || duration > _maximumEventDuration) return;
    final end = start.add(duration);
    if (capture.isBefore(start.subtract(_nearby)) ||
        capture.isAfter(end.add(_nearby))) {
      return;
    }
    result.add(
      CalendarMatchCandidate(
        uidHash: uidHash,
        title: title,
        start: start,
        end: end,
        originalStart: original,
        seriesLabel: recurring ? masterLabel ?? title : null,
        floating: date.time?.isFloating == true,
      ),
    );
  }

  if (base != null && baseStart?.isDateTime == true) {
    _instant(baseStart!);
    final lower = capture.subtract(_maximumEventDuration + _nearby);
    final upper = capture.add(_nearby);
    final occurrences = base.isRecurring
        ? base
              .occurrences(start: _asCalUtc(lower), end: _asCalUtc(upper))
              .take(64)
        : [baseStart];
    for (final occurrence in occurrences) {
      final start = _instant(occurrence);
      if (!detachedGroups.containsKey(start)) include(base, occurrence, start);
    }
  }
  for (final entry in detachedGroups.entries) {
    final detached = _latest(entry.value)!;
    if (detached.value('STATUS')?.toUpperCase() == EventStatusNames.cancelled) {
      continue;
    }
    final event = parser.parseComponent<EventComponent>(detached);
    final occurrence = event.dtstart;
    if (occurrence?.isDateTime == true) include(event, occurrence!, entry.key);
  }
  return result;
}

CalendarDocumentComponent? _latest(Iterable<CalendarDocumentComponent> events) {
  final sorted = events.toList()
    ..sort((left, right) {
      int sequence(CalendarDocumentComponent event) =>
          int.tryParse(event.value('SEQUENCE') ?? '') ?? 0;
      final revision = sequence(right).compareTo(sequence(left));
      if (revision != 0) return revision;
      return (right.value('DTSTAMP') ?? '').compareTo(
        left.value('DTSTAMP') ?? '',
      );
    });
  if (sorted.length > 1) {
    final first = sorted[0];
    final second = sorted[1];
    if ((first.value('SEQUENCE') ?? '0') == (second.value('SEQUENCE') ?? '0') &&
        first.value('DTSTAMP') == second.value('DTSTAMP') &&
        first.properties.map((p) => p.toString()).join('\n') !=
            second.properties.map((p) => p.toString()).join('\n')) {
      throw const FormatException(
        'Conflicting revisions of an event were skipped.',
      );
    }
  }
  return sorted.firstOrNull;
}

String? _cleanTitle(String? value) {
  final spoken = value?.replaceAll(RegExp(r'\s+'), ' ').trim() ?? '';
  return spoken.isEmpty ? null : String.fromCharCodes(spoken.runes.take(200));
}

CalendarDocumentComponent _normalizeZones(CalendarDocumentComponent event) =>
    CalendarDocumentComponent(
      name: event.name,
      lineNumber: event.lineNumber,
      components: event.components,
      properties: [
        for (final property in event.properties)
          _timeProperties.contains(property.name) &&
                  property.parameters.containsKey('TZID')
              ? _withKnownZone(property)
              : property,
      ],
    );

CalendarProperty _withKnownZone(CalendarProperty property) {
  final zones = property.parameters['TZID']!;
  if (zones.length != 1 || zones.single.trim().isEmpty) {
    throw const FormatException('A calendar time zone is ambiguous.');
  }
  final id = _supportedWindowsZones[zones.single] ?? zones.single;
  tz.getLocation(
    id,
  ); // The parser itself otherwise falls back silently to device local time.
  return CalendarProperty(
    name: property.name,
    parameters: {
      ...property.parameters,
      'TZID': [id],
    },
    value: property.value,
    lineNumber: property.lineNumber,
  );
}

DateTime _instant(CalDateTime date) {
  if (!date.isDateTime) {
    throw const FormatException('An event occurrence lacks a time.');
  }
  final time = date.time!;
  final native = date.native;
  bool sameWall(DateTime other) =>
      other.year == date.year &&
      other.month == date.month &&
      other.day == date.day &&
      other.hour == time.hour &&
      other.minute == time.minute &&
      other.second == time.second;
  if (!sameWall(native)) {
    throw const FormatException(
      'An event time falls in a daylight-saving gap.',
    );
  }
  final zone = time.tzid;
  if (zone != null) {
    final location = tz.getLocation(zone);
    final before = tz.TZDateTime.from(
      native.subtract(const Duration(days: 1)),
      location,
    );
    final after = tz.TZDateTime.from(
      native.add(const Duration(days: 1)),
      location,
    );
    final shift = (after.timeZoneOffset - before.timeZoneOffset).abs();
    if (shift > Duration.zero &&
        (sameWall(tz.TZDateTime.from(native.subtract(shift), location)) ||
            sameWall(tz.TZDateTime.from(native.add(shift), location)))) {
      throw const FormatException(
        'An event time is repeated by a daylight-saving change.',
      );
    }
  }
  return native.toUtc();
}

CalDateTime _asCalUtc(DateTime value) => CalDateTime.utc(
  value.year,
  value.month,
  value.day,
  value.hour,
  value.minute,
  value.second,
);
