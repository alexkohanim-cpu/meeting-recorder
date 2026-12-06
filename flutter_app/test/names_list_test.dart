// voices.parse_names (tests/test_names_list.py): the same files, the same answers.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/names_list.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:path/path.dart' as p;

void main() {
  final here = p.join('..', 'tests', 'fixtures', 'names');
  const want = {
    'plain.txt': ['Jordan Lee', 'Sam Park', 'Pat Smith-Jones'],
    'teams.csv': ['Jordan Lee', 'Riley Chen'],
    'roster.csv': ['Ana García', "Mary Ann O'Neil"],
    'zoom.csv': ['Dev Patel', 'Taylor Kim'],
    'nohead.csv': ['Jordan Lee', 'Sam Park'],
  };
  test('participant lists give the same names as voices.parse_names', () {
    want.forEach((name, names) {
      final text = decodeText(File(p.join(here, name)).readAsBytesSync());
      expect(parseNames(text, csvLike: name.endsWith('.csv')), names, reason: name);
    });
  });

  test('adding keeps one of each name', () {
    final lib = Directory.systemTemp.createTempSync('names').path;
    addTearDown(() => Directory(lib).deleteSync(recursive: true));
    expect(addNames(['Jordan Lee', 'Sam Park'], 'a.txt', lib: lib), 2);
    expect(addNames(['jordan lee', 'Riley Chen'], 'b.csv', lib: lib), 1);
    expect(voices.staffNames(lib), ['Jordan Lee', 'Riley Chen', 'Sam Park']);
  });
}
