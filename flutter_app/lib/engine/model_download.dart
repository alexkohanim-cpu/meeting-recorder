// setup_models.py in Dart: the speech and voice models, downloaded once from the sherpa-onnx
// releases (about 1.1 GB), so a new user needs nothing but the app. Each file is fetched to
// models/.download/ and moved into place only when complete; an archive is unpacked there first.
// A model already present is skipped, so an interrupted download just starts that file again.
import 'dart:io';
import 'dart:isolate';
import 'dart:math';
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
/// current step (null while unpacking). A dropped connection (a phone going to sleep, Wi-Fi
/// changing) is retried by itself, continuing where it stopped; after [attempts] tries in a row
/// without progress it throws with a readable reason, and the next call continues from there too.
Future<void> downloadModels(String models,
    {void Function(String stage, double? fraction)? progress,
    HttpClient? client,
    List<ModelFile> files = modelFiles,
    int attempts = 6,
    Duration Function(int attempt)? backoff,
    Duration idle = const Duration(seconds: 60)}) async {
  final todo = [for (final m in files) if (!m.readyIn(models)) m];
  final work = Directory(p.join(models, '.download'))..createSync(recursive: true);
  final http = client ?? HttpClient();
  final wait = backoff ?? (n) => Duration(seconds: [2, 5, 10, 20, 30][min(n - 1, 4)]);
  try {
    for (var i = 0; i < todo.length; i++) {
      final m = todo[i];
      final step = todo.length > 1 ? ' (${i + 1} of ${todo.length})' : '';
      final file = p.join(work.path, p.basename(Uri.parse(m.url).path));
      final part = File('$file.part');
      // an archive downloaded whole but not unpacked (the app closed meanwhile) is not fetched again
      for (var failed = 0; !(m.proof != null && File(file).existsSync());) {
        final before = part.existsSync() ? part.lengthSync() : 0;
        try {
          await _fetch(http, Uri.parse(m.url), part, idle,
              (f) => progress?.call('Downloading speech models$step', f));
          break;
        } on _Refused {
          rethrow;
        } catch (e) {
          final after = part.existsSync() ? part.lengthSync() : 0;
          failed = after > before ? 1 : failed + 1; // progress made: the count starts again
          if (failed >= attempts) {
            throw HttpException('${m.name}: the connection kept dropping ($e). Press Download again to continue '
                'where it stopped');
          }
          progress?.call('Connection lost; trying again$step', null);
          await Future<void>.delayed(wait(failed));
        }
      }
      if (m.proof == null) {
        part.renameSync(p.join(models, m.name));
        continue;
      }
      if (part.existsSync()) part.renameSync(file);
      progress?.call('Unpacking speech models$step', null);
      final out = p.join(work.path, 'unpacked');
      await Isolate.run(_unpacker(file, out));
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

class _Refused implements Exception {
  _Refused(this.message);
  final String message;
  @override
  String toString() => message;
}

/// One attempt at [url] into [part], continuing from what [part] already holds (an HTTP Range
/// request; a server that ignores it sends the whole file and [part] starts again). Redirects are
/// followed by hand so the Range header goes along. Finishes only with the whole file.
Future<void> _fetch(HttpClient http, Uri url, File part, Duration idle, void Function(double?) progress) async {
  var have = part.existsSync() ? part.lengthSync() : 0;
  var uri = url;
  HttpClientResponse? res;
  for (var hops = 0; hops < 8; hops++) {
    final req = await http.getUrl(uri);
    req.followRedirects = false;
    if (have > 0) req.headers.set(HttpHeaders.rangeHeader, 'bytes=$have-');
    res = await req.close();
    if (res.isRedirect || const [301, 302, 303, 307, 308].contains(res.statusCode)) {
      final to = res.headers.value(HttpHeaders.locationHeader);
      await res.drain<void>();
      if (to == null) throw HttpException('a redirect without a location');
      uri = uri.resolve(to);
      continue;
    }
    break;
  }
  if (res == null) throw HttpException('too many redirects');
  int total;
  if (res.statusCode == 206) {
    final range = RegExp(r'/(\d+)$').firstMatch(res.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    total = range != null ? int.parse(range.group(1)!) : have + res.contentLength;
  } else if (res.statusCode == 416 && have > 0) {
    final size = RegExp(r'/(\d+)$').firstMatch(res.headers.value(HttpHeaders.contentRangeHeader) ?? '');
    await res.drain<void>();
    if (size != null && int.parse(size.group(1)!) == have) return; // it was already whole
    // asked past the end of a different file: start it again
    part.deleteSync();
    throw HttpException('the partial file did not match; starting it again');
  } else if (res.statusCode == 200) {
    have = 0; // the whole file is coming
    total = res.contentLength;
  } else {
    await res.drain<void>();
    if (res.statusCode >= 400 && res.statusCode < 500 && res.statusCode != 408 && res.statusCode != 429) {
      throw _Refused('${url.pathSegments.last}: the download answered ${res.statusCode}');
    }
    throw HttpException('the download answered ${res.statusCode}');
  }
  final sink = part.openWrite(mode: have > 0 ? FileMode.append : FileMode.write);
  var got = have, shown = -1;
  try {
    await for (final chunk in res.timeout(idle)) {
      sink.add(chunk);
      got += chunk.length;
      final pct = total > 0 ? got * 100 ~/ total : -1;
      if (pct != shown) {
        shown = pct;
        progress(total > 0 ? got / total : null);
      }
    }
  } finally {
    await sink.close();
  }
  if (total > 0 && got != total) throw HttpException('the download stopped part way');
}

/// The unpacking, for a background isolate: made here so the closure holds only the two paths
/// (a closure made inside downloadModels would drag its callbacks along, which cannot be sent).
Future<void> Function() _unpacker(String file, String out) => () async {
      if (Directory(out).existsSync()) Directory(out).deleteSync(recursive: true);
      await extractFileToDisk(file, out, verify: true);
    };
