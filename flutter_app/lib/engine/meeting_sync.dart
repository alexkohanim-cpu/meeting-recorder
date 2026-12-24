import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'file_hash.dart';
import 'library.dart';
import 'meeting_attachments.dart';
import 'meeting_metadata.dart';

/// Immutable objects in an app-owned cloud folder. Large objects move file to file.
abstract interface class MeetingCloud {
  Future<Set<String>> list();
  Future<void> download(String key, File destination, {required int maxBytes});
  Future<void> upload(String key, File source);
}

const _assets = [
  'meeting.json', 'audio.wav', 'audio.flac', 'mic.pcm', 'computer.pcm', 'second.wav',
  'transcript.json', 'transcript.md',
];
const _meetingFiles = ['audio.wav', 'audio.flac', 'mic.pcm', 'computer.pcm', 'transcript.json'];
const _workspace = '.meeting-cloud-v1';
const _marker = '.meeting-cloud.json';
final _digest = RegExp(r'^[0-9a-f]{64}$');
final _identity = RegExp(r'^[0-9a-f]{32}$');

class MeetingSyncResult {
  int uploaded = 0;
  int downloaded = 0;
  int conflicts = 0;
  int deferred = 0;
  int attachmentsUploaded = 0;
  int attachmentsDownloaded = 0;
  int attachmentsPending = 0;
  int attachmentsUnverified = 0;
}

/// Attachment references live in meeting.json. Their bytes use the existing
/// blob namespace, so version 1 manifests remain readable by older devices.
Future<void> _uploadAttachments(Directory dir, Directory scratch, MeetingCloud cloud,
    Set<String> keys, MeetingSyncResult result) async {
  for (final attachment in readMeetingAttachments(dir.path)) {
    final key = 'blob-${attachment.hash}';
    if (keys.contains(key)) continue;
    try {
      final local = meetingAttachmentFile(dir.path, attachment);
      if (!await verifyMeetingAttachment(local, attachment)) continue;
      final staged = await local.copy(p.join(scratch.path, 'attachment-upload'));
      if (!await verifyMeetingAttachment(staged, attachment)) continue;
      if (!readMeetingAttachments(dir.path).any((item) =>
          item.id == attachment.id && item.hash == attachment.hash &&
          item.bytes == attachment.bytes && item.mimeType == attachment.mimeType)) {
        continue;
      }
      await cloud.upload(key, staged);
      keys.add(key);
      result.attachmentsUploaded++;
    } on Exception {
      // Leave the validated local attachment in place for the next sync.
    } on StateError {
      // A removed or in-flight attachment must not block transcript sync.
    }
  }
}

Future<void> _downloadAttachments(Directory dir, Directory scratch, MeetingCloud cloud,
    Set<String> keys, MeetingSyncResult result) async {
  final seen = <String>{};
  for (final attachment in readMeetingAttachments(dir.path)) {
    final key = 'blob-${attachment.hash}';
    if (!seen.add('$key:${attachment.mimeType}')) continue;
    try {
      if (await verifyMeetingAttachment(meetingAttachmentFile(dir.path, attachment), attachment)) {
        if (!keys.contains(key)) result.attachmentsPending++;
        continue;
      }
      if (keys.contains(key)) {
        final staged = File(p.join(scratch.path, 'attachment-download'));
        await cloud.download(key, staged, maxBytes: attachment.bytes);
        if (!await verifyMeetingAttachment(staged, attachment)) {
          result.attachmentsUnverified++;
          continue;
        }
        if (await installMeetingAttachment(dir.path, attachment, staged)) {
          result.attachmentsDownloaded++;
          continue;
        }
      }
    } on FormatException {
      result.attachmentsUnverified++;
      continue;
    } on Exception {
      // The meeting can still open. Retry the attachment independently next time.
    } on StateError {
      // The descriptor may have changed while downloading.
    }
    result.attachmentsPending++;
  }
}

