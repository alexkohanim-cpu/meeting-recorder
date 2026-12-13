import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

File _metadataFile(String folder) => File(p.join(folder, 'meeting.json'));

Map<String, dynamic> _read(File file) {
  if (!file.existsSync()) return <String, dynamic>{};
  final value = jsonDecode(file.readAsStringSync());
  if (value is! Map<String, dynamic>) {
    throw const FormatException('The meeting metadata is not a JSON object.');
  }
  return value;
}

Map<String, dynamic> readMeetingMetadata(String folder) {
  try {
    return _read(_metadataFile(folder));
  } on FormatException {
    return <String, dynamic>{};
  } on FileSystemException {
    return <String, dynamic>{};
  }
}

/// Use an existing sync asset so older clients can still sync this meeting.
/// Read again when saving so actions in different views preserve each other.
void writeMeetingMetadataValue(String folder, String key, Object? value) {
  final target = _metadataFile(folder);
  // A failed read must not turn a damaged file into an empty object on save.
  final metadata = _read(target);
  if (value == null) {
    if (!metadata.containsKey(key)) return;
    metadata.remove(key);
  } else {
    metadata[key] = value;
  }
  final temp = File('${target.path}.metadata-partial');
  try {
    temp.writeAsStringSync(jsonEncode(metadata), flush: true);
    temp.renameSync(target.path);
  } finally {
    if (temp.existsSync()) temp.deleteSync();
  }
}
