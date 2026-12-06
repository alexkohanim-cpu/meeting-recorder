// Voices… > Export / Import (voice_export.dart): a round trip gives the same library, a merge adds
// only what is missing and keeps this device's copies, the Names list is merged, and nothing in a
// zip can write outside the library.
import 'dart:convert';
import 'dart:io';
import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/voice_export.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:path/path.dart' as p;

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('voicelib'));
  tearDown(() => dir.deleteSync(recursive: true));

  String lib(String name) => p.join(dir.path, name);
  void put(String root, String rel, Object json) =>
      (File(p.join(root, rel))..parent.createSync(recursive: true)).writeAsStringSync(jsonEncode(json));
  Map<String, String> tree(String root) => {
        for (final f in Directory(root).listSync(recursive: true).whereType<File>())
          p.split(p.relative(f.path, from: root)).join('/'): f.readAsStringSync()
      };

  void sample(String root, String person, String name, String meeting, List<double> center) {
    put(root, '$person/person.json', {'name': name});
    put(root, '$person/$meeting.json', {'model': 'titanet-large', 'center': center, 'seconds': 42.0, 'computer': 'laptop'});
  }

  test('export then import into an empty library gives the same files', () {
    final a = lib('laptop');
    sample(a, 'jordan-lee', 'Jordan Lee', '2026-12-01_100000', [0.1, 0.2]);
    sample(a, 'jordan-lee', 'Jordan Lee', '2026-12-02_100000', [0.3, 0.4]);
    sample(a, 'sam-park', 'Sam Park', '2026-12-01_100000', [0.5, 0.6]);
    voices.saveStaffNames(['Jordan Lee', 'Riley Chen'], 'test', lib: a, now: DateTime(2026, 12, 6));
    final (zip, people) = exportLibrary(lib: a);
    expect(people, 2);
    final b = lib('phone');
    final r = importLibrary(zip, lib: b);
    expect((r.people, r.added, r.same, r.kept, r.skipped), (2, 3, 0, 0, 0));
    expect(r.names, 2);
    final want = tree(a)..remove(voices.staffFile);
    final got = tree(b)..remove(voices.staffFile);
    expect(got, want);
    expect(voices.staffNames(b), ['Jordan Lee', 'Riley Chen']);
    // the same zip again changes nothing
    final again = importLibrary(zip, lib: b);
    expect((again.people, again.added, again.same, again.kept, again.names), (0, 0, 5, 0, 0));
  });

  test('a merge adds what is missing and keeps this device\'s own copies', () {
    final a = lib('laptop'), b = lib('phone');
    sample(a, 'jordan-lee', 'Jordan Lee', '2026-12-01_100000', [0.1, 0.2]);
    sample(a, 'jordan-lee', 'Jordan Lee', '2026-12-02_100000', [0.3, 0.4]);
    voices.saveStaffNames(['Jordan Lee', 'Riley Chen'], 'test', lib: a);
    sample(b, 'jordan-lee', 'Jordan Lee', '2026-12-02_100000', [0.9, 0.9]); // the same meeting, learned here too
    sample(b, 'pat-smith', 'Pat Smith', '2026-12-03_100000', [0.7, 0.7]);
    voices.saveStaffNames(['riley chen', 'Pat Smith'], 'test', lib: b);
    final r = importLibrary(exportLibrary(lib: a).$1, lib: b);
    expect((r.people, r.added, r.same, r.kept), (0, 1, 1, 1));
    expect(jsonDecode(File(p.join(b, 'jordan-lee', '2026-12-02_100000.json')).readAsStringSync())['center'], [0.9, 0.9]);
    expect(File(p.join(b, 'jordan-lee', '2026-12-01_100000.json')).existsSync(), isTrue);
    expect(voices.staffNames(b), ['Jordan Lee', 'Pat Smith', 'riley chen']);
    expect(r.names, 1);
    expect(voices.people(b).keys, containsAll(['jordan-lee', 'pat-smith']));
  });

  test('nothing in a zip writes outside the library, and other files are skipped', () {
    final archive = Archive()
      ..add(ArchiveFile.string('voice-library/sam-park/person.json', '{"name": "Sam Park"}'))
      ..add(ArchiveFile.string('voice-library/../evil.json', '{}'))
      ..add(ArchiveFile.string('../../escape.json', '{}'))
      ..add(ArchiveFile.string('a/b/deep.json', '{}'))
      ..add(ArchiveFile.string('voice-library/sam-park/notes.txt', 'hello'))
      ..add(ArchiveFile.string('voice-library/sam-park/broken.json', '{not json'))
      ..add(ArchiveFile.string('voice-library/nobody/person.json', '{"no": "name"}'));
    final b = lib('phone');
    final r = importLibrary(ZipEncoder().encodeBytes(archive), lib: b);
    expect(r.people, 1);
    expect(r.skipped, 6);
    expect(tree(dir.path).keys, ['phone/sam-park/person.json']);
  });

  test('a file that is not a voice library is refused', () {
    expect(() => importLibrary(utf8.encode('not a zip'), lib: lib('x')), throwsFormatException);
    final other = Archive()..add(ArchiveFile.string('photo.jpg', 'jpeg'));
    expect(() => importLibrary(ZipEncoder().encodeBytes(other), lib: lib('x')), throwsFormatException);
  });
}