Future<void> _reuseAttachments(Directory source, Directory staged) async {
  for (final attachment in readMeetingAttachments(staged.path)) {
    try {
      final local = meetingAttachmentFile(source.path, attachment);
      await installMeetingAttachment(staged.path, attachment, local);
    } on StateError {
      // Leave unavailable or unsafe cache entries to the normal download pass.
    } on FileSystemException {
      // A simultaneous local change does not block the core revision.
    }
  }
}

class _Asset {
  const _Asset(this.hash, this.bytes);
  final String hash;
  final int bytes;
  String get key => 'blob-$hash';

  static Future<_Asset> read(File file) async {
    final result = await hashFile(file.path);
    return _Asset(result.hash, result.bytes);
  }

  /// A meeting's own file: read again only when its size or time changed.
  static Future<_Asset> remembered(Directory dir, String name, HashCache cache) async {
    final result = await cache.read(File(p.join(dir.path, name)), '${p.basename(dir.path)}/$name');
    return _Asset(result.hash, result.bytes);
  }

  Map<String, Object> json() => {'sha256': hash, 'bytes': bytes};

  static _Asset fromJson(Object? data) {
    if (data is! Map ||
        data['sha256'] is! String ||
        !_digest.hasMatch(data['sha256'] as String) ||
        data['bytes'] is! int ||
        (data['bytes'] as int) < 0) {
      throw const FormatException('Invalid cloud file metadata.');
    }
    return _Asset(data['sha256'] as String, data['bytes'] as int);
  }

  bool matches(_Asset other) => hash == other.hash && bytes == other.bytes;
}

class _Revision {
  _Revision(this.id, this.folder, this.parent, this.files);
  final String id;
  final String folder;
  final String? parent;
  final Map<String, _Asset> files;

  String get serialized => jsonEncode({
        'version': 1,
        'id': id,
        'folder': folder,
        'parent': parent,
        'files': {for (final name in _assets) if (files.containsKey(name)) name: files[name]!.json()},
      });
  String get hash => sha256.convert(utf8.encode(serialized)).toString();
  String get key => 'revision-$hash';

  static _Revision parse(String body, String key) {
    final data = jsonDecode(body);
    if (data is! Map ||
        data['version'] != 1 ||
        data['id'] is! String ||
        !_identity.hasMatch(data['id'] as String) ||
        data['folder'] is! String ||
        !_safeFolder(data['folder'] as String) ||
        (data['parent'] != null && (data['parent'] is! String || !_digest.hasMatch(data['parent'] as String))) ||
        data['files'] is! Map) {
      throw const FormatException('Invalid cloud meeting revision.');
    }
    final files = (data['files'] as Map).cast<String, Object?>();
    if (!_meetingFiles.any(files.containsKey) || files.keys.any((k) => !_assets.contains(k))) {
      throw const FormatException('Cloud meeting has unexpected files.');
    }
    final revision = _Revision(
      data['id'] as String,
      data['folder'] as String,
      data['parent'] as String?,
      files.map((name, asset) => MapEntry(name, _Asset.fromJson(asset))),
    );
    if (revision.key != key) throw const FormatException('Cloud meeting revision failed its checksum.');
    return revision;
  }

  bool sameFiles(Map<String, _Asset> other) =>
      files.length == other.length &&
      files.entries.every((entry) => other[entry.key]?.matches(entry.value) ?? false);
}

/// Remote folder names are suggestions only, and never paths. Standard timestamped recording
/// names preserve the capture date even for older meetings without a metadata file.
bool _safeFolder(String name) =>
    name.length <= 110 &&
    RegExp(r'^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}(?:[-_][a-zA-Z0-9_-]+)?$').hasMatch(name);

String _recordingFolder(Directory dir) {
  final name = p.basename(dir.path);
  if (_safeFolder(name)) return name;
  final started = (readMeeting(dir)?.started ?? dir.statSync().modified).toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${started.year.toString().padLeft(4, '0')}-${two(started.month)}-${two(started.day)}_'
      '${two(started.hour)}${two(started.minute)}${two(started.second)}';
}

