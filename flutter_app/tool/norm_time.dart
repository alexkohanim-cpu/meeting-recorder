// dart run tool/norm_time.dart <audio.wav>: how long normalize takes on a whole recording.
// ignore_for_file: avoid_print
import 'package:meeting_recorder/engine/audio.dart';

void main(List<String> a) {
  final x = toFloat(readWav(a[0]).samples);
  final c = Stopwatch()..start();
  final y = normalize(x);
  print('normalize ${(x.length / rate / 60).toStringAsFixed(0)} min in ${c.elapsedMilliseconds} ms, first ${y[1000]}');
}
