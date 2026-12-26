import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/calendar_match.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/quick_summary.dart';
import 'package:meeting_recorder/engine/title_choice.dart';
import 'package:meeting_recorder/engine/title_hint.dart';

// Monday, March 10, 2025, on this computer's clock.
DateTime at(int hour, [int minute = 0]) => DateTime(2025, 3, 10, hour, minute);

CalendarMatchCandidate event(String title, DateTime from, DateTime to, {List<String> people = const [], bool free = false, bool weekly = false}) =>
    CalendarMatchCandidate(
      uidHash: title, title: title, start: from, end: to, originalStart: from, people: people, free: free,
      seriesLabel: weekly ? title : null,
    );

typedef Said = (int spk, double start, String text);

late Directory folder;

Meeting record(DateTime started, double minutes, List<Said> said, {Map<int, String> names = const {}, Set<int> guessed = const {}, String? title}) {
  File('${folder.path}/meeting.json').writeAsStringSync(jsonEncode({'started_utc': started.toUtc().toIso8601String(), 'started': started.toIso8601String()}));
  File('${folder.path}/transcript.json').writeAsStringSync(jsonEncode({
    'title': ?title,
    'seconds': minutes * 60,
    'names': {for (final e in names.entries) '${e.key}': e.value},
    'guessed': {for (final spk in guessed) '$spk': .9},
    'turns': [
      for (final (spk, start, text) in said)
        {'spk': spk, 'start': start, 'end': start + (text == 'Yes.' ? 2 : 50), 'text': text},
    ],
  }));
  return readMeeting(folder)!;
}

/// Two people talking about [text] for as long as it takes.
List<Said> talk(String text, {int turns = 20, double step = 60}) => [for (var i = 0; i < turns; i++) (i % 2, i * step, text)];

String? titleOf(Meeting m, List<CalendarMatchCandidate> events, {String? you = 'Jordan Lee', List<RegularMeeting> regular = const []}) =>
    titleWith(chooseTitle(m, events: events, regular: regular, you: you)?.toJson(), 'Tent deposit');

/// A class: one voice does most of the talking.
List<Said> lesson(List<(double minute, String text)> teacher) => [
  for (final (i, (minute, text)) in teacher.indexed) ...[(0, minute * 60, text), (1 + i % 2, minute * 60 + 50, 'Yes.')],
];

