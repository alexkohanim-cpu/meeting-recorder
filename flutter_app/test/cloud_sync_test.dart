// Cloud sync of the voice library (cloud_sync.dart) against an in-memory cloud folder, with two or
// three devices: the first sync, Forget and renames reaching other devices, both sides changing,
// deleted-versus-changed, the Names list, and nothing done when nothing changed.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/cloud_sync.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:path/path.dart' as p;

class FakeCloud implements CloudFolder {
  final files = <String, (List<int>, String)>{};
  var _version = 0, calls = 0;
  @override
  Future<List<RemoteFile>> list() async => [for (final e in files.entries) RemoteFile(e.key, e.value.$2)];
  @override
  Future<List<int>> read(String path) async {
    calls++;
    return files[path]!.$1;
  }

  @override
  Future<RemoteFile> write(String path, List<int> bytes) async {
    calls++;
    files[path] = (List.of(bytes), 'v${++_version}');
    return RemoteFile(path, files[path]!.$2);
  }

  @override
  Future<void> delete(String path) async {
    calls++;
    files.remove(path);
  }
}

void main() {
  late Directory dir;
  late FakeCloud cloud;
  setUp(() {
    dir = Directory.systemTemp.createTempSync('cloudsync');
    cloud = FakeCloud();
  });
  tearDown(() => dir.deleteSync(recursive: true));

  String lib(String device) => p.join(dir.path, device, 'voices');
  SyncState state(String device) => SyncState.load(File(p.join(dir.path, device, 'sync.json')));
  Future<SyncResult> sync(String device) => syncLibrary(cloud, lib: lib(device), state: state(device));

  void sample(String device, String key, String name, String meeting, {String saved = '2026-12-06T10:00:00', double x = 0.1}) {
    final folder = Directory(p.join(lib(device), key))..createSync(recursive: true);
    File(p.join(folder.path, 'person.json')).writeAsStringSync(jsonEncode({'name': name}));
    File(p.join(folder.path, '$meeting.json'))
        .writeAsStringSync(jsonEncode({'name': name, 'model': 'titanet-large', 'center': [x], 'seconds': 10.0, 'saved': saved}));
  }

  Map<String, String> tree(String device) {
    final root = Directory(lib(device));
    if (!root.existsSync()) return {};
    return {
      for (final f in root.listSync(recursive: true).whereType<File>())
        p.split(p.relative(f.path, from: root.path)).join('/'): f.readAsStringSync()
    };
  }

  test('the first sync uploads, a second device downloads, and then nothing moves', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    sample('laptop', 'sam-park', 'Sam Park', 'm1');
    voices.saveStaffNames(['Jordan Lee', 'Riley Chen'], 'test', lib: lib('laptop'));
    expect((await sync('laptop')).uploaded, 5);
    final r = await sync('phone');
    expect(r.downloaded, 5);
    expect(tree('phone'), tree('laptop'));
    cloud.calls = 0;
    await sync('laptop');
    await sync('phone');
    expect(cloud.calls, 0); // only listing: no reads, writes or deletes
  });

  test('Forget on one device removes the person everywhere', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    sample('laptop', 'sam-park', 'Sam Park', 'm1');
    await sync('laptop');
    await sync('phone');
    voices.forget('Sam Park', lib('phone'));
    expect((await sync('phone')).deletedThere, 2);
    expect((await sync('laptop')).deletedHere, 2);
    expect(Directory(p.join(lib('laptop'), 'sam-park')).existsSync(), isFalse);
    expect(voices.people(lib('laptop')).keys, ['jordan-lee']);
  });

  test('a renamed speaker (the sample moves to another person) moves everywhere', () async {
    sample('laptop', 'sam-park', 'Sam Park', 'm1');
    await sync('laptop');
    await sync('phone');
    // on the phone the speaker in meeting m1 was really Pat: learn() moves the file
    File(p.join(lib('phone'), 'sam-park', 'm1.json')).deleteSync();
    sample('phone', 'pat-smith', 'Pat Smith', 'm1');
    await sync('phone');
    await sync('laptop');
    expect(tree('laptop'), tree('phone'));
    expect(File(p.join(lib('laptop'), 'pat-smith', 'm1.json')).existsSync(), isTrue);
    expect(File(p.join(lib('laptop'), 'sam-park', 'm1.json')).existsSync(), isFalse);
  });

  test('changed on both sides: the later save wins on every device', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    await sync('laptop');
    await sync('phone');
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1', saved: '2026-12-06T11:00:00', x: 0.2);
    sample('phone', 'jordan-lee', 'Jordan Lee', 'm1', saved: '2026-12-06T12:00:00', x: 0.3);
    await sync('laptop');
    final r = await sync('phone');
    expect(r.merged, 1);
    await sync('laptop');
    expect(tree('laptop'), tree('phone'));
    expect(jsonDecode(tree('laptop')['jordan-lee/m1.json']!)['center'], [0.3]);
  });

  test('deleted on one device and changed on another: the change is kept', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    await sync('laptop');
    await sync('phone');
    voices.forget('Jordan Lee', lib('laptop'));
    sample('phone', 'jordan-lee', 'Jordan Lee', 'm1', saved: '2026-12-06T12:00:00', x: 0.5);
    await sync('phone');
    await sync('laptop');
    expect(jsonDecode(tree('laptop')['jordan-lee/m1.json']!)['center'], [0.5]);
    expect(tree('laptop'), tree('phone'));
  });

  test('the Names list: a removal travels, and names added on two devices are both kept', () async {
    voices.saveStaffNames(['Jordan Lee', 'Riley Chen'], 'test', lib: lib('laptop'), now: DateTime(2026, 12, 6, 10));
    await sync('laptop');
    await sync('phone');
    voices.saveStaffNames(['Jordan Lee'], 'edited', lib: lib('phone'), now: DateTime(2026, 12, 6, 11)); // removed Riley
    await sync('phone');
    await sync('laptop');
    expect(voices.staffNames(lib('laptop')), ['Jordan Lee']);
    voices.saveStaffNames(['Jordan Lee', 'Sam Park'], 'x', lib: lib('laptop'), now: DateTime(2026, 12, 6, 12));
    voices.saveStaffNames(['Jordan Lee', 'Pat Smith'], 'y', lib: lib('phone'), now: DateTime(2026, 12, 6, 12, 5));
    await sync('laptop');
    await sync('phone');
    await sync('laptop');
    expect(voices.staffNames(lib('laptop')), ['Jordan Lee', 'Pat Smith', 'Sam Park']);
    expect(voices.staffNames(lib('phone')), voices.staffNames(lib('laptop')));
  });

  test('three devices end with the same library', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    sample('phone', 'sam-park', 'Sam Park', 'm2');
    sample('ipad', 'pat-smith', 'Pat Smith', 'm3');
    for (final d in ['laptop', 'phone', 'ipad', 'laptop', 'phone']) {
      await sync(d);
    }
    expect(tree('laptop'), tree('phone'));
    expect(tree('phone'), tree('ipad'));
    expect(voices.people(lib('ipad')).length, 3);
  });

  test('only library files travel: no other files, no dot-folders', () async {
    sample('laptop', 'jordan-lee', 'Jordan Lee', 'm1');
    File(p.join(lib('laptop'), 'notes.txt')).writeAsStringSync('x');
    File(p.join(lib('laptop'), 'random.json')).writeAsStringSync('{}');
    Directory(p.join(lib('laptop'), '.cache')).createSync();
    File(p.join(lib('laptop'), '.cache', 'x.json')).writeAsStringSync('{}');
    await sync('laptop');
    expect(cloud.files.keys.toList()..sort(), ['voices/jordan-lee/m1.json', 'voices/jordan-lee/person.json']);
  });
}
