// Reading a transcript: finding words, acting on a passage, the keys that play it, and what opening a
// long meeting costs.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/ui/meeting_notes.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:meeting_recorder/ui/transcript_search.dart';
import 'package:path/path.dart' as p;

class _Player extends Player {
  final asked = <double>[];
  @override
  Future<void> load(String? file) async {
    path = file;
    length = 6000;
  }

  @override
  Future<void> playFrom(double seconds) async {
    asked.add(seconds);
    position = seconds;
    playing = true;
    notifyListeners();
  }

  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }

  void at(double seconds) {
    position = seconds;
    notifyListeners();
  }
}

/// Counts every file looked at.
base class _Disk extends IOOverrides {
  int files = 0;
  @override
  File createFile(String path) {
    files++;
    return super.createFile(path);
  }
}

/// [said] in order, a word every half second, voices taking turns.
Directory _meeting(List<String> said, {Map<String, String> names = const {'0': 'Riley Chen'}, Map<String, double> guessed = const {}, int voices = 2}) {
  final folder = Directory.systemTemp.createTempSync('synthetic-transcript-');
  addTearDown(() => folder.deleteSync(recursive: true));
  File(p.join(folder.path, 'audio.wav')).createSync();
  final words = <Map<String, Object>>[], turns = <Map<String, Object>>[];
  var t = 0.0;
  for (final (i, text) in said.indexed) {
    final start = t;
    for (final w in text.split(' ')) {
      words.add({'w': w, 'spk': i % voices, 't': t, 'end': t + .4});
      t += .5;
    }
    turns.add({'spk': i % voices, 'start': start, 'end': t, 'text': text});
  }
  File(p.join(folder.path, 'transcript.json')).writeAsStringSync(jsonEncode(
      {'title': 'Synthetic review', 'seconds': t, 'names': names, 'guessed': guessed, 'words': words, 'turns': turns}));
  File(p.join(folder.path, 'meeting.json')).writeAsStringSync(jsonEncode({'started': '2026-12-23T09:00:00'}));
  return folder;
}