// Independently imported, byte-identical recordings with the same capture folder
// begin with the same identity, even if two devices first sync simultaneously.
String _initialIdentity(String folder, Map<String, _Asset> assets) {
  final fingerprint = [folder, for (final name in _assets) if (assets.containsKey(name)) '$name=${assets[name]!.hash}'];
  return sha256.convert(utf8.encode(fingerprint.join(':'))).toString().substring(0, 32);
}

class _Local {
  _Local(this.dir, this.id, this.base, this.folder);
  final Directory dir;
  String id;
  final String folder;
  String? base;

  factory _Local.open(Directory dir) {
    final file = File(p.join(dir.path, _marker));
    final data = jsonDecode(file.readAsStringSync()) as Map;
    final id = data['id'] as String;
    final folder = data['folder'] as String;
    final base = data['base'] as String?;
    if (!_identity.hasMatch(id) || !_safeFolder(folder) || (base != null && !_digest.hasMatch(base))) {
      throw const FormatException('An unreadable device sync record was preserved.');
    }
    return _Local(dir, id, base, folder);
  }

  void save() {
    final file = File(p.join(dir.path, _marker));
    final temp = File('${file.path}.partial');
    temp.writeAsStringSync(jsonEncode({'id': id, 'folder': folder, 'base': base}), flush: true);
    temp.renameSync(file.path);
  }
}

Map<String, FileStat> _stats(Directory dir) => {
      for (final entity in dir.listSync(followLinks: false))
        if (entity is File && _assets.contains(p.basename(entity.path)))
          p.basename(entity.path): entity.statSync(),
    };

bool _sameStats(Map<String, FileStat> before, Directory dir) {
  if (!dir.existsSync()) return false;
  final after = _stats(dir);
  return before.length == after.length &&
      before.entries.every((entry) =>
          after[entry.key]?.size == entry.value.size &&
          after[entry.key]?.modified == entry.value.modified &&
          after[entry.key]?.changed == entry.value.changed);
}

bool _inProgress(Directory dir) {
  if (File(p.join(dir.path, workingFile)).existsSync()) {
    if (workingOn(dir.path) != null || File(p.join(dir.path, workingFile)).existsSync()) return true;
  }
  final partial = dir.listSync(followLinks: false).any((entry) {
    final name = p.basename(entry.path);
    return name.endsWith('.partial') && name != '$_marker.partial';
  });
  if (partial) return true;
  final meta = File(p.join(dir.path, 'meeting.json'));
  if (!meta.existsSync()) return false; // older desktop recordings have no metadata
  try {
    final data = jsonDecode(meta.readAsStringSync());
    return data is! Map || data['finished'] == false;
  } on FormatException {
    return true;
  }
}

Map<String, _Revision> _heads(Map<String, _Revision> revisions) {
  final parents = {
    for (final revision in revisions.values)
      if (revision.parent != null && revisions[revision.parent]?.id == revision.id) revision.parent,
  };
  return {for (final entry in revisions.entries) if (!parents.contains(entry.key)) entry.key: entry.value};
}

bool _descends(String? ancestor, _Revision revision, Map<String, _Revision> revisions) {
  final seen = <String>{};
  for (_Revision? cursor = revision; cursor != null && seen.add(cursor.hash); cursor = revisions[cursor.parent]) {
    if (cursor.id != revision.id) return false;
    if (cursor.parent == ancestor && ancestor != null) return true;
  }
  return false;
}

/// Process death can interrupt the two directory renames. Restore the prior folder if needed;
/// otherwise archive it intact, including local-only files and speaker-training backups.
Future<void> recoverMeetingSync(String notes) async {
  final work = Directory(p.join(notes, _workspace));
  if (!work.existsSync()) return;
  final lock = await File(p.join(work.path, 'lock')).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.exclusive);
    _recoverSwap(work, notes);
  } finally {
    await lock.close();
  }
}

