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

const _beforeSummary = '.before-summary-';

/// What the copy says when there was no such file: the older desktop app records without one. An empty copy
/// would not do, a full disk can leave that.
const _none = 'null';

/// [save] a summary the app wrote by itself. In a synced meeting the file as it was stays beside the new
/// one, named after the new one's checksum, for [undoAutomaticSummary].
void saveAutomaticSummary(String folder, void Function() save) {
  final file = _metadataFile(folder), old = _beforeAutomatic(folder) ?? file;
  final synced = File(p.join(folder, '.meeting-cloud.json')).existsSync();
  final before = !synced ? null : old.existsSync() ? old.readAsBytesSync() : utf8.encode(_none);
  save();
  if (before == null) return;
  try {
    forgetAutomaticSummary(folder);
    File(p.join(folder, '$_beforeSummary${sha256.convert(file.readAsBytesSync())}'))
        .writeAsBytesSync(before, flush: true);
  } on FileSystemException {
    // Sync keeps both versions then, as after any other change.
  }
}

/// The meeting's file before the app alone changed it; null when someone changed anything in it since.
File? _beforeAutomatic(String folder) {
  final now = _metadataFile(folder);
  if (!now.existsSync()) return null;
  final before = File(p.join(folder, '$_beforeSummary${sha256.convert(now.readAsBytesSync())}'));
  return before.existsSync() ? before : null;
}

/// Whether a summary the app wrote by itself is all that changed since the file had the checksum [hash], or
/// since there was no file (null).
bool onlyAutomaticSummary(String folder, String? hash) {
  final before = _beforeAutomatic(folder)?.readAsBytesSync();
  return before != null && (hash == null ? String.fromCharCodes(before) == _none : '${sha256.convert(before)}' == hash);
}

/// Put the file with the checksum [hash] back, or take it away when there was none (null). False, and
/// nothing changes, when more changed since.
bool undoAutomaticSummary(String folder, String? hash) => withMeetingMetadataLock(folder, () {
  if (!onlyAutomaticSummary(folder, hash)) return false;
  if (hash != null) {
    _beforeAutomatic(folder)!.renameSync(_metadataFile(folder).path);
  } else {
    _metadataFile(folder).deleteSync();
    forgetAutomaticSummary(folder);
  }
  return true;
});

void forgetAutomaticSummary(String folder) {
  for (final file in Directory(folder).listSync(followLinks: false).whereType<File>()) {
    if (!p.basename(file.path).startsWith(_beforeSummary)) continue;
    try {
      file.deleteSync();
    } on FileSystemException {
      // In use, perhaps. One that stays counts only while its name is the checksum of the meeting's file.
    }
  }
}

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
