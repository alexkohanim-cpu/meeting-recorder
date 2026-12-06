// Voices… > Export / Import: the voice library as one small zip, to carry the people you have named
// to another device (a phone, an iPad, a second computer) without any server. The library is a
// folder of small JSON files (voices.dart: one folder per person, one file per meeting that taught
// that voice, plus staff-names.json), so importing merges by file: what is missing is added, a file
// that is already there is kept as it is, and the Names list gets the union of both.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'voices.dart' as voices;

const _top = 'voice-library';
const _maxFile = 2 * 1024 * 1024; // a sample file is a few KB; anything this big is not ours
const _maxTotal = 200 * 1024 * 1024;

/// Every JSON file of the library at [lib], zipped under voice-library/. Returns the zip's bytes
/// and how many people it holds.
(Uint8List, int) exportLibrary({String? lib}) {
  final root = Directory(lib ?? voices.libraryDir());
  final archive = Archive();
  var people = 0;
  if (root.existsSync()) {
    final files = root.listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.json')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    for (final f in files) {
      final rel = p.split(p.relative(f.path, from: root.path));
      if (rel.length > 2) continue; // only <person>/<file>.json and staff-names.json
      if (rel.length == 2 && rel[1] == 'person.json') people++;
      archive.add(ArchiveFile.bytes([_top, ...rel].join('/'), f.readAsBytesSync()));
    }
  }
  archive.add(ArchiveFile.string('$_top/README.txt',
      'A Meeting Recorder voice library: voice prints (numbers, never audio) of the people named in meetings.\n'
      'Import it in Meeting Recorder: Voices... > Import. Keep it private: these are people\'s voices.\n'));
  return (Uint8List.fromList(ZipEncoder().encodeBytes(archive)), people);
}

class ImportResult {
  int people = 0; // people new to this device
  int added = 0; // sample files added (new people and new meetings of known people)
  int same = 0; // already here, identical
  int kept = 0; // already here and different: this device's copy kept
  int names = 0; // names added to the Names list
  int skipped = 0; // entries that are not part of a voice library
  @override
  String toString() => 'people $people, added $added, same $same, kept $kept, names $names, skipped $skipped';
}

/// Merge the exported library [zip] into the library at [lib]. Throws FormatException when the
/// file is not a voice library at all.
ImportResult importLibrary(List<int> zip, {String? lib}) {
  final root = lib ?? voices.libraryDir();
  final Archive archive;
  try {
    archive = ZipDecoder().decodeBytes(zip);
  } catch (_) {
    throw const FormatException('This file is not a zip.');
  }
  final r = ImportResult();
  final importedNames = <String>[];
  var total = 0, recognised = 0;
  for (final entry in archive.files) {
    if (!entry.isFile) continue;
    var parts = entry.name.replaceAll('\\', '/').split('/').where((s) => s.isNotEmpty).toList();
    if (parts.isNotEmpty && parts.first == _top) parts = parts.sublist(1);
    final safe = parts.every((s) => s != '..' && s != '.' && !s.contains(':'));
    if (!safe || parts.isEmpty || parts.length > 2 || !parts.last.endsWith('.json')) {
      if (!(parts.length == 1 && parts.first == 'README.txt')) r.skipped++;
      continue;
    }
    final bytes = entry.content as List<int>;
    total += bytes.length;
    if (bytes.length > _maxFile || total > _maxTotal) {
      r.skipped++;
      continue;
    }
    Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } catch (_) {
      r.skipped++;
      continue;
    }
    if (parts.length == 1) {
      if (parts.first == voices.staffFile && json is Map && json['names'] is List) {
        importedNames.addAll([for (final n in json['names'] as List) if (n is String) n]);
        recognised++;
      } else {
        r.skipped++;
      }
      continue;
    }
    if (json is! Map || (parts[1] == 'person.json' && json['name'] is! String)) {
      r.skipped++;
      continue;
    }
    recognised++;
    final target = File(p.joinAll([root, ...parts]));
    if (target.existsSync()) {
      if (_same(target.readAsBytesSync(), bytes)) {
        r.same++;
      } else {
        r.kept++;
      }
      continue;
    }
    if (parts[1] == 'person.json') r.people++;
    target.parent.createSync(recursive: true);
    target.writeAsBytesSync(bytes, flush: true);
    if (parts[1] != 'person.json') r.added++;
  }
  if (recognised == 0) throw const FormatException('This zip holds no voice library.');
  if (importedNames.isNotEmpty) {
    final have = voices.staffNames(root);
    final known = {for (final n in have) n.toLowerCase()};
    final fresh = [for (final n in importedNames) if (n.split(' ').length >= 2 && known.add(n.toLowerCase())) n];
    if (fresh.isNotEmpty) {
      voices.saveStaffNames([...have, ...fresh], 'imported', lib: root);
      r.names = fresh.length;
    }
  }
  return r;
}

bool _same(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