void _recoverSwap(Directory work, String notes) {
  final swap = Directory(p.join(work.path, 'swap'));
  if (!swap.existsSync()) return;
  final old = Directory(p.join(swap.path, 'previous'));
  if (old.existsSync()) {
    final name = File(p.join(swap.path, 'target')).readAsStringSync();
    if (name.isEmpty || name.contains(RegExp(r'[/\\:]')) || name.startsWith('.')) {
      throw const FormatException('Meeting recovery has an invalid local folder name.');
    }
    final dest = Directory(p.join(notes, name));
    if (!dest.existsSync()) {
      old.renameSync(dest.path);
    } else {
      final archive = Directory(p.join(work.path, 'previous-versions'));
      archive.createSync();
      final slot = archive.createTempSync('previous-');
      old.renameSync(p.join(slot.path, name));
    }
  }
  swap.deleteSync(recursive: true);
}

typedef MeetingBlocked = bool Function(String folder);

/// Sync is append-only in Drive. A manifest appears only after all its content-addressed files
/// arrive, and a received meeting appears only after every file passes validation. Concurrent
/// edits form separate heads, both kept. Explicit device deletions are not copied to the cloud.
Future<MeetingSyncResult> syncMeetings(String notes, MeetingCloud cloud, {
  MeetingBlocked? blocked,
  MeetingBlocked? protectReplacement,
  // A later network failure must not erase completed transfers from the UI.
  void Function(MeetingSyncResult result)? onProgress,
}) async {
  final root = Directory(notes)..createSync(recursive: true);
  final work = Directory(p.join(notes, _workspace))..createSync();
  // A desktop user can open two windows against the same library. Never run two swaps together.
  final lock = await File(p.join(work.path, 'lock')).open(mode: FileMode.append);
  try {
    await lock.lock(FileLock.exclusive);
    _recoverSwap(work, notes);
    return await _sync(root, work, cloud, blocked ?? (_) => false, protectReplacement ?? (_) => false, onProgress);
  } finally {
    await lock.close();
  }
}

