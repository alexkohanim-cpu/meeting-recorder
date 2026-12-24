// Notes while recording: saved at once with the time typing started, never lost by Stop, a rebuild or
// a turned phone, and the field stays in reach with the keyboard open.
import 'dart:async';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/preview.dart';
import 'package:meeting_recorder/record/recorder.dart';
import 'package:meeting_recorder/ui/live_notes.dart';
import 'package:meeting_recorder/ui/recording_panel.dart';
import 'package:record/record.dart';

class _Mic implements AudioRecorder {
  var sound = StreamController<Uint8List>(sync: true);
  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Future<List<InputDevice>> listInputDevices() async => const [InputDevice(id: 'built-in', label: 'Built-in')];
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig c) async => (sound = StreamController<Uint8List>(sync: true)).stream;
  @override
  Stream<RecordState> onStateChanged() => const Stream.empty();
  @override
  Future<void> pause() async {}
  @override
  Future<void> resume() async {}
  @override
  Future<String?> stop() async => null;
  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  late Directory notes;
  setUp(() => notes = Directory.systemTemp.createTempSync('live-notes-'));
  tearDown(() => notes.deleteSync(recursive: true));

  late Recorder r;
  late _Mic mic;
  late String folder;
  Future<void> record(WidgetTester t) async {
    mic = _Mic();
    r = Recorder(recorder: mic);
    addTearDown(r.dispose);
    expect(await t.runAsync(() => r.start(notes.path)), isNull);
    folder = r.folder!;
  }

  void seconds(int n) => mic.sound.add(Uint8List(32000 * n)); // that much more is recorded

  final lines = [for (var i = 0; i < 30; i++) PreviewLine('Made-up sentence number $i about the library.', 'Jordan Lee')];
  var stops = 0;

  /// The app around the panel: its own Ctrl+R, as the home screen has, and a rebuild on every notice.
  Widget app({List<PreviewLine>? text}) => CallbackShortcuts(
        bindings: {const SingleActivator(LogicalKeyboardKey.keyR, control: true): () => stops++},
        child: ListenableBuilder(
            listenable: r, builder: (_, _) => RecordingPanel(recorder: r, onStop: () => stops++, lines: text ?? lines, listening: true)),
      );

  Future<void> show(WidgetTester t, Widget child, {Size size = const Size(390, 844), double text = 1, double keyboard = 0, Brightness mode = Brightness.light}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
        theme: ThemeData(brightness: mode),
        home: MediaQuery(
            data: MediaQueryData(size: size, textScaler: TextScaler.linear(text), viewInsets: EdgeInsets.only(bottom: keyboard)),
            child: Scaffold(appBar: AppBar(), body: child))));
    await t.pump();
  }

  Future<void> stop(WidgetTester t) async {
    await t.pumpWidget(const SizedBox());
    await t.runAsync(r.stop);
  }

  List<(int, String)> saved() => [for (final n in readMeetingBookmarks(folder)) (n.milliseconds, n.note)];
  final field = find.byType(TextField);
  setUp(() => stops = 0);

  testWidgets('a note has the time typing started, and is in the finished meeting', (t) async {
    await record(t);
    seconds(5);
    await show(t, app());
    await t.enterText(field, 'Ask about');
    seconds(7); // still typing while the meeting goes on
    await t.enterText(field, 'Ask about the budget');
    await t.tap(find.text('Add'));
    await t.pump();
    expect(saved(), [(5000, 'Ask about the budget')]);
    expect(find.text('0:05'), findsOneWidget);
    expect(find.text('Ask about the budget'), findsOneWidget);
    expect(t.widget<TextField>(field).controller!.text, isEmpty);

    // Enter adds too, and the next note goes on top
    seconds(8);
    await t.enterText(field, 'Riley Chen has the slides');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pump();
    expect(t.testTextInput.isVisible, isTrue, reason: 'the keyboard stays for the next note');
    expect(t.getTopLeft(find.text('Riley Chen has the slides')).dy, lessThan(t.getTopLeft(find.text('Ask about the budget')).dy));

    await stop(t);
    expect(readMeetingMetadata(folder), allOf(containsPair('finished', true), containsPair('seconds', 20)));
    expect(saved(), [(5000, 'Ask about the budget'), (20000, 'Riley Chen has the slides')]);
  });

  testWidgets('what is being typed is saved every two seconds, and once', (t) async {
    await record(t);
    seconds(3);
    await show(t, app());
    await t.enterText(field, 'Half a');
    await t.pump(const Duration(seconds: 1));
    expect(saved(), isEmpty);
    await t.enterText(field, 'Half a sen'); // typing on does not put it off
    await t.pump(const Duration(seconds: 1));
    expect(saved(), [(3000, 'Half a sen')], reason: 'a crash now keeps it');
    expect(LiveNotes.of(r).notes, isEmpty, reason: 'it is still being typed');
    await t.enterText(field, 'Half a sentence');
    await t.tap(find.text('Add'));
    await t.pump();
    expect(saved(), [(3000, 'Half a sentence')]);

    await t.enterText(field, 'Never mind');
    await t.pump(const Duration(seconds: 2));
    expect(saved(), hasLength(2));
    await t.enterText(field, '');
    await t.pump();
    expect(saved(), [(3000, 'Half a sentence')], reason: 'an emptied field leaves nothing behind');
    await stop(t);
  });

  testWidgets('Stop saves unsaved text, also when the recording is not on the screen', (t) async {
    await record(t);
    seconds(4);
    await show(t, app());
    await t.enterText(field, 'Call Casey Morgan');
    await t.pumpWidget(const SizedBox()); // another meeting is open
    seconds(4);
    await t.runAsync(r.stop);
    expect(saved(), [(4000, 'Call Casey Morgan')]);
    expect(LiveNotes.of(r).text.text, isEmpty, reason: 'the next recording starts with an empty field');
    expect(await t.runAsync(() => r.start(notes.path)), isNull);
    expect(LiveNotes.of(r).notes, isEmpty);
    await t.runAsync(r.stop);
  });

  testWidgets('typing survives a rebuild, a turned phone and another meeting', (t) async {
    await record(t);
    seconds(4);
    await show(t, app());
    await t.tap(field);
    await t.enterText(field, 'Two rooms');
    await show(t, app(), size: const Size(844, 390));
    expect(find.text('Two rooms'), findsOneWidget);
    expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue, reason: 'the keyboard stays open');
    r.pause(); // the recorder has news, so the whole panel is built again
    await t.pump();
    expect(find.text('Two rooms'), findsOneWidget);
    await show(t, const Text('another meeting'));
    await show(t, app());
    expect(find.text('Two rooms'), findsOneWidget);
    await stop(t);
    expect(saved(), [(4000, 'Two rooms')]);
  });

  testWidgets('one tap marks a moment; words can be added, changed, removed and brought back', (t) async {
    await record(t);
    seconds(65);
    await show(t, app());
    await t.tap(find.text('Mark this moment'));
    await t.pump();
    expect(saved(), [(65000, '')]);
    expect(find.text('1:05 · Marked'), findsOneWidget);

    await t.tap(find.byTooltip('Add a note at 1:05'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Note'), 'Sam Park agreed');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(saved(), [(65000, 'Sam Park agreed')]);
    expect(find.text('Sam Park agreed'), findsOneWidget);

    final id = readMeetingBookmarks(folder).single.id;
    editMeetingBookmark(folder, id, note: 'Sam Park agreed', document: 'https://example.com/agenda');
    LiveNotes.of(r).mark();
    await t.pump();
    await t.tap(find.byTooltip('Edit the note at 1:05'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Note'), 'Sam Park agreed to it');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
    expect(readMeetingBookmarks(folder).first.document, isNotNull, reason: 'its link is kept');

    await t.tap(find.descendant(of: find.widgetWithText(LiveNoteRow, 'Sam Park agreed to it'), matching: find.byTooltip('Remove the note at 1:05')));
    await t.pump();
    expect(saved(), [(65000, '')]);
    expect(find.text('Note removed'), findsOneWidget);
    await t.tap(find.text('Undo'));
    await t.pump();
    expect(readMeetingBookmarks(folder).map((n) => n.id), contains(id));
    expect(find.text('Sam Park agreed to it'), findsOneWidget);
    expect(find.text('Undo'), findsNothing);
    await stop(t);
  });

  testWidgets('an editor left open over Stop still saves', (t) async {
    await record(t);
    seconds(6);
    await show(t, app());
    await t.tap(find.text('Mark this moment'));
    await t.pump();
    await t.tap(find.byTooltip('Add a note at 0:06'));
    await t.pumpAndSettle();
    await t.runAsync(r.stop);
    await t.enterText(find.widgetWithText(TextField, 'Note'), 'Order the printer');
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(saved(), [(6000, 'Order the printer')]);
  });

  testWidgets('keys: Ctrl+M marks, Shift+Enter is a new line, Ctrl+R does not stop while typing', (t) async {
    await record(t);
    seconds(2);
    await show(t, app(), size: const Size(1000, 800));
    Future<void> chord(LogicalKeyboardKey hold, LogicalKeyboardKey key) async {
      await t.sendKeyDownEvent(hold);
      await t.sendKeyEvent(key);
      await t.sendKeyUpEvent(hold);
      await t.pump();
    }

    const ctrl = LogicalKeyboardKey.controlLeft;
    await chord(ctrl, LogicalKeyboardKey.keyM);
    expect(saved(), [(2000, '')]);
    await t.enterText(field, 'First');
    await chord(LogicalKeyboardKey.shiftLeft, LogicalKeyboardKey.enter);
    expect(t.widget<TextField>(field).controller!.text, 'First\n');
    await chord(ctrl, LogicalKeyboardKey.keyR);
    expect(stops, 0);
    await chord(ctrl, LogicalKeyboardKey.keyM);
    expect(LiveNotes.of(r).notes, hasLength(2));
    await chord(ctrl, LogicalKeyboardKey.keyA); // editing keys still work inside the field
    expect(t.widget<TextField>(field).controller!.selection.textInside('First\n'), 'First\n');
    await t.sendKeyEvent(LogicalKeyboardKey.escape); // out of the field: the app's keys are back
    await t.pump();
    await chord(ctrl, LogicalKeyboardKey.keyR);
    expect(stops, 1);
    await stop(t);
  });

  testWidgets('on a Mac the mark is on Cmd+Shift+M, and Cmd+M is left to the system', (t) async {
    await record(t);
    await show(t, app());
    await t.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    expect(saved(), isEmpty);
    await t.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyM);
    await t.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await t.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    expect(saved(), hasLength(1));
    await stop(t);
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('a long paste is cut at the limit instead of failing', (t) async {
    await record(t);
    await show(t, app());
    await t.enterText(field, '${'a' * (bookmarkNoteLimit - 1)}\u{1F600} and more');
    await t.pump();
    expect(find.textContaining('of $bookmarkNoteLimit letters'), findsOneWidget);
    await t.tap(find.text('Add'));
    await t.pump();
    expect(saved().single.$2, 'a' * (bookmarkNoteLimit - 1));
    await stop(t);
  });

  testWidgets('a note that cannot be saved stays in the field and says what to do', (t) async {
    await record(t);
    await show(t, app());
    final file = File('$folder/meeting.json'), good = file.readAsStringSync();
    file.writeAsStringSync('{');
    await t.enterText(field, 'Keep me');
    await t.pump();
    await t.tap(find.text('Add'));
    await t.pump();
    expect(find.textContaining('Could not save the note'), findsOneWidget);
    expect(t.widget<TextField>(field).controller!.text, 'Keep me');
    file.writeAsStringSync(good);
    await t.tap(find.text('Add'));
    await t.pump();
    expect(find.textContaining('Could not save the note'), findsNothing);
    expect(saved().single.$2, 'Keep me');
    await stop(t);
  });

  testWidgets('a phone shows the latest three notes, and all of them when asked', (t) async {
    await record(t);
    for (var i = 1; i <= 5; i++) {
      seconds(1);
      addMeetingBookmark(folder, r.seconds, note: 'Made-up note $i');
    }
    await show(t, app());
    expect(find.byType(LiveNoteRow), findsNWidgets(3));
    expect(find.text('Made-up note 5'), findsOneWidget);
    await t.ensureVisible(find.text('Show all 5 notes'));
    await t.pump();
    await t.tap(find.text('Show all 5 notes'));
    await t.pump();
    expect(find.text('Made-up note 1', skipOffstage: false), findsOneWidget);
    await stop(t);
  });

  testWidgets('a larger window has the notes beside the live text', (t) async {
    await record(t);
    LiveNotes.of(r).mark();
    await show(t, app(), size: const Size(919, 800));
    final live = t.getTopLeft(find.text('Live text')), mine = t.getTopLeft(find.text('My notes'));
    expect(live.dy, mine.dy);
    expect(live.dx, lessThan(mine.dx));
    await stop(t);
  });

  const phones = {
    'a small phone': (Size(360, 640), 280.0),
    'a phone': (Size(390, 844), 320.0),
    'a phone on its side': (Size(844, 390), 200.0),
    'a tablet on its side': (Size(1180, 820), 400.0),
    'a desktop window': (Size(919, 800), 0.0),
  };
  for (final MapEntry(key: name, value: (size, keyboard)) in phones.entries) {
    for (final text in [1.0, 2.0]) {
      testWidgets('with the keyboard open the field stays in view on $name, text x$text', (t) async {
        await record(t);
        seconds(2 * 60);
        for (var i = 0; i < 4; i++) {
          addMeetingBookmark(folder, r.seconds, note: 'A made-up note that is long enough to need a second line on a phone');
        }
        await show(t, app(), size: size, text: text, keyboard: keyboard, mode: Brightness.dark);
        await t.tap(field);
        await t.enterText(field, 'One\nTwo\nThree\nFour\nFive');
        await t.pump();
        expect(t.takeException(), isNull);
        expect(field.hitTestable(), findsOneWidget);
        expect(t.getRect(field).bottom, lessThanOrEqualTo(size.height - keyboard));
        expect(find.text('Add').hitTestable(), findsOneWidget);
        await t.ensureVisible(find.text('Stop and transcribe'));
        await t.pump();
        expect(find.text('Stop and transcribe').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
        await stop(t);
      });
    }
  }

  testWidgets('the clock and the level redraw neither the notes, the field nor the live text', (t) async {
    await record(t);
    LiveNotes.of(r).mark();
    for (final size in [const Size(390, 844), const Size(844, 390), const Size(919, 800)]) {
      await show(t, app(), size: size);
      final drawn = <String>{};
      debugOnRebuildDirtyWidget = (e, _) => drawn.add('${e.widget.runtimeType}');
      try {
        for (var i = 0; i < 5; i++) {
          seconds(1);
          r.meter.value = i / 10;
          await t.pump(const Duration(milliseconds: 100));
        }
      } finally {
        debugOnRebuildDirtyWidget = null;
      }
      expect(drawn, contains('ValueListenableBuilder<int>'));
      expect(
          drawn.intersection({'RecordingPanel', 'LiveNoteList', 'LiveNoteRow', 'LiveNoteField', 'TextField', 'EditableText', 'ListenableBuilder', 'LayoutBuilder', 'SliverLayoutBuilder', '_LiveText', 'ListView'}),
          isEmpty);
    }
    await stop(t);
  });

  testWidgets('a warning says what to do and offers the other microphones', (t) async {
    await record(t);
    r.mics = [...r.mics, Mic(const InputDevice(id: 'usb', label: 'USB desk microphone'))];
    r.note = 'No sound for 15 seconds from Built-in. Pick another microphone if it is the wrong one.';
    await show(t, app(), size: const Size(360, 640), text: 2);
    await t.ensureVisible(find.text('Change microphone'));
    await t.pump();
    await t.tap(find.text('Change microphone'));
    await t.pumpAndSettle();
    expect(find.textContaining('USB desk'), findsOneWidget);
    expect(t.takeException(), isNull);
    await t.tap(find.textContaining('USB desk'));
    await t.pump(); // the menu closes first
    expect(r.chosen, 'usb');
    for (var i = 0; i < 5 && r.activeId != 'usb'; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump();
    }
    expect(r.activeId, 'usb');
    expect(find.text('Change microphone'), findsNothing);
    await t.pump(const Duration(seconds: 3)); // the recorder looks for headsets to give back
    await stop(t);
  });

  testWidgets('paused by you is calm; paused by full storage is a warning', (t) async {
    await record(t);
    await show(t, app());
    Color? box(String words) => (t.widget<Container>(find.ancestor(of: find.textContaining(words), matching: find.byType(Container)).first).decoration! as BoxDecoration).color;
    final scheme = Theme.of(t.element(find.byType(RecordingPanel))).colorScheme;
    await t.runAsync(r.pause);
    await t.pump();
    expect(box('Paused. Nothing is recorded'), scheme.surfaceContainerHighest);
    r.note = 'This device is out of storage, so recording is paused. Free some space, then press Resume.';
    await show(t, const SizedBox());
    await show(t, app());
    expect(box('out of storage'), scheme.errorContainer);
    await stop(t);
  });

  testWidgets('after a crash the recovered meeting has the note that was being typed', (t) async {
    await record(t);
    seconds(9);
    await show(t, app());
    await t.enterText(field, 'Book the room');
    await t.pump(const Duration(seconds: 2));
    expect(recoverUnfinished(notes.path, quiet: Duration.zero), hasLength(1)); // what the next start does
    expect(readMeetingMetadata(folder), containsPair('finished', true));
    expect(saved(), [(9000, 'Book the room')]);
    await stop(t);
  });

  for (final mode in Brightness.values) {
    testWidgets('buttons are big enough, named and readable, ${mode.name}', (t) async {
      final semantics = t.ensureSemantics();
      await record(t);
      seconds(3);
      addMeetingBookmark(folder, 1, note: 'Made-up note');
      LiveNotes.of(r).mark();
      for (final size in [const Size(360, 800), const Size(919, 800)]) {
        await show(t, app(), size: size, mode: mode);
        await expectLater(t, meetsGuideline(androidTapTargetGuideline));
        await expectLater(t, meetsGuideline(labeledTapTargetGuideline));
        await expectLater(t, meetsGuideline(textContrastGuideline));
      }
      await stop(t);
      semantics.dispose();
    });
  }

  testWidgets('a touch outside the field on a phone keeps the keyboard; a click gives the keys back', (t) async {
    await record(t);
    await show(t, app());
    final focus = t.widget<TextField>(field).focusNode!;
    await t.tap(field);
    await t.pump();
    await t.tap(find.text('Mark this moment'));
    await t.pump();
    expect(focus.hasFocus, isTrue);
    await t.tap(find.text('Live text'), kind: PointerDeviceKind.mouse);
    await t.pump();
    expect(focus.hasFocus, isFalse);
    await stop(t);
  });
}
