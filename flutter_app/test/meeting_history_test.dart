import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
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

  test('carries reviewed actions without duplicating them and can complete and reopen', () {
    final source = meeting('earlier', 3);
    final target = meeting('current', 10);
    actions(source);
    final item = meetingFollowUps([source]).single;
    expect(item.excerpt.id, 'accepted');
    expect(item.sourceCurrent, isTrue);
    carryFollowUp(target, item);
    carryFollowUp(target, item);

    final history = readMeetingHistory(target);
    expect(history.carryovers, hasLength(1));
    expect(history.includes(item.source, [item]), isTrue);
    final renamedSource = FollowUpSource(
      'synced-id',
      source.started,
      item.excerpt.id,
    );
    expect(history.includes(renamedSource, []), isFalse);
    expect(history.carryovers.single.sameAction(renamedSource), isTrue);
    setFollowUpCompleted(item, true);
    expect(meetingFollowUps([source]).single.completed, isTrue);
    setFollowUpCompleted(item, false);
    expect(meetingFollowUps([source]).single.completed, isFalse);
  });

  test('keeps conflicting copies distinct, even when action IDs match', () {
    final current = meeting('current', 10);
    final original = meeting('earlier', 3);
    final conflict = meeting('earlier-conflict-0123456789', 3);
    actions(original);
    actions(conflict);
    final all = meetingFollowUps([original, conflict]);
    expect(all, hasLength(2));
    final first = all.singleWhere(
      (item) => item.meeting.folder == original.folder,
    );
    final second = all.singleWhere(
      (item) => item.meeting.folder == conflict.folder,
    );
    setFollowUpCompleted(first, true);
    carryFollowUp(current, second);

    final updated = meetingFollowUps([original, conflict]);
    final history = readMeetingHistory(current);
    expect(history.includes(first.source, updated), isFalse);
    expect(history.includes(second.source, updated), isTrue);
    expect(updated.singleWhere((item) => item.completed).meeting, original);
  });

  test('keeps a prior carryover marked across device timezone offsets', () {
    final origin = meeting('original-folder', 3);
    actions(origin);
    final item = meetingFollowUps([origin]).single;
    final history = MeetingHistory(
      carryovers: [
        FollowUpSource(
          origin.id,
          origin.started.add(const Duration(hours: 8)),
          item.excerpt.id,
        ),
      ],
    );
    expect(history.includes(item.source, [item]), isTrue);
  });

  test('will not carry a recap after the source transcript changes', () {
    final origin = meeting(
      'earlier',
      3,
      quote: 'Bring a drawing of the new garden path.',
    );
    final target = meeting('current', 10);
    actions(origin);
    final item = meetingFollowUps([origin]).single;
    expect(item.sourceCurrent, isTrue);
    final transcript = File(p.join(origin.folder, 'transcript.json'));
    transcript.writeAsStringSync(
      transcript.readAsStringSync().replaceFirst('garden path', 'garden fence'),
    );
    expect(() => carryFollowUp(target, item), throwsStateError);
    expect(readMeetingHistory(target).carryovers, isEmpty);
    expect(
      meetingFollowUps([readMeeting(Directory(origin.folder))!])
          .single
          .sourceCurrent,
      isFalse,
    );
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
