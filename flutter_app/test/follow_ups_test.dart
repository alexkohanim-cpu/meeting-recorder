import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/ui/follow_ups.dart';
import 'package:meeting_recorder/ui/meeting_history.dart';
import 'package:meeting_recorder/ui/you.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  final now = DateTime.now();
  DateTime day(int ahead) => DateTime(now.year, now.month, now.day + ahead);

  setUp(() {
    root = Directory.systemTemp.createTempSync('follow-ups-test-');
    You.instance = You()..load(ask: false);
  });
  tearDown(() {
    You.instance = You();
    root.deleteSync(recursive: true);
  });

  Meeting meeting(String title, int daysAgo, List<MeetingNoteExcerpt> lines, {
    Map<String, String> names = const {'0': 'Riley Chen'},
    String said = 'Good morning.',
  }) {
    final folder = Directory(p.join(root.path, title.replaceAll(' ', '-')))..createSync();
    final started = DateTime(now.year, now.month, now.day - daysAgo, 10);
    File(p.join(folder.path, 'meeting.json')).writeAsStringSync(jsonEncode({'started': started.toIso8601String()}));
    File(p.join(folder.path, 'transcript.json')).writeAsStringSync(
      jsonEncode({
        'title': title,
        'seconds': 100,
        'turns': [
          {'start': 0, 'end': 4, 'spk': 0, 'text': said},
        ],
        'names': names,
      }),
    );
    final made = readMeeting(folder)!;
    saveMeetingNotes(
      made,
      MeetingNotes(
        sourceDigest: meetingNotesSourceDigest(made),
        template: MeetingNotesTemplate.general,
        excerpts: lines,
      ),
    );
    return made;
  }

  MeetingNoteExcerpt line(String text, {DateTime? due, String? owner, bool kept = true, double start = 72, String? said}) =>
      MeetingNoteExcerpt(
        id: text,
        kind: MeetingNoteKind.action,
        sourceText: said ?? text,
        summary: said == null ? null : text,
        start: start,
        due: due,
        owner: owner,
        approved: kept,
      );

  (Meeting, double?)? opened;
  var changes = 0;
  String? person; // as this device remembers it
  setUp(() => person = null);

  Future<void> open(WidgetTester tester, List<Meeting> meetings, {Size size = const Size(1200, 900), double text = 1}) async {
    opened = null;
    changes = 0;
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, page) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
          child: page!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showFollowUps(
                context,
                meetings: () => meetings,
                onChanged: () async => changes++,
                openMeeting: (meeting, seconds) => opened = (meeting, seconds),
                person: person,
                onPerson: (name) => person = name,
              ),
              child: const Text('Open list'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open list'));
    await tester.pumpAndSettle();
  }

  MeetingNoteExcerpt saved(Meeting from, String id) =>
      readMeetingNotes(from)!.excerpts.singleWhere((entry) => entry.id == id);
  // Also with who has it in front.
  Finder box(String text) => find.byWidgetPredicate((w) => w is Checkbox && 'x: ${w.semanticLabel}'.endsWith(': $text'));

  testWidgets('groups the open ones, and ticks one with undo saved in the file', (tester) async {
    final garden = meeting('Garden review', 3, [
      line('Print the map', due: day(-2), owner: 'Sam Park'),
      line('Call the office', due: day(0), owner: 'Jordan Lee'),
      line('Order seeds', due: day(20)),
      line('Clean the shed'),
    ]);
    await open(tester, [garden]);
    for (final heading in ['Overdue (1)', 'This week (1)', 'Later (1)', 'No date (1)']) {
      expect(find.text(heading), findsOneWidget);
    }
    expect(find.text('Suggested (1)'), findsNothing);

    await tester.tap(box('Print the map'));
    await tester.pumpAndSettle();
    expect(readMeetingHistory(garden).completed, {'Print the map'});
    expect(changes, 1);
    expect(find.textContaining('Print the map'), findsNothing); // in Done, which starts folded
    expect(find.text('Done (1)'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(readMeetingHistory(garden).completed, isEmpty);
    expect(find.text('Overdue (1)'), findsOneWidget);
    expect(changes, 2);

    await tester.tap(find.textContaining('Garden review').first);
    await tester.pumpAndSettle();
    expect(find.text('Follow-ups'), findsNothing);
    expect(opened?.$1.id, garden.id);
    expect(opened?.$2, 72);
  });

  testWidgets('keeps and removes suggestions with undo', (tester) async {
    final garden = meeting('Garden review', 3, [line('Print the map', kept: false)]);
    final old = meeting('Old review', 45, [line('Too old to ask about', kept: false)]);
    await open(tester, [garden, old]);
    expect(find.text('Nothing is open right now.'), findsOneWidget);
    expect(find.text('Too old to ask about'), findsNothing);
    expect(find.byType(Checkbox), findsNothing);

    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(saved(garden, 'Print the map').approved, isTrue);
    expect(find.text('No date (1)'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(saved(garden, 'Print the map').approved, isFalse);

    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(saved(garden, 'Print the map').removed, isTrue);
    expect(find.text('Print the map'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(saved(garden, 'Print the map').toJson(), line('Print the map', kept: false).toJson());
    expect(find.text('Suggested (1)'), findsOneWidget);

    await tester.tap(find.byTooltip('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Print two maps');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((saved(garden, 'Print the map').text, saved(garden, 'Print the map').approved), ('Print two maps', true));
    expect(find.text('Saved and kept'), findsOneWidget);
    expect(find.text('No date (1)'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(saved(garden, 'Print the map').toJson(), line('Print the map', kept: false).toJson());
  });

  testWidgets('folds a long list of suggestions, and filters by person and words', (tester) async {
    final garden = meeting('Garden review', 3, [
      for (var i = 1; i <= 6; i++) line('Suggestion $i', kept: false, start: i * 10),
      for (var i = 1; i <= 10; i++) line('Task $i', owner: i.isEven ? 'Sam Park' : 'Jordan Lee', start: i * 10),
    ]);
    await open(tester, [garden]);
    await tester.scrollUntilVisible(find.text('Suggested (6)'), 200, scrollable: find.byType(Scrollable).first);
    expect(find.text('Suggestion 1'), findsNothing);
    await tester.drag(find.byType(ListView), const Offset(0, 3000));
    await tester.pumpAndSettle();

    await tester.tap(find.widgetWithText(ChoiceChip, 'Sam Park'));
    await tester.pumpAndSettle();
    expect(find.text('No date (5)'), findsOneWidget);
    expect(find.text('Sam Park: Task 2'), findsOneWidget);
    expect(find.textContaining('Task 1'), findsOneWidget, reason: 'Task 10, not Task 1');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Everyone'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'suggestion 4');
    await tester.pumpAndSettle();
    expect(find.text('Suggestion 4'), findsOneWidget); // a search opens what was folded
    expect(find.textContaining('Task 4'), findsNothing);
    await tester.tap(find.byTooltip('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('No date (10)'), findsOneWidget);
  });

  testWidgets('opens on the person chosen last, with everyone one tap away', (tester) async {
    final garden = meeting('Garden review', 3, [
      line('Print the map', owner: 'Casey Morgan'),
      line('Order seeds', owner: 'Jordan Lee'),
      line('Clean the shed', owner: 'Riley Chen'),
      line('Call the office', owner: 'sam park'),
    ]);
    Future<void> reopen() async {
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open list'));
      await tester.pumpAndSettle();
    }

    await open(tester, [garden], size: const Size(360, 740), text: 2);
    expect(find.text('No date (4)'), findsOneWidget);
    await tester.ensureVisible(find.text('sam park'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('sam park'));
    await tester.pumpAndSettle();
    expect(person, 'sam park');

    person = 'Sam Park'; // the same person, spelled as another meeting has it
    await reopen();
    expect(find.text('No date (1)'), findsOneWidget);
    expect(find.text('sam park: Call the office'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'sam park')).selected, isTrue);
    // Next to Everyone, not off the end of the row.
    final places = [for (final chip in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) (chip.label as Text).data];
    expect(places, ['Everyone', 'sam park', 'Casey Morgan', 'Jordan Lee', 'Riley Chen']);

    updateMeetingNote(garden, 'Call the office', (entry) => entry.copyWith(removed: true));
    await reopen();
    expect(find.text('Sam Park has nothing open.'), findsOneWidget);
    expect(find.textContaining('Print the map'), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text('Show everyone'));
    await tester.pumpAndSettle();
    expect(find.text('No date (3)'), findsOneWidget);
    expect(person, isNull);
    await reopen();
    expect(find.text('No date (3)'), findsOneWidget);
    expect(find.text('Sam Park'), findsNothing);
  });

  testWidgets('edits a line, and copies the list', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final garden = meeting('Garden review', 3, [
      line('Print the map', due: day(3)),
      line('Only a suggestion', kept: false),
    ]);
    await open(tester, [garden]);
    await tester.tap(find.byTooltip('Edit or remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Edit').last);
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Print two maps');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Riley Chen'));
    await tester.tap(find.widgetWithText(ChoiceChip, 'No date'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final after = saved(garden, 'Print the map');
    expect((after.text, after.owner, after.due), ('Print two maps', 'Riley Chen', null));

    await tester.tap(find.text('Copy list'));
    await tester.pumpAndSettle();
    expect(copied, 'Follow-ups\n\nRiley Chen\n- Print two maps');
  });

  testWidgets('adds one to the latest meeting, or to another, on a narrow screen with large text', (tester) async {
    final latest = meeting('Garden review', 1, [line('Print the map', due: day(-1), owner: 'Jordan Lee')]);
    final older = meeting('Budget review', 4, [
      line('Suggested with a rather long sentence that needs a few lines on a phone', kept: false),
    ]);
    await open(tester, [latest, older], size: const Size(360, 740), text: 2);
    expect(tester.takeException(), isNull);
    Future<void> add(String text, {String? to}) async {
      await tester.tap(find.byType(FloatingActionButton));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'What to do'), text);
      await tester.pump();
      if (to != null) {
        await tester.ensureVisible(find.byType(DropdownButtonFormField<Meeting>));
        await tester.pumpAndSettle();
        await tester.tap(find.byType(DropdownButtonFormField<Meeting>));
        await tester.pumpAndSettle();
        await tester.tap(find.textContaining(to).last);
        await tester.pumpAndSettle();
      }
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    }

    await add('Call the office');
    expect(readFollowUps(latest).where((item) => item.open), hasLength(2));
    await add('Order seeds', to: 'Budget review');
    expect(readFollowUps(older).singleWhere((item) => item.open).line.text, 'Order seeds');
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(readFollowUps(older).where((item) => item.open), isEmpty);
    // Every row fits, down to the end of the list.
    await tester.fling(find.byType(ListView), const Offset(0, -3000), 3000);
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('says why a change was not saved, and shows the current list', (tester) async {
    final garden = meeting('Garden review', 3, [line('Print the map'), line('Clean the shed')]);
    await open(tester, [garden]);
    final marker = File(p.join(garden.folder, workingFile))
      ..writeAsStringSync(jsonEncode({'host': Platform.localHostname, 'pid': pid, 'what': 'transcribing'}));
    await tester.tap(box('Print the map'));
    await tester.pumpAndSettle();
    expect(find.text('This meeting is being transcribed. Try again when it finishes.'), findsOneWidget);
    expect(readMeetingHistory(garden).completed, isEmpty);
    expect(changes, 0);
    marker.deleteSync();

    updateMeetingNote(garden, 'Print the map', (entry) => entry.copyWith(removed: true));
    await tester.tap(box('Print the map'));
    await tester.pumpAndSettle();
    expect(find.textContaining('This line changed meanwhile.'), findsOneWidget);
    expect(find.text('Print the map'), findsNothing);
    expect(find.text('Clean the shed'), findsOneWidget);
  });

  testWidgets('says what makes follow-ups appear', (tester) async {
    person = 'Sam Park';
    await open(tester, []);
    expect(find.byType(ChoiceChip), findsNothing);
    expect(find.textContaining('No follow-ups yet.'), findsOneWidget);
  });

  testWidgets('keeping a line or changing its words leaves it with whoever promised it', (tester) async {
    const said = "I'll print the map of the beds for Sam.", map = 'Print the map of the beds';
    const names = {'0': 'Jordan Lee', '1': 'Sam Park'};
    // A language model named the wrong one.
    final found = line(map, said: said, owner: 'Sam Park', kept: false, start: 0);
    final garden = meeting('Garden review', 3, [found], names: names, said: said);
    await open(tester, [garden]);
    expect(find.text('Jordan Lee: $map'), findsOneWidget);

    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect(find.text('No date (1)'), findsOneWidget);
    expect(find.text('Jordan Lee: $map'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(saved(garden, map).toJson(), found.toJson());

    await tester.tap(find.byTooltip('Edit'));
    await tester.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Jordan Lee'), findsOneWidget);
    await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Hang up two maps');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.text('Jordan Lee: Hang up two maps'), findsOneWidget);
    // And with that voice, once it has its right name.
    final corrected = meeting('Garden review', 3, [saved(garden, map)], names: {...names, '0': 'Riley Chen'}, said: said);
    expect(readFollowUps(corrected).single.who!.label, 'Riley Chen');
  });

  group('who is you', () {
    final saves = <(String?, bool)>[];
    void ask({String? name}) => You.instance = You()..load(name: name, save: (name, ask) => saves.add((name, ask)));
    setUp(() {
      saves.clear();
      ask();
    });

    List<String?> chips(WidgetTester tester) =>
        [for (final chip in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) (chip.label as Text).data];
    String chosen(WidgetTester tester) =>
        (tester.widgetList<ChoiceChip>(find.byType(ChoiceChip)).singleWhere((chip) => chip.selected).label as Text).data!;
    Finder you(String line) => find.byWidgetPredicate((w) => w is Checkbox && w.semanticLabel == 'You: $line');
    Future<void> reopen(WidgetTester tester) async {
      await tester.tap(find.byType(CloseButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Open list'));
      await tester.pumpAndSettle();
    }

    /// Jordan Lee is in all three meetings, the others in one each.
    List<Meeting> library() => [
      meeting('Garden review', 3, [
        line('Print the map', owner: 'Jordan Lee'),
        line('Call the office', owner: 'Sam Park', due: day(0)),
        line('Order seeds'),
      ], names: {'0': 'Jordan Lee', '1': 'Sam Park'}),
      meeting('Budget review', 4, [line('Send the numbers', owner: 'jordan lee')], names: {'0': 'Jordan Lee', '1': 'Riley Chen'}),
      meeting('Library day', 5, [line('Dust the shelves', kept: false)], names: {'0': 'Jordan Lee'}),
    ];

    testWidgets('one name is in clearly the most meetings: yes, and the page is theirs from then on', (tester) async {
      await open(tester, library());
      expect(find.text('Are you Jordan Lee?'), findsOneWidget);
      expect((chips(tester).first, chosen(tester)), ('Everyone', 'Everyone'));
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      expect(You.instance.name, 'Jordan Lee');
      expect(saves, [('Jordan Lee', false)]);
      expect(find.text('Are you Jordan Lee?'), findsNothing);
      expect(chips(tester), ['Yours', 'Everyone', 'Sam Park']);
      expect(chosen(tester), 'Yours');
      expect(you('Print the map'), findsOneWidget);
      expect(you('Send the numbers'), findsOneWidget);
      expect(find.textContaining('Call the office'), findsNothing);
      expect(person, isNull, reason: 'theirs is where it opens by itself');

      await reopen(tester);
      expect(chosen(tester), 'Yours');
      expect(find.text('Are you Jordan Lee?'), findsNothing);
      await tester.tap(find.text('Everyone'));
      await tester.pumpAndSettle();
      expect(find.text('Sam Park: Call the office'), findsOneWidget);
      await reopen(tester);
      expect(chosen(tester), 'Everyone', reason: 'as chosen the last time');
      await tester.tap(find.widgetWithText(ChoiceChip, 'Yours'));
      await tester.pumpAndSettle();
      await reopen(tester);
      expect(chosen(tester), 'Yours');
      person = 'Sam Park';
      await reopen(tester);
      expect(chosen(tester), 'Sam Park');
    });

    testWidgets('a wrong yes can be taken back', (tester) async {
      await open(tester, library());
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Are you Jordan Lee?'), findsOneWidget);
      expect((You.instance.name, chosen(tester)), (null, 'Everyone'));
      expect(saves.last, (null, true));
    });

    testWidgets('someone else: picked from the names, or typed', (tester) async {
      await open(tester, library());
      Future<void> other() async {
        await tester.tap(find.text('Someone else…'));
        await tester.pumpAndSettle();
      }

      await other();
      expect(tester.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(You.instance.name, isNull);
      expect(find.text('Are you Jordan Lee?'), findsOneWidget);
      await other();
      await tester.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text('Sam Park')));
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect((You.instance.name, chosen(tester)), ('Sam Park', 'Yours'));
      expect(you('Call the office'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      await other();
      await tester.enterText(find.byType(TextField).last, ' Casey  Morgan ');
      await tester.pump();
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(You.instance.name, 'Casey Morgan');
    });

    testWidgets('nobody stands out: the names to pick from', (tester) async {
      await open(tester, [
        meeting('Garden review', 3, [line('Print the map', owner: 'Jordan Lee')], names: {'0': 'Jordan Lee', '1': 'Sam Park'}),
      ]);
      expect(find.text('Which one is you?'), findsOneWidget);
      expect(find.text('Yes'), findsNothing);
      await tester.tap(find.widgetWithText(ActionChip, 'Jordan Lee'));
      await tester.pumpAndSettle();
      expect(You.instance.name, 'Jordan Lee');
      expect(you('Print the map'), findsOneWidget);
    });

    testWidgets('not now: it does not ask again, unless that was a mistake', (tester) async {
      await open(tester, library());
      await tester.tap(find.byTooltip('Don’t ask again'));
      await tester.pumpAndSettle();
      expect(find.text('Are you Jordan Lee?'), findsNothing);
      expect(saves, [(null, false)]);
      expect(chips(tester).first, 'Everyone');
      await tester.tap(find.text('Undo'));
      await tester.pumpAndSettle();
      expect(find.text('Are you Jordan Lee?'), findsOneWidget);
      await tester.tap(find.byTooltip('Don’t ask again'));
      await tester.pumpAndSettle();
      await reopen(tester);
      expect(find.text('Are you Jordan Lee?'), findsNothing);
    });

    testWidgets('there is nobody to ask about while no voice has a name', (tester) async {
      await open(tester, [
        meeting('Garden review', 3, [line('Print the map', owner: 'Sam Park')], names: const {}),
      ]);
      expect(find.byType(WhoIsYou), findsNothing);
    });

    testWidgets('it can be answered before there is anything to do', (tester) async {
      await open(tester, [meeting('Garden review', 3, [], names: {'0': 'Jordan Lee'})]);
      expect(find.text('Are you Jordan Lee?'), findsOneWidget);
      await tester.tap(find.text('Yes'));
      await tester.pumpAndSettle();
      expect(You.instance.name, 'Jordan Lee');
      expect(find.byType(WhoIsYou), findsNothing);
      expect(find.textContaining('No follow-ups yet.'), findsOneWidget);
    });

    testWidgets('yours also has the open ones nobody has yet: as many as the button says', (tester) async {
      ask(name: 'Jordan Lee');
      final all = library();
      await open(tester, all);
      expect(find.text('No date (2)'), findsOneWidget);
      expect(find.text('No name yet (1)'), findsOneWidget);
      expect(find.text('Order seeds'), findsOneWidget);
      final open_ = [for (final each in all) for (final item in readFollowUps(each)) if (item.open) item.who];
      expect(followUpsButton(open_, 'Jordan Lee').number, 3);
      expect(followUpsButton(open_, 'Jordan Lee').hint, '2 for you and 1 with no name yet. Someone else has 1.');

      for (final task in ['Print the map', 'Send the numbers', 'Order seeds']) {
        await tester.tap(box(task));
        await tester.pumpAndSettle();
      }
      expect(find.text('You have nothing open.'), findsOneWidget);
      await tester.tap(find.text('Show everyone'));
      await tester.pumpAndSettle();
      expect(find.text('Sam Park: Call the office'), findsOneWidget);
    });

    testWidgets('the copied list has the name, never "You"', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
      ask(name: 'Jordan Lee');
      await open(tester, library());
      expect(you('Print the map'), findsOneWidget);
      await tester.tap(find.text('Copy list'));
      await tester.pumpAndSettle();
      expect(copied, 'Follow-ups\n\nJordan Lee\n- Print the map\n- Send the numbers\n\nNo owner\n- Order seeds');
    });

    testWidgets('changing only the words leaves the owner to the voice', (tester) async {
      ask(name: 'Jordan Lee');
      final garden = meeting('Garden review', 3, [
        line("I'll print the map.", start: 0),
      ], names: {'0': 'Jordan Lee'}, said: "I'll print the map.");
      await open(tester, [garden]);
      await tester.tap(find.byTooltip('Edit or remove'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Edit').last);
      await tester.pumpAndSettle();
      expect(find.widgetWithText(TextField, 'Jordan Lee'), findsOneWidget, reason: 'the name, not "You"');
      await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Print two maps');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(saved(garden, "I'll print the map.").owner, isNull);
      expect(you('Print two maps'), findsOneWidget);
    });

    for (final (what, all) in [('a name to confirm', true), ('names to pick from', false)]) {
      testWidgets('fits a small phone with large text: $what', (tester) async {
        final semantics = tester.ensureSemantics();
        final meetings = library();
        await open(tester, all ? meetings : meetings.take(1).toList(), size: const Size(360, 640), text: 2);
        expect(tester.takeException(), isNull);
        expect(find.text(all ? 'Are you Jordan Lee?' : 'Which one is you?').hitTestable(), findsOneWidget);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await tester.tap(find.text('Someone else…'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text('Save').hitTestable(), findsOneWidget);
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
        await tester.tap(all ? find.text('Yes') : find.widgetWithText(ActionChip, 'Jordan Lee'));
        await tester.pumpAndSettle();
        expect(chosen(tester), 'Yours');
        await tester.fling(find.byType(ListView), const Offset(0, -3000), 3000);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        semantics.dispose();
      });
    }
  });

  test('what nobody has yet is listed by the day it is due, then without one', () {
    final all = [
      meeting('Garden review', 1, [line('Print the map', due: day(5)), line('Call the office')], names: const {}),
      meeting('Budget review', 2, [line('Clean the shed')], names: const {}),
      meeting('Library day', 3, [line('Order seeds', due: day(1)), line('Send the numbers', due: day(-1))], names: const {}),
    ];
    final groups = groupFollowUps([for (final each in all) ...readFollowUps(each)], now, owner: 'Jordan Lee', unnamed: true);
    expect([for (final item in groups[FollowUpGroup.unnamed]!) item.line.text],
        ['Send the numbers', 'Order seeds', 'Print the map', 'Call the office', 'Clean the shed']);
  });

  test('the button counts what can be for the user, and says how many others have', () {
    const jordan = FollowUpPerson('Jordan Lee'), sam = FollowUpPerson('Sam Park'), third = FollowUpPerson('Speaker 3', voice: 2);
    ({int number, String hint}) says(List<FollowUpPerson?> open, [String? you = 'Jordan Lee']) => followUpsButton(open, you);
    expect(says([]), (number: 0, hint: 'What to do from all meetings'));
    expect(says([jordan, sam, null], null), (number: 3, hint: '3 still open from all meetings'));
    expect(says([jordan, jordan, sam, sam]), (number: 2, hint: '2 for you. Other people have 2.'));
    expect(says([jordan, null, third, sam]), (number: 3, hint: '1 for you and 2 with no name yet. Someone else has 1.'));
    expect(says([sam, sam]), (number: 0, hint: 'Nothing open for you. Other people have 2.'));
    expect(says([null]), (number: 1, hint: '1 with no name yet.'));
  });

  testWidgets('related meetings: pick a series and see what is still open from it', (tester) async {
    final current = meeting('Garden today', 0, []);
    final before = meeting('Garden before', 7, [
      line('Print the map', owner: 'Sam Park'),
      line('Not kept', kept: false),
    ]);
    final other = meeting('Budget review', 9, [line('Send the numbers')]);
    setMeetingSeries(before, 'Garden Planning');
    // As an earlier version of the app linked it.
    writeMeetingMetadataValue(current.folder, 'recorderHistory', {
      'version': 1,
      'carryovers': [
        {'folder': other.id, 'started': other.started.toUtc().toIso8601String(), 'action': 'Send the numbers'},
      ],
    });
    tester.view.physicalSize = const Size(360, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        builder: (context, page) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)),
          child: page!,
        ),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMeetingHistory(
                context,
                current: current,
                meetings: [current, before, other],
                onChanged: () async {},
                openMeeting: (_, _) {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(find.text('Send the numbers', skipOffstage: false), findsOneWidget);
    await tester.tap(find.widgetWithText(ActionChip, 'Garden Planning'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(readMeetingHistory(current).series, 'Garden Planning');
    expect(readMeetingHistory(current).carryovers, hasLength(1));
    expect(find.textContaining('Garden before'), findsOneWidget);
    expect(find.text('Not kept', skipOffstage: false), findsNothing);
    await tester.ensureVisible(box('Print the map'));
    await tester.pumpAndSettle();
    await tester.tap(box('Print the map'));
    await tester.pumpAndSettle();
    expect(readMeetingHistory(before).completed, {'Print the map'});
    await tester.tap(box('Print the map')); // still there, to take it back
    await tester.pumpAndSettle();
    expect(readMeetingHistory(before).completed, isEmpty);

    await tester.tap(find.text('All follow-ups'));
    await tester.pumpAndSettle();
    expect(find.text('Follow-ups'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('related meetings: a long series reads the older ones when they are asked for', (tester) async {
    final current = meeting('Garden today', 0, []);
    final earlier = [for (var week = 1; week <= 12; week++) meeting('Garden $week', week * 7, [line('Water bed $week')])];
    for (final each in [current, ...earlier]) {
      setMeetingSeries(each, 'Garden Planning');
    }
    tester.view.physicalSize = const Size(1200, 4000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showMeetingHistory(
                context,
                current: current,
                meetings: [current, ...earlier],
                series: {for (final each in earlier) each.folder: readMeetingSeries(each)},
                onChanged: () async {},
                openMeeting: (_, _) {},
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(box('Water bed 10'), findsOneWidget);
    expect(find.text('Water bed 11'), findsNothing);
    await tester.tap(find.text('Show all 12 meetings'));
    await tester.pumpAndSettle();
    await tester.tap(box('Water bed 12'));
    await tester.pumpAndSettle();
    expect(readMeetingHistory(earlier.last).completed, {'Water bed 12'});
    expect(box('Water bed 11'), findsOneWidget);
  });
}
