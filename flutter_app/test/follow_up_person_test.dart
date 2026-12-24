// Who has to do a follow-up: worked out from the names the meeting's voices have now, in one place.
import 'dart:collection';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/library_index.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';

typedef Said = (int voice, String text);

void main() {
  late Directory root, folder;
  setUp(() {
    root = Directory.systemTemp.createTempSync('who-');
    folder = Directory('${root.path}/2026-01-05_090000')..createSync();
  });
  tearDown(() => root.deleteSync(recursive: true));

  const paint = "I'll order the paint for the library shelves.";
  const talk = <Said>[
    (0, 'The reading room opens again in spring.'),
    (1, paint),
    (0, 'The bakery sent three samples of the new bread.'),
  ];

  /// The transcript as someone saved it: naming a voice writes this file again. [automatic]: names the
  /// app knows from earlier meetings, as sure as typed ones.
  Meeting write(
    List<Said> said, {
    Map<String, String> names = const {},
    Map<String, double> guessed = const {},
    Map<String, String> automatic = const {},
  }) {
    File('${folder.path}/transcript.json').writeAsStringSync(
      jsonEncode({
        'title': 'Reading room',
        'seconds': said.length * 10.0,
        'turns': [
          for (final (i, (voice, text)) in said.indexed)
            {'start': i * 10.0, 'end': i * 10.0 + 8, 'spk': voice, 'text': text},
        ],
        'names': names,
        'guessed': guessed,
        'automaticNames': automatic,
      }),
    );
    return readMeeting(folder)!;
  }

  /// A summary of [said] with its follow-ups kept, as after a tap on Keep.
  Meeting kept(List<Said> said, {Map<String, String> names = const {}, Map<String, double> guessed = const {}}) {
    final meeting = write(said, names: names, guessed: guessed);
    final notes = generateMeetingNotes(meeting);
    saveMeetingNotes(
      meeting,
      notes.copyWith(
        excerpts: [
          for (final line in notes.excerpts) line.kind == MeetingNoteKind.action ? line.copyWith(approved: true) : line,
        ],
      ),
    );
    return meeting;
  }

  String copied(Meeting meeting) => followUpsText(readFollowUps(meeting), DateTime(2026, 1, 7));

  test('a promise by a voice without a name says which voice, as the transcript calls it', () {
    final meeting = kept(talk, names: {'0': 'Jordan Lee'});
    expect(exportMeetingNotes(meeting, readMeetingNotes(meeting)!), contains('- Speaker 2: Order the paint for the library shelves\n'));
    expect(recapPreview(meeting), 'Speaker 2: Order the paint for the library shelves');
  });

  test('naming the voice later puts the name on a line already kept', () {
    kept(talk, names: {'0': 'Jordan Lee'});
    final named = write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    expect(copied(named), 'Follow-ups\n\nSam Park\n- Order the paint for the library shelves');
    expect(recapPreview(named), isNull, reason: 'the summary is from before the change');
    expect(LibraryEntry.of(named).summary, contains('Sam Park: Order the paint for the library shelves'));
  });

  test('correcting a wrong name moves the kept line to the right person', () {
    kept(talk, names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
    final corrected = write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    expect(copied(corrected), 'Follow-ups\n\nSam Park\n- Order the paint for the library shelves');
    final [item] = readFollowUps(corrected);
    expect(groupFollowUps([item], DateTime(2026, 1, 7), owner: 'Riley Chen').values.expand((e) => e), isEmpty);
    expect(groupFollowUps([item], DateTime(2026, 1, 7), owner: 'Sam Park').values.expand((e) => e), [item]);
  });

  test('a corrected name does not come back when a missing word is added as well', () {
    kept(const [(0, "I'll print map of the flower beds for the parents.")], names: {'0': 'Riley Chen'});
    final corrected = write(const [(0, "I'll print the map of the flower beds for the parents.")], names: {'0': 'Sam Park'});
    putMeetingNotes(corrected, generateMeetingNotes(corrected), automatic: true); // the app does this by itself
    final [item] = readFollowUps(corrected);
    expect((item.who!.label, item.open, item.line.hasSource), ('Sam Park', true, true));
  });

  test('a passage given to someone else, or cut in two, takes its follow-up along', () {
    const names = {'0': 'Jordan Lee', '1': 'Riley Chen'};
    kept(talk, names: names);
    expect(copied(write([talk[0], (0, paint), talk[2]], names: names)), contains('Jordan Lee\n- Order the paint'));
    final file = File('${folder.path}/transcript.json');
    final data = jsonDecode(file.readAsStringSync()) as Map;
    data['turns'] = [
      {'start': 0.0, 'end': 10.4, 'spk': 0, 'text': 'The reading room opens again in spring. Right.'},
      {'start': 10.4, 'end': 18.0, 'spk': 1, 'text': '$paint Is Friday fine?'},
    ];
    file.writeAsStringSync(jsonEncode(data));
    expect(copied(readMeeting(folder)!), contains('Riley Chen\n- Order the paint'));
  });

  /// Who has each follow-up of [said], as the app shows it.
  List<String?> who(List<Said> said, {Map<String, String> names = const {}, Map<String, double> guessed = const {}}) =>
      [for (final item in readFollowUps(kept(said, names: names, guessed: guessed))) item.who?.label];

  test('a name the app only suggests has a question mark, until someone confirms it', () {
    final meeting = kept(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'}, guessed: {'1': .7});
    expect(exportMeetingNotes(meeting, readMeetingNotes(meeting)!), contains('- Sam Park?: Order the paint for the library shelves\n'));
    expect(copied(meeting), 'Follow-ups\n\nSam Park?\n- Order the paint for the library shelves');
    expect(readFollowUps(meeting).single.who!.voice, 1, reason: 'a tap asks about that voice');
    // Known from earlier meetings: as sure as a typed name.
    final known = write(talk, names: {'1': 'Sam Park'}, guessed: {'1': .9}, automatic: {'1': 'Sam Park'});
    expect(readFollowUps(known).single.who!.label, 'Sam Park');
    final confirmed = write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    expect(readFollowUps(confirmed).single.who!.label, 'Sam Park');
  });

  test('reworded, dated and kept lines still follow the voice', () {
    kept(talk, names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
    final before = readFollowUps(readMeeting(folder)!).single;
    updateMeetingNote(
      before.meeting,
      before.line.id,
      // As the edit window saves it, with the name it showed.
      (line) => FollowUpPeople(before.meeting)
          .give(line, before.who!.label)
          .copyWith(editedText: 'Paint: ask for two samples', due: DateTime(2026, 1, 9), approved: true),
    );
    write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    final after = readFollowUps(readMeeting(folder)!).single;
    expect((after.who!.label, after.line.text), ('Sam Park', 'Paint: ask for two samples'));
  });

  group('a name put on a line by hand', () {
    /// The only follow-up with [owner] typed into the edit window.
    FollowUp given(Meeting meeting, String? owner) {
      updateMeetingNote(
        meeting,
        readFollowUps(meeting).single.line.id,
        (line) => FollowUpPeople(meeting).give(line, owner).copyWith(approved: true),
      );
      return readFollowUps(meeting).single;
    }

    test('stays, whatever the voice is called later', () {
      expect(given(kept(talk, names: {'0': 'Jordan Lee'}), 'Riley Chen').who!.label, 'Riley Chen');
      write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
      expect(readFollowUps(readMeeting(folder)!).single.who!.label, 'Riley Chen');
      // Also when the voice had that very name by mistake on the day the summary was written.
      kept(talk, names: {'1': 'Riley Chen'});
      final corrected = write(talk, names: {'1': 'Sam Park'});
      expect(readFollowUps(corrected).single.who!.label, 'Sam Park');
      expect(given(corrected, 'Riley Chen').who!.label, 'Riley Chen');
    });

    test('stays also when it is the name of whoever said it', () {
      const tags = [(0, 'We need to order more name tags for the volunteers.'), (1, 'The bakery sent bread.')];
      final meeting = kept(tags, names: {'0': 'Jordan Lee'});
      expect(readFollowUps(meeting).single.who, isNull);
      expect(given(meeting, 'Jordan Lee').who!.label, 'Jordan Lee');
      final corrected = write(tags, names: {'0': 'Riley Chen'});
      expect(readFollowUps(corrected).single.who!.label, 'Jordan Lee');
    });

    test('stays also when an earlier version saved it, next to the same speaker', () {
      const ask = [(0, 'Can you send me the map of the flower beds?'), (1, 'The bakery sent bread.')];
      final meeting = kept(ask, names: {'0': 'Jordan Lee'});
      updateMeetingNote(meeting, readFollowUps(meeting).single.line.id, (line) => line.copyWith(owner: 'Jordan Lee', speaker: 'Jordan Lee'));
      expect(readFollowUps(meeting).single.who!.label, 'Jordan Lee');
    });

    test('can be taken off, and nobody has it then', () {
      final item = given(kept(talk, names: {'1': 'Sam Park'}), null);
      expect(item.who, isNull);
      expect(item.saidBy!.label, 'Sam Park');
      expect(copied(item.meeting), 'Follow-ups\n\nNo owner\n- Order the paint for the library shelves (said by Sam Park)');
    });

    test('is the same person with other capitals or two spaces', () {
      final item = given(kept(talk, names: {'0': 'Sam Park'}), 'sam  park');
      expect(item.who!.label, 'Sam Park');
      expect(item.who!.isYou('Sam Park'), isTrue);
      // A phone types ’ in a name that has ' in the transcript.
      final phone = given(kept(talk, names: {'0': "Sam O'Park"}), 'Sam O’Park');
      expect(phone.who!.label, "Sam O'Park");
      expect(phone.who!.isYou('Sam O’Park'), isTrue);
    });

    test('Speaker 2 is the voice with that number', () {
      final meeting = write(talk, names: {'0': 'Jordan Lee'});
      final added = addMeetingNote(meeting, kind: MeetingNoteKind.action, text: 'Wash the brushes', owner: 'Speaker 2').excerpts.last;
      expect(FollowUpPeople(meeting).whoHas(added)!.voice, 1);
      final named = write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
      expect(FollowUpPeople(named).whoHas(added)!.label, 'Sam Park');
    });
  });

  test('two people with one first name: that name alone is neither of them', () {
    Meeting two(Map<String, String> names) => write(talk, names: names);
    FollowUpPerson typed(Meeting meeting) => FollowUpPeople(
      meeting,
    ).whoHas(addMeetingNote(meeting, kind: MeetingNoteKind.action, text: 'Wash the brushes', owner: 'sam').excerpts.last)!;
    final one = typed(two({'0': 'Jordan Lee', '1': 'Sam Park'}));
    expect((one.isSame('Sam Park'), one.isYou('Sam Park'), one.isSame('Jordan Lee')), (true, true, false));
    final both = typed(two({'0': 'Sam Chen', '1': 'Sam Park'}));
    expect((both.isSame('Sam Park'), both.isSame('Sam Chen'), both.isSame('Sam')), (false, false, true));
    final other = typed(two({'0': 'Sam Chen', '1': 'Jordan Lee'}));
    expect((other.isSame('Sam Park'), other.isSame('Sam Chen')), (false, true), reason: 'the Sam who was there');
    expect(typed(two({'0': 'Jordan Lee'})).isSame('Sam Park'), isTrue, reason: 'no other Sam in that meeting');
  });

  test('a request belongs to whoever was asked, and to nobody when that is not known', () {
    const names = {'0': 'Jordan Lee', '1': 'Sam Park', '2': 'Riley Chen'};
    const ask = [
      (0, 'Riley, can you print the map of the flower beds?'),
      (2, 'The beds are all on one page.'),
      (1, 'The bakery sent three samples of the new bread.'),
    ];
    expect(who(ask, names: names), ['Riley Chen']);
    expect(who(ask, names: names, guessed: {'2': .6}), ['Riley Chen?']);
    // A language model can point at the question and the answer.
    const answered = [
      (0, 'Can you print the map of the flower beds?'),
      (2, "Sure, I'll do that."),
      (1, 'The bakery sent three samples of the new bread.'),
    ];
    FollowUpPerson? from(List<int> quotes) => FollowUpPeople(write(answered, names: names)).whoHas(
      MeetingNoteExcerpt(
        id: 'map',
        kind: MeetingNoteKind.action,
        sourceText: [for (final i in quotes) answered[i].$2].join('\n'),
        start: quotes.first * 10,
        relatedStarts: [for (final i in quotes.skip(1)) i * 10],
        summary: 'Print the map of the flower beds',
      ),
    );
    expect(from([0, 1])!.label, 'Riley Chen');
    expect(from([0]), isNull);
    const open = [
      (0, 'We need to order more name tags for the volunteers.'),
      (1, 'The bakery sent three samples of the new bread.'),
      (2, 'The beds are all on one page.'),
    ];
    final item = readFollowUps(kept(open, names: names)).single;
    expect((item.who, item.saidBy!.label), (null, 'Jordan Lee'));
    expect(recapPreview(item.meeting), 'Follow-up: Order more name tags for the volunteers');
    expect(exportMeetingNotes(item.meeting, readMeetingNotes(item.meeting)!), contains('- Order more name tags for the volunteers (said by Jordan Lee)\n'));
  });

  test('of several sentences, the one the line is about says who has it', () {
    const sheds = 'Paint the two garden sheds', garden = 'Send the budget for the spring garden';
    for (final (said, short, person) in [
      ("We need to paint the two garden sheds, and I'll do that.", sheds, 'Jordan Lee'),
      ("The budget for the spring garden is late. I'll send it tomorrow.", garden, 'Jordan Lee'),
      ('We are out of name tags for the volunteers. I can order more tomorrow.', 'Order more name tags for the volunteers', 'Jordan Lee'),
      ("I'll order the tags. We are out of name tags for all of the volunteers.", 'Order name tags for the volunteers', 'Jordan Lee'),
      ("After the spring garden day with all of the volunteers I'll order new paint.", null, 'Jordan Lee'),
      ('The map of the beds has no pond yet. Riley, can you fix that?', 'Add the pond to the map of the beds', 'Riley Chen'),
      // Not the speaker's, although the speaker promises something as well.
      ("I'll do that. We also need to paint the two garden sheds.", sheds, null),
      ("Riley said she'll paint the two garden sheds. I'll call the painter.", sheds, null),
      ("She'll paint it. I'll send the minutes.", 'Paint the shelves', null),
      ("Can you paint the two garden sheds? I'll do the rest.", sheds, null),
      ("Can you paint the two garden sheds? I'll do it if you cannot.", sheds, null),
    ]) {
      final meeting = write([(0, said), (1, 'The bakery sent bread.')], names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
      final line = MeetingNoteExcerpt(id: 'x', kind: MeetingNoteKind.action, sourceText: said, start: 0, summary: short);
      expect(FollowUp(meeting, line).who?.label, person, reason: said);
    }
  });

  test('what is not a promise names nobody, also in a line a language model wrote', () {
    for (final (said, short) in [
      ('Let me know when the paint for the shelves is here.', 'Report when the paint arrives'),
      ('I can see that the shelves need new paint.', 'Get new paint for the shelves'),
      ('I have to say the shelves look old without paint.', 'Paint the shelves'),
    ]) {
      final meeting = write([(0, said)], names: {'0': 'Jordan Lee'});
      final line = MeetingNoteExcerpt(id: 'x', kind: MeetingNoteKind.action, sourceText: said, start: 0, summary: short);
      final item = FollowUp(meeting, line);
      expect((item.who?.label, item.saidBy?.label), (null, 'Jordan Lee'), reason: said);
    }
    for (final said in ["I'll swing by for the paint.", 'I can order the paint.', "Let me see if there is paint left."]) {
      final meeting = write([(0, said)], names: {'0': 'Jordan Lee'});
      final line = MeetingNoteExcerpt(id: 'x', kind: MeetingNoteKind.action, sourceText: said, start: 0, summary: 'Get paint');
      expect(FollowUp(meeting, line).who?.label, 'Jordan Lee', reason: said);
    }
  });

  test('"make sure to" and "please" are part of the promise or request they stand in', () {
    for (final (said, person) in [
      ("I'll make sure to print the map of the beds.", 'Jordan Lee'),
      ("I'll also remember to print the map of the beds.", 'Jordan Lee'),
      ('Riley will be sure to print the map of the beds.', 'Riley Chen'),
      ('Riley, could you please print the map of the beds?', 'Riley Chen'),
      ('Riley, please make sure to print the map of the beds.', 'Riley Chen'),
      ('Please make sure to print the map of the beds.', null),
      ("I'll book the van, so please print the map of the beds.", null),
    ]) {
      final meeting = write([(0, said), (1, 'The bakery sent bread.')], names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
      final line = MeetingNoteExcerpt(id: 'x', kind: MeetingNoteKind.action, sourceText: said, start: 0, summary: 'Print the map of the beds');
      expect(FollowUp(meeting, line).who?.label, person, reason: said);
    }
  });

  test('the words alone name the person the app found on the day it wrote the summary', () {
    var lines = 0;
    for (final start in ["I'll", 'I can', 'Let me', 'Riley will', 'Riley, can you', 'Riley, please', 'Can you', 'We need to']) {
      for (final more in ['', 'also ', 'please ', 'make sure to ', 'go ahead and ']) {
        final meeting = write([
          (0, '$start ${more}send the opening hours to the printer.'),
          (1, 'The bakery sent bread.'),
        ], names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
        for (final line in generateMeetingNotes(meeting).ofKind(MeetingNoteKind.action)) {
          lines++;
          final again = FollowUpPeople(meeting).whoHas(line.copyWith(owner: null, speaker: null));
          expect(again?.label, line.owner, reason: line.sourceText);
        }
      }
    }
    expect(lines, greaterThan(30));
  });

  /// Who has "Print the map of the beds", as a summary puts it, when Jordan Lee says [said].
  String? printing(String said, {String? owner, String? speaker}) {
    final meeting = write([(0, said), (1, 'The bakery sent bread.')], names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
    final line = MeetingNoteExcerpt(
      id: 'x',
      kind: MeetingNoteKind.action,
      sourceText: said,
      start: 0,
      summary: 'Print the map of the beds',
      owner: owner,
      speaker: speaker,
    );
    return FollowUp(meeting, line).who?.label;
  }

  test('a promise the speaker only quotes is not the speaker\'s', () {
    for (final (said, person) in [
      ('Pat wrote back, "I will print the map of the beds."', null),
      ('He said, "The beds are done and I\'ll print the map of the beds."', null),
      ("And she goes, 'I'll print the map of the beds.'", null),
      ('Pat told me I will print the map of the beds.', null),
      ("Riley told Pat I'll print the map of the beds.", null),
      ('Pat said sure, I will print the map of the beds.', null),
      ("Pat replied, I'll print the map of the beds.", null),
      ("He's like, okay, sure, I'll print the map of the beds.", null),
      ("I'll print the map of the beds, she said.", null),
      ("I don't think I'll print the map of the beds.", null),
      // The speaker's own words.
      ("I told Pat I'll print the map of the beds.", 'Jordan Lee'),
      ("Like I said, I'll print the map of the beds.", 'Jordan Lee'),
      ("As Riley said, I'll print the map of the beds.", 'Jordan Lee'),
      ("That said, I'll print the map of the beds.", 'Jordan Lee'),
      ("Pat replied. I'll print the map of the beds.", 'Jordan Lee'),
      ("The \"old\" one is gone, 'cause it rained, so I'll print the map of the beds.", 'Jordan Lee'),
      ('I’ll print the map of the beds.', 'Jordan Lee'),
    ]) {
      expect(printing(said), person, reason: said);
      // Also when the summary has the speaker's name on it.
      expect(printing(said, owner: 'Jordan Lee', speaker: 'Jordan Lee'), person, reason: 'saved: $said');
    }
  });

  test('what the speaker leaves to someone else is not the speaker\'s', () {
    for (final (said, person) in [
      ("I'll need you to print the map of the beds.", null),
      ("I'll need Riley to print the map of the beds.", 'Riley Chen'),
      ('Riley, I will need you to print the map of the beds.', 'Riley Chen'),
      ("I'll need the map of the beds from Riley by Friday.", null),
      ("I'll ask Pat to print the map of the beds.", null),
      ("I'll have Riley print the map of the beds.", null),
      ("I'll make sure the office prints the map of the beds.", null),
      ("I'll see if Riley can print the map of the beds.", null),
      ("I'll be out on Friday, so someone else has to print the map of the beds.", null),
      ("I'll water the beds and Riley prints the map of the beds.", null),
      ("I'll send the file to Riley to print the map of the beds.", null),
      // The speaker does it, whoever else is in the sentence.
      ("I'll call Riley and print the map of the beds.", 'Jordan Lee'),
      ("I'll get with Riley to print the map of the beds.", 'Jordan Lee'),
      ("I'll make sure Riley gets the map of the beds in print.", 'Jordan Lee'),
      ("I'll print the map of the beds so Riley can print more.", 'Jordan Lee'),
      ("I'll give the map of the beds a quick print.", 'Jordan Lee'),
      ("I'll help you print the map of the beds.", 'Jordan Lee'),
    ]) {
      expect(printing(said), person, reason: said);
      expect(printing(said, owner: 'Jordan Lee', speaker: 'Jordan Lee'), person, reason: 'saved: $said');
    }
  });

  group('a line a language model wrote', () {
    const names = {'0': 'Jordan Lee', '1': 'Sam Park'};
    const agreed = <Said>[
      (0, 'Can you print the map of the flower beds?'),
      (1, "Sure, I'll print the map of the flower beds tonight."),
    ];

    /// The follow-up "Print the map of the flower beds" about all of [said], saved with the [owner] the
    /// model named, and read again.
    FollowUp model(List<Said> said, String? owner, {Map<String, String> names = names, Map<String, double> guessed = const {}}) {
      final meeting = write(said, names: names, guessed: guessed);
      saveMeetingNotes(
        meeting,
        MeetingNotes(
          sourceDigest: meetingNotesSourceDigest(meeting),
          template: MeetingNotesTemplate.general,
          model: 'made-up:20b',
          excerpts: [
            MeetingNoteExcerpt(
              id: 'map',
              kind: MeetingNoteKind.action,
              sourceText: [for (final (_, text) in said) text].join('\n'),
              start: 0,
              relatedStarts: [for (var i = 1; i < said.length; i++) i * 10.0],
              speaker: guessed.containsKey('0') ? null : names['0'],
              summary: 'Print the map of the flower beds',
              owner: owner,
            ),
          ],
        ),
      );
      return readFollowUps(meeting).single;
    }

    /// The same line after a tap on Keep.
    FollowUp keep(FollowUp item) {
      updateMeetingNote(item.meeting, item.line.id, FollowUpPeople(item.meeting).kept);
      return readFollowUps(item.meeting).single;
    }

    test('is for whoever promised it, not for whom the model named by mistake', () {
      const said = [(0, "I'll print the map of the flower beds for Sam.")];
      expect(model(said, 'Sam Park').who!.label, 'Jordan Lee');
      expect(keep(model(said, 'Sam Park')).who!.label, 'Jordan Lee', reason: 'a tap on Keep changes nobody');
      expect(keep(model(agreed, 'Jordan Lee')).who!.label, 'Sam Park', reason: 'Jordan only asked');
      // The model knows better when the promise is about something else, or says little.
      for (final said in const <List<Said>>[
        [(0, "I'll bring the paper, and the map of the flower beds is still not in print.")],
        [(0, "I'll print the posters and you print the map of the flower beds.")],
        [(0, 'Can you print the map of the flower beds?'), (2, "I'll look into that."), (1, 'No, that is mine.')],
        [(0, 'Can you print the map of the flower beds?'), (2, "I'll print the posters for the library.")],
        [(0, 'Can you print the map of the flower beds?'), (2, "I'll print the map of the upper floor.")],
      ]) {
        expect(keep(model(said, 'Sam Park')).who!.label, 'Sam Park', reason: said.first.$2);
      }
    });

    test('follows the voice when its name is corrected, also once it is kept', () {
      expect(keep(model(agreed, 'Sam Park')).who!.label, 'Sam Park');
      expect(readFollowUps(write(agreed, names: {'0': 'Jordan Lee', '1': 'Riley Chen'})).single.who!.label, 'Riley Chen');
      // Also when the question has more of the words of the line than the answer.
      const short = [(0, 'Can you print the map of the flower beds?'), (1, "Sure, I'll print the map tonight.")];
      expect(keep(model(short, 'Sam Park')).who!.label, 'Sam Park');
      expect(readFollowUps(write(short, names: {'0': 'Jordan Lee', '1': 'Riley Chen'})).single.who!.label, 'Riley Chen');
      // Also when the one who asked has no name yet.
      expect(keep(model(agreed, 'Sam Park', names: {'1': 'Sam Park'})).who!.label, 'Sam Park');
      expect(readFollowUps(write(agreed, names: {'1': 'Riley Chen'})).single.who!.label, 'Riley Chen');
    });

    test('keeps the question mark of a name the app only suggests', () {
      const said = [(0, 'The map of the flower beds is something for Sam.')];
      final kept = keep(model(said, 'Sam Park', guessed: {'1': .6}));
      expect((kept.who!.label, kept.who!.isYou('Sam Park')), ('Sam Park?', false));
      expect(readFollowUps(write(said, names: names)).single.who!.label, 'Sam Park', reason: 'confirmed since');
    });

    test('does not get a name back that was wrong, when it is kept', () {
      const said = [(0, 'The map of the flower beds is still not in print.')];
      model(said, 'Sam Park');
      final corrected = write(said, names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
      expect(readFollowUps(corrected).single.who, isNull);
      expect(keep(readFollowUps(corrected).single).who, isNull);
      // The one who said it, by the right name.
      model(said, 'Jordan Lee');
      final speaker = write(said, names: {'0': 'Riley Chen', '1': 'Sam Park'});
      expect(readFollowUps(speaker).single.who!.label, 'Riley Chen');
      expect(keep(readFollowUps(speaker).single).who!.label, 'Riley Chen');
      // The passage is gone as well.
      model(said, 'Jordan Lee');
      final redone = write(const [(0, 'The bakery sent bread.')], names: {'0': 'Riley Chen'});
      expect(readFollowUps(redone).single.who, isNull);
      expect(keep(readFollowUps(redone).single).who, isNull);
    });

    test('shows the same person after Keep and after new words, whatever was said and whoever is on it', () {
      const names = {'0': 'Jordan Lee', '1': 'Sam Park', '2': 'Sam Park'}, people = ['Jordan Lee', 'Sam Park', 'Riley Chen'];
      for (final said in const [
        "I'll print the map of the beds.",
        'Pat said I will print the map of the beds.',
        "I'll ask Sam to print the map of the beds.",
        'Jordan, can you print the map of the beds?',
        "I'll call the office. Can you print the map of the beds?",
        'We need to print the map of the beds.',
        'The map of the beds is still not in print.',
      ]) {
        for (final voice in const [0, 1, 2]) {
          final all = FollowUpPeople(write([(voice, said), (0, 'Good.'), (1, 'Yes.'), (2, 'Fine.')], names: names, guessed: {'2': .6}));
          for (final owner in [null, for (final name in people) ...[name, '$name?']]) {
            for (final speaker in [null, ...people]) {
              final line = MeetingNoteExcerpt(
                id: 'map',
                kind: MeetingNoteKind.action,
                sourceText: said,
                start: 0,
                summary: 'Print the map of the beds',
                owner: owner,
                speaker: speaker,
              );
              final before = all.whoHas(line)?.label, now = '"$said" by $voice, $owner on it, said by $speaker';
              expect(all.whoHas(all.kept(line))?.label, before, reason: now);
              for (final words in [line.text, 'Sweep the yard']) {
                expect(all.whoHas(all.edited(line, (text: words, owner: before, due: null)))?.label, before, reason: '$words: $now');
              }
            }
          }
        }
      }
    });

    test('that someone gave to another person stays with that person', () {
      final item = keep(model(agreed, 'Sam Park'));
      updateMeetingNote(item.meeting, 'map', (line) => FollowUpPeople(item.meeting).give(line, 'Jordan Lee'));
      expect(readFollowUps(item.meeting).single.who!.label, 'Jordan Lee');
      final corrected = write(agreed, names: {'0': 'Riley Chen', '1': 'Sam Park'});
      expect(readFollowUps(corrected).single.who!.label, 'Jordan Lee');
    });
  });

  test('a corrected surname reaches the request someone already kept', () {
    const ask = [
      (0, 'Riley, can you print the map of the flower beds?'),
      (2, 'The beds are all on one page.'),
    ];
    expect(who(ask, names: {'0': 'Jordan Lee', '2': 'Riley Chan'}), ['Riley Chan']);
    final corrected = write(ask, names: {'0': 'Jordan Lee', '2': 'Riley Chen'});
    expect(readFollowUps(corrected).single.who!.label, 'Riley Chen');
  });

  test('a request to someone whose name is only suggested still counts as one with a person', () {
    // A summary by a language model takes over the app's own follow-ups that have a person or a day.
    final meeting = write([
      (0, 'Riley, can you print the map of the flower beds?'),
      (2, 'The beds are all on one page.'),
    ], names: {'0': 'Jordan Lee', '2': 'Riley Chen'}, guessed: {'2': .6});
    final line = generateMeetingNotes(meeting).ofKind(MeetingNoteKind.action).single;
    expect((line.owner, FollowUpPeople(meeting).whoHas(line)!.label), ('Riley Chen?', 'Riley Chen?'));
  });

  test('getting something is up to whoever was asked for it, and to the speaker who sees to it', () {
    for (final (said, person) in [
      ("I'll ask Riley to get the keys to the shed.", null),
      ("I'll make sure Riley gets the keys to the shed.", 'Jordan Lee'),
    ]) {
      final meeting = write([(0, said), (1, 'The bakery sent bread.')], names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
      final line = MeetingNoteExcerpt(id: 'x', kind: MeetingNoteKind.action, sourceText: said, start: 0, summary: 'Get the keys to the shed');
      expect(FollowUp(meeting, line).who?.label, person, reason: said);
    }
  });

  test('new words for a follow-up leave the person the window showed', () {
    // Added from the transcript: all of the passage, with somebody else's part in it.
    const said = [(0, "Can you call the office? I'll send out the letters."), (1, 'The parents were worried.')];
    for (final (names, guessed, shown) in [
      (const {'1': 'Sam Park'}, const <String, double>{}, 'Speaker 1'),
      (const {'0': 'Jordan Lee'}, const {'0': .6}, 'Jordan Lee?'),
      (const {'0': 'Jordan Lee'}, const <String, double>{}, 'Jordan Lee'),
    ]) {
      final meeting = write(said, names: names, guessed: guessed), people = FollowUpPeople(meeting);
      final text = said.first.$2;
      final line = addMeetingNote(meeting, kind: MeetingNoteKind.action, text: text, start: 0, sourceText: text).excerpts.last;
      expect(people.whoHas(line)!.label, shown);
      for (final words in ['Mail the parents', 'Call the parents about the office hours']) {
        final changed = people.give(line.copyWith(editedText: words), shown);
        expect(people.whoHas(changed)!.label, shown, reason: words);
        final named = FollowUpPeople(write(said, names: {'0': 'Riley Chen'}));
        if (words == 'Mail the parents') expect(named.whoHas(changed)!.label, 'Riley Chen', reason: 'the voice, by its right name');
      }
    }
  });

  test('a passage cut in two: the half with the promise says who has it', () {
    /// Who has "Print the map of the flower beds" from [quote], said at 100 seconds, after a change.
    String? cut(String quote, List<(double, int, String)> turns) {
      File('${folder.path}/transcript.json').writeAsStringSync(
        jsonEncode({
          'title': 'Reading room',
          'seconds': 200.0,
          'turns': [
            for (final (start, voice, text) in turns) {'start': start, 'end': start + 6, 'spk': voice, 'text': text},
          ],
          'names': {'0': 'Jordan Lee', '1': 'Sam Park'},
          'guessed': {},
        }),
      );
      final line = MeetingNoteExcerpt(
        id: 'x',
        kind: MeetingNoteKind.action,
        sourceText: quote,
        start: 100,
        summary: 'Print the map of the flower beds',
      );
      return FollowUpPeople(readMeeting(folder)!).whoHas(line)?.label;
    }

    const ask = 'Can you print the map of the flower beds for all of the new volunteers?';
    expect(cut("$ask I'll do that.", [(100, 0, "$ask I'll do that.")]), isNull, reason: 'one voice: the question counts');
    expect(cut("$ask I'll do that.", [(100, 0, ask), (106, 1, "I'll do that.")]), 'Sam Park');
    expect(
      cut("I'll print the map of the flower beds by Friday.", [(100, 0, "I'll print the map"), (103, 1, 'of the flower beds by Friday.')]),
      'Jordan Lee',
    );
    // A word was corrected; the same words from someone else, long before, are not this line.
    expect(cut("I'll print that.", [(80, 1, "I'll print that."), (100, 0, "I'll print this.")]), 'Jordan Lee');
  });

  test('listing a meeting writes nothing to it, also when the names on its lines are old', () {
    kept(talk, names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
    final meeting = write(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    final earlier = DateTime(2026, 1, 5, 12);
    for (final file in folder.listSync().whereType<File>()) {
      file.setLastModifiedSync(earlier);
    }
    expect(LibraryEntry.of(meeting).open.single!.label, 'Sam Park');
    expect(copied(meeting), contains('Sam Park'));
    expect(exportMeetingNotes(meeting, readMeetingNotes(meeting)!), contains('Sam Park: '));
    expect([for (final file in folder.listSync()) file.statSync().modified], everyElement(earlier));
  });

  test('words that are not in the transcript any more name nobody', () {
    kept(talk, names: {'0': 'Jordan Lee'});
    final redone = write(const [
      (0, 'The reading room opens again in spring.'),
      (1, 'The bakery sent three samples of the new bread.'),
    ], names: {'0': 'Jordan Lee', '1': 'Riley Chen'});
    final item = readFollowUps(redone).single;
    expect((item.who, item.saidBy), (null, null));
  });

  test('the list says "To do" only for the user, and who has it for everyone else', () {
    final meeting = kept(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    expect(recapPreview(meeting), 'Sam Park: Order the paint for the library shelves');
    expect(recapPreview(meeting, you: 'Jordan Lee'), 'Sam Park: Order the paint for the library shelves');
    expect(recapPreview(meeting, you: 'sam park'), 'To do: Order the paint for the library shelves');
    // "Is this Sam Park?" is still open: not "you" yet.
    final suggested = kept(talk, names: {'1': 'Sam Park'}, guessed: {'1': .7});
    expect(recapPreview(suggested, you: 'Sam Park'), 'Sam Park?: Order the paint for the library shelves');
  });

  test('a follow-up that is done is not in the list of meetings as something to do', () {
    final meeting = kept(talk, names: {'0': 'Jordan Lee', '1': 'Sam Park'});
    setActionDone(meeting, readFollowUps(meeting).single.line.id, true);
    expect(LibraryEntry.of(meeting).preview?.shown('Sam Park') ?? '', isNot(contains('Order the paint')));
  });

  test('the number for the user has theirs and what nobody has, not what others have', () {
    const said = [
      (0, "I'll send the opening hours to the printer."),
      (1, paint),
      (2, "I'll measure the windows for the new blinds."),
      (0, 'We need to order more name tags for the volunteers.'),
    ];
    FollowUpCount count(Map<String, String> names, String you) =>
        countFollowUps(LibraryEntry.of(kept(said, names: names)).open, you);
    expect(count({'0': 'Jordan Lee', '1': 'Sam Park'}, 'Jordan Lee'), (yours: 1, unnamed: 1, others: 2));
    // Speaker 3 can still be Riley, who has no voice here yet.
    expect(count({'0': 'Jordan Lee', '1': 'Sam Park'}, 'Riley Chen'), (yours: 0, unnamed: 2, others: 2));
  });

  test('the user is asked for by the name in clearly the most meetings', () {
    Meeting with_(Map<String, String> names, {Map<String, double> guessed = const {}}) =>
        Meeting(folder.path, DateTime(2026), '', 0, const [], names, guessed);
    final jordan = with_({'0': 'Jordan Lee', '1': 'Sam Park'}), sam = with_({'0': 'Sam Park', '1': 'Speaker 2'});
    expect(namedPeople([jordan, sam]).names, ['Sam Park', 'Jordan Lee']);
    expect(namedPeople([jordan, sam]).clear, isFalse, reason: 'one meeting more is not much');
    expect(namedPeople([jordan, sam, with_({'3': 'sam  park'})]).clear, isTrue);
    expect(namedPeople([jordan, sam]).names, isNot(contains('Speaker 2')));
    expect(namedPeople([with_({'0': 'Riley Chen'}, guessed: {'0': .6})]).names, isEmpty, reason: 'only a guess');
    expect(namedPeople([with_({'0': 'Riley Chen'})]).clear, isTrue, reason: 'nobody else has a name');
  });

  test('finding the voice of a line does not read the whole transcript', () {
    final meeting = write([
      for (var i = 0; i < 1000; i++) (i % 3, "I'll carry box number $i to the library shelves."),
    ], names: {'0': 'Jordan Lee'});
    final turns = _Counted(meeting.turns);
    final people = FollowUpPeople(
      Meeting(meeting.folder, meeting.started, meeting.title, meeting.seconds, turns, meeting.names, meeting.guessed),
    );
    MeetingNoteExcerpt line(int i) => MeetingNoteExcerpt(
      id: '$i',
      kind: MeetingNoteKind.action,
      sourceText: '${meeting.turns[i]['text']}',
      start: i * 10,
    );
    people.whoHas(line(1)); // numbers the voices, once for the meeting
    turns.reads = 0;
    expect({for (var i = 0; i < 999; i += 9) people.whoHas(line(i))!.label}, {'Jordan Lee'});
    expect(people.whoHas(line(998))!.label, 'Speaker 3');
    expect(turns.reads / 112, lessThan(40));
  });
  group('a summary by a language model', () {
    const asked = 'We still need the measurements for the shelves.';
    const said = <Said>[(0, 'The shelves come next week.'), (0, asked), (1, 'They are in my notebook at home.')];

    /// The words do not say who has it: the model knows it from the rest of the talk.
    Meeting written() {
      final meeting = write(said);
      saveMeetingNotes(
        meeting,
        MeetingNotes(
          sourceDigest: meetingNotesSourceDigest(meeting),
          template: MeetingNotesTemplate.general,
          model: 'made-up:20b',
          overview: 'Two people talked about the shelves. Speaker 2 will look for the measurements.',
          short: 'The shelves come next week; Speaker 2 has the measurements',
          voices: const {2: (spk: 1, at: 21)},
          excerpts: const [
            MeetingNoteExcerpt(
              id: 'measure',
              kind: MeetingNoteKind.action,
              sourceText: asked,
              summary: 'Look in the notebook of Speaker 2.',
              start: 10,
              owner: 'Speaker 2',
            ),
          ],
        ),
      );
      return readMeeting(folder)!;
    }

    FollowUp only(Meeting meeting) => readFollowUps(meeting).single;
    String saved() => File('${folder.path}/meeting.json').readAsStringSync();

    test('gives a task to a voice without a name, and to the person as soon as it has one', () {
      final before = written();
      expect((only(before).who!.label, only(before).who!.voice), ('Speaker 2', 1));

      final guess = write(said, names: {'1': 'Sam Park'}, guessed: {'1': .6});
      expect(only(guess).who!.label, 'Sam Park?');

      final named = write(said, names: {'1': 'Sam Park'});
      expect((only(named).who!.label, only(named).who!.voice), ('Sam Park', null));
      expect(exportMeetingNotes(named, readMeetingNotes(named)!.named(named)), contains('- Sam Park: Look in the notebook of Sam Park.\n'));
      expect(LibraryEntry.of(named).searchText, allOf(contains('sam park: look in the notebook of sam park'), isNot(contains('speaker 2'))));
    });

    test('the list of meetings shows its one line, with the names of now', () {
      final before = written();
      expect(LibraryEntry.of(before).preview!.shown(null), 'The shelves come next week; Speaker 2 has the measurements');
      // Naming a voice makes a summary old until it is written again: then the list waits for that.
      final named = write(said, names: {'1': 'Sam Park'});
      saveMeetingNotes(named, readMeetingNotes(named)!.copyWith());
      expect(readMeetingNotes(named)!.named(named).short, 'The shelves come next week; Sam Park has the measurements');
    });

    test('a changed line still follows the voice when its name is corrected later', () {
      written();
      final wrong = write(said, names: {'1': 'Riley Chen'});
      final seen = only(wrong).line;
      expect(seen.owner, 'Riley Chen');
      final next = FollowUpPeople(wrong).give(seen, 'Riley Chen').copyWith(due: DateTime(2026, 1, 9), approved: true);
      replaceFollowUp(wrong, seen, next);
      expect(saved(), allOf(contains('"Speaker 2"'), isNot(contains('Riley Chen'))));

      final right = write(said, names: {'1': 'Sam Park'});
      expect((only(right).who!.label, only(right).line.due, only(right).open), ('Sam Park', DateTime(2026, 1, 9), true));

      // Undo compares with what the screen showed.
      final shown = only(right).line;
      replaceFollowUp(right, shown, shown.copyWith(removed: true));
      expect(readFollowUps(right), isEmpty);
      replaceFollowUp(right, shown.copyWith(removed: true), shown);
      expect(only(right).who!.label, 'Sam Park');
    });

    test('a kept line follows the voice too, also when its name was only suggested then', () {
      for (final all in [false, true]) {
        for (final (names, guessed, shown) in const [
          ({'1': 'Riley Chen'}, <String, double>{}, 'Riley Chen'),
          ({'1': 'Riley Chen'}, {'1': .6}, 'Riley Chen?'),
          (<String, String>{}, <String, double>{}, 'Speaker 2'),
        ]) {
          written();
          final then = write(said, names: names, guessed: guessed);
          expect(only(then).who!.label, shown);
          final keep = FollowUpPeople(then).kept;
          all ? updateMeetingNotes(then, {'measure'}, keep) : updateMeetingNote(then, 'measure', keep);
          expect((only(then).who!.label, only(then).line.approved), (shown, true));
          expect(only(write(said, names: {'1': 'Sam Park'})).who!.label, 'Sam Park', reason: '$shown, all: $all');
        }
      }
    });

    test('of several lines to change, one that is gone changes none', () {
      final meeting = written();
      expect(() => updateMeetingNotes(meeting, {'measure', 'gone'}, (l) => l.copyWith(approved: true)), throwsStateError);
      expect(only(meeting).line.approved, isFalse);
    });

    test('somebody else picked by hand stays, whoever the voice is', () {
      final meeting = written();
      final seen = only(meeting).line;
      replaceFollowUp(meeting, seen, FollowUpPeople(meeting).give(seen, 'Riley Chen').copyWith(approved: true));
      expect(only(write(said, names: {'1': 'Sam Park'})).who!.label, 'Riley Chen');
    });

    test('the voice counts, not its number: another one can be the second now', () {
      written();
      final meeting = write(const [(1, 'Good morning.'), (0, asked), (1, 'They are in my notebook at home.')]);
      expect((only(meeting).who!.label, only(meeting).who!.voice), ('Speaker 1', 1));
    });
  });
}

/// Counts how many passages are looked at.
class _Counted extends ListBase<Map<String, dynamic>> {
  _Counted(this.of);
  final List<Map<String, dynamic>> of;
  int reads = 0;
  @override
  int get length => of.length;
  @override
  set length(int value) => throw UnsupportedError('');
  @override
  Map<String, dynamic> operator [](int i) {
    reads++;
    return of[i];
  }

  @override
  void operator []=(int i, Map<String, dynamic> value) => throw UnsupportedError('');
}
