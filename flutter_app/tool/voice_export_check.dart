// ignore_for_file: avoid_print
// Export a real voice library and import it into an empty folder, then compare: the same files, the
// same people and voice centres.   dart run tool/voice_export_check.dart <library> <empty scratch dir>
import 'dart:io';
import 'package:meeting_recorder/engine/voice_export.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:path/path.dart' as p;

void main(List<String> args) {
  final (zip, people) = exportLibrary(lib: args[0]);
  final r = importLibrary(zip, lib: args[1]);
  Map<String, List<int>> tree(String root) => {
        for (final f in Directory(root).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.json')))
          p.relative(f.path, from: root): f.readAsBytesSync()
      };
  final a = tree(args[0])..remove(voices.staffFile), b = tree(args[1])..remove(voices.staffFile);
  final sameFiles = a.length == b.length && a.keys.every((k) => b[k] != null && b[k]!.length == a[k]!.length &&
      List.generate(a[k]!.length, (i) => a[k]![i] == b[k]![i]).every((x) => x));
  final pa = voices.people(args[0]), pb = voices.people(args[1]);
  print('zip ${zip.length ~/ 1024} KB, $people people; import: $r');
  print('files identical: $sameFiles (${a.length} files); people ${pa.length} -> ${pb.length}, '
      'same names: ${pa.values.map((x) => x.name).toSet().containsAll(pb.values.map((x) => x.name))}; '
      'names list ${voices.staffNames(args[0]).length} -> ${voices.staffNames(args[1]).length}');
}
