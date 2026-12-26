// SHA-256 of meeting files for sync. A pass used to read every recording in the library again
// (gigabytes, every ten minutes, on the app's main thread). Now each file is read once, off the main
// thread, and again only when its size or time changes.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';
import 'package:crypto/crypto.dart';

typedef FileHash = ({String hash, int bytes});

const _inline = 1 << 20; // smaller files are not worth starting an isolate for

Future<FileHash> hashFile(String path) async =>
    await File(path).length() < _inline ? _read(path) : Isolate.run(() => _read(path));

Future<FileHash> _read(String path) async =>
    (hash: (await sha256.bind(File(path).openRead()).first).toString(), bytes: await File(path).length());

/// Whether [copy] and [kept] have the same bytes: both are read now, from start to end. [kept] is also written
/// from memory to the disk before the answer is yes, because [copy] may then be deleted: a power cut must not
/// take the one that stays.
Future<bool> sameBytes(String copy, String kept) async =>
    await File(kept).length() < _inline ? _same(copy, kept) : Isolate.run(() => _same(copy, kept));

bool _same(String copy, String kept) {
  final open = <RandomAccessFile>[];
  RandomAccessFile opened(String path, [FileMode mode = FileMode.read]) {
    final file = File(path).openSync(mode: mode);
    open.add(file);
    return file;
  }

  // A read may give less than it was asked for before the end of the file.
  int fill(RandomAccessFile file, Uint8List into) {
    var n = 0;
    for (var got = 1; got > 0 && n < into.length; n += got) {
      got = file.readIntoSync(into, n);
    }
    return n;
  }

  try {
    final a = opened(copy), b = opened(kept);
    final x = Uint8List(_inline), y = Uint8List(_inline);
    for (var n = x.length; n == x.length;) {
      n = fill(a, x);
      if (fill(b, y) != n) return false;
      for (var i = 0; i < n; i++) {
        if (x[i] != y[i]) return false;
      }
    }
    opened(kept, Platform.isWindows ? FileMode.append : FileMode.read).flushSync(); // Windows: only a writer can
    return true;
  } finally {
    for (final file in open) {
      file.closeSync();
    }
  }
}

/// Remembered hashes, in one small file beside the sync workspace. Losing it only costs a re-read.
class HashCache {
  HashCache(this._file) {
    try {
      final data = jsonDecode(_file.readAsStringSync());
      if (data is Map && data['version'] == 1) _known.addAll((data['files'] as Map).cast<String, List>());
    } catch (_) {}
  }
  final File _file;
  final _known = <String, List>{};
  final _used = <String>{};
  bool _dirty = false;

  Future<FileHash> read(File file, String key) async {
    final before = await file.stat();
    final stamp = before.modified.microsecondsSinceEpoch;
    _used.add(key);
    if (_known[key] case [final int size, final int time, final String hash]
        when size == before.size && time == stamp) {
      return (hash: hash, bytes: size);
    }
    final result = await hashFile(file.path);
    final after = await file.stat();
    // A file written a moment ago can change again within the same time stamp: read it next time too.
    final settled = DateTime.now().difference(after.modified).inSeconds.abs() >= 3;
    if (settled && after.size == before.size && after.modified == before.modified && result.bytes == before.size) {
      _known[key] = [before.size, stamp, result.hash];
      _dirty = true;
    } else if (_known.remove(key) != null) {
      _dirty = true;
    }
    return result;
  }

  /// Keep what this pass used, so deleted meetings do not pile up. [complete]: every meeting was visited.
  void save({required bool complete}) {
    if (complete) {
      final before = _known.length;
      _known.removeWhere((key, _) => !_used.contains(key));
      if (_known.length != before) _dirty = true;
    }
    if (!_dirty) return;
    try {
      final temp = File('${_file.path}.partial')..writeAsStringSync(jsonEncode({'version': 1, 'files': _known}));
      temp.renameSync(_file.path);
      _dirty = false;
    } on FileSystemException {
      // Only a cache.
    }
  }
}
