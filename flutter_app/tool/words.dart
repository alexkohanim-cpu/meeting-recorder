// dart run tool/words.dart <models folder> <audio.wav> <threads> <out.json>
// The Flutter app's words pass from the command line, for comparing with engine.py.
import 'dart:convert';
import 'dart:io';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/recognizer.dart';

Future<void> main(List<String> a) async {
  await bindSherpa();
  final q = readWav(a[1]).samples;
  final clock = Stopwatch()..start();
  final rec = Recognizer(a[0], threads: int.parse(a[2]));
  final load = clock.elapsedMilliseconds / 1000;
  clock.reset();
  final words = rec.words(q, (_) => true)!;
  final took = clock.elapsedMilliseconds / 1000;
  File(a[3]).writeAsStringSync(jsonEncode({
    'device': 'dart-${Platform.operatingSystem}', 'threads': int.parse(a[2]), 'audio_seconds': q.length / rate,
    'load_seconds': load, 'words_seconds': took, 'words': [for (final w in words) w.toJson()],
  }));
  // ignore: avoid_print
  print('dart: ${(q.length / rate).toStringAsFixed(0)} s audio, words in ${took.toStringAsFixed(1)} s, ${words.length} words');
}
