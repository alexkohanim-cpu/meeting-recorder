// What a person reads when something goes wrong: what happened and what to do, never the program's own
// words, a path or a transcript.
import 'dart:async';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/job.dart';
import 'package:meeting_recorder/engine/library.dart' show readMeeting;
import 'package:meeting_recorder/engine/plain_error.dart';
import 'package:meeting_recorder/engine/voice_check.dart';
import 'package:meeting_recorder/engine/wav_writer.dart';
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/ui/edit.dart';
import 'package:meeting_recorder/ui/meeting_view.dart' show MeetingView, trash;

final programWords = RegExp(r'Exception|Error|Bad state|errno|made-up-folder|#0|/tmp|\$');

void main() {
  test('the reason stays when it helps, and the log has only the kind of error', () {
    final log = <String>[];
    String say(Object error, {String next = 'Try again.'}) => runZoned(
          () => plainError('The name was not saved.', error, next: next),
          zoneSpecification: ZoneSpecification(print: (_, _, _, line) => log.add(line)),
        );
    const path = '/made-up-folder/transcript.json';
    final full = Platform.isWindows ? 112 : 28;
    expect(say(FileSystemException('writeFrom failed', path, OSError('No space left on device', full))),
        'The name was not saved. There is no space left on this device. Free some space, then try again.');
    expect(say(const PathAccessException(path, OSError('Permission denied', 13))), contains('may not use that file or folder'));
    expect(say(const SocketException('Failed host lookup')), contains('Check the internet'));
    expect(say(const FormatException('Unexpected character', 'so I said to Riley')), 'The name was not saved. Try again.');
    expect(say(StateError('No element'), next: 'Choose another folder.'), 'The name was not saved. Choose another folder.');
    expect(say(PlainError('This file has no sound in it. Choose another recording.')), 'This file has no sound in it. Choose another recording.');
    expect(log, hasLength(6));
    expect(log.join(), isNot(matches(RegExp('made-up-folder|Riley|space left'))));
    expect(log.first, contains('FileSystemException $full'));
  });

  test('a change, a job and the Trash that fail say so plainly', () async {
    final folder = Directory.systemTemp.createTempSync('made-up-folder-');
    addTearDown(() => folder.deleteSync(recursive: true));
    final said = [
      renameSpeaker(folder.path, 0, 'Jordan Lee'),
      moveWords(folder.path, 0, 1, spk: 1),
      await runJob(JobKind.transcribe, folder.path, '${folder.path}/models'),
      await runJob(JobKind.checkVoices, folder.path, '${folder.path}/models'),
      answerVoiceQuestion(folder.path, const VoiceQuestion(first: 0, last: 1, voice: 0, likely: [1], atStake: 2), spk: 1),
      takeBackVoiceAnswer(folder.path),
      await undoVoiceCheck(folder.path),
      await trash('${folder.path}/not-there'),
    ];
    for (final sentence in said) {
      expect(sentence, isNotNull);
      expect(sentence, isNot(matches(programWords)));
      expect('.'.allMatches(sentence!).length, greaterThanOrEqualTo(2), reason: sentence);
    }
  });

  testWidgets('a meeting without a transcript shows the reason as it is', (t) async {
    final folder = Directory.systemTemp.createTempSync('made-up-folder-');
    addTearDown(() => folder.deleteSync(recursive: true));
    File('${folder.path}/meeting.json').writeAsStringSync('{"started": "2026-12-23T09:00:00", "finished": true}');
    File('${folder.path}/audio.wav').writeAsBytesSync([...WavWriter.header(3200, 16000), ...List.filled(3200, 0)]);
    Player.startSound = () async => throw StateError('no sound here');
    const reason = 'The transcript was not finished. The recording is safe. Try again.';
    void noop() {}
    await t.pumpWidget(MaterialApp(
      home: Scaffold(
        body: MeetingView(
          meeting: readMeeting(folder)!,
          player: Player(),
          error: reason,
          onTranscribe: noop,
          onChanged: noop,
          onDeleted: noop,
          onLearn: noop,
          onRespeak: noop,
          onAddSecond: noop,
          onOpenSeries: noop,
          onClose: noop,
          missingModels: const [],
          modelsFolder: '',
        ),
      ),
    ));
    await t.pumpAndSettle();
    expect(find.text(reason), findsOneWidget); // no "failed" in front of it
  });
}
