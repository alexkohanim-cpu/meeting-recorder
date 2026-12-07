import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;

import 'package:meeting_recorder/sync/google_meetings.dart';

String _key(String kind, String suffix) => '$kind-${List.filled(64, suffix).join()}';

void main() {
  test('finds all roots, streams a recording, and does not send auth to the upload URI', () async {
    final old = _key('blob', '1');
    final fresh = _key('blob', '2');
    final dir = Directory.systemTemp.createTempSync('drive-recording-');
    addTearDown(() => dir.deleteSync(recursive: true));
    const chunk = 4 * 1024 * 1024;
    final bytes = List<int>.generate(chunk + 37, (n) => n % 256);
    final source = File(p.join(dir.path, 'source'))..writeAsBytesSync(bytes);
    final paths = <String>[];
    final cloud = GoogleMeetingCloud(({bool refresh = false}) async => 'synthetic', client: MockClient((request) async {
      paths.add('${request.method} ${request.url.path}');
      final query = request.url.queryParameters['q'] ?? '';
      if (query.contains('appProperties has')) {
        expect(request.headers['authorization'], 'Bearer synthetic');
        return http.Response(jsonEncode({'files': [{'id': 'rootB'}, {'id': 'rootA'}]}), 200);
      }
      if (query.contains('rootA')) return http.Response('{"files":[]}', 200);
      if (query.contains('rootB')) {
        return http.Response(jsonEncode({'files': [{'id': 'audio', 'appProperties': {'meetingObject': old}}]}), 200);
      }
      if (request.method == 'GET' && request.url.path.endsWith('/audio')) return http.Response.bytes(bytes, 200);
      if (request.method == 'POST') {
        final metadata = jsonDecode(request.body) as Map;
        expect(metadata['parents'], ['rootA']);
        expect(request.headers['x-upload-content-length'], '${bytes.length}');
        return http.Response('', 200, headers: {
          'location': 'https://www.googleapis.com/upload/drive/v3/files?uploadType=resumable&upload_id=demo',
        });
      }
      if (request.method == 'PUT') {
        expect(request.headers['authorization'], isNull);
        final range = request.headers['content-range'];
        if (range == 'bytes 0-${chunk - 1}/${bytes.length}') {
          expect(request.bodyBytes, bytes.sublist(0, chunk));
          return http.Response('', 308, headers: {'range': 'bytes=0-${chunk - 1}'});
        }
        expect(range, 'bytes $chunk-${bytes.length - 1}/${bytes.length}');
        expect(request.bodyBytes, bytes.sublist(chunk));
        return http.Response('{"id":"new-audio"}', 200);
      }
      throw StateError('Unexpected Drive request');
    }));
    addTearDown(cloud.close);
    expect(await cloud.list(), {old});
    final download = File(p.join(dir.path, 'download'));
    await cloud.download(old, download, maxBytes: bytes.length);
    expect(download.readAsBytesSync(), bytes);
    await cloud.upload(fresh, source);
    await cloud.upload(fresh, source);
    expect(paths.where((path) => path.startsWith('PUT ')), hasLength(2));
  });
}