void main() {
  late _Player player;
  var changes = 0;

  /// Show the meeting in [folder], read again after every change as the library does.
  Future<void> show(WidgetTester t, Directory folder,
      {Size size = const Size(1100, 850), double text = 1, String? find, Brightness look = Brightness.light, bool busy = false, bool page = false}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    void noop() {}
    await t.pumpWidget(MaterialApp(
      theme: ThemeData(colorSchemeSeed: const Color(0xFF1F5FA6), brightness: look),
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, set) => MeetingView(
            meeting: readMeeting(folder)!,
            player: player,
            find: find,
            libraryBusy: busy,
            onTranscribe: noop,
            onChanged: () => set(() => changes++),
            onDeleted: noop,
            onLearn: noop,
            onRespeak: noop,
            onAddSecond: noop,
            onOpenSeries: noop,
            onClose: page ? null : noop,
            onBack: page ? noop : null,
            missingModels: const [],
            modelsFolder: '',
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
  }

  Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(key);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pumpAndSettle();
  }

  Finder more(int passage) => find.descendant(
      of: find.byWidgetPredicate((w) => w is Passage && w.index == passage), matching: find.byTooltip('More for this passage'));

  Future<void> choose(WidgetTester t, int passage, String action) async {
    await t.tap(more(passage));
    await t.pumpAndSettle();
    await t.tap(find.text(action));
    await t.pumpAndSettle();
  }

  /// The highlighted pieces of text on screen and the color behind each.
  List<(String, Color)> highlights(WidgetTester t) => [
        for (final text in t.widgetList<RichText>(find.descendant(of: find.byType(Passage), matching: find.byType(RichText))))
          ...() {
            final out = <(String, Color)>[];
            text.text.visitChildren((s) {
              if (s is TextSpan && s.style?.backgroundColor != null) out.add((s.text!, s.style!.backgroundColor!));
              return true;
            });
            return out;
          }(),
      ];

  setUp(() {
    player = _Player();
    changes = 0;
  });
  tearDown(() => player.dispose());

  final review = [
    'We looked at the room plan first.',
    "I'll send the room plan tomorrow.",
    'The Room  Plan is on the shared drive.'.replaceAll('  ', ' '),
    'Lunch is at noon.',
  ];

  test('finding ignores capitals, spaces and the kind of apostrophe, and takes any text as it is typed', () {
    expect(findPhrase(['The Room Plan. room\nplan'], ' room  plan '), [
      (passage: 0, start: 4, end: 13),
      (passage: 0, start: 15, end: 24),
    ]);
    expect(findPhrase(['I’ll go'], "i'll"), hasLength(1));
    expect(findPhrase(['a (b'], '(b'), hasLength(1));
    expect(findPhrase(['a'], '  '), isEmpty);
  });

  testWidgets('Ctrl+F opens the search from any page, steps through every match and wraps around', (t) async {
    await show(t, _meeting(review));
    expect(find.byType(MeetingSummary), findsOneWidget);
    await ctrl(t, LogicalKeyboardKey.keyF);
    expect(find.text('Find in transcript'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'room plan');
    await t.pump(const Duration(milliseconds: 200));
    await t.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    final marked = highlights(t);
    expect(marked.map((m) => m.$1), ['room plan', 'room plan', 'Room Plan']);
    expect(marked[0].$2, isNot(marked[1].$2)); // the current one stands out
    expect(marked[1].$2, marked[2].$2);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text('2 of 3'), findsOneWidget);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.pumpAndSettle();
    expect(find.text('1 of 3'), findsOneWidget);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.enter);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.pumpAndSettle();
    expect(find.text('3 of 3'), findsOneWidget);
    await t.enterText(find.byType(TextField), 'elephant');
    await t.pump(const Duration(milliseconds: 200));
    expect(find.text('Not found'), findsOneWidget);
    expect(t.widget<IconButton>(find.ancestor(of: find.byIcon(Icons.keyboard_arrow_down), matching: find.byType(IconButton))).onPressed, isNull);
    expect(player.asked, isEmpty); // searching never plays anything
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    expect(highlights(t), isEmpty);
  });

  testWidgets('a match far down, inside a passage taller than the screen, is brought into view and stays there', (t) async {
    final long = '${List.filled(900, 'word').join(' ')} zebra ${List.filled(300, 'word').join(' ')}';
    await show(t, _meeting([...List.filled(60, 'Nothing new here.'), long, 'The end.']), find: 'zebra');
    expect(find.text('1 of 1'), findsOneWidget);
    // Opened from the library's search: on the transcript, at the words.
    final text = t.renderObject<RenderParagraph>(find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == long));
    double top() => text.localToGlobal(text.getBoxesForSelection(TextSelection(baseOffset: 4500, extentOffset: 4505)).first.toRect().topLeft).dy;
    expect(top(), inInclusiveRange(150, 760));
    final was = top();
    player.playing = true;
    player.at(3); // playing far above
    await t.pumpAndSettle();
    expect(top(), was);
  });

  testWidgets('a title entered while the app works on the meeting stays in its field, and is saved after that', (t) async {
    final folder = _meeting(review);
    await show(t, folder);
    await t.tap(find.byTooltip('Rename meeting'));
    await t.pump();
    await t.enterText(find.widgetWithText(TextField, 'Synthetic review'), 'Garden day');
    await show(t, folder, busy: true);
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(find.widgetWithText(TextField, 'Garden day'), findsOneWidget);
    expect(find.text('The app is working on this meeting. The title is saved when that is done.'), findsOneWidget);
    expect(readMeeting(folder)!.title, 'Synthetic review');
    await show(t, folder);
    expect(readMeeting(folder)!.title, 'Garden day');
    expect(find.widgetWithText(TextField, 'Garden day'), findsNothing);
    expect(t.takeException(), isNull);
  });

  testWidgets('a meeting that could not go to the Trash can be played again', (t) async {
    final folder = _meeting(review), audio = File(p.join(folder.path, 'audio.wav'))..createSync();
    await show(t, folder);
    expect(player.path, audio.path);
    await t.tap(find.byTooltip('More meeting actions'));
    await t.pumpAndSettle();
    await t.tap(find.text('Delete meeting'));
    await t.pumpAndSettle();
    final elsewhere = folder.renameSync('${folder.path}-elsewhere'); // there is nothing to move
    await t.tap(find.text('Move to Trash'));
    await t.pump();
    expect(player.path, isNull);
    for (var i = 0; i < 100 && player.path == null; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    elsewhere.renameSync(folder.path);
    expect(player.path, audio.path);
    expect(find.textContaining('The meeting was not moved to the Trash'), findsOneWidget);
    await t.pumpAndSettle();
  }, skip: !Platform.isLinux);

  testWidgets('a meeting the library found by its title opens on the summary', (t) async {
    await show(t, _meeting(review), find: 'Synthetic review');
    expect(find.byType(MeetingSummary), findsOneWidget);
    expect(find.byType(TranscriptSearchBar), findsNothing);
    expect(MeetingView.findInOpenTranscript(), isTrue);
    await t.pumpAndSettle();
    expect(find.text('Find in transcript'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    expect(MeetingView.findInOpenTranscript(), isFalse);
  });

  testWidgets('another search in the library moves the open transcript to the new words', (t) async {
    final folder = _meeting([...review, ...List.filled(60, 'Nothing new here.'), 'A zebra came by.']);
    await show(t, folder, find: 'lunch');
    await show(t, folder, find: 'zebra');
    expect(t.takeException(), isNull);
    expect(find.text('1 of 1'), findsOneWidget);
    expect(highlights(t).map((h) => h.$1), ['zebra']);
  });

  testWidgets('voices say how long they talked, and scraps wait behind a button', (t) async {
    final folder = _meeting([List.filled(200, 'word').join(' '), List.filled(120, 'word').join(' '), 'a', 'b', 'c', 'd'], voices: 6);
    await show(t, folder, find: 'word');
    expect(find.text('Riley Chen · 2 min'), findsOneWidget);
    expect(find.text('Speaker 2 · Name this voice · 1 min'), findsOneWidget);
    expect(find.text('Speaker 3 · 1 s'), findsNothing);
    await t.tap(find.text('Show 4 brief voices'));
    await t.pumpAndSettle();
    expect(find.text('Speaker 3 · 1 s'), findsOneWidget);
  });

  testWidgets('a passage is added to follow-ups with its owner and day, once, and Undo takes it off', (t) async {
    final folder = _meeting(review, names: {'1': 'Riley Chen'});
    await show(t, folder);
    await t.tap(find.text('Transcript'));
    await t.pumpAndSettle();
    List<MeetingNoteExcerpt> lines() => [...?readMeetingNotes(readMeeting(folder)!)?.shown.where((e) => e.added)];
    final before = changes; // the summary wrote itself when the meeting opened
    await choose(t, 1, 'Add to follow-ups');
    expect(find.text('Added to follow-ups'), findsOneWidget);
    expect(changes, before + 1);
    final line = lines().single;
    expect((line.kind, line.text, line.start, line.owner, line.due, line.approved),
        (MeetingNoteKind.action, review[1], 3.5, 'Riley Chen', DateTime(2026, 12, 24), true));
    await choose(t, 1, 'Add to follow-ups');
    expect(find.text('Already in follow-ups'), findsOneWidget);
    expect(lines(), hasLength(1));
    await t.pump(const Duration(seconds: 10));
    await t.pumpAndSettle();
    await choose(t, 0, 'Add to decisions');
    expect(lines(), hasLength(2));
    expect(lines().where((e) => e.kind == MeetingNoteKind.decision).single.owner, isNull);
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(lines().single.text, review[1]);
  });

  testWidgets('a name the app only suggests is not made the owner', (t) async {
    final folder = _meeting(review, names: {'1': 'Riley Chen'}, guessed: {'1': .6});
    await show(t, folder, find: 'lunch');
    expect(find.text('Riley Chen? · 5 s'), findsOneWidget);
    await choose(t, 1, 'Add to follow-ups');
    final line = readMeetingNotes(readMeeting(folder)!)!.shown.singleWhere((e) => e.added);
    expect((line.owner, line.speaker), (null, null));
  });

  testWidgets('my notes take a passage, and Undo leaves what was there', (t) async {
    final folder = _meeting(review);
    await show(t, folder, find: 'lunch');
    final meeting = readMeeting(folder)!;
    editMeetingNotes(meeting, (_) => generateMeetingNotes(meeting).copyWith(personalNotes: 'Bring the keys.'));
    await choose(t, 2, 'Add to my notes');
    expect(readMeetingNotes(meeting)!.personalNotes, 'Bring the keys.\nRiley Chen (0:06): ${review[2]}');
    await t.tap(find.text('Undo'));
    await t.pumpAndSettle();
    expect(readMeetingNotes(meeting)!.personalNotes, 'Bring the keys.');
  });

  testWidgets('from a long passage one sentence is picked, with the time it was said', (t) async {
    final filler = 'This part is only here to make the passage long enough to ask about.';
    final folder = _meeting(['$filler $filler $filler I will check the printer. $filler']);
    await show(t, folder, find: 'printer');
    await choose(t, 0, 'Add to follow-ups');
    expect(find.text('Which part?'), findsOneWidget);
    await t.tap(find.widgetWithText(SimpleDialogOption, 'I will check the printer.'));
    await t.pumpAndSettle();
    final line = readMeetingNotes(readMeeting(folder)!)!.shown.singleWhere((e) => e.added);
    expect((line.sourceText, line.start, line.owner), ('I will check the printer.', 21.0, 'Riley Chen'));
  });

  testWidgets('copying works while the meeting is busy; changing it does not', (t) async {
    final copied = <String>[];
    t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied.add((call.arguments as Map)['text'] as String);
      return null;
    });
    addTearDown(() => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    await show(t, _meeting(review), find: 'lunch', busy: true);
    await choose(t, 0, 'Copy text');
    await choose(t, 0, 'Copy with name and time');
    expect(copied, [review[0], 'Riley Chen (0:00): ${review[0]}']);
    await t.tap(more(0));
    await t.pumpAndSettle();
    expect(t.widget<PopupMenuItem<Object?>>(find.ancestor(of: find.text('Correct words'), matching: find.bySubtype<PopupMenuItem<Object?>>())).enabled, isFalse);
  });

  testWidgets('part of a passage goes to someone else by tapping its first and last word', (t) async {
    final folder = _meeting(review);
    await show(t, folder, find: 'lunch');
    await choose(t, 0, 'Someone else said part of this');
    expect(find.text('Tap the first word they said.'), findsOneWidget);
    final text = t.renderObject<RenderParagraph>(
        find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == review[0]));
    Offset letter(int at) => text.localToGlobal(text.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + 1)).first.toRect().center);
    await t.tapAt(letter(17)); // room
    await t.pumpAndSettle();
    expect(find.text('Now tap the last word they said.'), findsOneWidget);
    await t.tapAt(letter(30)); // first.
    await t.pumpAndSettle();
    expect(find.text('Who said these words?'), findsOneWidget);
    await t.tap(find.textContaining('Same as after'));
    await t.pumpAndSettle();
    expect(player.asked, isEmpty);
    expect(readMeeting(folder)!.turns.first['text'], 'We looked at the');
  });

  testWidgets('correcting words says at once when the count is off, and saves when it fits', (t) async {
    final folder = _meeting(review);
    await show(t, folder, find: 'lunch');
    await choose(t, 3, 'Correct words');
    final field = find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField));
    await t.enterText(field, 'Lunch is at one today.');
    await t.pump();
    expect(find.text('There were 4 words and now there are 5. Make them equal to save.'), findsOneWidget);
    expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull);
    await t.enterText(field, 'Lunch is  at one. ');
    await t.pump();
    await t.tap(find.text('Save'));
    for (var i = 0; i < 50 && find.text('Transcript corrected').evaluate().isEmpty; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20))); // the file lock is real
      await t.pumpAndSettle();
    }
    expect(readMeeting(folder)!.turns.last['text'], 'Lunch is at one.');
    expect(find.text('Transcript corrected'), findsOneWidget);
    expect(find.text('Lunch is at one.', findRichText: true), findsOneWidget);
  });

  testWidgets('Space, Left and Right play and move, except while typing or on a button', (t) async {
    await show(t, _meeting(review));
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.asked, [0]);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.playing, isFalse);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(player.position, 10);
    await ctrl(t, LogicalKeyboardKey.keyF);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect((player.position, player.playing), (10, false));
    await t.sendKeyEvent(LogicalKeyboardKey.escape);
    await t.pumpAndSettle();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(player.position, 20);
    await t.sendKeyEvent(LogicalKeyboardKey.tab); // to the first button
    await t.pump();
    await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    expect(player.position, 20);
  });

  testWidgets('a screen reader hears the title, then the page, then the player, not everything at once', (t) async {
    final reader = t.ensureSemantics();
    await show(t, _meeting(['Good morning.', 'Hello.']));
    final title = t.getSemantics(find.text('Synthetic review'));
    expect(title.label, startsWith('Synthetic review'));
    expect(title.label.split('\n'), hasLength(2), reason: 'the title and the day, without the player');
    expect(title.rect.height, lessThan(200), reason: 'not the whole page');
    expect(t.getSemantics(find.byType(Slider)), isSemantics(label: 'Place in the recording', value: '0:00 of 1:40:00', hasIncreaseAction: true));
    reader.dispose();
  });

  testWidgets('asking who someone is: plain words, and the colors of the transcript, also in the dark', (t) async {
    final folder = _meeting([for (var i = 0; i < 6; i++) 'one ' * 90 + '$i'], voices: 3);
    await show(t, folder, find: 'one', look: Brightness.dark);
    Set<Color?> dots(Finder where) =>
        {for (final dot in t.widgetList<CircleAvatar>(find.descendant(of: where, matching: find.byType(CircleAvatar)))) dot.backgroundColor};
    await choose(t, 0, 'Someone else said this');
    expect(dots(find.byType(AlertDialog)), {speakerColorsDark[1], speakerColorsDark[2]});
    await t.tap(find.text('Cancel'));
    await t.pumpAndSettle();
    await t.tap(find.textContaining('Speaker 2 · Name this voice'));
    await t.pumpAndSettle();
    expect(find.text('Who is Speaker 2?'), findsOneWidget);
    expect(find.text('Type a name'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
    expect(find.textContaining(RegExp('chips|library|match 0')), findsNothing);
  });

  testWidgets('the speed is chosen from the bar and shown there', (t) async {
    await show(t, _meeting(review));
    await t.tap(find.byTooltip('Playback speed'));
    await t.pumpAndSettle();
    await t.tap(find.text('1.5x').last);
    await t.pumpAndSettle();
    expect(player.speed, 1.5);
    expect(find.text('1.5x'), findsOneWidget);
  });

  testWidgets('everything fits a small phone with double text, in light and dark', (t) async {
    final folder = _meeting(review);
    for (final (size, look, text) in [
      (const Size(360, 740), Brightness.light, 1.0),
      (const Size(360, 740), Brightness.dark, 2.0),
      (const Size(740, 360), Brightness.dark, 1.0), // on its side
      (const Size(740, 360), Brightness.light, 2.0),
      (const Size(360, 400), Brightness.light, 1.0), // with the keyboard open
      (const Size(360, 400), Brightness.light, 2.0),
    ]) {
      await t.pumpWidget(const SizedBox());
      await show(t, folder, size: size, text: text, look: look);
      expect(t.takeException(), isNull, reason: '$size $text');
      await t.ensureVisible(find.text('Files & links'));
      await t.tap(find.text('Files & links'));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      for (final button in ['Play (Space)', 'Forward 10 seconds (Right)', 'Playback speed']) {
        final target = find.ancestor(of: find.byTooltip(button), matching: find.byType(IconButton));
        expect(t.getSize(target.evaluate().isEmpty ? find.byTooltip(button) : target).shortestSide, greaterThanOrEqualTo(44));
      }
      await ctrl(t, LogicalKeyboardKey.keyF);
      await t.enterText(find.byType(TextField), 'elephant');
      await t.pump(const Duration(milliseconds: 200));
      expect(find.text('Not found'), findsOneWidget);
      expect(t.takeException(), isNull, reason: '$size $text');
    }
  });

  testWidgets('with large text on a phone the title gets a second line instead of losing its end', (t) async {
    final folder = _meeting(review);
    for (final (text, lines) in [(1.0, 1), (2.0, 2)]) {
      await show(t, folder, size: const Size(360, 520), text: text, page: true);
      expect(t.widget<Text>(find.text('Synthetic review')).maxLines, lines);
      expect(t.takeException(), isNull);
    }
  });

  testWidgets('speaker names read at 4.5:1 on the page and on the passage being played', (t) async {
    double ratio(Color a, Color b) {
      final x = a.computeLuminance(), y = b.computeLuminance();
      return ((x > y ? x : y) + .05) / ((x > y ? y : x) + .05);
    }

    for (final look in Brightness.values) {
      final scheme = ColorScheme.fromSeed(seedColor: const Color(0xFF1F5FA6), brightness: look);
      final playing = Color.alphaBlend(scheme.primary.withValues(alpha: .08), scheme.surface);
      for (final color in look == Brightness.light ? speakerColors : speakerColorsDark) {
        expect(ratio(color, scheme.surface), greaterThanOrEqualTo(4.5), reason: '$look $color');
        expect(ratio(color, playing), greaterThanOrEqualTo(4.5), reason: '$look $color playing');
      }
    }
  });

  testWidgets('a long meeting shows its text first, then its words, and no row touches the disk', (t) async {
    final folder = _meeting([for (var i = 0; i < 700; i++) 'Passage $i ${List.filled(17, 'word').join(' ')}'], voices: 6);
    final disk = _Disk();
    IOOverrides.global = disk;
    addTearDown(() => IOOverrides.global = null);
    await show(t, folder, find: 'Passage 300');
    expect(find.textContaining('Passage 300 '), findsOneWidget);
    player.at(300 * 19 * .5 + 5.1);
    await t.pump();
    expect(highlights(t).map((h) => h.$1), ['Passage 300']); // no words to light yet
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await t.pumpAndSettle();
    player.at(300 * 19 * .5 + 5.2);
    await t.pump();
    expect(highlights(t).map((h) => h.$1), ['Passage 300', 'word']);
    await t.tapAt(t.getCenter(find.textContaining('Passage 301 ')));
    await t.pump();
    expect(player.asked.single, greaterThan(301 * 19 * .5));

    // A word is corrected while the recording plays: the same place is lit once the new words are read.
    final file = File(p.join(folder.path, 'transcript.json'));
    file.writeAsStringSync(file.readAsStringSync().replaceAll('Passage 299 word', 'Passage 299 corrected'));
    await show(t, folder, find: 'Passage 300');
    expect(t.takeException(), isNull);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500)));
    await t.pumpAndSettle();
    expect(highlights(t).map((h) => h.$1), ['Passage 300', isNotEmpty]);

    disk.files = 0;
    await t.drag(find.byType(Passage).first, const Offset(0, -2500));
    await t.pumpAndSettle();
    expect(find.textContaining('Passage 300 '), findsNothing);
    expect(disk.files, 0);
  });
}
