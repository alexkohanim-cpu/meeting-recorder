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
import 'package:path/path.dart' as p;

void main() {
  late Directory root;
  final now = DateTime.now();
  DateTime day(int ahead) => DateTime(now.year, now.month, now.day + ahead);

  setUp(() => root = Directory.systemTemp.createTempSync('follow-ups-test-'));
  tearDown(() => root.deleteSync(recursive: true));

  Meeting meeting(String title, int daysAgo, List<MeetingNoteExcerpt> lines) {
    final folder = Directory(p.join(root.path, title.replaceAll(' ', '-')))..createSync();
    final started = DateTime(now.year, now.month, now.day - daysAgo, 10);
    File(p.join(folder.path, 'meeting.json')).writeAsStringSync(jsonEncode({'started': started.toIso8601String()}));
    File(p.join(folder.path, 'transcript.json')).writeAsStringSync(
      jsonEncode({
        'title': title,
        'seconds': 100,
        'turns': [
          {'start': 0, 'end': 4, 'spk': 0, 'text': 'Good morning.'},
        ],
        'names': {'0': 'Riley Chen'},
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

  MeetingNoteExcerpt line(String text, {DateTime? due, String? owner, bool kept = true, double start = 72}) =>
      MeetingNoteExcerpt(
        id: text,
        kind: MeetingNoteKind.action,
        sourceText: text,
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
  Finder box(String text) => find.byWidgetPredicate((w) => w is Checkbox && w.semanticLabel == text);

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
    expect(find.text('Print the map'), findsNothing); // in Done, which starts folded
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
    expect(find.text('Task 1'), findsNothing);
    await tester.tap(find.widgetWithText(ChoiceChip, 'Everyone'));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'suggestion 4');
    await tester.pumpAndSettle();
    expect(find.text('Suggestion 4'), findsOneWidget); // a search opens what was folded
    expect(find.text('Task 4'), findsNothing);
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
    expect(find.text('Call the office'), findsOneWidget);
    expect(tester.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'sam park')).selected, isTrue);
    // Next to Everyone, not off the end of the row.
    final places = [for (final chip in tester.widgetList<ChoiceChip>(find.byType(ChoiceChip))) (chip.label as Text).data];
    expect(places, ['Everyone', 'sam park', 'Casey Morgan', 'Jordan Lee', 'Riley Chen']);

    updateMeetingNote(garden, 'Call the office', (entry) => entry.copyWith(removed: true));
    await reopen();
    expect(find.text('Sam Park has nothing open.'), findsOneWidget);
    expect(find.text('Print the map'), findsNothing);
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
