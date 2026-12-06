// dart run tool/preview_check.dart <models> <audio.wav>: stream a recording through the live preview.
// ignore_for_file: avoid_print
import 'dart:async';
import 'dart:typed_data';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/preview.dart';

Future<void> main(List<String> a) async {
  final q = readWav(a[1]).samples;
  final lines = <PreviewLine>[];
  final live = await LivePreview.start(a[0], lines.add);
  if (live == null) return print('no preview (models missing)');
  for (var i = 0; i < q.length; i += 1600) {
    final end = i + 1600 > q.length ? q.length : i + 1600;
    live.add(Uint8List.view(Int16List.fromList(q.sublist(i, end)).buffer));
  }
  live.add(Uint8List.view(Int16List(16000 * 2).buffer)); // two seconds of silence ends the last stretch
  await Future.delayed(const Duration(seconds: 20));
  live.stop();
  for (final l in lines) {
    print('${l.name ?? '-'}\t${l.text}');
  }
}
