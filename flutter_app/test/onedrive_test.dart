// OneDriveFolder against an in-memory stand-in for Microsoft Graph's app folder (children with
// paging, content by path, PUT creating folders, DELETE, throttling), and two devices syncing.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:meeting_recorder/engine/cloud_sync.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/sync/onedrive.dart';
import 'package:path/path.dart' as p;

class FakeGraph {
  final files = <String, (List<int>, int)>{}; // path below the app folder -> (content, version)
  var version = 0, throttleOnce = false;
  final calls = <String>[];

  late final client = MockClient((req) async {
    if (throttleOnce) {
      throttleOnce = false;
      return http.Response('', 429, headers: {'retry-after': '0'});
    }
    final full = req.url.toString();
    calls.add('${req.method} ${req.url.path}');
    final m = RegExp(r'/me/drive/special/approot:/(.+?):?/(children|content)').firstMatch(Uri.decodeFull(full));
    final del = RegExp(r'/me/drive/special/approot:/(.+)$').firstMatch(Uri.decodeFull(req.url.path));
    if (m != null && m.group(2) == 'children') {
      final folder = m.group(1)!;
      final under = files.keys.where((k) => k.startsWith('$folder/'));
      if (under.isEmpty) return http.Response('{"error":{"message":"itemNotFound"}}', 404);
      final names = <String, Map<String, dynamic>>{};
      for (final k in under) {
        final rest = k.substring(folder.length + 1).split('/');
        names[rest.first] = rest.length > 1
            ? {'name': rest.first, 'folder': {}}
            : {'name': rest.first, 'file': {}, 'cTag': 'c${files[k]!.$2}'};
      }
      final all = names.values.toList();
      final skip = int.tryParse(req.url.queryParameters['skip'] ?? '0')!;
      const size = 4;
      return http.Response(
          jsonEncode({
            'value': all.skip(skip).take(size).toList(),
            if (skip + size < all.length)
              '@odata.nextLink': '${req.url.replace(queryParameters: {...req.url.queryParameters, 'skip': '${skip + size}'})}',
          }),
          200);
    }
    if (m != null && m.group(2) == 'content') {
      final path = m.group(1)!;
      if (req.method == 'PUT') {
        files[path] = (req.bodyBytes, ++version);
        return http.Response(jsonEncode({'name': p.basename(path), 'cTag': 'c$version'}), 201);
      }
      final f = files[path];
      return f == null ? http.Response('{"error":{"message":"itemNotFound"}}', 404) : http.Response.bytes(f.$1, 200);
    }
    if (req.method == 'DELETE' && del != null) {
      return files.remove(del.group(1)!) == null ? http.Response('', 404) : http.Response('', 204);
    }
    return http.Response('{"error":{"message":"not in the fake: ${req.method} $full"}}', 400);
  });
}

void main() {
  late Directory dir;
  late FakeGraph graph;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('onedrive');
    graph = FakeGraph();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  Future<String> token({bool refresh = false}) async => 't';
  String lib(String d) => p.join(dir.path, d, 'voices');
  Future<SyncResult> sync(String d) => syncLibrary(OneDriveFolder(token, client: graph.client),
      lib: lib(d), state: SyncState.load(File(p.join(dir.path, d, 'state.json'))));
  void sample(String d, String key, String name, String meeting) {
    final f = Directory(p.join(lib(d), key))..createSync(recursive: true);
    File(p.join(f.path, 'person.json')).writeAsStringSync(jsonEncode({'name': name}));
    File(p.join(f.path, '$meeting.json')).writeAsStringSync(
        jsonEncode({'name': name, 'model': 'titanet-large', 'center': [0.1], 'saved': '2026-12-06T10:00:00'}));
  }

  test('two devices sync through OneDrive: paging, update, delete, throttling', () async {
    for (final (k, n) in [('jordan-lee', 'Jordan Lee'), ('sam-park', 'Sam Park'), ('pat-smith', 'Pat Smith')]) {
      sample('laptop', k, n, 'm1');
      sample('laptop', k, n, 'm2');
    }
    voices.saveStaffNames(['Jordan Lee', 'Riley Chen'], 't', lib: lib('laptop'));
    expect((await sync('laptop')).uploaded, 10);
    expect(graph.files.keys, contains('voices/staff-names.json'));
    graph.throttleOnce = true; // a 429 is waited out
    expect((await sync('phone')).downloaded, 10); // folders and files over pages of 4
    expect(voices.people(lib('phone')).length, 3);

    voices.forget('Sam Park', lib('phone'));
    voices.saveStaffNames(['Jordan Lee'], 't', lib: lib('phone'), now: DateTime(2026, 12, 7));
    final r = await sync('phone');
    expect((r.uploaded, r.deletedThere), (1, 3));
    final back = await sync('laptop');
    expect((back.downloaded, back.deletedHere), (1, 3));
    expect(voices.people(lib('laptop')).keys.toList()..sort(), ['jordan-lee', 'pat-smith']);
  });

  test('an empty OneDrive (no app folder yet) lists nothing', () async {
    expect(await OneDriveFolder(token, client: graph.client).list(), isEmpty);
  });

  test('a refusal comes back as a readable error', () async {
    final denied = MockClient((_) async => http.Response('{"error":{"message":"Access denied"}}', 403));
    await expectLater(OneDriveFolder(token, client: denied).write('voices/x.json', [1]),
        throwsA(predicate((e) => '$e'.contains('403') && '$e'.contains('Access denied'))));
  });
}
