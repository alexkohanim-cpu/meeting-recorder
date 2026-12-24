import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/ui/meeting_notes.dart';

void main() {
  late Directory root, folder;
  late int changes;
  double? opened;
  int? named;

  const said = [
    'I will send the budget to Riley by Friday.',
    'We decided to use the new sign up form.',
    'Who has the key for the garden shed?',
    'The seed order is late because the supplier moved.',
    'Can you print the posters for the reading day?',
  ];

  Meeting write([List<String> lines = said]) {
    File('${folder.path}/transcript.json').writeAsStringSync(
      jsonEncode({
        'title': 'Garden planning',
        'seconds': 600.0,
        'turns': [
          for (final (i, text) in lines.indexed)
            {'start': i * 60.0, 'end': i * 60.0 + 50, 'spk': i.isEven ? 0 : 1, 'text': text},
        ],
        'names': {'0': 'Jordan Lee'},
      }),
    );
    return readMeeting(folder)!;
  }

  MeetingNoteExcerpt line(int i, MeetingNoteKind kind, [String? short]) => MeetingNoteExcerpt(
    id: noteId(i * 60.0, said[i]),
    kind: kind,
    sourceText: said[i],
    start: i * 60.0,
    speaker: i.isEven ? 'Jordan Lee' : null,
    summary: short,
  );

  void save(Meeting meeting, {String? model}) => saveMeetingNotes(
    meeting,
    MeetingNotes(
      sourceDigest: meetingNotesSourceDigest(meeting),
      template: MeetingNotesTemplate.general,
      revision: quickSummaryRevision,
      model: model,
      overview: 'The group planned the spring garden.',
      topics: const [MeetingTopic(title: 'Budget and sign up', start: 0), MeetingTopic(title: 'Seed order', start: 180)],
      excerpts: [
        line(1, MeetingNoteKind.decision, 'Use the new sign up form'),
        line(0, MeetingNoteKind.action, 'Send the budget to Riley').copyWith(approved: true, owner: 'Jordan Lee'),
        line(4, MeetingNoteKind.action, 'Print the posters for the reading day'),
        line(2, MeetingNoteKind.question),
        line(3, MeetingNoteKind.overview),
      ],
    ),
  );

  setUp(() {
    root = Directory.systemTemp.createTempSync('summary-');
    folder = Directory('${root.path}/2026-01-05_090000')..createSync();
    changes = 0;
    opened = null;
    named = null;
  });
  tearDown(() => root.deleteSync(recursive: true));

  MeetingNotes saved() => readMeetingNotes(readMeeting(folder)!)!;
  MeetingNoteExcerpt one(int i) => saved().excerpts.firstWhere((e) => e.id == noteId(i * 60.0, said[i]));

  Future<void> show(
    WidgetTester tester, {
    Size size = const Size(700, 1600),
    double text = 1,
    bool dark = false,
    bool canEdit = true,
    Meeting? meeting,
  }) async {
    tester.view
      ..physicalSize = size
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: dark ? Brightness.dark : Brightness.light),
        home: MediaQuery(
          data: MediaQueryData(size: size, textScaler: TextScaler.linear(text)),
          child: Scaffold(
            body: MeetingSummary(
              meeting: meeting ?? readMeeting(folder)!,
              canEdit: canEdit,
              onChanged: () => changes++,
              onOpenSource: (seconds) => opened = seconds,
              onNameVoice: (spk) => named = spk,
            ),
          ),
        ),
      ),
    );
    await tester.pump();
  }

  testWidgets('shows what came of the meeting, and a tap goes to the moment it was said', (tester) async {
    save(write());
    await show(tester);
    for (final text in [
      'The group planned the spring garden.',
      '1 open',
      'Send the budget to Riley',
      'Use the new sign up form',
      'Seed order',
      'Open questions',
      'Key points',
    ]) {
      expect(find.text(text), findsOneWidget, reason: text);
    }
    await tester.tap(find.text('Use the new sign up form'));
    expect(opened, 60);
    await tester.tap(find.text('Seed order'));
    expect(opened, 180);
  });

  testWidgets('a meeting without a summary gets one by itself, and one from an older version is written again', (tester) async {
    final meeting = write();
    await show(tester);
    await tester.pump();
    expect(saved().revision, quickSummaryRevision);
    expect(changes, 1);

    final old = saved().toJson()..remove('revision');
    final notes = MeetingNotes.fromJson(jsonDecode(jsonEncode(old)) as Map<String, dynamic>);
    saveMeetingNotes(meeting, notes.copyWith(personalNotes: 'Bring gloves'));
    await tester.pumpWidget(const SizedBox()); // closed, and opened again later
    await show(tester, meeting: readMeeting(folder));
    await tester.pump();
    expect((saved().revision, saved().personalNotes), (quickSummaryRevision, 'Bring gloves'));
  });

  testWidgets('ticking a follow-up is saved and can be undone', (tester) async {
    save(write());
    await show(tester);
    await tester.tap(find.byType(Checkbox));
    await tester.pumpAndSettle();
    expect(readMeetingHistory(readMeeting(folder)!).completed, {one(0).id});
    expect(find.text('1 open'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(readMeetingHistory(readMeeting(folder)!).completed, isEmpty);
    expect(changes, 2);
  });

  testWidgets('a suggested follow-up is kept or removed, with Undo', (tester) async {
    save(write());
    await show(tester);
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(one(4).removed, isTrue);
    expect(find.text('Print the posters for the reading day'), findsNothing);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Keep'));
    await tester.pumpAndSettle();
    expect((one(4).removed, one(4).approved), (false, true));
    expect(find.text('2 open'), findsOneWidget);
  });

  testWidgets('many suggestions are folded so the decisions stay in reach', (tester) async {
    final meeting = write();
    save(meeting);
    editMeetingNotes(
      meeting,
      (notes) => notes!.copyWith(
        excerpts: [
          ...notes.excerpts,
          for (var i = 0; i < 6; i++)
            MeetingNoteExcerpt(id: 'more-$i', kind: MeetingNoteKind.action, sourceText: 'Task $i', start: 300.0 + i),
        ],
      ),
    );
    await show(tester);
    expect(find.text('Keep'), findsNWidgets(3));
    await tester.tap(find.text('Show 4 more'));
    await tester.pump();
    expect(find.text('Keep'), findsNWidgets(7));
  });

  testWidgets('a follow-up can be added with an owner', (tester) async {
    save(write());
    await show(tester);
    await tester.tap(find.text('Add').first);
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).at(find.byType(TextField).evaluate().length - 2), 'Order more soil');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Jordan Lee'));
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    final added = saved().excerpts.where((e) => e.added).single;
    expect((added.text, added.owner, added.approved), ('Order more soil', 'Jordan Lee', true));
  });

  testWidgets('a line can be reworded, moved to follow-ups and taken off', (tester) async {
    save(write());
    await show(tester);
    Future<void> menu(String text, String action) async {
      final row = find.ancestor(of: find.text(text), matching: find.byType(Row)).first;
      await tester.tap(find.descendant(of: row, matching: find.byTooltip('Edit or remove')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(action).last);
      await tester.pumpAndSettle();
    }

    await menu('Use the new sign up form', 'Edit');
    expect(find.textContaining('We decided to use the new sign up form.'), findsOneWidget);
    await tester.enterText(find.byType(TextField).last, 'New form from March');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(one(1).text, 'New form from March');

    await menu('New form from March', 'Make it a follow-up');
    expect((one(1).kind, one(1).approved), (MeetingNoteKind.action, true));
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect((one(1).kind, one(1).approved), (MeetingNoteKind.decision, false));
  });

  testWidgets('my notes save as I type and are not replaced while I am typing', (tester) async {
    save(write());
    await show(tester);
    final field = find.widgetWithText(TextField, 'Type your own notes. They save as you type.');
    await tester.enterText(field, 'Ask about par');
    await show(tester, meeting: readMeeting(folder)); // the library read the folder again
    expect(find.text('Ask about par'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'Ask about parking');
    await tester.pump(const Duration(seconds: 1));
    expect(saved().personalNotes, 'Ask about parking');
    await tester.enterText(find.byType(TextField), 'Ask about parking and keys');
    await tester.pumpWidget(const SizedBox()); // left before the pause that saves
    expect(saved().personalNotes, 'Ask about parking and keys');
  });

  testWidgets('notes typed while recording are listed with their time', (tester) async {
    save(write());
    addMeetingBookmark(folder.path, 125, note: 'Check the shed');
    await show(tester);
    await tester.tap(find.text('Check the shed'));
    expect(opened, 125);
  });

  testWidgets('copies plain text for an e-mail', (tester) async {
    save(write());
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    await show(tester);
    await tester.tap(find.text('Copy'));
    await tester.pump();
    expect(copied, contains('Follow-ups\n[ ] Send the budget to Riley - Jordan Lee (0:00)\n'));
    expect(copied, contains('Possible follow-ups\n[ ] Print the posters for the reading day (4:00)\n'));
    expect(copied, contains('Decisions\n- Use the new sign up form (1:00)\n'));
    expect(copied, isNot(contains('#')));
  });

  testWidgets('a summary written by a model waits for a request after the transcript changed', (tester) async {
    save(write(), model: 'made-up:20b');
    await show(tester);
    expect(find.textContaining('Written by made-up 20b'), findsOneWidget);
    await show(tester, meeting: write([...said, 'One more thing.']));
    expect(find.text('The transcript changed after this was written.'), findsOneWidget);
    expect(saved().model, 'made-up:20b');
    await tester.tap(find.text('Write again'));
    await tester.pumpAndSettle();
    expect(saved().model, isNull);
    expect(one(0).owner, 'Jordan Lee');
  });

  testWidgets('an unnamed voice asks for a name', (tester) async {
    save(write());
    await show(tester);
    await tester.tap(find.text('Name speaker 2'));
    expect(named, 1);
  });

  testWidgets('nothing can be changed while the transcript is being written', (tester) async {
    save(write());
    await show(tester, canEdit: false);
    expect(find.text('Keep'), findsNothing);
    expect(find.text('Add'), findsNothing);
    expect(tester.widgetList<Checkbox>(find.byType(Checkbox)).map((box) => box.onChanged), everyElement(isNull));
    expect(find.text('Copy'), findsOneWidget);
  });

  for (final (name, size, text, dark) in [
    ('small phone with double text', const Size(360, 5200), 2.0, false),
    ('phone, dark', const Size(390, 2600), 1.0, true),
    ('wide window', const Size(1000, 1400), 1.0, false),
  ]) {
    testWidgets('fits: $name', (tester) async {
      save(write());
      await show(tester, size: size, text: text, dark: dark);
      expect(tester.takeException(), isNull);
      final followUps = tester.getTopLeft(find.text('Follow-ups')), topics = tester.getTopLeft(find.text('Topics'));
      if (size.width >= 860) {
        expect(topics.dx, greaterThan(followUps.dx + 300));
      } else {
        expect(topics.dy, greaterThan(followUps.dy));
      }
    });
  }
}
