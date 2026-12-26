// dart run tool/respeak_check.dart <models> <meeting folder copy> <people>
// Redo speakers on a COPY of a meeting, for comparing with `python engine.py --respeak` on another copy.
// ignore_for_file: avoid_print
import 'package:meeting_recorder/engine/pipeline.dart';
import 'package:meeting_recorder/engine/recognizer.dart';

Future<void> main(List<String> a) async {
  await bindSherpa();
  final c = Stopwatch()..start();
  respeak(a[1], a[0], people: int.parse(a[2]), asPython: true);
  print('dart respeak in ${c.elapsed.inSeconds} s');
}
