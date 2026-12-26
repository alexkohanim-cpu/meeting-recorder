import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/ui/follow_up_tile.dart';
import 'package:meeting_recorder/ui/meeting_notes.dart';
import 'package:meeting_recorder/ui/summary_model.dart';
import 'package:meeting_recorder/ui/you.dart';

/// Writes when the test says so.
class _Writer implements SummaryWriter {
  final go = Completer<void>();
  late void Function(int, int) step;
  @override
  String get label => 'made-up 20b';
  @override
  Future<MeetingNotes> summarize(Meeting meeting, MeetingNotes? previous, void Function(int, int) progress) async {
    step = progress;
    await go.future;
    return MeetingNotes(
      sourceDigest: meetingNotesSourceDigest(meeting),
      template: MeetingNotesTemplate.general,
      excerpts: const [],
      overview: 'The garden opens in April.',
      model: 'made-up:20b',
    );
  }

  @override
  void cancel() {}
}

class _Model extends SummaryModel {
  final made = _Writer();
  @override
  SummaryWriter? writer() => chosen == null ? null : made;
  @override
  Future<List<LocalModel>> installed() async => const [LocalModel('made-up:20b', 14000000000, suggested: true), LocalModel('tiny:1b', 900000000)];
}

final _isRoot = !Platform.isWindows && '${Process.runSync('id', ['-u']).stdout}'.trim() == '0';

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

  void save(Meeting meeting, {String? model, String? overview = 'The group planned the spring garden.'}) => saveMeetingNotes(
    meeting,
    MeetingNotes(
      sourceDigest: meetingNotesSourceDigest(meeting),
      template: MeetingNotesTemplate.general,
      revision: quickSummaryRevision,
      model: model,
      overview: overview,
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
      'Jordan Lee: Send the budget to Riley',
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

  testWidgets('a long summary shows the screen first and has every line a moment later', (tester) async {
    save(write());
    editMeetingNotes(readMeeting(folder)!, (notes) => notes!.copyWith(excerpts: [
      for (var i = 0; i < 40; i++)
        MeetingNoteExcerpt(id: 'd$i', kind: MeetingNoteKind.decision, sourceText: 'Decision number $i', start: i * 60),
    ]));
    await show(tester, size: const Size(1000, 400));
    Finder line(int i) => find.text('Decision number $i', skipOffstage: false);
    expect((line(0).evaluate().length, line(39).evaluate().length), (1, 0));
    final top = tester.getTopLeft(line(0));
    await tester.pumpAndSettle();
    expect((line(39).evaluate().length, tester.getTopLeft(line(0))), (1, top));

    // Select all takes the lines below the screen too.
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    final region = tester.state<SelectableRegionState>(find.byType(SelectableRegion));
    region.selectAll();
    await tester.pump();
    Actions.invoke(tester.element(line(0)), CopySelectionTextIntent.copy);
    await tester.pump();
    expect(copied, allOf(contains('Decision number 0'), contains('Decision number 39')));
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

  testWidgets('a wrong suggestion is corrected in one step, and that keeps it, with Undo', (tester) async {
    save(write());
    final before = one(4).toJson();
    await show(tester);
    await tester.tap(find.byTooltip('Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Print ten posters');
    await tester.tap(find.widgetWithText(ChoiceChip, 'Jordan Lee'));
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect((one(4).text, one(4).owner, one(4).approved), ('Print ten posters', 'Jordan Lee', true));
    expect(find.text('Saved and kept'), findsOneWidget);
    expect(find.text('2 open'), findsOneWidget);
    await tester.tap(find.text('Undo'));
    await tester.pumpAndSettle();
    expect(one(4).toJson(), before);
    expect(find.text('1 open'), findsOneWidget);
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

  testWidgets('a pause while typing my notes takes away neither the new line nor the place of the cursor', (tester) async {
    save(write());
    await show(tester);
    await tester.showKeyboard(find.byType(TextField));
    tester.testTextInput.updateEditingValue(
      const TextEditingValue(text: 'Call Sam\nAsk Riley\n', selection: TextSelection.collapsed(offset: 8)),
    );
    await tester.pump(const Duration(seconds: 1));
    expect(saved().personalNotes, 'Call Sam\nAsk Riley');
    await show(tester, meeting: readMeeting(folder)); // the library read the folder again
    final typed = tester.widget<TextField>(find.byType(TextField)).controller!;
    expect((typed.text, typed.selection.baseOffset), ('Call Sam\nAsk Riley\n', 8));
  });

  testWidgets('Ctrl+R while typing my notes does not reach the page, where it starts a recording', (tester) async {
    save(write());
    final keys = <String>[];
    await show(tester);
    final page = tester.widget<MaterialApp>(find.byType(MaterialApp));
    await tester.pumpWidget(
      CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.keyR, control: true): () => keys.add('record'),
          const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () => keys.add('record'),
          const SingleActivator(LogicalKeyboardKey.keyK, control: true): () => keys.add('search'),
        },
        child: page,
      ),
    );
    await tester.showKeyboard(find.byType(TextField));
    Future<void> press(LogicalKeyboardKey held, LogicalKeyboardKey key) async {
      await tester.sendKeyDownEvent(held);
      await tester.sendKeyEvent(key);
      await tester.sendKeyUpEvent(held);
    }

    await press(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyR);
    await press(LogicalKeyboardKey.metaLeft, LogicalKeyboardKey.keyR);
    expect(keys, isEmpty);
    await press(LogicalKeyboardKey.controlLeft, LogicalKeyboardKey.keyK);
    expect(keys, ['search'], reason: 'the other keys still work');
  });

  testWidgets('my notes that cannot be saved stay in the field, also after leaving, and are saved later', (tester) async {
    save(write());
    final file = File('${folder.path}/meeting.json'), before = file.readAsStringSync();
    void full(bool now) => Process.runSync('chmod', [now ? '555' : '755', folder.path]);
    addTearDown(() => full(false));
    await show(tester);
    full(true);
    await tester.enterText(find.byType(TextField), 'Ask about parking');
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('could not be saved yet'), findsOneWidget);
    await show(tester, meeting: readMeeting(folder)); // the library read the folder again
    expect(find.text('Ask about parking'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
    expect(file.readAsStringSync(), before);
    await show(tester);
    expect(find.text('Ask about parking'), findsOneWidget);
    full(false);
    await tester.pump(const Duration(seconds: 10));
    expect(saved().personalNotes, 'Ask about parking');
    await tester.pumpWidget(const SizedBox());
  }, skip: Platform.isWindows || _isRoot); // a folder nobody may write in: root still may (the Fedora job)

  testWidgets('a summary from a newer version is left alone, and the page does not blame the disk', (tester) async {
    final meeting = write();
    File('${folder.path}/meeting.json').writeAsStringSync('{"recorderNotes":{"version":2,"future":true}}');
    await show(tester, meeting: meeting);
    await tester.pumpAndSettle();
    expect(File('${folder.path}/meeting.json').readAsStringSync(), '{"recorderNotes":{"version":2,"future":true}}');
    expect(find.textContaining('free space'), findsNothing);
    expect(find.textContaining('newer version'), findsOneWidget);
  });

  testWidgets('a damaged transcript is not called silence', (tester) async {
    final file = File('${folder.path}/transcript.json');
    for (final (text, sentence) in [
      ('{"title":"Garden","seconds":60.0,"turns":[{"start":0.0,"en', 'damaged'),
      ('{"title":"Garden","seconds":60.0,"turns":[]}', 'No speech was found'),
    ]) {
      file.writeAsStringSync(text);
      await show(tester);
      expect(find.textContaining(sentence), findsOneWidget);
      expect(file.readAsStringSync(), text);
    }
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
    Future<String> copy() async {
      await tester.tap(find.text('Copy summary'));
      await tester.pump();
      return copied!;
    }

    await copy();
    expect(find.textContaining('Summary copied. Paste it'), findsOneWidget);
    // For someone without the app: what happened in sentences, then who does what, and nothing else.
    expect(
      copied,
      'Garden planning\nMonday, January 5, 2026, 9:00 AM · 10 min\n\n'
      'The group planned the spring garden.\n\n'
      'Follow-ups\n- Jordan Lee: Send the budget to Riley\n\n'
      'Possible follow-ups (not confirmed)\n- Print the posters for the reading day (said by Jordan Lee)\n\n'
      'This summary was made automatically, so a line can be wrong.\n',
    );

    // Every list of the page is one more tap.
    await tester.tap(find.byTooltip('Summary options'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Copy every list'));
    await tester.pumpAndSettle();
    expect(copied, startsWith('Garden planning\nMonday, January 5, 2026, 9:00 AM · 10 min\nPeople: Jordan Lee\n\nThe group planned'));
    expect(copied!.split('\n').skip(2).join('\n'), isNot(contains(RegExp(r'\d:\d\d'))), reason: 'no times in the recording');
    expect(copied, contains('\nFollow-ups\n- Jordan Lee: Send the budget to Riley\n\nDecisions\n- Use the new sign up form\n'));
    expect(copied, contains('\nOpen questions\n- Who has the key for the garden shed? (Jordan Lee)\n'));
    expect(copied, contains('\nTopics\n- Budget and sign up\n- Seed order\n'));

    await tester.tap(find.byType(Checkbox));
    await tester.enterText(find.byType(TextField), 'Bring gloves');
    await tester.pump(const Duration(seconds: 1));
    expect(await copy(), contains('\n- Jordan Lee: Send the budget to Riley (done)\n'));
    expect(copied, contains('\nNotes\nBring gloves\n'));
    await tester.pump(const Duration(seconds: 1));
    expect(find.textContaining('with your notes at the end'), findsOneWidget);
  });

  testWidgets('a copied summary never shows what nobody confirmed as agreed', (tester) async {
    final meeting = write();
    save(meeting);
    updateMeetingNote(meeting, noteId(0, said[0]), (line) => line.copyWith(approved: false, due: DateTime(2026, 1, 9)));
    final text = exportMeetingNotes(meeting, saved());
    expect(text, isNot(contains('\nFollow-ups\n')));
    expect(text, contains('\nFollow-ups (not confirmed)\n- Jordan Lee: Send the budget to Riley (due Fri, Jan 9)\n'));
  });

  testWidgets('without a model the app says in a sentence who met and what about', (tester) async {
    final meeting = write();
    save(meeting, overview: null);
    await show(tester);
    const opening = 'Jordan Lee and 1 other talked for 10 minutes. They talked about budget and sign up and seed order.';
    expect(find.text(opening), findsOneWidget);
    final text = exportMeetingNotes(meeting, saved());
    expect(text, startsWith('Garden planning\nMonday, January 5, 2026, 9:00 AM · 10 min\n'));
    expect(text, contains('\n\n$opening\n\nFollow-ups\n'));
    // Sentences the app picked out of the talk stay on the page: on paper nobody can tell what they are about.
    expect(text, isNot(contains('supplier moved')));
  });

  testWidgets('the menu of the summary does not look like the menu of the meeting', (tester) async {
    save(write());
    await show(tester);
    final menu = find.byTooltip('Summary options');
    expect(find.descendant(of: menu, matching: find.byIcon(Icons.tune)), findsOneWidget);
    expect(find.descendant(of: menu, matching: find.byIcon(Icons.more_vert)), findsNothing);
    await tester.tap(menu);
    await tester.pumpAndSettle();
    expect(find.text('Write it again'), findsOneWidget);
  });

  testWidgets('a summary written by a model waits for a request after the transcript changed', (tester) async {
    save(write(), model: 'made-up:20b');
    await show(tester);
    expect(find.textContaining('Written by made-up 20b'), findsOneWidget);
    await show(tester, meeting: write([...said, 'One more thing.']));
    expect(find.text('Names or words changed after this was written.'), findsOneWidget);
    expect(saved().model, 'made-up:20b');
    await tester.tap(find.text('Write again'));
    await tester.pumpAndSettle();
    expect(saved().model, isNull);
    expect(one(0).owner, 'Jordan Lee');
  });

  group('with a language model on this computer', () {
    final before = SummaryModel.instance;
    late _Model model;
    final settings = <Object?>[];
    setUp(() {
      settings.clear();
      model = _Model()
        ..load(save: (name, automatic) => settings.add((name, automatic)), declined: () => settings.add('no thanks'));
      SummaryModel.instance = model;
    });
    tearDown(() => SummaryModel.instance = before);

    final offered = find.textContaining('This computer can write a real summary of every meeting');

    testWidgets('one tap turns on real summaries: this one starts, and the older ones are asked about', (tester) async {
      var asked = 0;
      model
        ..olderCount = (() => 4)
        ..writeOlder = (() => asked++);
      save(write());
      await show(tester);
      await tester.pump();
      expect(offered, findsOneWidget);
      await tester.tap(find.text('Turn on'));
      await tester.pump();
      expect(settings, [('made-up:20b', true)]);
      expect(model.automatic, isTrue);
      expect(offered, findsNothing);
      expect(find.textContaining('3 more meetings of the last two months'), findsOneWidget);
      await tester.tap(find.text('Write them'));
      await tester.pump();
      expect((asked, find.text('Write them').evaluate().length), (1, 0));
      expect(find.text('made-up 20b is writing the summary. You can keep working.'), findsOneWidget);
      expect(find.text('Starting the model…'), findsOneWidget);
      model.made.step(1, 1);
      await tester.pump();
      expect(find.text('Writing the summary…'), findsOneWidget);
      expect(find.text('The group planned the spring garden.'), findsOneWidget, reason: 'the old one stays until then');
      await tester.runAsync(() async {
        model.made.go.complete();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(find.text('The garden opens in April.'), findsOneWidget);
      expect(find.textContaining('Written by made-up 20b on your computer'), findsOneWidget);
      expect(saved().excerpts.where((line) => line.approved), hasLength(1), reason: 'what was kept stays');
      expect(tester.takeException(), isNull);
    });

    testWidgets('once it is on, a meeting without a real summary gets one by itself, and Stop means stop', (tester) async {
      model.choose('made-up:20b');
      save(write());
      await show(tester);
      expect(model.run, isNull, reason: 'someone may only look something up');
      await tester.pump(const Duration(seconds: 2));
      expect(model.run, isNotNull);
      await tester.pump();
      await tester.tap(find.text('Stop'));
      await tester.pump();
      await show(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(model.run, isNull);
    });

    testWidgets('corrected names get a new summary, and what is typed meanwhile is no error', (tester) async {
      model.choose('made-up:20b');
      save(write(), model: 'made-up:20b');
      await show(tester);
      await tester.pump(const Duration(seconds: 5));
      expect(model.run, isNull, reason: 'nothing changed');
      await show(tester, meeting: write([...said, 'One more thing.']));
      expect(find.textContaining('A new one is written when you leave this meeting.'), findsOneWidget);
      expect(find.text('Write it now'), findsOneWidget);
      await tester.pump(const Duration(seconds: 2));
      expect(model.run, isNotNull);
      write([...said, 'One more thing.', 'And another.']);
      await tester.runAsync(() async {
        model.made.go.complete();
        await Future<void>.delayed(const Duration(milliseconds: 50));
      });
      await tester.pump();
      expect(model.run, isNull);
      expect(find.textContaining('changed while'), findsNothing);
      expect(saved().overview, 'The group planned the spring garden.');
    });

    testWidgets('no thanks is remembered, and the settings stay one tap away', (tester) async {
      save(write());
      await show(tester);
      await tester.pump();
      await tester.tap(find.text('No thanks'));
      await tester.pump();
      expect(settings, ['no thanks']);
      expect(offered, findsNothing);
      expect(find.text('Get better summaries'), findsOneWidget);
    });

    for (final dark in [false, true]) {
      testWidgets('the offer fits a narrow window with large text, ${dark ? 'dark' : 'light'}', (tester) async {
        save(write());
        await show(tester, size: const Size(360, 1200), text: 2, dark: dark);
        await tester.pump();
        expect(find.text('Turn on'), findsOneWidget);
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
      });
    }
  });

  testWidgets('a screen reader hears each line under its own title', (tester) async {
    final reader = tester.ensureSemantics();
    save(write());
    editMeetingNotes(readMeeting(folder)!, (now) => now!.copyWith(personalNotes: 'Bring the old map'));
    await show(tester, size: const Size(1100, 1600));
    String said(String text) => tester.getSemantics(find.textContaining(text).first).label;
    expect(said('Follow-ups'), 'Follow-ups\n1 open');
    expect(said('Suggested.'), 'Suggested. Keep the ones that matter.');
    expect(said('People'), 'People');
    expect(said('Jordan Lee'), isNot(contains('Suggested')));
    expect(tester.getSemantics(find.text('Budget and sign up')), isSemantics(isButton: true, hasTapAction: true, label: '0:00\nBudget and sign up'));
    expect(tester.getSemantics(find.byType(TextField)), isSemantics(isTextField: true, label: 'My notes', value: 'Bring the old map'));
    reader.dispose();
  });

  testWidgets('an unnamed voice asks for a name', (tester) async {
    save(write());
    await show(tester);
    await tester.tap(find.text('Name speaker 2'));
    expect(named, 1);
  });

  group('who has a follow-up', () {
    const talk = [
      "I'll order the paint for the library shelves.",
      "I'll measure the windows for the new blinds.",
      "I'll book the van for the old chairs.",
      "I'll call the painter about the ceiling.",
    ];

    /// Every promise in [talk] as a follow-up: the first two kept, the others suggested.
    void promises(Meeting meeting) => saveMeetingNotes(
      meeting,
      MeetingNotes(
        sourceDigest: meetingNotesSourceDigest(meeting),
        template: MeetingNotesTemplate.general,
        revision: quickSummaryRevision,
        excerpts: [
          for (final (i, text) in talk.indexed)
            MeetingNoteExcerpt(
              id: noteId(i * 60.0, text),
              kind: MeetingNoteKind.action,
              sourceText: text,
              start: i * 60.0,
              approved: i < 2,
            ),
        ],
      ),
    );

    /// The transcript after someone named the voices.
    Meeting name(Map<String, String> names) {
      final file = File('${folder.path}/transcript.json');
      file.writeAsStringSync(jsonEncode({...jsonDecode(file.readAsStringSync()) as Map, 'names': names}));
      return readMeeting(folder)!;
    }

    /// Who has each follow-up, from the top: as a screen reader says it.
    List<String> shown(WidgetTester tester) => [
      for (final tile in tester.widgetList<FollowUpTile>(find.byType(FollowUpTile)))
        '${tile.item.who!.shown(tile.you)}: ${talk.indexOf(tile.item.line.sourceText)}',
    ];

    setUp(() => You.instance = You());
    tearDown(() => You.instance = You());

    testWidgets('a voice without a name can be named from the line, and the line then has the name', (tester) async {
      promises(write(talk));
      await show(tester);
      expect(shown(tester), ['Jordan Lee: 0', 'Speaker 2: 1', 'Jordan Lee: 2', 'Speaker 2: 3']);
      await tester.tap(find.text('Speaker 2').first);
      expect((named, opened), (1, null));
      await show(tester, meeting: name({'0': 'Jordan Lee', '1': 'Sam Park'}));
      expect(shown(tester), ['Jordan Lee: 0', 'Sam Park: 1', 'Jordan Lee: 2', 'Sam Park: 3']);
      expect(find.text('Sam Park: ${talk[1]}'), findsOneWidget);
      await show(tester, meeting: name({'0': 'Riley Chen', '1': 'Sam Park'}));
      expect(shown(tester).first, 'Riley Chen: 0', reason: 'a wrong name corrected');
    });

    for (final dark in [false, true]) {
      testWidgets('a voice can be named from the line on a small phone with large text${dark ? ', in the dark' : ''}', (tester) async {
        final semantics = tester.ensureSemantics();
        promises(write(talk));
        await show(tester, size: const Size(360, 640), text: 2, dark: dark);
        final voice = find.text('Speaker 2').first;
        for (var i = 0; i < 40 && find.text('Speaker 2').evaluate().isEmpty; i++) {
          await tester.drag(find.byType(Scrollable).first, const Offset(0, -100));
          await tester.pump();
        }
        await tester.ensureVisible(voice);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        await expectLater(tester, meetsGuideline(textContrastGuideline));
        await tester.tap(voice);
        expect(named, 1);
        semantics.dispose();
      });
    }

    testWidgets('a voice cannot be named while the transcript is being written', (tester) async {
      promises(write(talk));
      await show(tester, canEdit: false);
      expect(find.text('Speaker 2: ${talk[1]}'), findsOneWidget);
    });

    testWidgets('the user\'s own come first and say "You", as soon as the app knows who that is', (tester) async {
      String? copied;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
        if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
        return null;
      });
      promises(write(talk));
      name({'0': 'Jordan Lee', '1': 'Sam Park'});
      await show(tester);
      expect(shown(tester), ['Jordan Lee: 0', 'Sam Park: 1', 'Jordan Lee: 2', 'Sam Park: 3']);
      You.instance.set('Sam Park');
      await tester.pump();
      expect(shown(tester), ['You: 1', 'Jordan Lee: 0', 'You: 3', 'Jordan Lee: 2']);
      expect(find.text('You'), findsNWidgets(2));

      await tester.tap(find.text('Copy summary'));
      await tester.pump();
      expect(copied, contains('- Sam Park: ${talk[1]}\n'));
      expect(copied, isNot(contains('You:')));
    });

    testWidgets('keeping a line or changing its words leaves it with whoever promised it', (tester) async {
      const short = ['Order the paint', 'Measure the windows', 'Book the van', 'Call the painter'];
      write(talk);
      final meeting = name({'0': 'Jordan Lee', '1': 'Sam Park'});
      // A language model named the wrong one in every line.
      final found = MeetingNotes(
        sourceDigest: meetingNotesSourceDigest(meeting),
        template: MeetingNotesTemplate.general,
        model: 'made-up:20b',
        excerpts: [
          for (final (i, text) in talk.indexed)
            MeetingNoteExcerpt(
              id: noteId(i * 60.0, text),
              kind: MeetingNoteKind.action,
              sourceText: text,
              start: i * 60.0,
              summary: short[i],
              speaker: i.isEven ? 'Jordan Lee' : 'Sam Park',
              owner: i.isEven ? 'Sam Park' : 'Jordan Lee',
            ),
        ],
      );
      saveMeetingNotes(meeting, found);
      const right = ['Jordan Lee: 0', 'Sam Park: 1', 'Jordan Lee: 2', 'Sam Park: 3'];
      await show(tester);
      expect(shown(tester), right);
      Future<void> tap(Finder button) async {
        await tester.tap(button);
        await tester.pumpAndSettle();
      }

      for (final keep in [find.text('Keep').first, find.text('Keep all')]) {
        await tap(keep);
        expect(shown(tester), right);
        await tap(find.text('Undo'));
        expect(saved().toJson(), found.toJson(), reason: 'as it was before');
      }

      await tap(find.byTooltip('Edit').first);
      expect(find.widgetWithText(TextField, 'Jordan Lee'), findsOneWidget);
      await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Get two tins of white');
      await tap(find.text('Save'));
      expect(find.text('Jordan Lee: Get two tins of white'), findsOneWidget);
      await tap(find.text('Keep all'));
      expect(shown(tester), right);
      await show(tester, meeting: name({'0': 'Riley Chen', '1': 'Sam Park'}));
      expect(shown(tester), ['Riley Chen: 0', 'Sam Park: 1', 'Riley Chen: 2', 'Sam Park: 3'], reason: 'a wrong name corrected');
    });

    testWidgets('the edit window has the name, and leaving it alone leaves the line to the voice', (tester) async {
      promises(write(talk));
      You.instance.set('Jordan Lee');
      await show(tester);
      Future<void> edit(int i, Future<void> Function() change) async {
        final tile = find.byWidgetPredicate((w) => w is FollowUpTile && w.item.line.sourceText == talk[i]);
        await tester.tap(find.descendant(of: tile, matching: find.byTooltip('Edit or remove')));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Edit').last);
        await tester.pumpAndSettle();
        await change();
        await tester.pump();
        await tester.tap(find.text('Save'));
        await tester.pumpAndSettle();
      }

      MeetingNoteExcerpt line(int i) => saved().excerpts.singleWhere((e) => e.sourceText == talk[i]);
      final owner = find.widgetWithText(TextField, 'Owner');
      await edit(0, () async {
        expect(find.widgetWithText(TextField, 'Jordan Lee'), findsOneWidget);
        await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Order white paint');
      });
      expect((line(0).text, line(0).owner), ('Order white paint', null));
      await edit(1, () async => tester.enterText(owner, 'Riley Chen'));
      expect(line(1).owner, 'Riley Chen');
      expect(find.text('Riley Chen: ${talk[1]}'), findsOneWidget);
      await edit(1, () async => tester.enterText(owner, ''));
      expect(find.text(talk[1]), findsOneWidget, reason: 'taken off, although the words say "I"');
    });
  });

  testWidgets('nothing can be changed while the transcript is being written', (tester) async {
    save(write());
    await show(tester, canEdit: false);
    expect(find.text('Keep'), findsNothing);
    expect(find.text('Add'), findsNothing);
    expect(tester.widgetList<Checkbox>(find.byType(Checkbox)).map((box) => box.onChanged), everyElement(isNull));
    expect(find.text('Copy summary'), findsOneWidget);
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
