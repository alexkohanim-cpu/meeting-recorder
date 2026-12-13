import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

File _metadataFile(String folder) => File(p.join(folder, 'meeting.json'));

Map<String, dynamic> _read(File file) {
  final type = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (type == FileSystemEntityType.notFound) return <String, dynamic>{};
  if (type != FileSystemEntityType.file) {
    throw const FormatException('The meeting metadata is not a regular file.');
  }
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

/// Keep the lock beside the meeting so replacing a synced folder does not
/// replace the lock. Hold it only for local, synchronous edits or swaps.
T withMeetingMetadataLock<T>(String folder, T Function() operation) {
  final path = p.normalize(p.absolute(folder));
  final locks = Directory(p.join(p.dirname(path), '.meeting-metadata-locks'))
    ..createSync();
  final identity = sha256.convert(utf8.encode(p.basename(path)));
  final handle = File(p.join(locks.path, '$identity'))
      .openSync(mode: FileMode.append);
  try {
    handle.lockSync(FileLock.blockingExclusive);
    return operation();
  } finally {
    handle.closeSync();
  }
}

/// Use an existing sync asset so older clients can still sync this meeting.
/// Call [save] inside [edit] after reading or updating the locked metadata.
T editMeetingMetadata<T>(
  String folder,
  T Function(Map<String, dynamic> metadata, void Function() save) edit,
) => withMeetingMetadataLock(folder, () {
  final target = _metadataFile(folder);
  final metadata = _read(target); // Preserve damaged metadata on a failed read.
  void save() {
    final stage = Directory(folder).createTempSync('.metadata-');
    try {
      final temp = File(p.join(stage.path, 'meeting.json'))
        ..writeAsStringSync(jsonEncode(metadata), flush: true);
      temp.renameSync(target.path);
    } finally {
      stage.deleteSync(recursive: true);
    }
  }

  return edit(metadata, save);
});

void writeMeetingMetadataValue(String folder, String key, Object? value) {
  editMeetingMetadata(folder, (metadata, save) {
    if (value == null) {
      if (!metadata.containsKey(key)) return;
      metadata.remove(key);
    } else {
      metadata[key] = value;
    }
    save();
  });
}
