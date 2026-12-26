import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/local_recap.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';

void main() {
  late Directory folder;
  late Meeting meeting;
  setUp(() {
    folder = Directory.systemTemp.createTempSync('local-recap-');
    meeting = Meeting(
      folder.path,
      DateTime(2026),
      'Workshop',
      110,
      [
        {'start': 2.0, 'text': 'Should we reserve a bus for the workshop?'},
        {
          'start': 14.0,
          'text': "Let's go with the central library for the workshop.",
        },
        {
          'start': 24.0,
          'text': 'Agreed. The central library has accessible entrances.',
        },
        {
          'start': 56.0,
          'text': 'I will send the workshop invitation probably on Wednesday.',
          'spk': 1,
        },
        {
          'start': 72.0,
          'text': "Let's defer the bus reservation until we know attendance.",
        },
      ],
      {'1': 'Jordan Lee'},
      {},
    );
  });
  tearDown(() => folder.deleteSync(recursive: true));
  void progress(int i, int n) {}
  Map<String, Object> item(String kind, String text, List<int> ids) => {
    'kind': kind,
    'text': text,
    'sources': ids,
  };
  String result(List<Map<String, Object>> items) =>
      jsonEncode({'title': 'Central library workshop', 'items': items});
  test(
    'grounds a decision across speakers and preserves qualified commitments',
    () async {
      final notes = await generateLocalRecap(
        meeting,
        null,
        (prompt) async => result([
          item('decision', 'Use the central library for the workshop.', [2, 3]),
          item(
            'action',
            'Jordan Lee will send the workshop invitation Wednesday.',
            [4],
          ),
          item('question', 'Should we reserve a bus for the workshop?', [1]),
          item('recommendation', 'Reserve a bus for the workshop.', [1, 5]),
          item(
            'deferred',
            'Bus reservation deferred until attendance is known.',
            [1, 5],
          ),
        ]),
        progress,
      );
      final choice = notes.excerpts.singleWhere(
        (e) => e.kind == MeetingNoteKind.decision,
      );
      expect(choice.start, 14);
      expect(choice.relatedStarts, [24.0]);
      expect(choice.sourceText, contains('Agreed'));
      expect(
        notes.excerpts.where((e) => e.kind == MeetingNoteKind.recommendation),
        isEmpty,
      );
      expect(
        notes.excerpts
            .where((e) => e.kind == MeetingNoteKind.action)
            .single
            .text,
        contains('probably'),
      );
      expect(
        notes.excerpts.where((e) => e.kind == MeetingNoteKind.deferred),
        hasLength(1),
      );
      expect(
        notes.excerpts.where((e) => e.kind == MeetingNoteKind.question),
        isEmpty,
      );
      expect(notes.suggestedTitle, 'Central library workshop');
    },
  );

  test('refuses invalid citations, fictitious owners, dates and a proposal without assent', () async {
    await expectLater(
      generateLocalRecap(
        meeting,
        null,
        (_) async => result([
          item('decision', 'Use the central library for the workshop.', [2]),
          item('decision', 'Central library decision Friday.', [2, 3]),
          item('overview', 'Central library meeting.', [0]),
          item('overview', 'Central library meeting.', [99]),
          item(
            'action',
            'Sam Park will send the invitation probably on Wednesday.',
            [4],
          ),
          item('decision', 'Reserve the workshop bus.', [1, 5]),
        ]),
        progress,
      ),
      throwsFormatException,
    );
    expect(readMeetingNotes(meeting), isNull);
  });

  test('concurrent note edits win over an older model request', () async {
    final initial = generateMeetingNotes(meeting);
    saveMeetingNotes(meeting, initial);
    final refreshed = await generateLocalRecap(
      meeting,
      initial,
      (_) async => result([
        item('decision', 'Use the central library for the workshop.', [2, 3]),
      ]),
      progress,
    );
    saveMeetingNotes(
      meeting,
      initial.copyWith(personalNotes: 'Keep my correction'),
    );
    expect(
      () => saveMeetingNotes(
        meeting,
        refreshed,
        checkPrevious: true,
        previous: initial,
      ),
      throwsA(isA<RecapChanged>()),
    );
    expect(readMeetingNotes(meeting)!.personalNotes, 'Keep my correction');
  });

  test(
    'long transcripts use a final ranking pass and keep original evidence',
    () async {
      for (int i = 0; i < 30; i++) {
        meeting.turns.add({
          'start': 110.0 + i,
          'text': 'Garden space and workshop access. ' * 10,
        });
      }
      var passes = 0;
      final notes = await generateLocalRecap(meeting, null, (prompt) async {
        passes++;
        if (prompt.contains('Rank the most consequential')) {
          return result([
            item('decision', 'Invented wording.', [1]),
          ]);
        }
        if (prompt.contains('accessible entrances')) {
          return result([
            item('decision', 'Use the central library for the workshop.', [
              2,
              3,
            ]),
          ]);
        }
        return result([]);
      }, progress);
      expect(passes, greaterThan(2));
      expect(
        notes.excerpts.first.text,
        'Use the central library for the workshop.',
      );
      expect(notes.excerpts.first.relatedStarts, [24.0]);
    },
  );

  test('keeps owners, due days, added and removed lines', () async {
    saveMeetingNotes(meeting, generateMeetingNotes(meeting));
    final promise = readMeetingNotes(meeting)!.ofKind(MeetingNoteKind.action).single;
    updateMeetingNote(meeting, promise.id, (e) => e.copyWith(owner: 'Sam Park', due: DateTime(2026, 1, 7), approved: true));
    addMeetingNote(meeting, kind: MeetingNoteKind.action, text: 'Book the piano.');
    final deferred = readMeetingNotes(meeting)!.ofKind(MeetingNoteKind.deferred).single;
    updateMeetingNote(meeting, deferred.id, (e) => e.copyWith(removed: true));

    final notes = await generateLocalRecap(
      meeting,
      readMeetingNotes(meeting),
      (_) async => result([
        item('decision', 'Use the central library for the workshop.', [2, 3]),
        item('action', 'Jordan Lee will probably send the workshop invitation Wednesday.', [4]),
        item('deferred', 'Bus reservation deferred until attendance is known.', [5]),
      ]),
      progress,
      model: 'made-up-4b',
    );

    final actions = notes.ofKind(MeetingNoteKind.action).toList();
    expect([for (final e in actions) (e.owner, e.due)], [('Sam Park', DateTime(2026, 1, 7)), (null, null)]);
    expect(actions.last.text, 'Book the piano.');
    expect(notes.ofKind(MeetingNoteKind.deferred), isEmpty);
    expect(notes.model, 'made-up-4b');
  });

  test('an interrupted model cannot replace a saved summary', () async {
    final old = generateMeetingNotes(meeting);
    saveMeetingNotes(meeting, old);
    await expectLater(
      generateLocalRecap(meeting, old, (_) async => '{"items":[', progress),
      throwsFormatException,
    );
    expect(readMeetingNotes(meeting)!.toJson(), old.toJson());
  });
}
