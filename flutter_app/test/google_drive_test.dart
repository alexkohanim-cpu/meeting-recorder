// GoogleDriveFolder against an in-memory stand-in for the Drive v3 API (the requests the app makes:
// find or make the folder, list with paging, multipart create, media update, download, trash), and
// two devices syncing their voice libraries through it.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_recorder/engine/cloud_sync.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/sync/google_drive.dart';
import 'package:path/path.dart' as p;
import 'package:crypto/crypto.dart';

class FakeDrive {
  final files = <String, Map<String, dynamic>>{}; // id -> {name, parents, mimeType, appProperties, trashed, data}
  var next = 0, tokensSeen = <String>{}, expireFirst = false;
  final requests = <String>[];

  late final client = MockClient((req) async {
    final auth = req.headers['Authorization'] ?? '';
    tokensSeen.add(auth);
    if (expireFirst && auth == 'Bearer t0') return http.Response('{"error":{"message":"expired"}}', 401);
    requests.add('${req.method} ${req.url.path}');
    final u = req.url, path = u.path;
    Map<String, dynamic> out(Map f) => {'id': f['id'], 'md5Checksum': f['md5'], 'appProperties': f['appProperties']};
    if (req.method == 'GET' && path == '/drive/v3/files') {
      final q = u.queryParameters['q']!;
      var hits = files.values.where((f) => f['trashed'] != true).toList();
      final folderQ = RegExp(r"name = '([^']+)' and mimeType").firstMatch(q);
      if (folderQ != null) {
        hits = hits.where((f) => f['name'] == folderQ.group(1) && f['mimeType'] == 'application/vnd.google-apps.folder').toList();
      } else {
        final parent = RegExp(r"'([^']+)' in parents").firstMatch(q)!.group(1);
        hits = hits.where((f) => (f['parents'] as List).contains(parent)).toList();
      }
      final start = int.tryParse(u.queryParameters['pageToken'] ?? '0')!;
      const size = 3; // small pages, so paging is exercised
      final page = hits.skip(start).take(size).toList();
      return http.Response(
          jsonEncode({'files': page.map(out).toList(), if (start + size < hits.length) 'nextPageToken': '${start + size}'}), 200);
    }
    if (req.method == 'POST' && path == '/drive/v3/files') {
      final meta = jsonDecode(req.body) as Map;
      final id = 'f${next++}';
      files[id] = {'id': id, 'name': meta['name'], 'mimeType': meta['mimeType'], 'parents': ['root'], 'trashed': false};
      return http.Response(jsonEncode({'id': id}), 200);
    }
    if (req.method == 'POST' && path == '/upload/drive/v3/files') {
      final boundary = RegExp(r'boundary=(.+)').firstMatch(req.headers['content-type']!)!.group(1)!;
      final parts = latin1.decode(req.bodyBytes).split('--$boundary');
      final meta = jsonDecode(parts[1].split('\r\n\r\n')[1].trim()) as Map;
      final data = parts[2].split('\r\n\r\n').sublist(1).join('\r\n\r\n');
      final bytes = latin1.encode(data.substring(0, data.length - 2));
      final id = 'f${next++}';
      files[id] = {
        'id': id, 'name': meta['name'], 'parents': meta['parents'], 'appProperties': meta['appProperties'],
        'trashed': false, 'data': bytes, 'md5': md5.convert(bytes).toString(),
      };
      return http.Response(jsonEncode({'id': id, 'md5Checksum': files[id]!['md5']}), 200);
    }
    final media = RegExp(r'^/upload/drive/v3/files/(\w+)$').firstMatch(path);
    if (req.method == 'PATCH' && media != null) {
      final f = files[media.group(1)]!;
      f['data'] = req.bodyBytes;
      f['md5'] = md5.convert(req.bodyBytes).toString();
      return http.Response(jsonEncode({'id': f['id'], 'md5Checksum': f['md5']}), 200);
    }
    final one = RegExp(r'^/drive/v3/files/(\w+)$').firstMatch(path);
    if (one != null && req.method == 'GET' && u.queryParameters['alt'] == 'media') {
      return http.Response.bytes(files[one.group(1)]!['data'] as List<int>, 200);
    }
    if (one != null && req.method == 'PATCH') {
      files[one.group(1)]!['trashed'] = (jsonDecode(req.body) as Map)['trashed'];
      return http.Response(jsonEncode({'id': one.group(1)}), 200);
    }
    return http.Response('{"error":{"message":"not in the fake: ${req.method} $path"}}', 404);
  });
}

void main() {
  late Directory dir;
  late FakeDrive drive;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('gdrive');
    drive = FakeDrive();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  var tokens = 0;
  Future<String> token({bool refresh = false}) async => refresh ? 't${++tokens}' : 't$tokens';
  String lib(String d) => p.join(dir.path, d, 'voices');
  Future<SyncResult> sync(String d) => syncLibrary(GoogleDriveFolder(token, client: drive.client),
      lib: lib(d), state: SyncState.load(File(p.join(dir.path, d, 'state.json'))));
  void sample(String d, String key, String name, String meeting) {
    final f = Directory(p.join(lib(d), key))..createSync(recursive: true);
    File(p.join(f.path, 'person.json')).writeAsStringSync(jsonEncode({'name': name}));
    File(p.join(f.path, '$meeting.json')).writeAsStringSync(
        jsonEncode({'name': name, 'model': 'titanet-large', 'center': [0.1], 'saved': '2026-12-06T10:00:00'}));
  }

  test('two devices sync through Drive: one folder, paging, update, trash', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    sample('laptop', 'sam-park', 'Sam Park', 'm1');
    sample('laptop', 'sam-park', 'Sam Park', 'm2');
    voices.saveStaffNames(['Jordan Lee', 'Riley Chen'], 't', lib: lib('laptop'));
    expect((await sync('laptop')).uploaded, 6);
    final folders = drive.files.values.where((f) => f['name'] == 'Meeting Recorder').toList();
    expect(folders, hasLength(1));
    expect((await sync('phone')).downloaded, 6); // 6 files over pages of 3
    expect(voices.people(lib('phone')).length, 2);

    voices.saveStaffNames(['Jordan Lee'], 't', lib: lib('phone'), now: DateTime(2026, 12, 7)); // a media update
    voices.forget('Sam Park', lib('phone')); // three files to the trash
    final r = await sync('phone');
    expect((r.uploaded, r.deletedThere), (1, 3));
    expect(drive.files.values.where((f) => f['trashed'] == true), hasLength(3));
    expect(drive.files.values.where((f) => f['name'] == 'Meeting Recorder'), hasLength(1)); // found, not made again
    final back = await sync('laptop');
    expect((back.downloaded, back.deletedHere), (1, 3));
    expect(voices.people(lib('laptop')).keys, ['jordan-lee']);
    expect(voices.staffNames(lib('laptop')), ['Jordan Lee']);
  });

  test('an expired token is replaced once and the request goes through', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    tokens = 0;
    drive.expireFirst = true;
    expect((await sync('laptop')).uploaded, 2);
    expect(drive.tokensSeen, containsAll(['Bearer t0', 'Bearer t1']));
  });

  test('a refusal comes back as a readable error', () async {
    final denied = MockClient((_) async => http.Response('{"error":{"message":"Insufficient permissions"}}', 403));
    final folder = GoogleDriveFolder(token, client: denied);
    await expectLater(folder.list(), throwsA(predicate((e) => '$e'.contains('403') && '$e'.contains('Insufficient'))));
  });
}
