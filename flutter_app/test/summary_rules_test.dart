import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';

typedef Said = (int voice, String text);

void main() {
  /// A meeting on Wednesday, December 23, with one passage every [step] seconds.
  Meeting meeting(
    List<Said> said, {
    double step = 10,
    Map<String, String> names = const {'0': 'Jordan Lee', '1': 'Sam Park', '2': 'Riley Chen'},
    Map<String, double> guessed = const {},
    Set<String> automatic = const {},
  }) => Meeting('/nowhere', DateTime(2026, 12, 23, 9), 'Test', said.length * step, [
    for (final (i, (voice, text)) in said.indexed)
      {'start': i * step, 'end': i * step + step * .8, 'spk': voice, 'text': text},
  ], names, guessed, null, automatic);

  List<MeetingNoteExcerpt> lines(List<Said> said, MeetingNoteKind kind, {Map<String, double> guessed = const {}, Set<String> automatic = const {}}) =>
      generateMeetingNotes(meeting(said, guessed: guessed, automatic: automatic)).ofKind(kind).toList();
  List<String> tasks(List<String> said) =>
      [for (final e in lines([for (final text in said) (0, text)], MeetingNoteKind.action)) e.text];
  List<String> decisions(List<String> said) =>
      [for (final e in lines([for (final text in said) (0, text)], MeetingNoteKind.decision)) e.text];

  test('a short recording is counted in seconds, not rounded up to a minute', () {
    for (final (seconds, said) in [(37.0, '37 seconds'), (1.0, '1 second'), (59.8, '1 minute'), (95.0, '2 minutes')]) {
      final short = meeting([(0, 'Testing the microphone.')], step: seconds);
      expect(openingText(short, generateMeetingNotes(short)), startsWith('Jordan Lee spoke for $said.'));
    }
  });

  group('follow-ups', () {
    test('a promise reads as a task and keeps the exact quote', () {
      final line = lines([(0, "Okay, so I'll send the budget to Riley by Friday, and then we can talk.")], MeetingNoteKind.action).single;
      expect(line.text, 'Send the budget to Riley by Friday');
      expect(line.sourceText, "Okay, so I'll send the budget to Riley by Friday, and then we can talk.");
      expect(line.owner, 'Jordan Lee');
      expect(line.due, DateTime(2026, 12, 25));
      expect(line.approved, isFalse);
    });

    test('promises and requests are found in the ways people say them', () {
      for (final (said, line) in [
        ("I'm going to call the printer about the brochures.", 'Call the printer about the brochures'),
        ("I need to order the new badges.", 'Order the new badges'),
        ("We'll schedule a tour with the library.", 'Schedule a tour with the library'),
        ('We need to follow up with the bakery about the invoice.', 'Follow up with the bakery about the invoice'),
        ('Could you email the seating chart to Casey?', 'Email the seating chart to Casey'),
        ('Please send the signed lease to Casey.', 'Send the signed lease to Casey'),
        ("I'll get back to Casey about the lease.", 'Get back to Casey about the lease'),
        ("I'll double check with Casey tomorrow.", 'Double check with Casey tomorrow'),
        ("I'll send you the brochure files tonight.", 'Send you the brochure files tonight'),
        ('Can you give me the list of vendors, please?', 'Give me the list of vendors'),
        ('Action item: replace the projector bulb.', 'Replace the projector bulb'),
      ]) {
        expect(tasks([said]), [line], reason: said);
      }
    });

    test('talk that asks nothing of anybody is skipped', () {
      for (final said in [
        'Let me share my screen.',
        "I'll go ahead and share my screen with the budget.",
        "We'll see.",
        'Let me see the budget spreadsheet.',
        "I'll do that.",
        "I'll send it.",
        "I'll call.",
        'I would send the budget to Riley if we had one.',
        "If they ask, I'll send the budget to Riley.",
        "I don't think I'll send the budget to Riley.",
        'I will not send the budget to Riley.',
        "He said I'll send the budget to Riley.",
        'I sent the budget to Riley yesterday.',
        'You can always email the front desk.',
        'You need to click the budget tab right here.',
        'Can I ask you a question about the budget?',
        "I'll give you an example about the budget.",
        'Let me give you some background on the bakery.',
        'Please let me know about the bakery.',
        "I'll tell you a story about the bakery.",
        "Every time I need to order badges, I'll email the printer.",
        "We're going to call it the garden budget.",
        'Let me give you a tour of the garden budget.',
        "I'm about to get the bakery trophy.",
        "When the guests come in, I'll share the bakery menu.",
        "I'll get a parrot.",
        "We'll have to buy garden chairs.",
      ]) {
        expect(tasks([said]), isEmpty, reason: said);
      }
    });

    test('two people naming the next meeting is one line', () {
      expect(lines([
        (0, "We'll meet on December 30th at the bakery."),
        (1, "And we need to meet on December 30th with the baker."),
      ], MeetingNoteKind.action), hasLength(1));
    });

    test('a procedure read out loud is not a follow-up', () {
      const step = 'I will update the signed form.';
      expect(lines([(0, 'We are nearly done. $step')], MeetingNoteKind.action), hasLength(1));
      expect(lines([(0, 'The customer asks for a refund. $step')], MeetingNoteKind.action), isEmpty);
      expect(lines([(0, "$step Now I click the green arrow.")], MeetingNoteKind.action), isEmpty);
    });

    test('someone agreeing right after makes a request count', () {
      const ask = (0, 'Can you make a flyer?');
      expect(lines([ask, (1, 'The parking lot was full this morning again.')], MeetingNoteKind.action), isEmpty);
      expect(lines([ask, (1, 'Sure, no problem.')], MeetingNoteKind.action), hasLength(1));
    });

    test('at most ten, in the order they were said', () {
      const items = ['lease', 'budget', 'invoice', 'brochure', 'roster', 'agenda', 'contract', 'receipt', 'schedule', 'menu', 'map', 'poster', 'survey'];
      final found = lines([for (final item in items) (0, "I'll send the $item to Riley.")], MeetingNoteKind.action);
      expect(found, hasLength(10));
      expect([for (final e in found) e.start], [for (final e in found) e.start]..sort());
    });

    test('a request and the promise that answers it are one line', () {
      final found = lines([
        (0, 'Sam, can you send the garden budget to Riley?'),
        (1, "Sure, I'll send the garden budget to Riley tomorrow."),
      ], MeetingNoteKind.action);
      expect(found.single.owner, 'Sam Park');
      expect(found.single.due, DateTime(2026, 12, 24));
      expect(found.single.relatedStarts, [0.0]);
    });
  });

  test('a day that belongs to something else is not the due day', () {
    final line = lines([(0, "I'll update the garden brochure, and then we publish it on Friday.")], MeetingNoteKind.action).single;
    expect((line.text, line.due), ('Update the garden brochure', null));
    expect(lines([(0, "On Friday I'll send the brochure to Riley.")], MeetingNoteKind.action).single.due, DateTime(2026, 12, 25));
  });

  group('owner', () {
    test('the speaker, only when the name is confirmed or automatic', () {
      const said = [(1, "I'll send the budget to Riley.")];
      String? owner({Map<String, double> guessed = const {}, Set<String> automatic = const {}}) =>
          lines(said, MeetingNoteKind.action, guessed: guessed, automatic: automatic).single.owner;
      expect(owner(), 'Sam Park');
      expect(owner(guessed: {'1': .8}), isNull);
      expect(owner(guessed: {'1': .98}, automatic: {'1'}), 'Sam Park');
      expect(lines([(7, "I'll send the budget to Riley.")], MeetingNoteKind.action).single.owner, isNull);
    });

    test('the person asked, when it is one of the names in the meeting', () {
      String? owner(String said) => lines([(0, said)], MeetingNoteKind.action).single.owner;
      expect(owner('Riley, can you send the lease to Casey?'), 'Riley Chen');
      expect(owner('Can you send the lease to Casey, Sam?'), 'Sam Park');
      expect(owner('Riley is going to send the lease to Casey.'), 'Riley Chen');
      expect(owner('Casey, can you send the lease to Riley?'), isNull);
      expect(owner('We need to send the lease to Riley.'), isNull);
    });
  });

  test('a short line only ever drops words', () {
    for (final said in [
      "Um, so I'll, uh, send the the budget to Riley, you know, by Friday, because she asked.",
      'And yeah, please email the seating chart to Casey, okay?',
      "Okay, well, we're going with the blue folders.",
    ]) {
      final notes = generateMeetingNotes(meeting([(0, said)]));
      final spoken = said.toLowerCase().split(RegExp(r'[^a-z]+')).toList();
      for (final word in notes.excerpts.single.text.toLowerCase().split(RegExp(r'[^a-z]+')).where((w) => w.isNotEmpty)) {
        final at = spoken.indexOf(word);
        expect(at, isNonNegative, reason: '"$word" in "$said"');
        spoken.removeRange(0, at + 1); // same words, same order
      }
    }
    expect(tasks(["Um, so I'll, uh, send the the budget to Riley, you know, by Friday, because she asked."]), ['Send the budget to Riley by Friday']);
  });

  group('decisions', () {
    test('informal ones count', () {
      for (final said in [
        "Let's go with the blue folders.",
        "We're going to use the garden room.",
        'We agreed on the smaller venue.',
        'So the plan is to open the library on Saturdays.',
        "We'll keep the paper badges.",
        "We'll stop the printed newsletter.",
        "We're not going to renew the parking contract.",
        'So we moved the fair to the meadow.',
        "We're no longer printing the newsletter.",
        "We're going to start on Saturdays with the plant market.",
      ]) {
        expect(decisions([said]), hasLength(1), reason: said);
      }
      expect(decisions(['We should move the workshop to the library.', "Okay, that's what we'll do."]), ['Agreed to move the workshop to the library.']);
    });

    test('questions, maybes and what happens next in the meeting do not', () {
      for (final said in [
        "Let's go with the next question.",
        "Maybe we'll use the garden room.",
        "If it rains, we're going to use the garden room.",
        'Are we going with the blue folders?',
        "We're going to use the projector right now.",
        "Let's keep going.",
        'We have not decided on the garden room.',
        "We'll keep the paper badges I guess.",
        "We're going to start getting to the garden chapters.",
      ]) {
        expect(decisions([said]), isEmpty, reason: said);
      }
    });

    test('six at most', () {
      const items = ['lease', 'badge', 'invoice', 'brochure', 'roster', 'agenda', 'contract', 'receipt'];
      expect(decisions([for (final item in items) 'We decided to replace the old $item.']), hasLength(6));
    });
  });

  group('open questions', () {
    List<String> open(List<Said> said) => [for (final e in lines(said, MeetingNoteKind.question)) e.text];

    test('one that was answered is not open; one nobody could answer is', () {
      const ask = (0, 'Who approves the catering budget?');
      expect(open([ask, (1, 'That goes through the front office every spring.')]), isEmpty);
      expect(open([ask, (1, "I don't know, we have to ask the front office.")]), hasLength(1));
      expect(open([ask, (1, 'No.')]), isEmpty);
      expect(open([ask, (0, 'Because last time we had to pay for it with our own money.')]), isEmpty);
      expect(open([ask]), hasLength(1));
    });

    test('small talk and checks are not questions', () {
      for (final said in ['Can you hear me?', 'That makes sense, right?', 'How was the weekend trip?', 'Can you see my screen?', 'What do you think?']) {
        expect(open([(0, said)]), isEmpty, reason: said);
      }
    });

    test('five at most, and the same one asked twice is one', () {
      const items = ['lease', 'badge', 'invoice', 'brochure', 'roster', 'agenda', 'contract'];
      expect(open([for (final item in items) (0, 'Who approves the $item order?')]), hasLength(5));
      expect(open([(0, 'Who approves the badge order?'), (0, 'Who approves the badge order then?')]), hasLength(1));
    });
  });

  /// Twenty-four minutes about three things, a passage every twenty seconds.
  List<Said> long() => [
    (0, "Good morning, today we're going to talk about the spring garden fair, okay?"),
    for (var i = 0; i < 24; i++)
      (i % 2, [
        'The food trucks need a permit from the city before March.',
        'It was like that and then they moved it.',
        'Our food trucks pay a flat fee for the garden fair.',
        'Because of that it is what it is.',
      ][i % 4]),
    for (var i = 0; i < 24; i++)
      (i % 2, [
        'The volunteer schedule has two shifts on Saturday.',
        'So that was something.',
        'Every volunteer schedule goes out by email in the spring.',
        'And they did it anyway.',
      ][i % 4]),
    for (var i = 0; i < 24; i++)
      (i % 2, [
        'The parking permits cost more than the tents this year.',
        'Yeah, exactly.',
        'Our neighbors asked for parking permits during the garden fair.',
        'That is it.',
      ][i % 4]),
  ];

  test('key points make sense alone and come from all over the meeting', () {
    final notes = generateMeetingNotes(meeting(long(), step: 20));
    final points = notes.ofKind(MeetingNoteKind.overview).toList();
    expect(points.length, inInclusiveRange(3, 6));
    for (final point in points) {
      expect(point.text, isNot(matches(RegExp(r'^(?:and|so|it|that|because|yeah)\b', caseSensitive: false))));
    }
    expect(points.first.start, lessThan(500));
    expect(points.last.start, greaterThan(960));
  });

  test('two lines worth reading are better than six', () {
    final said = [
      'We had a ferry captain with a parrot on the harbor back then.',
      'The harbor and the ferry and the lighthouse on the poster.',
      'The harbor tour costs twelve dollars per person.',
      'Having the harbor posters by the ferry window looked nice.',
      "We're going to look at the harbor map and the ferry list.",
      'The harbor was like wow and the ferry captain waved.',
      'The ferry captain paints the harbor and the lighthouse.',
      'The ferry company no longer takes cash because the booth was robbed.',
      'Click the harbor tab and the ferry list opens on the left.',
      'The ferry hat sits by the harbor map It was the lighthouse.',
    ];
    List<String> points(List<Said> talk, double step) =>
        [for (final e in generateMeetingNotes(meeting(talk, step: step)).ofKind(MeetingNoteKind.overview)) e.text];
    expect(points([
      for (final (i, text) in said.indexed) ...[
        (i % 2, text),
        for (var j = 0; j < 9; j++) (j % 2, 'The alpha$i$j went by.'),
      ],
    ], 12), [said[2], said[7]]);
    // An example acted out.
    expect(points([(0, 'A visitor walks in at the harbor with twelve ferry tickets.')], 10), isEmpty);
    // A one-minute recording where nothing was settled still says what it was.
    expect(points([for (var i = 0; i < 9; i++) (0, i == 4 ? said[6] : 'The alpha$i went by.')], 7), [said[6]]);
  });

  test('something said in one breath is no title', () {
    List<Said> talk(String again) => [
      for (var i = 0; i < 60; i++) (i % 2, i == 20 ? 'The garlic bread is burning. $again' : 'The alpha$i went by.'),
      (0, again.isEmpty ? 'Our garlic bread needs a new oven.' : 'Good.'),
    ];
    expect(generateMeetingNotes(meeting(talk('That garlic bread is black.'))).suggestedTitle, isNull);
    expect(generateMeetingNotes(meeting(talk(''))).suggestedTitle, 'Garlic bread');
    // Nor in a minute of a long meeting.
    expect(generateMeetingNotes(meeting([
      for (var i = 0; i < 160; i++) (i % 2, i == 90 ? 'The garlic bread is burning.' : i == 92 ? 'That garlic bread is black.' : 'The alpha$i went by.'),
    ])).suggestedTitle, isNull);
  });

  test('a long meeting is split into parts named after what was said', () {
    final said = long();
    final notes = generateMeetingNotes(meeting(said, step: 20));
    expect([for (final topic in notes.topics) topic.title], ['Food trucks', 'Volunteer schedule', 'Parking permits']);
    expect(notes.topics.first.start, 0);
    for (final topic in notes.topics) {
      // One sentence about that part, or none.
      expect(topic.summary?.toLowerCase() ?? '', anyOf(isEmpty, contains(topic.title.toLowerCase().split(' ').first)));
    }
    expect(notes.topics.first.summary, contains('food trucks'));
    expect(notes.topics[1].start, closeTo(500, 90));
    expect(notes.topics[2].start, closeTo(980, 90));
    expect(notes.suggestedTitle, 'The spring garden fair');
    // The same talk in under eight minutes is one part.
    expect(generateMeetingNotes(meeting(said, step: 5)).topics, isEmpty);
  });

  test('a long talk is named after one of its parts, not after words said all the way through', () {
    final notes = generateMeetingNotes(meeting([
      for (final (i, (who, text)) in long().indexed) (who, i % 6 == 2 ? 'That was the copper kettle.' : text.replaceAll('spring garden fair', 'day')),
    ], step: 20));
    final parts = [for (final topic in notes.topics) topic.title];
    expect(parts, contains('Parking permits'));
    expect(parts, isNot(contains('Copper kettle')));
    expect(parts.any((part) => notes.suggestedTitle!.toLowerCase().contains(part.toLowerCase())), isTrue, reason: notes.suggestedTitle);
  });

  test('a part keeps a plain sentence about it', () {
    const plain = {
      'The volunteer schedule has two shifts on Saturday.': 'The volunteer schedule is on the kitchen wall.',
      'Every volunteer schedule goes out by email in the spring.': 'Every volunteer schedule is by the kitchen door.',
    };
    final notes = generateMeetingNotes(meeting([for (final (who, text) in long()) (who, plain[text] ?? text)], step: 20));
    expect(notes.topics[1].summary, contains('volunteer schedule'));
  });

  test('a side remark never names a part', () {
    final notes = generateMeetingNotes(meeting([
      ...long(),
      for (var i = 0; i < 24; i++)
        (i % 2, i == 5 ? 'I brought an energy drink.' : i == 9 ? 'Is that energy drink any good?' : 'Yeah, that is it.'),
    ], step: 20));
    expect([for (final topic in notes.topics) topic.title], ['Food trucks', 'Volunteer schedule', 'Parking permits']);
  });

  test('a name is never a topic or a title', () {
    final notes = generateMeetingNotes(meeting([
      for (var i = 0; i < 40; i++) (i % 2, i.isEven ? 'Riley Chen knows Casey Morgan from the fair.' : 'The permit office opens at nine.'),
      for (var i = 0; i < 40; i++) (i % 2, i.isEven ? 'Casey Morgan paid the tent deposit.' : 'Riley Chen has a tent deposit receipt.'),
    ], step: 20));
    final titles = [notes.suggestedTitle ?? '', for (final topic in notes.topics) topic.title].join(' ');
    expect(titles, isNot(contains(RegExp('Riley|Casey|Morgan|Chen'))));
    expect(titles, contains('eposit'));
  });

  test('the line in the list is a decision, then a follow-up, then a key point, never a removed one', () {
    final folder = Directory.systemTemp.createTempSync('preview-');
    addTearDown(() => folder.deleteSync(recursive: true));
    File('${folder.path}/transcript.json').writeAsStringSync(jsonEncode({
      'turns': [
        for (final (i, text) in [
          'The garden fair needs a permit from the city.',
          "I'll send the permit form to Riley.",
          'We decided to rent the bigger tents.',
        ].indexed)
          {'start': i * 10.0, 'end': i * 10.0 + 8, 'spk': 0, 'text': text},
      ],
    }));
    final m = readMeeting(folder)!;
    expect(recapPreview(m), isNull);
    saveMeetingNotes(m, generateMeetingNotes(m));
    void remove(MeetingNoteKind kind) =>
        updateMeetingNote(m, readMeetingNotes(m)!.ofKind(kind).single.id, (e) => e.copyWith(removed: true));
    expect(recapPreview(m), 'We decided to rent the bigger tents.');
    remove(MeetingNoteKind.decision);
    expect(recapPreview(m), 'Speaker 1: Send the permit form to Riley');
    remove(MeetingNoteKind.action);
    expect(recapPreview(m), 'The garden fair needs a permit from the city.');
    remove(MeetingNoteKind.overview);
    expect(recapPreview(m), isNull);
  });

  test('an empty meeting has an empty summary', () {
    final notes = generateMeetingNotes(meeting([]));
    expect([...notes.excerpts, ...notes.topics], isEmpty);
    expect(notes.suggestedTitle, isNull);
  });

  test('writes the same summary in another isolate', () async {
    final m = meeting(long(), step: 20);
    final here = generateMeetingNotes(m).toJson();
    expect(await Isolate.run(() => generateMeetingNotes(m).toJson()), here);
  });
}
