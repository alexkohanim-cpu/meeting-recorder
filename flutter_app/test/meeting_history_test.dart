import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/library_index.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;

  setUp(
    () => root = Directory.systemTemp.createTempSync('recorder-history-test-'),
  );
  tearDown(() => root.deleteSync(recursive: true));

  Meeting meeting(
    String id,
    int day, {
    String? quote,
    double start = 12,
    bool guessed = false,
  }) {
    final folder = Directory(p.join(root.path, id))..createSync();
    final date = DateTime(2025, 3, day, 10);
    File(p.join(folder.path, 'meeting.json')).writeAsStringSync(
      jsonEncode({'started': date.toIso8601String(), 'capture': 'preserve'}),
    );
    File(p.join(folder.path, 'transcript.json')).writeAsStringSync(
      jsonEncode({
        'title': id,
        'seconds': 100,
        'turns': [
          if (quote != null)
            {'start': start, 'end': start + 2, 'spk': 0, 'text': quote},
        ],
        'names': {'0': 'Riley Chen'},
        'guessed': {if (guessed) '0': 0.9},
      }),
    );
    return readMeeting(folder)!;
  }

  int open(Meeting source) => readFollowUps(source).where((item) => item.open).length;

  void actions(Meeting source) {
    saveMeetingNotes(
      source,
      MeetingNotes(
        sourceDigest: meetingNotesSourceDigest(source),
        template: MeetingNotesTemplate.checkIn,
        excerpts: const [
          MeetingNoteExcerpt(
            id: 'accepted',
            kind: MeetingNoteKind.action,
            sourceText: 'Bring a drawing of the new garden path.',
            start: 12,
            approved: true,
          ),
          MeetingNoteExcerpt(
            id: 'suggestion',
            kind: MeetingNoteKind.action,
            sourceText: 'Print a second copy for the display.',
            start: 26,
          ),
        ],
      ),
    );
  }

  test('lists only earlier meetings with the same series and preserves other metadata', () {
    final current = meeting('current', 17);
    final mostRecent = meeting('recent', 10);
    final old = meeting('old', 3);
    final future = meeting('future', 24);
    final unrelated = meeting('other', 5);
    setMeetingSeries(current, ' Garden Planning ');
    setMeetingSeries(mostRecent, 'garden   planning');
    setMeetingSeries(old, 'Garden Planning');
    setMeetingSeries(future, 'Garden Planning');
    setMeetingSeries(unrelated, 'Book club');

    expect(readMeetingHistory(current).series, 'Garden Planning');
    expect(readMeetingMetadata(current.folder)['capture'], 'preserve');
    expect(
      previousSeriesMeetings(current, [
        current,
        old,
        mostRecent,
        unrelated,
        future,
      ]),
      [mostRecent, old],
    );
  });

  test('calendar series group by invitation identity and respect manual assignments', () {
    final earlier = meeting('earlier', 3);
    final current = meeting('current', 10);
    final sameTitle = meeting('unrelated', 5);
    void link(Meeting item, String uid) {
      final instant = item.started.toUtc().toIso8601String();
      writeMeetingMetadataValue(item.folder, 'recorderCalendar', {
        'version': 1,
        'uid': uid,
        'title': 'Open library',
        'start': instant,
        'originalStart': instant,
        'series': 'Open library',
      });
    }

    link(earlier, 'a' * 64);
    link(current, 'a' * 64);
    link(sameTitle, 'b' * 64);
    expect(meetingSeriesLabel(current), 'Open library');
    expect(previousSeriesMeetings(current, [earlier, sameTitle]), [earlier]);

    setMeetingSeries(current, 'Manual series');
    expect(meetingSeriesLabel(current), 'Manual series');
    expect(previousSeriesMeetings(current, [earlier, sameTitle]), isEmpty);
    setMeetingSeries(sameTitle, 'Manual series');
    expect(previousSeriesMeetings(current, [earlier, sameTitle]), [sameTitle]);
  });

  /// What an earlier version of the app wrote when it linked a follow-up to a later meeting.
  void carry(Meeting target, String folder, DateTime started) =>
      writeMeetingMetadataValue(target.folder, 'recorderHistory', {
        'version': 1,
        'completed': ['ticked before'],
        'carryovers': [
          {
            'folder': folder,
            'started': started.toUtc().toIso8601String(),
            'action': 'accepted',
          },
        ],
      });

  test('ticks and reopens a follow-up, and keeps what other versions stored', () {
    final source = meeting('earlier', 3);
    actions(source);
    writeMeetingMetadataValue(source.folder, 'recorderHistory', {
      'version': 1,
      'series': 'Garden Planning',
      'completed': ['ticked before'],
      'fromTheFuture': true,
    });
    setActionDone(source, 'accepted', true);
    var saved = readMeetingMetadata(source.folder)['recorderHistory'] as Map;
    expect(saved['completed'], ['ticked before', 'accepted']);
    expect(saved['fromTheFuture'], isTrue);
    expect(saved['series'], 'Garden Planning');
    var item = readFollowUps(source).first;
    expect(item.done, isTrue);
    expect(isoDay(item.doneOn!), isoDay(DateTime.now()));
    expect(open(source), 0);

    setActionDone(source, 'accepted', false);
    saved = readMeetingMetadata(source.folder)['recorderHistory'] as Map;
    expect(saved['completed'], ['ticked before']);
    expect(saved.containsKey('doneOn'), isFalse);
    item = readFollowUps(source).first;
    expect(item.open, isTrue);
    expect(open(source), 1);
  });

  test('a suggested line is not open until someone keeps it', () {
    final source = meeting('earlier', 3);
    actions(source);
    final [kept, suggested] = readFollowUps(source);
    expect((kept.open, kept.suggested), (true, false));
    expect((suggested.open, suggested.suggested), (false, true));
    expect(open(source), 1);
    replaceFollowUp(source, suggested.line, suggested.line.copyWith(approved: true));
    expect(open(source), 2);
    // Someone else changed it since it was shown: neither change is lost.
    expect(
      () => replaceFollowUp(source, suggested.line, suggested.line.copyWith(removed: true)),
      throwsStateError,
    );
    final now = readFollowUps(source).last.line;
    replaceFollowUp(source, now, now.copyWith(removed: true));
    expect(readFollowUps(source), hasLength(1));
    expect(() => setActionDone(source, 'suggestion', true), throwsStateError);
  });

  test('shows carryovers of an earlier version, distinct from a conflicting copy', () {
    final current = meeting('current', 10);
    final original = meeting('earlier', 3);
    final conflict = meeting('earlier-conflict-0123456789', 3);
    actions(original);
    actions(conflict);
    carry(current, conflict.id, conflict.started);
    setActionDone(original, 'accepted', true);

    final history = readMeetingHistory(current);
    expect(history.completed, {'ticked before'});
    final all = [...readFollowUps(original), ...readFollowUps(conflict)];
    expect(
      [for (final item in all) if (history.includes(item, all)) item.meeting],
      [conflict],
    );
    expect(all.singleWhere((item) => item.done).meeting, original);
  });

  test('finds a carryover whose meeting folder was renamed by sync', () {
    final current = meeting('current', 10);
    final origin = meeting('synced-id', 3);
    actions(origin);
    carry(current, 'original-folder', origin.started);
    final all = readFollowUps(origin);
    expect(readMeetingHistory(current).includes(all.first, all), isTrue);
    expect(readMeetingHistory(current).includes(all.last, all), isFalse);
  });

  test('offers each series name once', () {
    final names = ['Garden Planning', 'garden  planning', '', 'Book club'];
    final meetings = [
      for (var i = 0; i < names.length; i++) meeting('m$i', i + 1),
    ];
    for (final (i, name) in names.indexed) {
      setMeetingSeries(meetings[i], name);
    }
    expect(meetingSeriesNames(meetings), ['Book club', 'Garden Planning']);
  });

  test('the list knows each series, so finding the earlier meetings reads no files', () {
    final current = meeting('2025-03-17_100000', 17);
    final typed = meeting('2025-03-10_100000', 10);
    final invited = meeting('2025-03-05_100000', 5);
    setMeetingSeries(current, 'Garden Planning');
    setMeetingSeries(typed, 'garden  planning');
    final instant = invited.started.toUtc().toIso8601String();
    writeMeetingMetadataValue(invited.folder, 'recorderCalendar', {
      'version': 1,
      'uid': 'a' * 64,
      'title': 'Open library',
      'start': instant,
      'originalStart': instant,
      'series': 'Open library',
    });
    final known = {
      for (final entry in scanChanges(root.path, const {}).changed) entry.meeting.folder: entry.series,
    };
    expect(known[invited.folder]?.label, 'Open library');

    final all = [current, typed, invited];
    for (final each in [typed, invited]) {
      File(p.join(each.folder, 'meeting.json')).deleteSync();
    }
    expect(previousSeriesMeetings(current, all, known: known), [typed]);
    expect(meetingSeriesNames(all, known: known), ['Garden Planning', 'Open library']);

    // One the list has not read yet is looked up in its file.
    setMeetingSeries(typed, 'Garden Planning');
    expect(previousSeriesMeetings(current, all), [typed]);
  });

  group('the list over all meetings', () {
    final today = DateTime(2025, 3, 12, 15); // a Wednesday
    FollowUp item(
      Meeting from,
      String text, {
      DateTime? due,
      String? owner,
      bool kept = true,
      bool done = false,
      DateTime? doneOn,
    }) => FollowUp(
      from,
      MeetingNoteExcerpt(
        id: text,
        kind: MeetingNoteKind.action,
        sourceText: text,
        start: 5,
        due: due,
        owner: owner,
        approved: kept,
      ),
      done: done,
      doneOn: doneOn,
    );

    test('groups by day, with the week ending on Sunday', () {
      final source = meeting('source', 10);
      FollowUpGroup? group(DateTime? due, [DateTime? now]) =>
          followUpGroup(item(source, 'x', due: due), now ?? today);
      expect(group(DateTime(2025, 3, 11)), FollowUpGroup.overdue);
      expect(group(DateTime(2025, 3, 12)), FollowUpGroup.thisWeek);
      expect(group(DateTime(2025, 3, 16)), FollowUpGroup.thisWeek);
      expect(group(DateTime(2025, 3, 17)), FollowUpGroup.later);
      expect(group(null), FollowUpGroup.noDate);
      // On a Sunday only that day is left; on a Monday the week has just begun.
      expect(group(DateTime(2025, 3, 16), DateTime(2025, 3, 16, 23)), FollowUpGroup.thisWeek);
      expect(group(DateTime(2025, 3, 17), DateTime(2025, 3, 16, 23)), FollowUpGroup.later);
      expect(group(DateTime(2025, 3, 23), DateTime(2025, 3, 17)), FollowUpGroup.thisWeek);
    });

    test('drops old suggestions and old finished lines, never open ones', () {
      final old = meeting('old', 1);
      final later = DateTime(2025, 5, 1);
      expect(followUpGroup(item(old, 'x', kept: false), later), isNull);
      expect(followUpGroup(item(old, 'x', kept: false), today), FollowUpGroup.suggested);
      expect(followUpGroup(item(old, 'x', done: true), later), isNull);
      expect(
        followUpGroup(item(old, 'x', done: true, doneOn: DateTime(2025, 4, 30)), later),
        FollowUpGroup.done,
      );
      expect(followUpGroup(item(old, 'x'), later), FollowUpGroup.noDate);
    });

    test('a long list works out what day it is once, not for every line', () {
      final source = meeting('source', 10);
      final day = _CountingDay(today);
      final groups = groupFollowUps([
        for (var i = 0; i < 100; i++) item(source, 'line $i', due: DateTime(2025, 3, 11 + i % 7), kept: i.isEven, done: i % 5 == 0),
      ], day);
      expect(groups.values.expand((list) => list), hasLength(100));
      expect(day.asked, lessThan(2));
    });

    test('sorts by due day, narrows by person and words, and writes a list to paste', () {
      final older = meeting('older', 3), newer = meeting('newer', 10);
      final items = [
        item(older, 'Print the map', due: DateTime(2025, 3, 14), owner: 'Sam Park'),
        item(older, 'Call the office', due: DateTime(2025, 3, 10), owner: 'Jordan Lee'),
        item(older, 'Water the plants'),
        item(newer, 'Order\n seeds', due: DateTime(2025, 3, 13), owner: 'sam park'),
        item(newer, 'Clean the shed'),
      ];
      final groups = groupFollowUps(items, today);
      List<String> texts(FollowUpGroup group, [Map<FollowUpGroup, List<FollowUp>>? from]) =>
          [for (final item in (from ?? groups)[group]!) item.line.text];
      expect(texts(FollowUpGroup.thisWeek), ['Order\n seeds', 'Print the map']);
      expect(texts(FollowUpGroup.noDate), ['Clean the shed', 'Water the plants']);
      expect(followUpOwners(items), ['Jordan Lee', 'Sam Park']);

      final sam = groupFollowUps(items, today, owner: 'Sam Park', text: 'MAP older');
      expect(texts(FollowUpGroup.thisWeek, sam), ['Print the map']);
      expect(sam.values.expand((list) => list), hasLength(1));

      expect(
        followUpsText(groups.values.expand((list) => list), today),
        'Follow-ups\n\n'
        'Jordan Lee\n- Call the office (was due Mon, Mar 10)\n\n'
        'Sam Park\n- Order seeds (due Thu, Mar 13)\n- Print the map (due Fri, Mar 14)\n\n'
        'No owner\n- Clean the shed\n- Water the plants',
      );
    });
  });

  test('blocks history writes while a meeting is being updated', () {
    final active = meeting('working', 10);
    File(p.join(active.folder, workingFile)).writeAsStringSync(
      jsonEncode({
        'host': Platform.localHostname,
        'pid': pid,
        'what': 'transcribing',
      }),
    );
    expect(() => setMeetingSeries(active, 'Garden Planning'), throwsStateError);
    expect(readMeetingHistory(active).series, isEmpty);
    actions(active);
    expect(meetingBusy(active), contains('being transcribed'));
    expect(() => setActionDone(active, 'suggestion', true), throwsStateError);
    expect(readFollowUps(active).last.line.approved, isFalse);
  });

  test(
    'ranks exact transcript passages by matching words and returns a timestamp',
    () {
      final relevant = meeting(
        'planning',
        3,
        quote: 'We changed the garden watering process to mornings.',
        start: 34.5,
        guessed: true,
      );
      final newer = meeting('other', 10, quote: 'The garden has tulips.');
      final hits = findTranscriptReferences([
        newer,
        relevant,
      ], 'When did we decide to change the garden watering process?');
      expect(hits.first.meeting, relevant);
      expect(hits.first.start, 34.5);
      expect(hits.first.speaker, 'Riley Chen (unconfirmed)');
      expect(
        hits.first.quote,
        'We changed the garden watering process to mornings.',
      );
      expect(
        findTranscriptReferences([relevant], 'What time is the comet?'),
        isEmpty,
      );
    },
  );
}

/// A day that counts how often it is asked which year it is in.
class _CountingDay implements DateTime {
  _CountingDay(this._day);
  final DateTime _day;
  int asked = 0;

  @override
  int get year {
    asked++;
    return _day.year;
  }

  @override
  int get month => _day.month;
  @override
  int get day => _day.day;
  @override
  int get microsecondsSinceEpoch => _day.microsecondsSinceEpoch;
  @override
  bool get isUtc => _day.isUtc;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
