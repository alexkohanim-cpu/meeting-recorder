// ignore_for_file: avoid_print
// The first-run model download for real, into a scratch folder:  dart run tool/model_download_check.dart <dir>
// Compare the result with a working models folder afterwards (same files, same bytes).
import 'package:meeting_recorder/engine/model_download.dart';

Future<void> main(List<String> args) async {
  var last = '';
  final started = DateTime.now();
  await downloadModels(args.first, progress: (stage, f) {
    final line = '$stage ${f == null ? '' : '${(f * 100).floor() ~/ 10 * 10}%'}';
    if (line != last) print('${DateTime.now().difference(started).inSeconds}s $line');
    last = line;
  });
  print('done in ${DateTime.now().difference(started).inSeconds}s; missing: ${modelsToGet(args.first).map((m) => m.name)}');
}
