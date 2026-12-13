import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/calendar_match.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/voices.dart' show Places;
import 'package:meeting_recorder/ui/calendar_match.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

String _calendar(Iterable<String> events) => [
  'BEGIN:VCALENDAR',
  'VERSION:2.0',
  'PRODID:-//Example//Calendar Test//EN',
  ...events,
  'END:VCALENDAR',
  '',
].join('\r\n');

String _event(
  String id,
  List<String> properties, {
  String stamp = '20250101T160000Z',
}) => [
  'BEGIN:VEVENT',
  'UID:$id',
  'DTSTAMP:$stamp',
  ...properties,
  'END:VEVENT',
].join('\r\n');

void main() {
  test('uses an early spoken lecture announcement among nearby events', () {
    final calendar = _calendar([
      _event('brief', [
        'DTSTART:20250310T150000Z',
        'DTEND:20250310T160000Z',
        'SUMMARY:IT Morning Brief · Week 9',
      ]),
      _event('lecture', [
        'DTSTART:20250310T160000Z',
        'DTEND:20250310T170000Z',
        r'SUMMARY:IT Lecture · Expansion Cards\, Peripherals & Drivers',
      ]),
    ]);
    final start = DateTime.utc(2025, 3, 10, 15, 35);
    final meeting = Meeting(
      'unused',
      start,
      'Recording',
      3300,
      [
        {
          'start': 12,
          'text': "Today we'll cover expansion cards and peripheral drivers.",
        },
        {'start': 150, 'text': 'This is our morning brief.'},
      ],
      {},
      {},
    );
    final matches = matchCalendar(calendar, start).candidates;
    expect(matches, hasLength(2));
    expect(
      matches
          .where((candidate) => matchesSpokenIntroduction(meeting, candidate))
          .map((candidate) => candidate.uidHash),
      [
        matches
            .singleWhere(
              (candidate) => candidate.title.contains('Expansion Cards'),
            )
            .uidHash,
      ],
    );
  });

  test('keeps a late briefing match and requires an opening cue', () {
    final start = DateTime.utc(2025, 3, 10, 16, 20);
    final brief = matchCalendar(
      _calendar([
        _event('brief', [
          'DTSTART:20250310T150000Z',
          'DTEND:20250310T160000Z',
          'SUMMARY:IT Morning Brief',
        ]),
      ]),
      start,
    ).candidates.single;
    Meeting recording(String text) => Meeting(
      'unused',
      start,
      'Recording',
      1200,
      [
        {'start': 25, 'text': text},
      ],
      {},
      {},
    );
    expect(
      matchesSpokenIntroduction(
        recording('This is the morning brief for Monday.'),
        brief,
      ),
      isTrue,
    );
    expect(
      matchesSpokenIntroduction(
        recording('I saw something in the morning brief last week.'),
        brief,
      ),
      isFalse,
    );
  });

  testWidgets(
    'opens nearby suggestions from the remembered calendar without linking',
    (tester) async {
      final scratch = Directory.systemTemp.createTempSync('saved-calendar-');
      addTearDown(() => scratch.deleteSync(recursive: true));
      final priorConfig = Places.configDirOverride;
      Places.configDirOverride = scratch.path;
      addTearDown(() => Places.configDirOverride = priorConfig);
      final remembered = File(p.join(scratch.path, 'match-calendar.ics'))
        ..writeAsStringSync(
          _calendar([
            _event('lecture', [
              'DTSTART:20250310T160000Z',
              'DTEND:20250310T170000Z',
              'SUMMARY:IT Lecture: Expansion Cards',
            ]),
          ]),
        );
      final meeting = Meeting(
        scratch.path,
        DateTime.utc(2025, 3, 10, 15, 45),
        'New recording',
        2700,
        [
          {'start': 30, 'text': 'Today we will cover expansion cards.'},
        ],
        {},
        {},
      );
      var savedLinks = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showCalendarMatch(
                  context,
                  meeting: meeting,
                  onChanged: () async {
                    savedLinks++;
                  },
                ),
                child: const Text('Open calendar match'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open calendar match'));
      await tester.runAsync(() async {
        for (
          var i = 0;
          i < 80 && find.text('IT Lecture: Expansion Cards').evaluate().isEmpty;
          i++
        ) {
          await tester.pump(const Duration(milliseconds: 20));
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Using the calendar saved on this device.'),
        findsOneWidget,
      );
      expect(find.text('IT Lecture: Expansion Cards'), findsOneWidget);
      expect(find.text('Link event'), findsNothing);
      expect(savedLinks, 0);
      expect(remembered.existsSync(), isTrue);
    },
  );

  test('keeps simultaneous timed candidates, ignores all-day and cancelled events, and unfolds and unescapes titles', () {
    final result = matchCalendar(
      _calendar([
        _event('first', [
          'DTSTART:20250310T160000Z',
          'DTEND:20250310T163000Z',
          r'SUMMARY:Garden\, path',
          ' planning',
        ]),
        _event('second', [
          'DTSTART:20250310T160000Z',
          'DURATION:PT30M',
          'SUMMARY:Seed labels',
        ]),
        _event('all-day', [
          'DTSTART;VALUE=DATE:20250310',
          'SUMMARY:Garden day',
        ]),
        _event('cancelled', [
          'DTSTART:20250310T160000Z',
          'STATUS:CANCELLED',
          'SUMMARY:Cancelled',
        ]),
        _event('late', ['DTSTART:20250310T190000Z', 'SUMMARY:Later call']),
      ]),
      DateTime.utc(2025, 3, 10, 16, 10),
    );

    expect(result.skippedGroups, 0);
    expect(result.candidates.map((match) => match.title), [
      'Garden, pathplanning',
      'Seed labels',
    ]);
    expect(
      result.candidates.map((match) => match.uidHash).toSet(),
      hasLength(2),
    );
    expect(
      result.candidates.every((match) => match.seriesLabel == null),
      isTrue,
    );
  });

  test('expands Outlook Pacific weekly occurrences at the same wall time across DST', () {
    final calendar = _calendar([
      _event('weekly', [
        'DTSTART;TZID=Pacific Standard Time:20250303T090000',
        'DTEND;TZID=Pacific Standard Time:20250303T093000',
        'RRULE:FREQ=WEEKLY;COUNT=4',
        'SUMMARY:Garden planning',
      ]),
      _event('other-weekly', [
        'DTSTART;TZID=America/Los_Angeles:20250303T090000',
        'DURATION:PT30M',
        'RRULE:FREQ=WEEKLY;COUNT=4',
        'SUMMARY:Garden planning',
      ]),
    ]);
    final first = matchCalendar(calendar, DateTime.utc(2025, 3, 3, 17, 4));
    final second = matchCalendar(calendar, DateTime.utc(2025, 3, 10, 16, 4));

    expect(first.candidates.map((match) => match.start).toSet(), {
      DateTime.utc(2025, 3, 3, 17),
    });
    expect(second.candidates.map((match) => match.start).toSet(), {
      DateTime.utc(2025, 3, 10, 16),
    });
    expect(
      second.candidates.map((match) => match.uidHash).toSet(),
      hasLength(2),
    );
    expect(
      second.candidates.map((match) => match.uidHash),
      first.candidates.map((match) => match.uidHash),
    );
    expect(second.candidates.map((match) => match.seriesLabel).toSet(), {
      'Garden planning',
    });
  });

  test(
    'replaces a moved instance and excludes cancelled or excluded occurrences',
    () {
      final calendar = _calendar([
        _event('weekly', [
          'DTSTART:20250303T160000Z',
          'DTEND:20250303T163000Z',
          'RRULE:FREQ=WEEKLY;COUNT=4',
          'EXDATE:20250317T160000Z',
          'RDATE:20250401T160000Z',
          'SUMMARY:Garden planning',
        ]),
        _event('weekly', [
          'RECURRENCE-ID:20250310T160000Z',
          'SEQUENCE:2',
          'DTSTART:20250310T180000Z',
          'DTEND:20250310T183000Z',
          'SUMMARY:Mulch budget',
        ]),
        _event('weekly', [
          'RECURRENCE-ID:20250324T160000Z',
          'STATUS:CANCELLED',
          'SEQUENCE:1',
        ]),
      ]);
      final moved = matchCalendar(
        calendar,
        DateTime.utc(2025, 3, 10, 18, 10),
      ).candidates.single;
      expect(moved.start, DateTime.utc(2025, 3, 10, 18));
      expect(moved.originalStart, DateTime.utc(2025, 3, 10, 16));
      expect(moved.title, 'Mulch budget');
      expect(moved.seriesLabel, 'Garden planning');
      expect(
        matchCalendar(calendar, DateTime.utc(2025, 3, 10, 16)).candidates,
        isEmpty,
      );
      expect(
        matchCalendar(calendar, DateTime.utc(2025, 3, 17, 16)).candidates,
        isEmpty,
      );
      expect(
        matchCalendar(calendar, DateTime.utc(2025, 3, 24, 16)).candidates,
        isEmpty,
      );
      expect(
        matchCalendar(calendar, DateTime.utc(2025, 4, 1, 16)).candidates,
        hasLength(1),
      );
    },
  );

  test('ignores unsupported zones and RANGE changes without losing a nearby valid event', () {
    final result = matchCalendar(
      _calendar([
        _event('made-up-zone', [
          'DTSTART;TZID=Example Standard Time:20250310T160000',
          'SUMMARY:Invalid',
        ]),
        _event('recurring', [
          'DTSTART:20250303T160000Z',
          'RRULE:FREQ=WEEKLY',
          'SUMMARY:Recurring',
        ]),
        _event('recurring', [
          'RECURRENCE-ID;RANGE=THISANDFUTURE:20250310T160000Z',
          'DTSTART:20250310T180000Z',
          'SUMMARY:Unsupported move',
        ]),
        _event('good', ['DTSTART:20250310T160000Z', 'SUMMARY:Garden planning']),
      ]),
      DateTime.utc(2025, 3, 10, 16),
    );
    expect(result.skippedGroups, 2);
    expect(result.candidates.single.title, 'Garden planning');
  });

  test(
    'latest sequence wins and conflicting same-sequence revisions are skipped',
    () {
      final result = matchCalendar(
        _calendar([
          _event('revision', [
            'DTSTART:20250310T160000Z',
            'SUMMARY:Old title',
            'SEQUENCE:1',
          ]),
          _event('revision', [
            'DTSTART:20250310T160000Z',
            'SUMMARY:New title',
            'SEQUENCE:2',
          ]),
          _event('conflicted', [
            'DTSTART:20250310T160000Z',
            'SUMMARY:First title',
          ]),
          _event('conflicted', [
            'DTSTART:20250310T160000Z',
            'SUMMARY:Second title',
          ]),
        ]),
        DateTime.utc(2025, 3, 10, 16),
      );
      expect(result.skippedGroups, 1);
      expect(result.candidates.single.title, 'New title');
    },
  );

  test('links only the selected occurrence and preserves manual title, series and notes', () {
    final folder = Directory.systemTemp.createTempSync(
      'recorder-calendar-test-',
    );
    addTearDown(() => folder.deleteSync(recursive: true));
    final metadata = File(p.join(folder.path, 'meeting.json'));
    metadata.writeAsStringSync(
      jsonEncode({
        'started': '2025-03-10T09:00:00',
        'started_utc': '2025-03-10T16:00:00Z',
        'recorderHistory': {'version': 1, 'series': 'Manual series'},
        'recorderNotes': {'version': 1, 'personalNotes': 'Keep these notes.'},
      }),
    );
    File(p.join(folder.path, 'transcript.json'))
        .writeAsStringSync(jsonEncode({'title': 'Manual title'}));
    final meeting = readMeeting(folder)!;
    final capture = calendarCaptureTime(meeting);
    expect(capture.instant, DateTime.utc(2025, 3, 10, 16));
    expect(capture.estimated, isFalse);
    final candidate = matchCalendar(
      _calendar([
        _event('weekly', [
          'DTSTART:20250310T160000Z',
          'SUMMARY:Garden meeting',
          'RRULE:FREQ=WEEKLY',
          'ATTENDEE:mailto:riley@example.org',
          'DESCRIPTION:Synthetic private details',
        ]),
      ]),
      capture.instant,
    ).candidates.single;

    saveCalendarLink(meeting, candidate, useSeries: false);
    expect(readCalendarLink(meeting)!.seriesKey, isNull);
    expect(readMeeting(folder)!.title, 'Manual title');
    saveCalendarLink(meeting, candidate, useSeries: true);
    final linked = readCalendarLink(meeting)!;
    expect(linked.seriesKey, candidate.uidHash);
    expect(linked.seriesLabel, 'Garden meeting');
    expect(
      metadata.readAsStringSync(),
      isNot(contains('Synthetic private details')),
    );
    expect(metadata.readAsStringSync(), isNot(contains('@example.org')));
    expect(metadata.readAsStringSync(), isNot(contains('"uid":"weekly"')));
    useCalendarEventTitle(meeting, linked);
    expect(readMeeting(folder)!.title, 'Garden meeting');
    removeCalendarLink(meeting);
    final remaining = readMeetingMetadata(folder.path);
    expect(readCalendarLink(meeting), isNull);
    expect((remaining['recorderHistory'] as Map)['series'], 'Manual series');
    expect(
      (remaining['recorderNotes'] as Map)['personalNotes'],
      'Keep these notes.',
    );
  });
}
