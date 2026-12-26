import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/dates.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/library_index.dart';
import 'package:meeting_recorder/engine/library_search.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/quick_summary.dart';
import 'package:meeting_recorder/ui/library_search.dart';
import 'package:meeting_recorder/ui/library_welcome.dart';
import 'package:meeting_recorder/ui/meeting_list.dart';

late Directory notes;

Directory write(DateTime started, String title,
    {List<(int, String)> said = const [(0, 'Good morning.')], Map<String, String> names = const {}}) {
  String two(int n) => '$n'.padLeft(2, '0');
  final stamp = '${started.year}-${two(started.month)}-${two(started.day)}_${two(started.hour)}${two(started.minute)}00';
  final d = Directory('${notes.path}/$stamp')..createSync();
  File('${d.path}/transcript.json').writeAsStringSync(jsonEncode({
    'title': title,
    'seconds': 3900.0,
    'turns': [for (final (i, (spk, text)) in said.indexed) {'spk': spk, 'start': i * 10.0, 'end': i * 10.0 + 40, 'text': text}],
    'names': names,
  }));
  return d;
}

List<LibraryEntry> read() => scanChanges(notes.path, const {}).changed;

Future<LibrarySearch> show(WidgetTester t, List<LibraryEntry> entries,
    {String? selected, String? recording, ValueListenable<int>? elapsed, void Function(LibraryEntry, SearchHit?)? onOpen, double text = 1, bool dark = false}) async {
  final search = LibrarySearch()..entries = entries;
  addTearDown(search.dispose);
  await t.binding.setSurfaceSize(const Size(360, 640));
  addTearDown(() => t.binding.setSurfaceSize(null));
  await t.pumpWidget(MaterialApp(
    theme: dark ? ThemeData.dark() : ThemeData.light(),
    home: MediaQuery(
      data: MediaQueryData(size: const Size(360, 640), textScaler: TextScaler.linear(text)),
      child: Scaffold(
        body: Column(children: [
          LibrarySearchField(search: search),
          Expanded(child: MeetingList(entries: entries, search: search, selected: selected, recording: recording, elapsed: elapsed, onOpen: onOpen ?? (_, _) {})),
        ]),
      ),
    ),
  ));
  return search;
}

Future<void> look(WidgetTester t, String words) async {
  await t.enterText(find.byType(TextField), words);
  await t.pump(LibrarySearch.wait);
  await t.pumpAndSettle();
}

