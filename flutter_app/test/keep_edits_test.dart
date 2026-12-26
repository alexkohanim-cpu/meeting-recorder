import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';

const said = [
  'I will send the budget on Friday.',
  'We decided to use the new form.',
  'I will call the printer tomorrow.',
];

void main() {
  late Directory folder;

  Meeting write([List<String> lines = said]) {
    File('${folder.path}/transcript.json').writeAsStringSync(
      jsonEncode({
        'turns': [
          for (final (i, text) in lines.indexed) {'start': i * 10.0, 'end': i * 10.0 + 9, 'spk': i % 2, 'text': text},
        ],
        'names': {'0': 'Jordan Lee', '1': 'Sam Park'},
      }),
    );
    return readMeeting(folder)!;
  }

  MeetingNoteExcerpt line(int i, {MeetingNoteKind kind = MeetingNoteKind.action, String? summary}) => MeetingNoteExcerpt(
    id: '${kind.name}-$i-$summary',
    kind: kind,
    sourceText: said[i],
    start: i * 10.0,
    summary: summary,
  );

  MeetingNotes notes(Meeting meeting, List<MeetingNoteExcerpt> lines, {String personal = ''}) => MeetingNotes(
    sourceDigest: meetingNotesSourceDigest(meeting),
    template: MeetingNotesTemplate.general,
    excerpts: lines,
    personalNotes: personal,
  );

  /// Save the summary the way versions 0.3 and 0.4 do: they read what they know and write only that.
  void inVersion04({void Function(Map<String, dynamic> line)? line, String? mine, bool again = false, bool v03 = false}) =>
      editMeetingMetadata(folder.path, (metadata, save) {
        final notes = metadata['recorderNotes'] as Map<String, dynamic>;
        final lines = [
          for (final old in (notes['excerpts'] as List).cast<Map<String, dynamic>>())
            {
              for (final key in const ['id', 'kind', 'outcome', 'summary', 'relatedStarts', 'sourceText', 'start',
                'speaker', 'editedText', 'approved', 'hasSource'])
                if (old.containsKey(key) && !(v03 && const {'outcome', 'summary', 'relatedStarts'}.contains(key)))
                  key: old[key],
            },
        ];
        if (line != null) lines.forEach(line);
        metadata['recorderNotes'] = {
          'version': 1,
          'sourceDigest': notes['sourceDigest'],
          'template': notes['template'],
          'excerpts': [
            for (final l in lines)
              // Written again there: only lines it knows as edited or tracked stay, the rest is found again.
              if (!again || l['approved'] == true || l['editedText'] != null) l
              else if ('${l['sourceText']}'.contains('budget')) {...l, 'summary': 'As 0.4 puts it'},
          ],
          if (notes['suggestedTitle'] != null) 'suggestedTitle': notes['suggestedTitle'],
          if (mine ?? notes['personalNotes'] case final String text) 'personalNotes': text,
        };
        save();
      });

  setUp(() => folder = Directory.systemTemp.createTempSync('2026-01-05 0900 Keep edits '));
  tearDown(() => folder.deleteSync(recursive: true));

  test('writing the summary again keeps wording, owner, due day, ticks, added lines and my notes', () {
    final meeting = write();
    final before = notes(meeting, [
      line(0).copyWith(approved: true, owner: 'Riley Chen', due: DateTime(2026, 1, 9)),
      line(1, kind: MeetingNoteKind.decision).copyWith(editedText: 'New form from Monday'),
      line(2),
    ], personal: 'Ask about parking.');
    final fresh = notes(meeting, [line(0, summary: 'Send the budget'), line(1, kind: MeetingNoteKind.decision, summary: 'x')]);

    final kept = keepEdits(fresh, before, meeting);

    expect(kept.ofKind(MeetingNoteKind.action).single.owner, 'Riley Chen');
    expect(kept.ofKind(MeetingNoteKind.action).single.due, DateTime(2026, 1, 9));
    expect(kept.ofKind(MeetingNoteKind.decision).single.text, 'New form from Monday');
    expect(kept.excerpts.every((e) => e.hasSource), isTrue);
    expect(kept.personalNotes, 'Ask about parking.');
  });

  test('a removed line stays removed, whoever writes the summary next', () {
    final meeting = write();
    final before = notes(meeting, [line(2).copyWith(removed: true)]);
    final fresh = notes(meeting, [line(2, summary: 'Call the printer'), line(0)]);
    expect(keepEdits(fresh, before, meeting).shown.map((e) => e.start), [0.0]);
  });

  test('an edited line whose words are gone stays, without a link to the wrong moment', () {
    final before = notes(write(), [line(0).copyWith(approved: true), line(2).copyWith(approved: true)]);
    final changed = write([said[0], said[1], 'Something else was said here.']);
    final kept = keepEdits(notes(changed, const []), before, changed);
    expect([for (final e in kept.excerpts) (e.start, e.hasSource)], [(0.0, true), (20.0, false)]);
  });

  test('correcting a misheard word keeps a ticked, removed or edited line, and does not list it twice', () {
    const heard = [
      'I will send the garden budgit to everyone by Friday.',
      'We decided to open the green howse in April.',
      'I will call the printer about the postirs tomorrow.',
    ];
    final meeting = write(heard);
    putMeetingNotes(meeting, generateMeetingNotes(meeting));
    final [house, budget, posters] = readMeetingNotes(meeting)!.excerpts;
    setActionDone(meeting, budget.id, true);
    updateMeetingNote(meeting, house.id, (e) => e.copyWith(editedText: 'Greenhouse opens in April'));
    updateMeetingNote(meeting, posters.id, (e) => e.copyWith(removed: true));

    final corrected = write([
      for (final text in heard)
        text.replaceAll('budgit', 'budget').replaceAll('howse', 'house').replaceAll('postirs', 'posters'),
    ]);
    putMeetingNotes(corrected, generateMeetingNotes(corrected, previous: readMeetingNotes(corrected)));

    final now = readMeetingNotes(corrected)!;
    expect([for (final e in now.shown) (e.text, e.hasSource)], [
      ('Greenhouse opens in April', true),
      ('Send the garden budget to everyone by Friday', true),
    ]);
    expect(readFollowUps(corrected).single.done, isTrue);
    // And again, as another device or a later version does.
    expect(generateMeetingNotes(corrected, previous: now).toJson(), now.toJson());
  });

  group('in a transcript made again', () {
    Meeting timed(List<(double, String)> lines, {List<int>? speakers}) {
      File('${folder.path}/transcript.json').writeAsStringSync(
        jsonEncode({
          'turns': [
            for (final (i, (start, text)) in lines.indexed)
              {'start': start, 'end': start + 2, 'spk': speakers?[i] ?? 0, 'text': text},
          ],
          'names': {'0': 'Jordan Lee', '1': 'Sam Park'},
        }),
      );
      return readMeeting(folder)!;
    }

    /// Keep the lines about [kept], remove those about [removed], then transcribe the meeting again.
    MeetingNotes again(List<(double, String)> first, List<(double, String)> second,
        {List<String> kept = const [], List<String> removed = const [], List<int>? speakers}) {
      final meeting = timed(first, speakers: speakers);
      putMeetingNotes(meeting, generateMeetingNotes(meeting));
      for (final text in [...kept, ...removed]) {
        final id = readMeetingNotes(meeting)!.excerpts.singleWhere((e) => e.sourceText == text).id;
        updateMeetingNote(meeting, id, (e) => e.copyWith(approved: kept.contains(text), removed: removed.contains(text)));
      }
      final now = timed(second, speakers: speakers);
      putMeetingNotes(now, generateMeetingNotes(now, previous: readMeetingNotes(now)));
      final notes = readMeetingNotes(now)!;
      expect(generateMeetingNotes(now, previous: notes).toJson(), notes.toJson(), reason: 'writing it again changes nothing');
      return notes;
    }

    List<(String, bool, bool)> lines(MeetingNotes notes) =>
        [for (final e in notes.shown) (e.sourceText, e.approved, e.hasSource)];

    test('a word more or less and a little later is the same sentence', () {
      final notes = again(
        [(0, 'I will send the whole garden budget on Friday.'), (10, 'I will call the printer tomorrow.'), (20, 'I will order the seeds today.')],
        [(0.4, 'I will send the garden budget on Friday.'), (12, 'I will call the printer back tomorrow.'), (20.3, 'I will order the seeds today.')],
        kept: ['I will send the whole garden budget on Friday.', 'I will order the seeds today.'],
        removed: ['I will call the printer tomorrow.'],
      );
      expect(lines(notes), [
        ('I will send the garden budget on Friday.', true, true),
        ('I will order the seeds today.', true, true),
      ]);
      expect(notes.shown.map((e) => e.start), [0.4, 20.3]);
      expect(notes.shown.first.text, 'Send the garden budget on Friday');
    });

    test('a sentence that says something else is another one', () {
      const promise = 'I will send the draft report to Jordan.';
      for (final other in const [
        'I will send the draft report to Sam.', // another word in its place
        'I will not send the draft report to Jordan.',
        'I will send the 3 draft report to Jordan.',
        'I will send the draft report and the garden budget to Jordan.',
      ]) {
        final notes = again([(10, promise)], [(12, other)], removed: [promise]);
        expect(notes.excerpts.singleWhere((e) => e.removed).hasSource, isFalse, reason: other);
        expect(notes.excerpts.singleWhere((e) => e.removed).sourceText, promise);
      }
      // Too far away, or somebody else said it.
      expect(lines(again([(10, promise)], [(30, 'I will send the draft report to Jordan today.')], removed: [promise])),
          [('I will send the draft report to Jordan today.', false, true)]);
    });

    test('a sentence that was there before does not take the place of the one that is gone', () {
      const first = 'I will send the draft report.', second = 'I will send the draft report tomorrow.';
      final notes = again([(10, first), (13, second)], [(10, 'Something else was said here.'), (13, second)],
          removed: [first], speakers: [0, 1]);
      expect(notes.shown.map((e) => e.sourceText), contains(second));
    });
  });

  test('a line typed by hand survives and is saved with the meeting', () {
    final meeting = write();
    addMeetingNote(meeting, kind: MeetingNoteKind.action, text: 'Book the room', owner: 'Sam Park');
    final again = generateMeetingNotes(meeting, previous: readMeetingNotes(meeting));
    saveMeetingNotes(meeting, again);
    final read = readMeetingNotes(readMeeting(folder)!)!;
    final mine = read.shown.where((e) => e.added).single;
    expect((mine.text, mine.owner, mine.hasSource), ('Book the room', 'Sam Park', false));
    expect(read.excerpts.last == mine || read.ofKind(MeetingNoteKind.action).last.id == mine.id, isTrue);
  });

  test('a summary a language model wrote is not replaced by itself after version 0.4 saved it', () {
    final meeting = write();
    String id(String kind, String summary) =>
        sha256.convert(utf8.encode(jsonEncode([kind, 0.0, said[0], summary]))).toString();
    writeMeetingMetadataValue(folder.path, 'recorderNotes', {
      'version': 1,
      'sourceDigest': meetingNotesSourceDigest(meeting),
      'template': 'general',
      'excerpts': [
        for (final (kind, summary) in [('action', 'Send Riley the budget'), ('overview', 'The budget is nearly done')])
          {'id': id(kind, summary), 'kind': kind, 'summary': summary, 'sourceText': said[0], 'start': 0.0},
      ],
      'personalNotes': 'Ask about parking.',
    });
    final notes = readMeetingNotes(meeting)!;
    expect((notes.model, needsQuickSummary(meeting, notes)), ('a language model', false));
    // The app's own summary, written by 0.4, is still brought up to date.
    putMeetingNotes(meeting, generateMeetingNotes(meeting));
    editMeetingMetadata(folder.path, (metadata, save) {
      (metadata['recorderNotes'] as Map).remove('revision');
      metadata.remove('recorderNotesBeside');
      save();
    });
    expect(needsQuickSummary(meeting, readMeetingNotes(meeting)), isTrue);
  });

  test('a follow-up tracked in version 0.4 gets its owner and due day; one cleared here stays clear', () {
    final meeting = write();
    MeetingNoteExcerpt first() => readFollowUps(meeting).firstWhere((e) => e.line.sourceText == said[0]).line;
    writeMeetingMetadataValue(folder.path, 'recorderNotes', {
      'version': 1,
      'sourceDigest': meetingNotesSourceDigest(meeting),
      'template': 'general',
      'excerpts': [
        {'id': noteId(0, said[0]), 'kind': 'action', 'sourceText': said[0], 'start': 0.0, 'approved': true},
      ],
    });
    putMeetingNotes(meeting, generateMeetingNotes(meeting, previous: readMeetingNotes(meeting)));
    expect((first().approved, first().owner, first().due?.weekday), (true, 'Jordan Lee', DateTime.friday));
    updateMeetingNote(meeting, first().id, (e) => e.copyWith(owner: null, due: null));
    putMeetingNotes(meeting, generateMeetingNotes(meeting, previous: readMeetingNotes(meeting)));
    expect((first().owner, first().due), (null, null));
  });

  test('picking a passage for another heading keeps the line someone wrote about it', () {
    final meeting = write();
    putMeetingNotes(meeting, notes(meeting, [
      line(1, kind: MeetingNoteKind.decision),
      line(2, kind: MeetingNoteKind.overview),
    ].map((e) => MeetingNoteExcerpt(id: noteId(e.start, e.sourceText), kind: e.kind, sourceText: e.sourceText, start: e.start)).toList()));
    updateMeetingNote(meeting, noteId(10, said[1]), (e) => e.copyWith(editedText: 'New form from Monday, Riley has copies'));
    for (final i in [1, 2, 1]) {
      addMeetingNote(meeting, kind: MeetingNoteKind.action, text: said[i], start: i * 10.0, sourceText: said[i]);
    }
    expect([for (final e in readMeetingNotes(meeting)!.shown) (e.kind, e.text)], unorderedEquals([
      (MeetingNoteKind.decision, 'New form from Monday, Riley has copies'),
      (MeetingNoteKind.action, said[1]),
      (MeetingNoteKind.action, said[2]), // the app's own line moved
    ]));
    final again = generateMeetingNotes(meeting, previous: readMeetingNotes(meeting));
    expect(again.shown.where((e) => e.sourceText == said[1]), hasLength(2));
  });

  test('a typed or picked line survives a visit to version 0.4, which knows only edited and tracked lines', () {
    final meeting = write();
    addMeetingNote(meeting, kind: MeetingNoteKind.decision, text: 'Buy a second shed');
    addMeetingNote(meeting, kind: MeetingNoteKind.question, text: said[2], start: 20, sourceText: said[2]);
    // 0.4 saves the lines without the fields it does not know, and without the revision. This one was
    // saved by a version that kept no second copy of them.
    editMeetingMetadata(folder.path, (metadata, save) {
      metadata.remove('recorderNotesBeside');
      save();
    });
    inVersion04();
    final back = readMeeting(folder)!, notes = readMeetingNotes(back);
    expect(needsQuickSummary(back, notes), isTrue);
    putMeetingNotes(back, generateMeetingNotes(back, previous: notes));
    final now = readMeetingNotes(back)!;
    expect(now.ofKind(MeetingNoteKind.decision).map((e) => e.text), contains('Buy a second shed'));
    expect(now.ofKind(MeetingNoteKind.question).map((e) => e.text), [said[2]]);
  });

  group('a summary an older version saved', () {
    late Meeting meeting;
    MeetingNotes now() => readMeetingNotes(meeting)!;
    MeetingNoteExcerpt about(int i) => now().excerpts.firstWhere((e) => e.sourceText == said[i] && !e.added);

    setUp(() {
      meeting = write();
      putMeetingNotes(meeting, generateMeetingNotes(meeting));
      editMeetingNotes(meeting, (n) => MeetingNotes(
        sourceDigest: n!.sourceDigest,
        template: n.template,
        excerpts: n.excerpts,
        suggestedTitle: n.suggestedTitle,
        overview: 'The budget and the new form.',
        topics: const [MeetingTopic(title: 'Budget', start: 0), MeetingTopic(title: 'New form', start: 10)],
        model: 'a model',
      ));
      updateMeetingNote(meeting, about(0).id, (e) => e.copyWith(approved: true, owner: 'Riley Chen', due: DateTime(2026, 1, 9)));
      updateMeetingNote(meeting, about(2).id, (e) => e.copyWith(removed: true));
      addMeetingNote(meeting, kind: MeetingNoteKind.action, text: 'Book the room', owner: 'Sam Park');
    });

    test('has the owners, days, removed lines and parts back, and the words edited there', () {
      final before = now().toJson();
      inVersion04();
      expect(jsonEncode(readMeetingMetadata(folder.path)['recorderNotes']), isNot(contains('Riley Chen')));
      expect(now().toJson(), before);
      expect(needsQuickSummary(meeting, now()), isFalse);
      // Version 0.3 also leaves out the short wording, "put off" and "recommended", and the related moments.
      expect(jsonEncode(before), contains('"summary":"Send the budget on Friday"'));
      inVersion04(v03: true);
      expect(jsonEncode(readMeetingMetadata(folder.path)['recorderNotes']), isNot(contains('Send the budget')));
      expect(now().toJson(), before);

      inVersion04(mine: 'Typed there.', line: (l) {
        if (l['sourceText'] == said[0]) l['editedText'] = 'Budget goes out Friday';
        if (l['sourceText'] == said[1]) l['approved'] = true;
      });
      expect((about(0).text, about(0).owner, about(0).due), ('Budget goes out Friday', 'Riley Chen', DateTime(2026, 1, 9)));
      expect((about(1).approved, now().personalNotes), (true, 'Typed there.'));
      expect((now().overview, now().topics.length, now().model), ('The budget and the new form.', 2, 'a model'));
      expect(now().shown.map((e) => e.sourceText), isNot(contains(said[2])));
      expect(readFollowUps(meeting).map((e) => e.line.owner), containsAll(['Riley Chen', 'Sam Park']));
    });

    test('does not bring back an owner or a day someone cleared here, also when it is written again', () {
      inVersion04();
      updateMeetingNote(meeting, about(0).id, (e) => e.copyWith(owner: null, due: null));
      inVersion04();
      expect((about(0).owner, about(0).due), (null, null));
      inVersion04(again: true);
      expect(needsQuickSummary(meeting, now()), isTrue, reason: 'the older version wrote another summary');
      expect((now().overview, now().topics.length, now().model), (null, 0, null));
      putMeetingNotes(meeting, generateMeetingNotes(meeting, previous: now()));
      expect((about(0).approved, about(0).owner, about(0).due), (true, null, null));
      expect(now().shown.map((e) => e.sourceText), isNot(contains(said[2])), reason: 'removed here');
      expect(now().shown.where((e) => e.added).single.owner, 'Sam Park');
    });

    test('shows a removed line again only when someone edits or keeps it there', () {
      inVersion04(line: (l) {
        if (l['sourceText'] == said[2]) l['editedText'] = 'Call the printer on Monday';
      });
      expect(now().shown.map((e) => e.text), contains('Call the printer on Monday'));
    });

    test('is the same file on two devices that change the same thing next', () {
      inVersion04();
      final file = File('${folder.path}/meeting.json'), there = file.readAsStringSync();
      String next() {
        file.writeAsStringSync(there);
        updateMeetingNote(meeting, about(1).id, (e) => e.copyWith(approved: true));
        return file.readAsStringSync();
      }
      expect(next(), next());
    });
  });
}
