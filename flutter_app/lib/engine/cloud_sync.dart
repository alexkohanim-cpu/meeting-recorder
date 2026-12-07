// Cloud sync of the voice library (Google Drive, OneDrive): the library's JSON files mirrored in a
// folder of the user's own cloud storage, so every device that signs in to the same account knows
// the same voices. No server of ours is involved; a provider only needs to list, read, write and
// delete files in the app's folder (CloudFolder).
//
// Sync is a three-way merge against what both sides looked like after this device's last sync
// (SyncState, kept per device in the settings folder, never in the library):
//   - added or changed on one side only: copied to the other side;
//   - deleted on one side only (Forget, a speaker renamed so a sample moved): deleted on the other;
//   - changed on both sides: staff-names.json gets the union of both lists; any other file, the copy
//     saved later ("saved" inside it) wins on both sides;
//   - deleted on one side and changed on the other: the change is kept.
import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'voices.dart' as voices;

/// A file in the cloud folder: its path below the app's folder (`voices/<person>/<file>.json`) and
/// a version that changes whenever its content does (Drive's md5Checksum, OneDrive's eTag).
class RemoteFile {
  const RemoteFile(this.path, this.version);
  final String path;
  final String version;
}

/// What a cloud provider offers the sync: one folder that belongs to the app.
abstract class CloudFolder {
  /// Every file under the app's folder.
  Future<List<RemoteFile>> list();
  Future<List<int>> read(String path);

  /// Create or replace; returns the file as the provider now has it.
  Future<RemoteFile> write(String path, List<int> bytes);
  Future<void> delete(String path);
}

class SyncResult {
  int uploaded = 0, downloaded = 0, deletedHere = 0, deletedThere = 0, merged = 0;
  bool get changedHere => downloaded + deletedHere + merged > 0;
  @override
  String toString() =>
      'uploaded $uploaded, downloaded $downloaded, deleted here $deletedHere, deleted there $deletedThere, merged $merged';
}

/// This device's memory of the last sync: path -> (local content hash, remote version).
class SyncState {
  SyncState(this.file);
  final File file;
  final entries = <String, (String, String)>{};

  static SyncState load(File file) {
    final s = SyncState(file);
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      (j['files'] as Map<String, dynamic>).forEach((k, v) => s.entries[k] = ((v as List)[0] as String, v[1] as String));
    } catch (_) {} // no state yet (or unreadable): every file counts as new, which is safe
    return s;
  }

  void save() {
    file.parent.createSync(recursive: true);
    final tmp = File('${file.path}.tmp')
      ..writeAsStringSync(jsonEncode({
        'files': {for (final e in entries.entries) e.key: [e.value.$1, e.value.$2]}
      }));
    tmp.renameSync(file.path);
  }
}

const _prefix = 'voices/';

String _hash(List<int> bytes) => sha256.convert(bytes).toString();

/// The library's files as sync sees them: `<person>/<file>.json` and staff-names.json, by relative
/// path with '/'. Folders starting with '.' are left alone.
Map<String, File> _localFiles(String lib) {
  final root = Directory(lib);
  final out = <String, File>{};
  if (!root.existsSync()) return out;
  for (final f in root.listSync(recursive: true).whereType<File>()) {
    if (!f.path.endsWith('.json')) continue;
    final parts = p.split(p.relative(f.path, from: lib));
    if (parts.length > 2 || parts.any((s) => s.startsWith('.'))) continue;
    if (parts.length == 1 && parts.first != voices.staffFile) continue;
    out[parts.join('/')] = f;
  }
  return out;
}

