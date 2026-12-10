// dart run tool/combine_check.dart <models> <meeting folder copy> <second recording>
// Add a second recording to a COPY of a meeting, for comparing with
// `python engine.py --combine <another copy> <second recording>`.
// ignore_for_file: avoid_print
import 'package:meeting_recorder/engine/combine.dart';
import 'package:meeting_recorder/engine/recognizer.dart';
import 'package:path/path.dart' as p;

Future<void> main(List<String> a) async {
  await bindSherpa();
  final c = Stopwatch()..start();
  final raw = await decodeSecond(a[1], a[2]);
  combineMeeting(a[1], raw, p.basename(a[2]), a[0]);
  print('dart combine in ${c.elapsed.inSeconds} s');
}
