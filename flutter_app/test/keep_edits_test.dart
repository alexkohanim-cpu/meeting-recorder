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
    // The app's own summary, saved by 0.4, is still brought up to date.
    putMeetingNotes(meeting, generateMeetingNotes(meeting));
    editMeetingMetadata(folder.path, (metadata, save) {
      (metadata['recorderNotes'] as Map).remove('revision');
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
    // 0.4 saves the lines without the fields it does not know, and without the revision.
    editMeetingMetadata(folder.path, (metadata, save) {
      final notes = metadata['recorderNotes'] as Map<String, dynamic>..remove('revision');
      for (final line in notes['excerpts'] as List) {
        (line as Map).removeWhere((key, _) => const {'added', 'removed', 'owner', 'due'}.contains(key));
      }
      save();
    });
    final back = readMeeting(folder)!, notes = readMeetingNotes(back);
    expect(needsQuickSummary(back, notes), isTrue);
    putMeetingNotes(back, generateMeetingNotes(back, previous: notes));
    final now = readMeetingNotes(back)!;
    expect(now.ofKind(MeetingNoteKind.decision).map((e) => e.text), contains('Buy a second shed'));
    expect(now.ofKind(MeetingNoteKind.question).map((e) => e.text), [said[2]]);
  });
}
