// The first-run model download (setup_models.py): files land in place only when complete, archives
// are unpacked, a dropped connection is retried and continues where it stopped (HTTP Range, through
// redirects as GitHub's downloads use), and present models are skipped.
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/model_download.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  late HttpServer server;
  late List<int> tarBz2;
  final single = List<int>.generate(100000, (i) => i * 7 % 251);
  var cuts = 0; // how many of the next responses stop half way
  var ranges = <String>[]; // Range headers the server was asked for
  var downloads = 0; // file requests that reached the file (not the redirect)

  setUp(() async {
    dir = Directory.systemTemp.createTempSync('models');
    final archive = Archive();
    for (final f in ['encoder.int8.onnx', 'joiner.int8.onnx', 'tokens.txt']) {
      archive.add(ArchiveFile.bytes('fake-asr/$f', List<int>.generate(50000, (i) => (i + f.length) % 256)));
    }
    tarBz2 = BZip2Encoder().encodeBytes(TarEncoder().encodeBytes(archive));
    cuts = 0;
    ranges = [];
    downloads = 0;
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      if (req.uri.path.startsWith('/redirect/')) {
        // like github.com/.../releases/download -> the CDN, with a query string
        await req.response.redirect(Uri.parse('/files/${req.uri.pathSegments.last}?token=x'));
        return;
      }
      downloads++;
      final body = req.uri.path.endsWith('.tar.bz2') ? tarBz2 : single;
      final range = req.headers.value(HttpHeaders.rangeHeader);
      var from = 0;
      if (range != null) {
        ranges.add(range);
        from = int.parse(RegExp(r'bytes=(\d+)-').firstMatch(range)!.group(1)!);
        if (from >= body.length) {
          req.response.statusCode = 416;
          req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */${body.length}');
          await req.response.close();
          return;
        }
        req.response.statusCode = 206;
        req.response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $from-${body.length - 1}/${body.length}');
      }
      final rest = body.sublist(from);
      req.response.contentLength = rest.length;
      if (cuts > 0) {
        cuts--;
        final socket = await req.response.detachSocket(writeHeaders: true);
        socket.add(rest.sublist(0, rest.length ~/ 2));
        await socket.flush();
        socket.destroy();
        return;
      }
      req.response.add(rest);
      await req.response.close();
    });
  });
  tearDown(() async {
    await server.close(force: true);
    dir.deleteSync(recursive: true);
  });

  String url(String path) => 'http://127.0.0.1:${server.port}$path';
  List<ModelFile> files() => [
        ModelFile('fake-asr', url('/redirect/fake-asr.tar.bz2'), 'joiner.int8.onnx'),
        ModelFile('vad.onnx', url('/redirect/vad.onnx')),
      ];
  Duration now(int _) => Duration.zero;

  test('downloads through redirects, unpacks and moves each model into place', () async {
    final models = p.join(dir.path, 'models');
    final stages = <String>{};
    await downloadModels(models, files: files(), backoff: now, progress: (s, _) => stages.add(s));
    expect(File(p.join(models, 'fake-asr', 'tokens.txt')).lengthSync(), 50000);
    expect(File(p.join(models, 'vad.onnx')).readAsBytesSync(), single);
    expect(Directory(p.join(models, '.download')).existsSync(), isFalse);
    expect(stages, containsAll(['Downloading speech models (1 of 2)', 'Unpacking speech models (1 of 2)']));
    // present models are skipped: nothing is fetched again
    final again = files();
    await server.close(force: true);
    await downloadModels(models, files: again);
  });

  test('a dropped connection is retried by itself and continues where it stopped', () async {
    final models = p.join(dir.path, 'models');
    cuts = 3; // the archive breaks twice, then the single file once
    final stages = <String>[];
    await downloadModels(models, files: files(), backoff: now, progress: (s, _) => stages.add(s));
    expect(files().every((m) => m.readyIn(models)), isTrue);
    expect(File(p.join(models, 'vad.onnx')).readAsBytesSync(), single);
    expect(ranges, hasLength(3)); // each retry asked only for the rest
    expect(stages, contains('Connection lost; trying again (1 of 2)'));
  });

  test('when it keeps failing it stops with a reason, and the next try continues', () async {
    final models = p.join(dir.path, 'models');
    cuts = 1;
    final one = [files().last];
    await expectLater(downloadModels(models, files: one, attempts: 1, backoff: now),
        throwsA(predicate((e) => '$e'.contains('Press Download again'))));
    expect(one.single.readyIn(models), isFalse);
    final part = File(p.join(models, '.download', 'vad.onnx.part'));
    expect(part.lengthSync(), single.length ~/ 2);
    await downloadModels(models, files: one, backoff: now);
    expect(File(p.join(models, 'vad.onnx')).readAsBytesSync(), single);
    expect(ranges.single, 'bytes=${single.length ~/ 2}-');
  });

  test('a partial file that is already whole is kept, and a whole archive is not fetched again', () async {
    final models = p.join(dir.path, 'models');
    final work = Directory(p.join(models, '.download'))..createSync(recursive: true);
    File(p.join(work.path, 'vad.onnx.part')).writeAsBytesSync(single); // complete, never renamed
    File(p.join(work.path, 'fake-asr.tar.bz2')).writeAsBytesSync(tarBz2); // downloaded, never unpacked
    await downloadModels(models, files: files(), backoff: now);
    expect(files().every((m) => m.readyIn(models)), isTrue);
    expect(downloads, 1); // only the 416 check for the single file
  });

  test('a missing file is a clear refusal, not endless retries', () async {
    final models = p.join(dir.path, 'models');
    await server.close(force: true);
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((req) async {
      req.response.statusCode = 404;
      await req.response.close();
    });
    await expectLater(downloadModels(models, files: [ModelFile('x.onnx', url('/x.onnx'))], backoff: now),
        throwsA(predicate((e) => '$e'.contains('404'))));
  });
}