Future<MeetingSyncResult> _sync(Directory root, Directory work, MeetingCloud cloud,
    MeetingBlocked blocked, MeetingBlocked protectReplacement, void Function(MeetingSyncResult)? onProgress) async {
  final result = MeetingSyncResult();
  final keys = await cloud.list();
  final seen = Directory(p.join(work.path, 'seen'))..createSync();
  final scratch = work.createTempSync('transfer-');
  File receipt(String hash) => File(p.join(seen.path, hash));
  final revisions = <String, _Revision>{};
  final locals = <_Local>[];
  final hashes = HashCache(File(p.join(work.path, 'hashes.json')));
  var visited = false;
  try {
    // Drive lists immutable keys. Reuse only verified objects still in that
    // listing, independently of receipts (which track applied heads).
    final cache = Directory(p.join(work.path, 'manifests'))..createSync();
    Future<void> remember(_Revision revision) async {
      try {
        final staged = File(p.join(scratch.path, revision.key));
        await staged.writeAsString(revision.serialized);
        await staged.rename(p.join(cache.path, revision.key));
      } on FileSystemException {
        // A cache miss next time is safe. Never fail a sync over this.
      }
    }

    Future<_Revision> load(String key) async {
      final cached = File(p.join(cache.path, key));
      try {
        if (await cached.exists() && await cached.length() <= 65536) {
          return _Revision.parse(await cached.readAsString(), key);
        }
      } on FormatException {
        // Invalid or mismatched object. Fetch again from the authoritative store.
      } on FileSystemException {
        // The cache is disposable.
      }
      final file = File(p.join(scratch.path, 'download-$key'));
      await cloud.download(key, file, maxBytes: 65536);
      if (await file.length() > 65536) throw const FormatException('Cloud meeting revision is too large.');
      final revision = _Revision.parse(await file.readAsString(), key);
      await remember(revision);
      return revision;
    }

    final manifests = keys.where((key) => key.startsWith('revision-') && _digest.hasMatch(key.substring(9)));
    final pending = manifests.iterator;
    final loaded = <String, _Revision>{};
    Future<void> worker() async {
      while (pending.moveNext()) {
        final key = pending.current;
        loaded[key] = await load(key);
      }
    }
    // Bound cold-start requests and wait for all workers before deleting scratch.
    await Future.wait(List.generate(4, (_) => worker()));
    // Preserve the original tie order for identical heads regardless of latency.
    for (final key in manifests) {
      final revision = loaded[key]!;
      revisions[revision.hash] = revision;
    }

    for (final dir in root.listSync(followLinks: false).whereType<Directory>()) {
      if (p.basename(dir.path).startsWith('.')) continue;
      final stats = _stats(dir);
      if (!_meetingFiles.any(stats.containsKey)) continue;
      if (blocked(dir.path) || _inProgress(dir)) {
        if (File(p.join(dir.path, _marker)).existsSync()) locals.add(_Local.open(dir));
        result.deferred++;
        continue;
      }
      final existing = File(p.join(dir.path, _marker)).existsSync() ? _Local.open(dir) : null;
      if (existing != null) locals.add(existing);
      final assets = {
        for (final name in stats.keys) name: await _Asset.remembered(dir, name, hashes),
      };
      if (blocked(dir.path) || !_sameStats(stats, dir)) {
        result.deferred++;
        continue;
      }
      final sent = result.attachmentsUploaded;
      await _uploadAttachments(dir, scratch, cloud, keys, result);
      if (sent != result.attachmentsUploaded) onProgress?.call(result);
      if (blocked(dir.path) || !_sameStats(stats, dir)) {
        result.deferred++;
        continue;
      }
      final folder = existing?.folder ?? _recordingFolder(dir);
      final local = existing ?? _Local(dir, _initialIdentity(folder, assets), null, folder);
      if (existing == null) {
        local.save();
        locals.add(local);
      }
      final current = revisions[local.base];
      if (current != null && current.id == local.id && current.sameFiles(assets)) continue;
      final alike = _heads(revisions).values
          .where((version) => (version.id == local.id || (local.base == null && version.folder == folder)) &&
              version.sameFiles(assets)).firstOrNull;
      if (alike != null) {
        local.id = alike.id;
        local.base = alike.hash;
        local.save();
        receipt(alike.hash).writeAsStringSync('');
        continue;
      }
      // Another device changed this meeting, and here only the app wrote its summary again, when it was
      // opened: the other version comes first, without a second copy of the meeting.
      final before = current?.id == local.id ? current!.files['meeting.json'] : null;
      if (before != null &&
          current!.sameFiles({...assets, 'meeting.json': before}) &&
          _heads(revisions).values.any((head) => _descends(local.base, head, revisions)) &&
          onlyAutomaticSummary(dir.path, before.hash)) {
        if (blocked(dir.path) || protectReplacement(dir.path)) {
          result.deferred++; // on the screen: when it is closed
          continue;
        }
        if (undoAutomaticSummary(dir.path, before.hash)) continue;
      }
      final revision = _Revision(local.id, local.folder, current?.id == local.id ? current?.hash : null, assets);
      var changed = false;
      for (final entry in revision.files.entries) {
        if (keys.contains(entry.value.key)) continue;
        if (blocked(dir.path) || !_sameStats(stats, dir)) {
          changed = true;
          break;
        }
        final staged = await File(p.join(dir.path, entry.key)).copy(p.join(scratch.path, 'blob'));
        if (!entry.value.matches(await _Asset.read(staged))) {
          changed = true;
          break;
        }
        await cloud.upload(entry.value.key, staged);
        keys.add(entry.value.key);
      }
      if (changed || blocked(dir.path) || !_sameStats(stats, dir)) {
        result.deferred++;
        continue;
      }
      final file = File(p.join(scratch.path, 'manifest'))..writeAsStringSync(revision.serialized);
      await cloud.upload(revision.key, file);
      await remember(revision);
      revisions[revision.hash] = revision;
      local.base = revision.hash; // if another edit landed while publishing, it is still local
      local.save();
      receipt(revision.hash).writeAsStringSync('');
      if (_sameStats(stats, dir)) forgetAutomaticSummary(dir.path);
      result.uploaded++;
      onProgress?.call(result);
    }

    visited = result.deferred == 0;
    hashes.save(complete: visited); // before the downloads: they can fail, and the reading is done

    final heads = _heads(revisions).values.toList()..sort((a, b) => a.hash.compareTo(b.hash));
    for (final revision in heads) {
      if (receipt(revision.hash).existsSync() ||
          locals.any((local) => local.id == revision.id && local.base == revision.hash)) {
        continue;
      }
      final matching = locals.where((local) => local.id == revision.id).toList();
      final candidate = matching.where((local) => _descends(local.base, revision, revisions)).firstOrNull;
      if (candidate != null && (blocked(candidate.dir.path) || protectReplacement(candidate.dir.path) || _inProgress(candidate.dir))) {
        result.deferred++;
        continue;
      }
      final stats = candidate == null ? null : _stats(candidate.dir);
      final base = revisions[candidate?.base];
      final canReplace = candidate != null && base != null &&
          base.sameFiles({for (final name in stats!.keys) name: await _Asset.remembered(candidate.dir, name, hashes)});
      if (canReplace && (blocked(candidate.dir.path) || !_sameStats(stats, candidate.dir))) {
        result.deferred++;
        continue;
      }

      final stage = scratch.createTempSync('download-');
      for (final entry in revision.files.entries) {
        final file = File(p.join(stage.path, entry.key));
        if (canReplace && (base.files[entry.key]?.matches(entry.value) ?? false)) {
          await File(p.join(candidate.dir.path, entry.key)).copy(file.path);
        } else {
          await cloud.download(entry.value.key, file, maxBytes: entry.value.bytes);
        }
        if (!entry.value.matches(await _Asset.read(file))) {
          throw const FormatException('A downloaded meeting file failed its checksum.');
        }
      }
      _Local(stage, revision.id, revision.hash, revision.folder).save();
      if (canReplace) {
        await _reuseAttachments(candidate.dir, stage);
        final replaced = withMeetingMetadataLock(candidate.dir.path, () {
          if (blocked(candidate.dir.path) || protectReplacement(candidate.dir.path) ||
              !_sameStats(stats, candidate.dir)) {
            return false;
          }
          final swap = Directory(p.join(work.path, 'swap'))..createSync();
          File(p.join(swap.path, 'target')).writeAsStringSync(p.basename(candidate.dir.path), flush: true);
          candidate.dir.renameSync(p.join(swap.path, 'previous'));
          try {
            stage.renameSync(candidate.dir.path);
          } finally {
            _recoverSwap(work, root.path);
          }
          return true;
        });
        if (!replaced) {
          result.deferred++;
          continue;
        }
        candidate.base = revision.hash;
      } else {
        final conflict = matching.isNotEmpty || heads.where((head) => head.id == revision.id).length > 1;
        var destination = p.join(root.path, revision.folder);
        if (conflict || FileSystemEntity.typeSync(destination, followLinks: false) != FileSystemEntityType.notFound) {
          final stem = '${revision.folder.substring(0, 17)}-${conflict ? 'conflict' : 'synced'}-${revision.hash.substring(0, 10)}';
          destination = p.join(root.path, stem);
          for (var suffix = 2;
              FileSystemEntity.typeSync(destination, followLinks: false) != FileSystemEntityType.notFound;
              suffix++) {
            destination = p.join(root.path, '$stem-$suffix');
          }
        }
        stage.renameSync(destination);
        locals.add(_Local(Directory(destination), revision.id, revision.hash, revision.folder));
        if (conflict) result.conflicts++;
      }
      receipt(revision.hash).writeAsStringSync('');
      result.downloaded++;
      onProgress?.call(result);
    }
    // Also hydrate meetings already received by an older client, whose
    // revision receipts mean the normal download loop will skip them.
    for (final dir in root.listSync(followLinks: false).whereType<Directory>()) {
      if (p.basename(dir.path).startsWith('.') || blocked(dir.path) || _inProgress(dir) ||
          !_meetingFiles.any((name) => File(p.join(dir.path, name)).existsSync())) {
        continue;
      }
      final received = result.attachmentsDownloaded;
      await _downloadAttachments(dir, scratch, cloud, keys, result);
      if (received != result.attachmentsDownloaded) onProgress?.call(result);
    }
    return result;
  } finally {
    hashes.save(complete: visited);
    scratch.deleteSync(recursive: true);
  }
}
