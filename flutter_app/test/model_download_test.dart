// The first-run model download (setup_models.py): files land in place only when complete, archives
// are unpacked, a broken download leaves nothing half-written, and present models are skipped.
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/model_download.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late HttpServer server;
  late List<int> tarBz2;
  var cut = false;

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('models');
    final src = Directory(p.join(dir.path, 'src', 'fake-asr'))..createSync(recursive: true);
    for (final f in ['encoder.int8.onnx', 'joiner.int8.onnx', 'tokens.txt']) {
      File(p.join(src.path, f)).writeAsStringSync('model $f');
    }
    final archive = Archive();
    for (final f in src.listSync().whereType<File>()) {
      archive.add(ArchiveFile.bytes('fake-asr/${p.basename(f.path)}', f.readAsBytesSync()));
    }
    tarBz2 = BZip2Encoder().encodeBytes(TarEncoder().encodeBytes(archive));
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      final body = req.uri.path.endsWith('.tar.bz2') ? tarBz2 : List<int>.filled(1000, 7);
      req.response.contentLength = body.length;
      if (cut) {
        final socket = await req.response.detachSocket(writeHeaders: true);
        socket.add(body.sublist(0, body.length ~/ 2));
        await socket.flush();
        socket.destroy();
        return;
      }
      req.response.add(body);
      await req.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  List<ModelFile> files() => [
        ModelFile('fake-asr', 'http://127.0.0.1:${server.port}/asr/fake-asr.tar.bz2', 'joiner.int8.onnx'),
        ModelFile('vad.onnx', 'http://127.0.0.1:${server.port}/asr/vad.onnx'),
      ];

  test('downloads, unpacks and moves each model into place', () async {
    final models = p.join(dir.path, 'models');
    final stages = <String>{};
    await downloadModels(models, files: files(), progress: (s, _) => stages.add(s));
    expect(File(p.join(models, 'fake-asr', 'joiner.int8.onnx')).readAsStringSync(), 'model joiner.int8.onnx');
    expect(File(p.join(models, 'vad.onnx')).lengthSync(), 1000);
    expect(Directory(p.join(models, '.download')).existsSync(), isFalse);
    expect(stages, containsAll(['Downloading speech models (1 of 2)', 'Unpacking speech models (1 of 2)']));
    // present models are skipped: nothing is fetched again
    final again = files();
    await server.close(force: true);
    await downloadModels(models, files: again);
  });

  test('a download that stops part way leaves no model behind', () async {
    final models = p.join(dir.path, 'models');
    cut = true;
    await expectLater(downloadModels(models, files: files()), throwsA(anything));
    expect(files().where((m) => m.readyIn(models)), isEmpty);
    cut = false;
    await downloadModels(models, files: files());
    expect(files().every((m) => m.readyIn(models)), isTrue);
  });
}