void main() {
  setUp(() => folder = Directory.systemTemp.createTempSync('titles-'));
  tearDown(() => folder.deleteSync(recursive: true));

  group('an event at the same time', () {
    final walk = event('North wing tile walkthrough', at(10), at(11), people: ['Riley Chen', 'Casey Morgan', 'Jordan Lee']);

    test('is not the recording when other people talked about something else', () {
      final m = record(at(10, 5), 30, talk('The bake sale needs more tables.'), names: {0: 'Jordan Lee', 1: 'Sam Park'});
      expect(chooseTitle(m, events: [walk], you: 'Jordan Lee'), isNull);
      expect(chooseTitle(m, events: [walk]), isNull); // also when nobody said who uses the app
      expect(eventsAt(m, [walk]), [walk]); // a person can still choose it
    });

    test('is not the recording for its time alone', () {
      final m = record(at(10, 5), 30, talk('The bake sale needs more tables.'));
      expect(chooseTitle(m, events: [walk], you: 'Jordan Lee'), isNull);
    });

    test('is the recording when who was invited is there', () {
      final m = record(at(10, 5), 30, talk('Good to see you.'), names: {0: 'Jordan Lee', 1: 'Riley Chen'});
      expect(titleOf(m, [walk]), 'North wing tile walkthrough');
    });

    test('a guessed name is no proof', () {
      final m = record(at(10, 5), 30, talk('Good to see you.'), names: {0: 'Jordan Lee', 1: 'Riley Chen'}, guessed: {1});
      expect(chooseTitle(m, events: [walk], you: 'Jordan Lee'), isNull);
    });

    test('is the recording when its title names who was there, or its subject was talked about', () {
      var m = record(at(10, 5), 30, talk('Good to see you.'), names: {0: 'Jordan Lee', 1: 'Riley Chen'});
      expect(titleOf(m, [event('Jordan & Riley | Budget check-in', at(10), at(10, 30))]), 'Jordan & Riley · Budget check-in');
      m = record(at(10, 5), 30, talk('The lantern festival needs a permit.'));
      expect(titleOf(m, [event('Lantern festival permits', at(10), at(11))]), 'Lantern festival permits');
      // Words every meeting uses prove nothing.
      m = record(at(10, 5), 30, talk('The students and the staff have a meeting this week.'));
      expect(chooseTitle(m, events: [event('Weekly staff meeting: students', at(10), at(11))]), isNull);
    });

    test('has to last with the recording, wherever each of them starts', () {
      final festival = event('Lantern festival permits', at(9), at(10));
      const said = 'The lantern festival needs a permit.';
      expect(titleOf(record(at(8, 20), 80, talk(said)), [festival]), 'Lantern festival permits');
      expect(chooseTitle(record(at(9, 56), 60, talk(said)), events: [festival]), isNull);
    });

    test('leaves out cancelled events and reminders', () {
      final m = record(at(10, 5), 30, talk('The lantern festival needs a permit.'));
      expect(chooseTitle(m, events: [event('Canceled: Lantern festival permits', at(10), at(11))]), isNull);
      expect(chooseTitle(m, events: [event('Lantern festival permits', at(10), at(11), free: true)]), isNull);
    });

    test('with who was invited goes before a note about the same call', () {
      final m = record(at(10, 1), 25, talk('The lantern permit needs a stamp.'), names: {0: 'Jordan Lee', 1: 'Riley Chen'});
      final note = event('Call Riley about lantern permit stamps', at(9, 45), at(10, 45));
      final call = event('Permit chat', at(10), at(10, 30), people: ['Riley Chen']);
      expect(titleOf(m, [note, call]), 'Permit chat');
    });

    test('for everybody needs more than two of them', () {
      final all = event('Spring party', at(10), at(11), people: ['Sam Park', 'Riley Chen', for (var i = 0; i < 12; i++) 'Guest Number$i']);
      final m = record(at(10, 5), 30, talk('Good to see you.'), names: {0: 'Sam Park', 1: 'Riley Chen'});
      expect(chooseTitle(m, events: [all], you: 'Jordan Lee'), isNull);
    });
  });

  test('titles are tidied', () {
    String tidy(String title) => eventTitle(event(title, at(9), at(10)));
    expect(tidy('RE: Garden club 03/10/2025'), 'Garden club');
    expect(tidy('Sam | Budget'), 'Sam · Budget');
    expect(tidy('x ' * 100).length, lessThan(92));
    // Of a long one, the part they talked about.
    final long = event('Example Town Adult Garden Society | Copper Valve Repair Scope | Example Plumbing & Friends', at(9), at(10));
    expect(eventTitle(long, {'copper', 'valv', 'repair', 'garden', 'adult'}), 'Copper Valve Repair Scope');
  });

  group('weekly meetings', () {
    const weekly = RegularMeeting('Garden club', DateTime.monday, 15 * 60);

    test('name what is recorded around that time', () {
      expect(titleOf(record(at(15, 28), 40, talk('Good.')), [], regular: [weekly]), 'Garden club · Tent deposit');
      expect(titleOf(record(at(14, 45), 40, talk('Good.')), [], regular: [weekly]), 'Garden club · Tent deposit');
      expect(chooseTitle(record(at(16), 40, talk('Good.')), regular: [weekly]), isNull);
      expect(chooseTitle(record(at(15).add(const Duration(days: 1)), 40, talk('Good.')), regular: [weekly]), isNull);
      expect(chooseTitle(record(at(15), 1, talk('Good.', turns: 2, step: 20)), regular: [weekly]), isNull);
    });

    test('give way to an event that is certain, and only to that', () {
      final permits = event('Lantern festival permits', at(15), at(16));
      expect(titleOf(record(at(15, 5), 40, talk('The lantern festival needs a permit.')), [permits], regular: [weekly]), 'Lantern festival permits');
      expect(titleOf(record(at(15, 5), 40, talk('Good.')), [permits], regular: [weekly]), 'Garden club · Tent deposit');
    });

    test('a series in the calendar gets its subject too', () {
      final series = event('Garden club with Riley', at(15), at(16), weekly: true);
      final m = record(at(15, 5), 40, talk('Good.'), names: {0: 'Jordan Lee', 1: 'Riley Chen'});
      expect(titleOf(m, [series]), 'Garden club with Riley · Tent deposit');
    });

    test('are read back as they were saved', () {
      final again = RegularMeeting.fromJson(jsonDecode(jsonEncode(weekly.toJson())))!;
      expect((again.name, again.weekday, again.minutes), ('Garden club', 1, 900));
      expect(RegularMeeting.fromJson({'name': 'x', 'weekday': 9, 'minutes': 0}), isNull);
    });
  });

  group('a morning brief', () {
    final brief = event('IT Morning Brief · Week 9', at(8), at(9)), lecture = event('IT Lecture · Copper Pipes & Valves', at(9), at(10));
    final said = lesson([
      (1, 'Welcome to our quick morning brief.'),
      (6, 'The lecture is at nine, and later we clean up.'),
      (14, 'Okay, now we jump into the lecture.'),
      (20, 'Copper pipes bend, and valves close.'),
      (40, 'These valves fit copper pipes.'),
    ]);

    test('and the lecture in one recording are both in the title, with where the lecture starts', () {
      final hint = chooseTitle(record(at(8, 40), 70, said), events: [brief, lecture])!;
      expect(titleWith(hint.toJson(), 'Tent deposit'), 'IT Morning Brief + Lecture · Copper Pipes & Valves');
      expect(hint.from, closeTo(14 * 60, 50));
    });

    test('that nobody announced still counts when the calendar has both', () {
      final hint = chooseTitle(record(at(8, 40), 70, [for (final s in said) if (!s.$3.contains('jump') && !s.$3.contains('quick')) s]), events: [brief, lecture])!;
      expect(titleWith(hint.toJson(), null), 'IT Morning Brief + Lecture · Copper Pipes & Valves');
      expect(hint.from, 20 * 60); // when the lecture was planned
    });

    test('is not added to a lecture recorded on its own', () {
      expect(titleOf(record(at(9, 1), 50, said.sublist(6)), [brief, lecture]), 'IT Lecture · Copper Pipes & Valves');
    });

    test('is heard without a calendar', () {
      final hint = chooseTitle(record(at(8, 40), 70, said))!;
      expect(hint.lead, 'Morning Brief + Lecture');
      expect(hint.from, closeTo(14 * 60, 50));
      // The calendar around that day knows the name of the course.
      final other = event('IT Lecture · Paint', at(9).add(const Duration(days: 7)), at(10).add(const Duration(days: 7)));
      expect(chooseTitle(record(at(8, 40), 70, said), events: [other])!.lead, 'IT Morning Brief + Lecture');
    });

    test('that only says the lecture comes later stays a brief', () {
      final m = record(at(8, 20), 25, lesson([
        (1, 'This is our morning brief.'),
        (8, 'In a little while we start the lecture.'),
        (12, 'Then we jump into the lecture.'),
      ]));
      final hint = chooseTitle(m)!;
      expect((hint.lead, hint.from), ('Morning Brief', null));
    });

    test('is not two people talking about one', () {
      final m = record(at(8, 40), 70, [for (var i = 0; i < 40; i++) (i % 3, i * 100, i == 2 ? 'I start with a quick morning brief.' : 'Now start the lecture.')]);
      expect(chooseTitle(m), isNull);
    });
  });

  test('a lecture says so without a calendar', () {
    final m = record(at(11), 45, lesson([for (var i = 0; i < 20; i++) (i * 2.0, i < 4 ? 'This is in the lecture notes.' : 'Copper pipes bend.')]));
    expect(chooseTitle(m)!.lead, 'Lecture');
  });

  test('two people talking about a lecture are not one', () {
    final m = record(at(11), 45, [for (var i = 0; i < 30; i++) (i == 9 ? 2 : i % 4 == 0 ? 1 : 0, i * 80, 'The lecture needs a room.')]);
    expect(chooseTitle(m), isNull);
  });

  test('the subject of a brief and a lecture is the lecture\'s', () {
    final hint = const TitleHint(lead: 'Morning Brief + Lecture', from: 900).toJson();
    const topics = [(0.0, 'Parking'), (900.0, 'Tools'), (1100.0, 'Copper pipes'), (3000.0, 'Lunch')];
    expect(titleWith(hint, 'Parking · tools', topics: topics), 'Morning Brief + Lecture · Copper pipes');
    expect(titleWith(hint, 'Bending copper', topics: topics, written: true), 'Morning Brief + Lecture · Bending copper');
    expect(titleWith(const TitleHint(lead: 'Garden club').toJson(), 'Garden club about tents'), 'Garden club about tents');
    expect(titleWith(const TitleHint(lead: 'Garden club').toJson(), null), 'Garden club');
    expect(titleWith(null, ' Tents '), 'Tents');
  });

  group('in the library', () {
    final festival = event('Lantern festival permits', at(10), at(11));
    Meeting now() => readMeeting(folder)!;

    test('a new transcript gets it, a better summary keeps it, and a typed title wins', () async {
      record(at(10, 5), 30, talk('The lantern festival needs a permit.'));
      expect(await nameFolder(folder.path, fresh: true, events: [festival], regular: const []), isTrue);
      expect(await writeQuickSummary(folder.path), isTrue);
      expect(now().title, 'Lantern festival permits');
      putMeetingNotes(now(), MeetingNotes(sourceDigest: meetingNotesSourceDigest(now()), template: MeetingNotesTemplate.general, excerpts: const [], suggestedTitle: 'Tents', model: 'made-up'));
      expect(now().title, 'Lantern festival permits');
      setTitle(now(), 'My own name');
      expect(updateTitle(now(), fresh: false), isFalse);
      expect(now().title, 'My own name');
    });

    test('a recorder\'s file name with only a date gives way, one with words stays', () async {
      Future<String> title(String name, {bool fresh = true}) async {
        record(at(10, 5), 30, talk('The lantern festival needs a permit.'));
        final own = Directory('${folder.path}/2025-03-10_100500_$name')..createSync();
        for (final file in ['meeting.json', 'transcript.json']) {
          File('${folder.path}/$file').copySync('${own.path}/$file');
        }
        if (fresh) await nameFolder(own.path, fresh: true, events: [festival], regular: const []);
        await writeQuickSummary(own.path);
        return readMeeting(own)!.title;
      }

      expect(await title('Mar-10-at-10-05'), 'Lantern festival permits');
      expect(await title('Recording-7'), 'Lantern festival permits');
      expect(await title('Tent-talk'), 'Tent talk');
      expect(await title('Mar-10-at-10-06', fresh: false), 'Mar 10 at 10 06'); // from before
    });

    test('older recordings keep their titles', () async {
      record(at(10, 5), 30, talk('The lantern festival needs a permit.'));
      await writeQuickSummary(folder.path);
      final before = File('${folder.path}/meeting.json').readAsStringSync();
      for (final fresh in [true, false]) {
        expect(await nameFolder(folder.path, fresh: fresh, events: [festival], regular: const []), isFalse);
      }
      expect(File('${folder.path}/meeting.json').readAsStringSync(), before);
    });

    test('naming people later can find the event, and losing the calendar does not lose it', () async {
      record(at(10, 5), 30, talk('Good to see you.'));
      final walk = event('North wing tile walkthrough', at(10), at(11), people: ['Riley Chen', 'Jordan Lee']);
      Future<bool> again(List<CalendarMatchCandidate> events, {bool fresh = false}) =>
          nameFolder(folder.path, fresh: fresh, events: events, regular: const [], you: 'Jordan Lee');
      await again([walk], fresh: true);
      await writeQuickSummary(folder.path);
      expect(now().title, isNot(contains('walkthrough')));
      final file = File('${folder.path}/transcript.json');
      file.writeAsStringSync(jsonEncode({...jsonDecode(file.readAsStringSync()) as Map, 'names': {'0': 'Jordan Lee', '1': 'Riley Chen'}}));
      expect(await again([walk]), isTrue);
      expect(now().title, 'North wing tile walkthrough');
      expect(await again([]), isFalse);
      expect(now().title, 'North wing tile walkthrough');
    });

    test('the start of the lecture is marked once, and stays away when somebody removes it', () {
      final m = record(at(8, 40), 70, lesson([(1, 'This is our morning brief.'), (14, 'Okay, now we jump into the lecture.'), (20, 'Copper bends.')]));
      expect(updateTitle(m, fresh: true), isTrue);
      final mark = readMeetingBookmarks(folder.path).single;
      expect(mark.note, 'Lecture starts');
      expect(mark.seconds, closeTo(14 * 60, 50));
      updateTitle(m, fresh: false);
      expect(readMeetingBookmarks(folder.path), hasLength(1));
      removeMeetingBookmark(folder.path, mark.id);
      updateTitle(m, fresh: false);
      updateTitle(m, fresh: true);
      expect(readMeetingBookmarks(folder.path), isEmpty);
    });

    test('what a newer version wrote is left alone', () {
      final m = record(at(10, 5), 30, talk('Good.'));
      writeMeetingMetadataValue(folder.path, titleHintKey, {'version': 2});
      expect(updateTitle(m, fresh: true, events: [festival]), isFalse);
      expect(titleWith({'version': 2, 'title': 'x'}, 'Tents'), 'Tents');
    });
  });
}
