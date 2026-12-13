import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:path/path.dart' as p;

Map<String, Object> word(String text, double start, int speaker) => {
  'w': text,
  't': start,
  'end': start + .5,
  'spk': speaker,
};

void saveWords(
  Directory folder,
  List<Map<String, Object>> words, {
  Map<String, String> names = const {'0': 'Speaker One', '1': 'Speaker Two'},
  Map<String, double> guessed = const {},
}) {
  writeTranscript(folder.path, {
    'seconds': 3000,
    'names': names,
    'guessed': guessed,
    'words': words,
    'turns': turnsOf(words),
    'segments': segmentsOfWords(words),
  });
}

class _ReviewPlayer extends Player {
  double? audition;
  double? auditionEnd;

  @override
  Future<void> load(String? file) async {
    path = file;
    length = 3000;
  }

  @override
  Future<void> playPreview(double start, double end) async {
    audition = start;
    auditionEnd = end;
    position = start;
    playing = true;
    notifyListeners();
  }

  @override
  void pause() {
    playing = false;
    notifyListeners();
  }
}

void main() {
  late Directory folder;
  setUp(
    () => folder = Directory.systemTemp.createTempSync('speaker-split-test-'),
  );
  tearDown(() => folder.deleteSync(recursive: true));

  test(
    'splits one passage among three speakers and preserves other edits',
    () async {
      final original = [
        word('Opening.', 0, 1),
        word('First', 1, 0),
        word('answer.', 1.5, 0),
        word('Hold', 1.8, 0),
        word('on.', 2, 0),
        word('Next', 2.3, 0),
        word('question.', 2.7, 0),
        word('Closing.', 3.5, 1),
      ];
      saveWords(folder, original, guessed: {'1': .7});
      final before = readTranscript(folder.path);
      final oldTurns = List.of(before['turns'] as List);
      final snapshot = original
          .sublist(1, 7)
          .map((value) => speakerSplitWord(value)!)
          .toList();

      await splitSpeakerPassage(
        folder.path,
        passage: 1,
        firstWord: 1,
        expected: snapshot,
        parts: [
          (firstWord: 0, speaker: 0),
          (firstWord: 2, speaker: 1),
          (firstWord: 4, speaker: -1),
        ],
      );
      final result = readTranscript(folder.path);
      final turns = result['turns'] as List;
      expect(turns.first, oldTurns.first);
      expect(turns.last, oldTurns.last);
      expect(turns.map((turn) => turn['text']), [
        'Opening.',
        'First answer.',
        'Hold on.',
        'Next question.',
        'Closing.',
      ]);
      expect(turns.map((turn) => turn['spk']), [1, 0, 1, 2, 1]);
      expect(result['names'], before['names']);
      expect(result['guessed'], before['guessed']);
      expect(result['edited'], isTrue);
      expect(
        (result['words'] as List).map((value) => value['t']),
        original.map((value) => value['t']),
      );
      expect(
        (result['words'] as List).map((value) => value['end']),
        original.map((value) => value['end']),
      );
      expect(
        File(p.join(folder.path, 'transcript-before-speaker-split.json'))
            .existsSync(),
        isTrue,
      );
      expect(
        File(p.join(folder.path, 'transcript.md')).readAsStringSync(),
        contains('Hold on.'),
      );
    },
  );

  test(
    'rejects a reviewed split if the passage was reassigned meanwhile',
    () async {
      final words = [
        word('First', 0, 0),
        word('reply.', 1, 0),
        word('Closing.', 2, 1),
      ];
      saveWords(folder, words);
      final snapshot = words
          .take(2)
          .map((value) => speakerSplitWord(value)!)
          .toList();
      final newer = readTranscript(folder.path);
      reassign(newer, 0, 1, spk: 1);
      writeTranscript(folder.path, newer);
      final original = File(p.join(folder.path, 'transcript.json'))
          .readAsStringSync();

      await expectLater(
        splitSpeakerPassage(
          folder.path,
          passage: 0,
          firstWord: 0,
          expected: snapshot,
          parts: [(firstWord: 0, speaker: 1), (firstWord: 1, speaker: -1)],
        ),
        throwsFormatException,
      );
      expect(
        File(p.join(folder.path, 'transcript.json')).readAsStringSync(),
        original,
      );
    },
  );

  testWidgets('starts a split from the transcript and assigns a part', (
    tester,
  ) async {
    final player = _ReviewPlayer();
    addTearDown(player.dispose);
    saveWords(folder, [
      word('First', 0, 0),
      word('reply.', .5, 0),
      word('Hold', 1, 0),
      word('on.', 1.35, 0),
      word('Closing.', 4, 1),
    ]);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: StatefulBuilder(
            builder: (context, refresh) => MeetingView(
              meeting: readMeeting(folder)!,
              player: player,
              onTranscribe: () {},
              onChanged: () => refresh(() {}),
              onDeleted: () {},
              onLearn: () => fail(
                'Splitting must not train voices from overlapping audio.',
              ),
              onRespeak: () {},
              onAddSecond: () {},
              missingModels: const [],
              modelsFolder: folder.path,
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Transcript'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Split speaker passage').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilterChip, 'Hold'));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<FilledButton>(find.widgetWithText(FilledButton, 'Save split'))
          .onPressed,
      isNull,
    );
    await tester.tap(find.byType(DropdownButton<int>).last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Speaker Two').last);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Save split'));
    await tester.runAsync(() async {
      for (var i = 0; i < 80 && readMeeting(folder)!.turns.length < 3; i++) {
        await tester.pump(const Duration(milliseconds: 20));
        await Future<void>.delayed(const Duration(milliseconds: 20));
      }
    });
    await tester.pumpAndSettle();
    final turns = readMeeting(folder)!.turns;
    expect(turns.map((turn) => turn['text']), [
      'First reply.',
      'Hold on.',
      'Closing.',
    ]);
    expect(turns.map((turn) => turn['spk']), [0, 1, 1]);
  });

  testWidgets(
    'confirms a longest-passage preview and returns to the next suggestion',
    (tester) async {
      final words = [
        for (var i = 0; i < 28; i++) word('Opening.', i * 22, 2),
        for (var i = 0; i < 5; i++) word('Longest', 640 + i * .5, 0),
        word('Second suggestion.', 680, 1),
      ];
      saveWords(folder, words, guessed: {'0': .8, '1': .7});
      File(p.join(folder.path, 'audio.wav')).createSync();
      final player = _ReviewPlayer();
      var learns = 0;
      addTearDown(player.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, refresh) => MeetingView(
                meeting: readMeeting(folder)!,
                player: player,
                onTranscribe: () {},
                onChanged: () => refresh(() {}),
                onDeleted: () {},
                onLearn: () => learns++,
                onRespeak: () {},
                onAddSecond: () {},
                missingModels: const [],
                modelsFolder: folder.path,
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Transcript'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Next suggested speaker'));
      await tester.pumpAndSettle();
      expect(find.text('Is this Speaker One?'), findsOneWidget);
      await tester.tap(find.byTooltip('Play passage at 10:40'));
      await tester.pumpAndSettle();
      expect(player.audition, 640);
      expect(player.auditionEnd, 642.5);
      expect(find.text('Is this Speaker One?'), findsOneWidget);
      await tester.tap(find.byTooltip('Pause passage at 10:40'));
      await tester.pumpAndSettle();
      expect(player.playing, isFalse);
      await tester.tap(find.byTooltip('Play passage at 10:40'));
      await tester.pumpAndSettle();
      expect(player.playing, isTrue);
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(player.playing, isFalse);
      expect(learns, 1);
      expect(find.text('Next suggested speaker'), findsOneWidget);
      await tester.tap(find.text('Next suggested speaker'));
      await tester.pumpAndSettle();
      expect(find.text('Is this Speaker Two?'), findsOneWidget);
    },
  );
}
