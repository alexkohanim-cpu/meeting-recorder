import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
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
}
