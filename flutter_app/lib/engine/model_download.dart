// setup_models.py in Dart: the speech and voice models, downloaded once from the sherpa-onnx
// releases (about 1.1 GB), so a new user needs nothing but the app. Each file is fetched to
// models/.download/ and moved into place only when complete; an archive is unpacked there first.
// A model already present is skipped, so an interrupted download just starts that file again.
import 'dart:io';
import 'dart:isolate';
import 'package:archive/archive_io.dart';
import 'package:path/path.dart' as p;

const modelBase = 'https://github.com/k2-fsa/sherpa-onnx/releases/download';

class ModelFile {
  const ModelFile(this.name, this.url, [this.proof]);
  final String name; // folder or file in the models folder
  final String url;
  final String? proof; // for a folder: the file that shows it is complete
  bool readyIn(String models) =>
      proof == null ? File(p.join(models, name)).existsSync() : File(p.join(models, name, proof)).existsSync();
}

/// setup_models.MODELS: the words model, the older one that fills skipped phrases, the speech
/// detector and the voice model.
const modelFiles = [
  ModelFile('sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming',
      '$modelBase/asr-models/sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming.tar.bz2', 'joiner.int8.onnx'),
  ModelFile('sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8',
      '$modelBase/asr-models/sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8.tar.bz2', 'joiner.int8.onnx'),
  ModelFile('silero_vad.onnx', '$modelBase/asr-models/silero_vad.onnx'),
  ModelFile('nemo_en_titanet_large.onnx', '$modelBase/speaker-recongition-models/nemo_en_titanet_large.onnx'),
];

List<ModelFile> modelsToGet(String models) => [for (final m in modelFiles) if (!m.readyIn(models)) m];

/// Download every missing model into [models]. [progress] gets a line to show and a fraction of the
/// current step (null while unpacking). Throws with a readable reason when a download fails.
Future<void> downloadModels(String models,
    {void Function(String stage, double? fraction)? progress, HttpClient? client, List<ModelFile> files = modelFiles}) async {
  final todo = [for (final m in files) if (!m.readyIn(models)) m];
  final work = Directory(p.join(models, '.download'))..createSync(recursive: true);
  final http = client ?? HttpClient();
  try {
    for (var i = 0; i < todo.length; i++) {
      final m = todo[i];
      final step = todo.length > 1 ? ' (${i + 1} of ${todo.length})' : '';
      final file = p.join(work.path, p.basename(Uri.parse(m.url).path));
      final part = File('$file.part');
      final req = await http.getUrl(Uri.parse(m.url));
      final res = await req.close();
      if (res.statusCode != 200) {
        await res.drain<void>();
        throw HttpException('${m.name}: the download answered ${res.statusCode}');
      }
      final total = res.contentLength;
      var got = 0, shown = -1;
      final sink = part.openWrite();
      try {
        await for (final chunk in res) {
          sink.add(chunk);
          got += chunk.length;
          final pct = total > 0 ? got * 100 ~/ total : -1;
          if (pct != shown) {
            shown = pct;
            progress?.call('Downloading speech models$step', total > 0 ? got / total : null);
          }
        }
      } finally {
        await sink.close();
      }
      if (total > 0 && got != total) throw HttpException('${m.name}: the download stopped part way');
      if (m.proof == null) {
        part.renameSync(p.join(models, m.name));
        continue;
      }
      part.renameSync(file);
      progress?.call('Unpacking speech models$step', null);
      final out = p.join(work.path, 'unpacked');
      await Isolate.run(() async {
        if (Directory(out).existsSync()) Directory(out).deleteSync(recursive: true);
        await extractFileToDisk(file, out, verify: true);
      });
      final unpacked = Directory(p.join(out, m.name));
      if (!File(p.join(unpacked.path, m.proof)).existsSync()) throw StateError('${m.name}: the archive was not complete');
      final dest = Directory(p.join(models, m.name));
      if (dest.existsSync()) dest.deleteSync(recursive: true);
      unpacked.renameSync(dest.path);
      File(file).deleteSync();
      Directory(out).deleteSync(recursive: true);
    }
    work.deleteSync(recursive: true);
  } finally {
    if (client == null) http.close(force: true);
  }
}
