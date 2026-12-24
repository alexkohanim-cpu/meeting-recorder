// The recording screen, the record bar and playback: what is shown when, that nothing runs over the
// edge from a small phone to a desktop (also with doubled text), and that playing redraws only the
// passage being played.
import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/preview.dart';
import 'package:meeting_recorder/record/recorder.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:meeting_recorder/ui/record_bar.dart';
import 'package:meeting_recorder/ui/recording_panel.dart';
import 'package:record/record.dart';

class _Mic implements AudioRecorder {
  final states = StreamController<RecordState>.broadcast(sync: true);
  final sound = StreamController<Uint8List>(sync: true);
  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Future<List<InputDevice>> listInputDevices() async => const [InputDevice(id: 'built-in', label: 'Built-in')];
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig c) async => sound.stream;
  @override
  Stream<RecordState> onStateChanged() => states.stream;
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

const sizes = {
  'small phone': Size(360, 640),
  'phone': Size(390, 844),
  'phone on its side': Size(844, 390),
  'tablet': Size(1180, 820),
  'desktop, beside the list': Size(919, 800),
};

void main() {
  late Directory notes;
  setUp(() => notes = Directory.systemTemp.createTempSync('recording-screen-'));
  tearDown(() => notes.deleteSync(recursive: true));

  Future<(Recorder, _Mic)> recording(WidgetTester t) async {
    final mic = _Mic(), r = Recorder(recorder: mic);
    expect(await t.runAsync(() => r.start(notes.path)), isNull);
    addTearDown(r.dispose);
    return (r, mic);
  }

  Future<void> show(WidgetTester t, Size size, Widget child, {double text = 1}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    await t.pumpWidget(MaterialApp(
        home: MediaQuery(
            data: MediaQueryData(size: size, textScaler: TextScaler.linear(text)), child: Scaffold(body: child))));
    await t.pump();
  }

  final lines = [for (var i = 0; i < 30; i++) PreviewLine('Made-up sentence number $i about the library opening hours.', i.isEven ? 'Jordan Lee' : null)];

  for (final MapEntry(key: name, value: size) in sizes.entries) {
    for (final text in [1.0, 2.0]) {
      testWidgets('recording screen fits a $name, text x$text', (t) async {
        final (r, mic) = await recording(t);
        mic.sound.add(Uint8List(32000 * 5));
        await show(t, size, ListenableBuilder(listenable: r, builder: (_, _) => RecordingPanel(recorder: r, onStop: () {}, lines: lines, note: 'A rough draft.', listening: true)), text: text);
        expect(find.text('0:05'), findsOneWidget);
        r.elapsed.value = 2 * 3600 + 38 * 60 + 15;
        await t.pump();
        expect(find.text('2:38:15'), findsOneWidget);
        expect(find.text('Recording'), findsOneWidget);
        mic.states.add(RecordState.pause); // a call: the longest state and note
        await t.pump();
        expect(find.text('Waiting for the microphone'), findsOneWidget);
        expect(find.textContaining('A call or another app'), findsOneWidget);
        await t.ensureVisible(find.text('Stop and transcribe'));
        await t.pump();
        expect(find.text('Stop and transcribe').hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
        await t.pumpWidget(const SizedBox());
        await t.runAsync(r.stop);
      });
    }
  }

  testWidgets('the record bar: Record, then state, time and Stop; the strip leads back to the recording', (t) async {
    final mic = _Mic(), r = Recorder(recorder: mic);
    addTearDown(r.dispose);
    await t.runAsync(r.refreshMics);
    var opened = 0, pressed = 0;
    Widget bar() => ListenableBuilder(
        listenable: r,
        builder: (_, _) => RecordBar(
              recorder: r,
              menu: const Icon(Icons.more_vert),
              onRecord: () => pressed++,
              onOpenRecording: () => opened++,
              onChooseMic: (_) {},
              onTestMic: () {},
              people: 0,
              onPeople: (_) {},
              online: false,
              onOnline: (_) {},
            ));
    for (final text in [1.0, 2.0]) {
      await show(t, const Size(360, 640), bar(), text: text);
      expect(t.takeException(), isNull);
    }
    await t.tap(find.text('Record'));
    expect(pressed, 1);
    expect(await t.runAsync(() => r.start(notes.path)), isNull);
    mic.sound.add(Uint8List(32000 * 65));
    for (final text in [2.0, 1.0]) {
      await show(t, const Size(360, 640), bar(), text: text);
      expect(t.takeException(), isNull);
    }
    expect(find.text('Record'), findsNothing);
    expect(find.text('1:05'), findsOneWidget);
    r.elapsed.value = 2 * 3600 + 38 * 60 + 15;
    await show(t, const Size(360, 640), bar(), text: 2);
    expect(t.takeException(), isNull);
    r.elapsed.value = 65;
    await show(t, const Size(360, 640), bar());
    await t.tap(find.text('1:05'));
    expect(opened, 1);
    await t.tap(find.text('Stop'));
    expect(pressed, 2);
    await t.pumpWidget(const SizedBox());
    await t.runAsync(r.stop);
  });

  testWidgets('playing redraws the passage being played, and no other', (t) async {
    final spot = ValueNotifier<Spot>((passage: -1, word: -1));
    addTearDown(spot.dispose);
    final asked = <double>[];
    final picked = <int>[];
    var menus = 0, picking = false;
    Widget page(int count) => Column(children: [
          for (var i = 0; i < count; i++)
            Passage(
              key: ValueKey(i),
              index: i,
              speaker: 'Jordan Lee',
              color: Colors.blue,
              start: i * 10,
              text: 'one two three',
              words: [for (var k = 0; k < 3; k++) {'w': ['one', 'two', 'three'][k], 't': i * 10.0 + k, 'end': i * 10.0 + k + .9}],
              spot: spot,
              onPlay: asked.add,
              onPick: picking ? picked.add : null,
              onMenu: (_) => menus++,
            ),
        ]);
    await show(t, const Size(800, 900), page(5));
    final drawn = <int>[];
    debugOnRebuildDirtyWidget = (e, _) {
      if (e.widget case Passage(:final index)) drawn.add(index);
    };
    try {
      spot.value = (passage: 1, word: 0);
      await t.pump();
      expect(drawn, [1]);
      spot.value = (passage: 1, word: 0); // a tick within the same word
      await t.pump();
      expect(drawn, [1]);
      spot.value = (passage: 2, word: 0);
      await t.pump();
      expect(drawn.sublist(1)..sort(), [1, 2]);
    } finally {
      debugOnRebuildDirtyWidget = null;
    }
    Offset word(int k) {
      final text = t.renderObject<RenderParagraph>(find.descendant(
          of: find.byKey(const ValueKey(3)), matching: find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText() == 'one two three')));
      return text.localToGlobal(text.getBoxesForSelection(TextSelection(baseOffset: k * 4, extentOffset: k * 4 + 3)).first.toRect().center);
    }
    await t.tapAt(word(2));
    await t.pump();
    expect(asked, [32]);
    await t.tapAt(word(1), buttons: kSecondaryButton);
    await t.pump();
    await t.longPressAt(word(1));
    expect(menus, 2);
    picking = true; // choosing what someone else said: a tap picks the word instead of playing it
    await show(t, const Size(800, 900), page(5));
    await t.tapAt(word(1));
    await t.pump();
    expect(picked, [1]);
    expect(asked, [32]);
    await show(t, const Size(800, 900), page(2)); // fewer passages: the others let go of the notifier
    spot.value = (passage: 4, word: 1);
    await t.pump();
    expect(t.takeException(), isNull);
  });
}