/// Bring the library at [lib] and [cloud] to the same files. [state] is this device's memory of
/// the last sync with this cloud folder.
Future<SyncResult> syncLibrary(CloudFolder cloud, {required String lib, required SyncState state}) async {
  final result = SyncResult();
  final local = _localFiles(lib);
  final remote = {
    for (final r in await cloud.list())
      if (r.path.startsWith(_prefix) && r.path.endsWith('.json')) r.path.substring(_prefix.length): r
  };
  final paths = {...state.entries.keys, ...local.keys, ...remote.keys}.toList()..sort();
  for (final path in paths) {
    final base = state.entries[path];
    final l = local[path], r = remote[path];
    final lBytes = l?.readAsBytesSync();
    final lHash = lBytes == null ? null : _hash(lBytes);
    final localChanged = base == null ? l != null : lHash != base.$1;
    final remoteChanged = base == null ? r != null : r?.version != base.$2;
    final target = File(p.joinAll([lib, ...path.split('/')]));

    Future<void> upload(List<int> bytes) async {
      final written = await cloud.write('$_prefix$path', bytes);
      state.entries[path] = (_hash(bytes), written.version);
      result.uploaded++;
    }

    Future<void> download(RemoteFile from, List<int> bytes) async {
      target.parent.createSync(recursive: true);
      final tmp = File('${target.path}.part')..writeAsBytesSync(bytes, flush: true);
      tmp.renameSync(target.path);
      state.entries[path] = (_hash(bytes), from.version);
      result.downloaded++;
    }

    if (l == null && r == null) {
      state.entries.remove(path);
    } else if (!localChanged && !remoteChanged) {
      // unchanged on both sides
    } else if (localChanged && !remoteChanged) {
      if (l == null) {
        await cloud.delete('$_prefix$path');
        state.entries.remove(path);
        result.deletedThere++;
      } else {
        await upload(lBytes!);
      }
    } else if (remoteChanged && !localChanged) {
      if (r == null) {
        _deleteLocal(target, lib);
        state.entries.remove(path);
        result.deletedHere++;
      } else {
        await download(r, await cloud.read(r.path));
      }
    } else if (l == null) {
      await download(r!, await cloud.read(r.path)); // deleted here, changed there: keep the change
    } else if (r == null) {
      await upload(lBytes!); // changed here, deleted there: keep the change
    } else {
      final rBytes = await cloud.read(r.path);
      if (_hash(rBytes) == lHash) {
        state.entries[path] = (lHash!, r.version); // both sides made the same change
        continue;
      }
      final winner = _merge(path, lBytes!, rBytes);
      result.merged++;
      if (_hash(winner) != lHash) {
        target.writeAsBytesSync(winner, flush: true);
      }
      if (_hash(winner) != _hash(rBytes)) {
        final written = await cloud.write('$_prefix$path', winner);
        state.entries[path] = (_hash(winner), written.version);
      } else {
        state.entries[path] = (_hash(winner), r.version);
      }
    }
  }
  // A person is one unit: when Forget on one device met a new sample from another, the sample was
  // kept but person.json went. Put it back (from the sample's own name) so every device agrees.
  final root = Directory(lib);
  if (root.existsSync()) {
    for (final folder in root.listSync().whereType<Directory>()) {
      final key = p.basename(folder.path);
      if (key.startsWith('.') || File(p.join(folder.path, 'person.json')).existsSync()) continue;
      String? name;
      for (final f in folder.listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
        try {
          name ??= (jsonDecode(f.readAsStringSync()) as Map)['name'] as String?;
        } catch (_) {}
      }
      if (name == null) continue;
      final bytes = utf8.encode(jsonEncode({'name': name}));
      File(p.join(folder.path, 'person.json')).writeAsBytesSync(bytes, flush: true);
      final written = await cloud.write('$_prefix$key/person.json', bytes);
      state.entries['$key/person.json'] = (_hash(bytes), written.version);
      result.uploaded++;
    }
  }
  state.save();
  return result;
}

/// Both sides changed [path]: the Names list keeps every name; anything else, the later save wins
/// (the same answer on every device, so they agree after one more sync).
List<int> _merge(String path, List<int> mine, List<int> theirs) {
  Map<String, dynamic>? read(List<int> b) {
    try {
      return jsonDecode(utf8.decode(b)) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  final a = read(mine), b = read(theirs);
  if (a == null) return theirs;
  if (b == null) return mine;
  if (path == voices.staffFile) {
    final seen = <String>{};
    final names = [
      for (final n in [...(a['names'] as List? ?? []), ...(b['names'] as List? ?? [])])
        if (n is String && seen.add(n.toLowerCase())) n
    ]..sort((x, y) => x.toLowerCase().compareTo(y.toLowerCase()));
    final saved = [a['saved'], b['saved']].whereType<String>().fold<String>('', (m, s) => s.compareTo(m) > 0 ? s : m);
    return utf8.encode(jsonEncode({'source': 'merged', 'saved': saved, 'names': names}));
  }
  final sa = '${a['saved'] ?? ''}', sb = '${b['saved'] ?? ''}';
  if (sa != sb) return sa.compareTo(sb) > 0 ? mine : theirs;
  return _hash(mine).compareTo(_hash(theirs)) >= 0 ? mine : theirs; // a tie: still the same choice everywhere
}

void _deleteLocal(File f, String lib) {
  if (f.existsSync()) f.deleteSync();
  final dir = f.parent;
  if (p.equals(dir.path, lib)) return;
  if (dir.existsSync() && dir.listSync().isEmpty) dir.deleteSync(); // a forgotten person's empty folder
}