void main() {
  setUp(() => notes = Directory.systemTemp.createTempSync('library'));
  tearDown(() => notes.deleteSync(recursive: true));
  final now = DateTime.now();

  test('headings: today, yesterday, weeks from Monday, then months', () {
    final wednesday = DateTime(2026, 12, 23, 15);
    String at(int month, int day, [int year = 2026]) => groupOf(DateTime(year, month, day, 23), wednesday);
    expect([at(12, 23), at(12, 22), at(12, 21), at(12, 20), at(12, 14), at(12, 13), at(11, 2), at(11, 2, 2025)],
        ['Today', 'Yesterday', 'This week', 'Last week', 'Last week', 'December 2026', 'November 2026', 'November 2025']);
    expect(groupOf(DateTime(2026, 12, 20), DateTime(2026, 12, 21)), 'Yesterday');
    expect(groupOf(DateTime(2026, 12, 19), DateTime(2026, 12, 21)), 'Last week');
    expect(whenInGroup(DateTime(2026, 12, 23, 9, 5), wednesday), '9:05 AM');
    expect(whenInGroup(DateTime(2026, 12, 14, 14), wednesday), 'Monday, 2:00 PM');
    expect(whenInGroup(DateTime(2026, 11, 2, 14), wednesday), 'Nov 2, 2:00 PM');
    expect([lengthText(40), lengthText(1500), lengthText(3900), lengthText(7200), lengthText(null)], ['40 sec', '25 min', '1 hr 5 min', '2 hr', '']);
  });

  test('the newest meetings come first, then the rest, and nothing is read twice', () async {
    for (var i = 0; i < 40; i++) {
      write(DateTime(2026, 1, 1, 9).add(Duration(days: i)), 'Meeting $i');
    }
    final sizes = <int>[], firsts = <List<LibraryEntry>>[];
    late final LibraryIndex index;
    index = LibraryIndex(notes.path, onChanged: () {
      sizes.add(index.entries.length);
      firsts.add(index.entries.take(LibraryIndex.firstBatch).toList());
      expect(index.complete, index.entries.length == 40);
    });
    expect(await index.refresh(), isTrue);
    expect(sizes, [8, 24, 40]);
    expect(firsts.first.first.meeting.title, 'Meeting 39');
    expect(firsts.last, firsts.first, reason: 'the rows already shown stay the same objects');
    expect([for (final m in index.meetings) m.title], [for (final m in scanLibrary(notes.path)) m.title]);
    expect(await index.refresh(), isFalse);
    expect(sizes, hasLength(3));
  });

  test('an empty folder is reported once, so the start screen can say so', () async {
    var calls = 0;
    final index = LibraryIndex(notes.path, onChanged: () => calls++);
    await index.refresh();
    await index.refresh();
    expect((calls, index.started, index.complete, index.entries.length), (1, true, true, 0));
  });

  test('a damaged transcript does not hide the other meetings', () async {
    write(now, 'Fine');
    final d = write(now.subtract(const Duration(days: 1)), 'Damaged');
    File('${d.path}/transcript.json').writeAsStringSync('{"title":"Damaged","turns":[{"text":"Half a passage."}]}');
    final entries = read();
    expect([for (final e in entries) e.meeting.title], ['Fine', 'Damaged']);
    expect(findIn(entries.last, ['passage'])!.text, 'Half a passage.');
  });

  test('a search needs every word, and picks the sentence that has them', () {
    write(now, 'Budget', said: [(0, 'We talked about the room.'), (1, 'The room is small. The new room needs a projector.')], names: {'1': 'Sam Park'});
    final entry = read().single;
    final hit = findIn(entry, searchWords(' ROOM  projector '))!;
    expect((hit.text, hit.seconds, hit.speaker), ('The new room needs a projector.', 10.0, 'Sam Park'));
    expect(hit.found, 'room needs a projector');
    expect(findIn(entry, searchWords('new Room'))!.found, 'new room');
    expect(findIn(entry, ['projector', 'zebra']), isNull);
    final title = findIn(entry, ['budget'])!;
    expect((title.text, title.seconds, title.found), (null, null, null));
    expect(findIn(entry, ['sam'])!.text, isNull);
    addMeetingNote(entry.meeting, kind: MeetingNoteKind.action, text: 'Order the blue chairs');
    final line = findIn(read().single, ['blue', 'chairs'])!;
    expect((line.text, line.seconds), ('Order the blue chairs', null));
  });

  test('a note typed while recording is found, and shown as the line it is', () {
    final d = write(now, 'Winter reading day');
    addMeetingBookmark(d.path, 343, note: 'Opening times, for the poster');
    addMeetingBookmark(d.path, 360); // a marked moment without words
    final entry = read().single;
    expect(entry.summary, ['Opening times, for the poster']);
    expect(findIn(entry, searchWords('poster opening'))!.text, 'Opening times, for the poster');
    // What cannot be read costs only itself.
    File('${d.path}/meeting.json').writeAsStringSync('{"recorderBookmarks": {"later": "version"}}');
    expect(findIn(read().single, ['morning'])!.text, 'Good morning.');
  });

  testWidgets('search: count, sentence with the word in bold, clear, Esc, and nothing found', (t) async {
    for (var i = 0; i < 3; i++) {
      write(now.subtract(Duration(days: 40 * i)), 'Planning $i', said: [(0, i == 1 ? 'Nothing here.' : 'Please order the projector today.')], names: {'0': 'Riley Chen'});
    }
    (LibraryEntry, SearchHit?)? opened;
    await show(t, read(), onOpen: (e, h) => opened = (e, h));
    expect(find.byType(MeetingRow), findsNWidgets(3));
    expect(find.byTooltip('Clear search'), findsNothing);

    await t.enterText(find.byType(TextField), 'project');
    await t.pump(const Duration(milliseconds: 100));
    expect(find.byType(MeetingRow), findsNWidgets(3), reason: 'waits for a pause in typing');
    await t.pump(const Duration(milliseconds: 60));
    await t.pumpAndSettle();
    expect(find.text('2 meetings'), findsOneWidget);
    expect(find.byType(MeetingRow), findsNWidgets(2));
    final sentence = find.textContaining('0:00 · Riley Chen', findRichText: true).first;
    final bold = <String>[];
    t.widget<RichText>(find.descendant(of: sentence, matching: find.byType(RichText), matchRoot: true)).text.visitChildren((s) {
      if (s is TextSpan && s.style?.fontWeight == FontWeight.bold) bold.add(s.text!);
      return true;
    });
    expect(bold, ['project']);
    await t.tap(find.byType(MeetingRow).first);
    expect((opened!.$1.meeting.title, opened!.$2!.seconds), ('Planning 0', 0.0));

    await t.tap(find.byTooltip('Clear search'));
    await t.pumpAndSettle();
    expect(find.byType(MeetingRow), findsNWidgets(3));
    expect(find.text('2 meetings'), findsNothing);

    await look(t, 'zebra');
    expect(find.text('Nothing matches "zebra". Try one word or a name.'), findsOneWidget);
    expect(find.byType(MeetingRow), findsNothing);
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(MeetingRow), findsNWidgets(3));
  });

  testWidgets('a row: headings, people, open follow-ups, and only the rows in sight are built', (t) async {
    for (var i = 0; i < 60; i++) {
      write(DateTime(now.year, now.month, now.day, 9).subtract(Duration(days: i)), 'Meeting $i', said: [(0, 'Hello.'), (1, 'Hi.')], names: i == 0 ? {'0': 'Jordan Lee', '1': 'Casey Morgan'} : {});
    }
    addMeetingNote(read().first.meeting, kind: MeetingNoteKind.action, text: 'Send the plan');
    addMeetingNote(read().first.meeting, kind: MeetingNoteKind.action, text: 'Book the room');
    final entries = read();
    final semantics = t.ensureSemantics();
    await show(t, entries, selected: entries.first.id);
    expect(find.text('Today'), findsOneWidget);
    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('9:00 AM · 1 hr 5 min · Jordan Lee, Casey Morgan'), findsOneWidget);
    expect(find.text('2 open'), findsOneWidget);
    expect(find.bySemanticsLabel(RegExp('2 open follow-ups')), findsOneWidget);
    expect(find.byType(MeetingRow).evaluate().length, lessThan(15));
    expect(t.widget<MeetingRow>(find.byType(MeetingRow).first).selected, isTrue);
    semantics.dispose();
  });

  testWidgets('the line under a meeting: "To do" for the user, a name for someone else, "Follow-up" when nobody has it', (t) async {
    for (final (i, said) in const [
      [(0, "I'll send the permit form.")],
      [(0, 'Good morning.'), (1, "I'll call the painter.")],
      [(0, 'Good morning.'), (2, "I'll book the small room.")],
      [(0, 'Someone needs to order the chairs.')],
    ].indexed) {
      final m = readMeeting(write(now.subtract(Duration(days: i)), 'Meeting $i', said: said, names: {'0': 'Jordan Lee', '1': 'Sam Park'}))!;
      if (i < 3) {
        saveMeetingNotes(m, generateMeetingNotes(m));
      } else {
        saveMeetingNotes(m, MeetingNotes(sourceDigest: meetingNotesSourceDigest(m), template: MeetingNotesTemplate.general, excerpts: [
          MeetingNoteExcerpt(id: 'chairs', kind: MeetingNoteKind.action, sourceText: said.single.$2, start: 0, summary: 'Order the chairs'),
        ]));
      }
    }
    final entries = read(), search = await show(t, entries);
    List<String?> lines() => [
          for (final row in find.byType(MeetingRow).evaluate())
            (row.widget as MeetingRow).entry.preview?.shown((row.widget as MeetingRow).you),
        ];
    const others = ['Sam Park: Call the painter', 'Speaker 2: Book the small room', 'Follow-up: Order the chairs'];
    expect(lines(), ['Jordan Lee: Send the permit form', ...others]);
    for (final line in lines()) {
      expect(find.text(line!), findsOneWidget);
    }
    await t.pumpWidget(MaterialApp(home: Scaffold(body: MeetingList(entries: entries, search: search, you: 'jordan  lee', onOpen: (_, _) {}))));
    expect(lines(), ['To do: Send the permit form', ...others]);
    expect(find.text('To do: Send the permit form'), findsOneWidget);
    expect(find.text('Jordan Lee: Send the permit form'), findsNothing);
  });

  testWidgets('while recording only that row changes, and a rebuild of the page leaves the rows alone', (t) async {
    for (var i = 0; i < 4; i++) {
      write(now.subtract(Duration(days: i)), 'Meeting $i');
    }
    final entries = read(), elapsed = ValueNotifier(0);
    addTearDown(elapsed.dispose);
    final search = await show(t, entries, recording: entries.first.meeting.folder, elapsed: elapsed);
    expect(find.text('Recording'), findsOneWidget);
    final rebuilt = <String>[];
    debugOnRebuildDirtyWidget = (e, _) => rebuilt.add('${e.widget.runtimeType}');
    addTearDown(() => debugOnRebuildDirtyWidget = null);
    await t.pump();
    rebuilt.clear();
    elapsed.value = 65;
    await t.pump();
    expect(find.textContaining('1:05'), findsOneWidget);
    expect(rebuilt.where((w) => w == 'ValueListenableBuilder<int>'), hasLength(1));
    expect(rebuilt.where((w) => w == 'MeetingRow' || w == 'ListTile'), isEmpty);
    rebuilt.clear();
    await t.pumpWidget(MaterialApp(home: Scaffold(body: MeetingList(entries: entries, search: search, recording: entries.first.meeting.folder, elapsed: elapsed, onOpen: (_, _) {}))));
    rebuilt.clear();
    await t.pumpWidget(MaterialApp(home: Scaffold(body: MeetingList(entries: entries, search: search, recording: entries.first.meeting.folder, elapsed: elapsed, onOpen: (_, _) {}))));
    expect(rebuilt.where((w) => w == 'MeetingRow'), isEmpty);
    debugOnRebuildDirtyWidget = null;
  });

  testWidgets('the older meetings arriving below leave the place in the list alone', (t) async {
    for (var i = 0; i < 40; i++) {
      write(now.subtract(Duration(days: i)), 'Meeting $i');
    }
    final entries = read();
    final search = await show(t, entries.take(24).toList());
    await t.drag(find.byType(ListView), const Offset(0, -500));
    await t.pumpAndSettle();
    final row = find.byType(MeetingRow).at(2), title = t.widget<MeetingRow>(row).entry.meeting.title, at = t.getTopLeft(find.text(title));
    await t.pumpWidget(MaterialApp(
        theme: ThemeData.light(),
        home: MediaQuery(
            data: const MediaQueryData(size: Size(360, 640)),
            child: Scaffold(
                body: Column(children: [
              LibrarySearchField(search: search),
              Expanded(child: MeetingList(entries: entries, search: search, onOpen: (_, _) {})),
            ])))));
    await t.pumpAndSettle();
    expect(t.getTopLeft(find.text(title)), at);
  });

  testWidgets('results start at the top, and clearing the search returns to the same place', (t) async {
    for (var i = 0; i < 40; i++) {
      write(now.subtract(Duration(days: i)), 'Meeting $i');
    }
    await show(t, read());
    double at() => t.state<ScrollableState>(find.descendant(of: find.byType(MeetingList), matching: find.byType(Scrollable)).first).position.pixels;
    await t.drag(find.byType(ListView), const Offset(0, -900));
    await t.pumpAndSettle();
    final before = at();
    expect(before, greaterThan(500));
    await look(t, 'morning');
    expect(at(), 0);
    await t.tap(find.byTooltip('Clear search'));
    await t.pumpAndSettle();
    expect(at(), before);
  });

  testWidgets('double text size in the dark on a small phone', (t) async {
    write(now, 'A rather long name for a meeting about the second room', said: [(0, 'Please order the projector for the second room before Friday.')], names: {'0': 'Jordan Lee'});
    addMeetingNote(read().single.meeting, kind: MeetingNoteKind.action, text: 'Order it');
    await show(t, read(), text: 2, dark: true);
    expect(t.takeException(), isNull);
    await look(t, 'projector');
    expect(find.text('1 meeting'), findsOneWidget);
    expect(t.takeException(), isNull);
  });

  testWidgets('the start screen names one next step', (t) async {
    var records = 0;
    await t.pumpWidget(MaterialApp(home: Scaffold(body: LibraryWelcome(empty: true, onRecord: () => records++, onImport: () {}))));
    expect(find.text('Record your first meeting'), findsOneWidget);
    expect(find.byType(FilledButton), findsOneWidget);
    await t.tap(find.text('Record'));
    expect(records, 1);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: LibraryWelcome(empty: false))));
    expect(find.text('Choose a meeting'), findsOneWidget);
    expect(find.byWidgetPredicate((w) => w is ButtonStyleButton), findsNothing);
  });

  group('quick summary after a transcript', () {
    const said = [(0, 'We decided to move the workshop to Tuesday.'), (1, 'I will send the invitation on Monday.')];
    test('keeps notes typed while recording', () async {
      final d = write(now, 'Workshop', said: said);
      final m = readMeeting(d)!;
      addMeetingNote(m, kind: MeetingNoteKind.action, text: 'Ask about parking');
      editMeetingNotes(m, (n) => n!.copyWith(personalNotes: 'Bring the badge'));
      expect(await writeQuickSummary(d.path), isTrue);
      final after = readMeetingNotes(readMeeting(d)!)!;
      expect(after.personalNotes, 'Bring the badge');
      expect([for (final e in after.excerpts) e.text], contains('Ask about parking'));
      expect(after.ofKind(MeetingNoteKind.decision), isNotEmpty);
      expect(after.isStale(readMeeting(d)!), isFalse);
    });

    test('keeps an edit made while it was being written', () async {
      final d = write(now, 'Workshop', said: said);
      final writing = writeQuickSummary(d.path);
      addMeetingNote(readMeeting(d)!, kind: MeetingNoteKind.action, text: 'Typed meanwhile');
      expect(await writing, isTrue);
      expect([for (final e in readMeetingNotes(readMeeting(d)!)!.excerpts) e.text], contains('Typed meanwhile'));
    });

    test("leaves a language model's summary of this transcript alone", () async {
      final d = write(now, 'Workshop', said: said);
      final m = readMeeting(d)!;
      saveMeetingNotes(m, MeetingNotes(sourceDigest: meetingNotesSourceDigest(m), template: MeetingNotesTemplate.general, excerpts: const [], overview: 'The workshop moves.', model: 'made-up'));
      final before = jsonEncode(readMeetingMetadata(d.path));
      expect(await writeQuickSummary(d.path), isFalse);
      expect(jsonEncode(readMeetingMetadata(d.path)), before);
    });
  });
}
