import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/naming.dart';
import 'package:path/path.dart' as p;

void main() {
  test('a transcript correction keeps the audio alignment and saves the first original', () async {
    final folder = Directory.systemTemp.createTempSync(
      'synthetic-corrections-',
    );
    addTearDown(() => folder.deleteSync(recursive: true));
    writeTranscript(folder.path, {
      'seconds': 10.0,
      'names': <String, String>{},
      'words': [
        {'w': 'Check', 'spk': 0, 't': 1.0, 'end': 1.2},
        {'w': 'alpha.', 'spk': 0, 't': 1.3, 'end': 1.5},
      ],
    });
    await correctWords(folder.path, 0, ['Check', 'alpha.'], 'Check ALPHA.');
    final transcript = readTranscript(folder.path);
    expect(transcript['words'][1], {
      'w': 'ALPHA.',
      'spk': 0,
      't': 1.3,
      'end': 1.5,
    });
    expect(transcript['turns'][0]['text'], 'Check ALPHA.');
    expect(
      File(p.join(folder.path, 'transcript.md')).readAsStringSync(),
      contains('Check ALPHA.'),
    );
    expect(
      File(p.join(folder.path, 'transcript-before-corrections.json'))
          .readAsStringSync(),
      contains('alpha.'),
    );
    await expectLater(
      correctWords(folder.path, 1, ['alpha.'], 'Beta.'),
      throwsFormatException,
    );
    expect(
      () => correctWords(folder.path, 1, ['ALPHA.'], 'two words'),
      throwsFormatException,
    );
  });
}
