// dart run tool/process_check.dart <models> <audio.wav> <out.json> [people]
// The Flutter transcription pipeline (words, gap fill, speakers) without saving, for comparing with
// tests/process_golden.py (engine.read_words, fill_gaps, speakers.assign_with_prints).
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/recognizer.dart';
import 'package:meeting_recorder/engine/speakers.dart';

Future<void> main(List<String> a) async {
  await bindSherpa();
  final q = readWav(a[1]).samples;
  final c = Stopwatch()..start();
  var rec = Recognizer(a[0], threads: 6);
  var words = rec.words(q, (_) => true)!;
  rec.free();
  rec = Recognizer(a[0], threads: 6, folder: fillFolder);
  words = fillGaps(words, rec.words(q, (_) => true)!);
  rec.free();
  tellApart(q, words, a[0], people: a.length > 3 ? int.parse(a[3]) : 0, asPython: true);
  File(a[2]).writeAsStringSync(jsonEncode([for (final w in words) w.toJson()]));
  print('dart: ${words.length} words, ${words.map((w) => w.spk).toSet().length} speakers in ${c.elapsed.inSeconds} s');
}
