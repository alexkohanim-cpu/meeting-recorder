import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

import 'bookmarks.dart';
import 'meeting_metadata.dart';

const _key = 'recorderAttachments';
const _directory = 'attachments';
const _maxCount = 10;
const _maxFileBytes = 10 * 1024 * 1024;
const _maxMeetingBytes = 50 * 1024 * 1024;
final _digest = RegExp(r'^[0-9a-f]{64}$');
final _identifier = RegExp(r'^[0-9a-f]{24}$');
final _unsafeName = RegExp(r'[/\\:\x00-\x1f\x7f]');
final _invalidText = RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]');
final _random = Random.secure();

enum _AttachmentType {
  pdf('pdf', 'application/pdf'),
  png('png', 'image/png'),
  jpeg('jpg', 'image/jpeg'),
  text('txt', 'text/plain');

  const _AttachmentType(this.extension, this.mimeType);
  final String extension;
  final String mimeType;

  static _AttachmentType? fromName(String name) =>
      switch (p.extension(name).toLowerCase()) {
        '.pdf' => pdf,
        '.png' => png,
        '.jpg' || '.jpeg' => jpeg,
        '.txt' => text,
        _ => null,
      };
}

class MeetingAttachment {
  const MeetingAttachment._(
    this.id,
    this.hash,
    this.bytes,
    this.displayName,
    this._type,
    this.bookmarkId,
  );

  final String id;
  final String hash;
  final int bytes;
  final String displayName;
  final _AttachmentType _type;
  final String? bookmarkId;
  String get mimeType => _type.mimeType;

  Map<String, Object> _toJson() => {
    'id': id,
    'hash': hash,
    'bytes': bytes,
    'name': displayName,
    'bookmarkId': ?bookmarkId,
  };

  static MeetingAttachment? _fromJson(Object? data) {
    if (data is! Map) return null;
    final id = data['id'], hash = data['hash'], bytes = data['bytes'];
    final name = data['name'], bookmark = data['bookmarkId'];
    if (id is! String ||
        !_identifier.hasMatch(id) ||
        hash is! String ||
        !_digest.hasMatch(hash) ||
        bytes is! int ||
        bytes <= 0 ||
        bytes > _maxFileBytes ||
        name is! String ||
        !_validName(name) ||
        (bookmark != null &&
            (bookmark is! String || !_identifier.hasMatch(bookmark)))) {
      return null;
    }
    final type = _AttachmentType.fromName(name);
    if (type == null) return null;
    return MeetingAttachment._(
      id,
      hash,
      bytes,
      name,
      type,
      bookmark as String?,
    );
  }
}

bool _validName(String name) =>
    name.trim() == name &&
    name.isNotEmpty &&
    name.length <= 180 &&
    !_unsafeName.hasMatch(name);

List<MeetingAttachment> _attachments(String folder, {bool editing = false}) {
  final validFolder =
      FileSystemEntity.typeSync(folder, followLinks: false) ==
      FileSystemEntityType.directory;
  final metadataType = FileSystemEntity.typeSync(
    p.join(folder, 'meeting.json'),
    followLinks: false,
  );
  if (!validFolder ||
      (metadataType != FileSystemEntityType.file &&
          metadataType != FileSystemEntityType.notFound)) {
    if (editing) throw StateError('The meeting metadata is unavailable.');
    return [];
  }
  final value = readMeetingMetadata(folder)[_key];
  if (value == null) return [];
  if (value is! Map || value['version'] != 1 || value['files'] is! List) {
    if (editing) {
      throw StateError('This meeting uses an unsupported attachment format.');
    }
    return [];
  }
  final entries = value['files'] as List;
  if (entries.length > _maxCount) {
    if (editing) {
      throw StateError(
        'The existing attachment list exceeds its allowed size.',
      );
    }
    return [];
  }
  final parsed = <MeetingAttachment>[];
  final ids = <String>{};
  var total = 0;
  for (final entry in entries) {
    final candidate = MeetingAttachment._fromJson(entry);
    if (candidate == null ||
        total + candidate.bytes > _maxMeetingBytes ||
        !ids.add(candidate.id)) {
      if (editing) {
        throw StateError('The existing attachment list could not be read.');
      }
      continue;
    }
    parsed.add(candidate);
    total += candidate.bytes;
  }
  return parsed;
}

List<MeetingAttachment> readMeetingAttachments(String folder) =>
    _attachments(folder);

Directory _attachmentDirectory(String folder, {bool create = false}) {
  if (FileSystemEntity.typeSync(folder, followLinks: false) !=
      FileSystemEntityType.directory) {
    throw StateError('The meeting folder is no longer available.');
  }
  final directory = Directory(p.join(folder, _directory));
  final kind = FileSystemEntity.typeSync(directory.path, followLinks: false);
  if (kind == FileSystemEntityType.notFound) {
    if (create) directory.createSync();
  } else if (kind != FileSystemEntityType.directory) {
    throw StateError('The attachment folder is unavailable.');
  }
  return directory;
}

File meetingAttachmentFile(String folder, MeetingAttachment attachment) {
  final dir = _attachmentDirectory(folder);
  final file = File(
    p.join(dir.path, '${attachment.hash}.${attachment._type.extension}'),
  );
  final kind = FileSystemEntity.typeSync(file.path, followLinks: false);
  if (kind != FileSystemEntityType.file &&
      kind != FileSystemEntityType.notFound) {
    throw StateError('The attachment file is unavailable.');
  }
  return file;
}

Future<bool> _hasFormat(File file, _AttachmentType type) async {
  if (type == _AttachmentType.text) {
    return !await utf8.decoder.bind(file.openRead()).any(_invalidText.hasMatch);
  }
  final signature = switch (type) {
    _AttachmentType.pdf => const [37, 80, 68, 70, 45],
    _AttachmentType.png => const [137, 80, 78, 71, 13, 10, 26, 10],
    _AttachmentType.jpeg => const [255, 216, 255],
    _AttachmentType.text => const <int>[],
  };
  final handle = await file.open();
  try {
    final actual = await handle.read(signature.length);
    return actual.length == signature.length &&
        Iterable<int>.generate(signature.length)
            .every((i) => actual[i] == signature[i]);
  } finally {
    await handle.close();
  }
}

Future<bool> verifyMeetingAttachment(
  File file,
  MeetingAttachment attachment,
) async {
  try {
    if (FileSystemEntity.typeSync(file.path, followLinks: false) !=
            FileSystemEntityType.file ||
        await file.length() != attachment.bytes ||
        !await _hasFormat(file, attachment._type)) {
      return false;
    }
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString() == attachment.hash;
  } on FileSystemException {
    return false;
  } on FormatException {
    return false;
  }
}

Future<int> _copyLimited(File source, File destination, int limit) async {
  if (FileSystemEntity.typeSync(source.path, followLinks: false) !=
      FileSystemEntityType.file) {
    throw const FormatException('This file cannot be opened. Choose another one.');
  }
  final size = await source.length();
  if (size <= 0 || size > limit) {
    throw const FormatException('Choose a file between 1 byte and 10 MB.');
  }
  var bytes = 0;
  final sink = destination.openWrite();
  try {
    await sink.addStream(
      source.openRead().map((chunk) {
        bytes += chunk.length;
        if (bytes > limit) {
          throw const FormatException(
            'Choose a file between 1 byte and 10 MB.',
          );
        }
        return chunk;
      }),
    );
    await sink.flush();
  } finally {
    await sink.close();
  }
  if (bytes != size) {
    throw const FormatException(
      'The file changed while it was being copied. Add it again.',
    );
  }
  return bytes;
}

void _setAttachments(
  Map<String, dynamic> metadata,
  List<MeetingAttachment> entries,
) {
  metadata[_key] = {
    'version': 1,
    'files': [for (final item in entries) item._toJson()],
  };
}

void _checkBookmark(String folder, String? bookmarkId) {
  if (bookmarkId != null &&
      !readMeetingBookmarks(folder)
          .any((bookmark) => bookmark.id == bookmarkId)) {
    throw StateError('The bookmark is no longer available.');
  }
}

/// Copy a user-selected file into the meeting. The original path is never
/// retained, and a staged file is visible only after its bytes are validated.
Future<MeetingAttachment> addMeetingAttachment(
  String folder,
  File source, {
  required String displayName,
  String? bookmarkId,
  bool Function()? canCommit,
}) async {
  final name = displayName.trim();
  final type = _AttachmentType.fromName(name);
  if (!_validName(name) || type == null) {
    throw const FormatException('Choose a PDF, PNG, JPEG, or plain-text file.');
  }
  _checkBookmark(folder, bookmarkId);
  final staging = _attachmentDirectory(
    folder,
    create: true,
  ).createTempSync('.attachment-');
  final copy = File(p.join(staging.path, 'copy'));
  try {
    final bytes = await _copyLimited(source, copy, _maxFileBytes);
    if (!await _hasFormat(copy, type)) {
      throw const FormatException('This file is not what its name says. Save it again as a PDF, PNG, JPEG or text file.');
    }
    final hash = (await sha256.bind(copy.openRead()).first).toString();
    final id = List.generate(
      12,
      (_) => _random.nextInt(256).toRadixString(16).padLeft(2, '0'),
    ).join();
    final item = MeetingAttachment._(id, hash, bytes, name, type, bookmarkId);
    final existingCopy = meetingAttachmentFile(folder, item);
    final keepCopy = await verifyMeetingAttachment(existingCopy, item);
    if (canCommit?.call() == false) {
      throw StateError(
        'The meeting changed while the file was being copied. Add it again.',
      );
    }

    return editMeetingMetadata<MeetingAttachment>(folder, (metadata, save) {
      _checkBookmark(folder, bookmarkId);
      final entries = _attachments(folder, editing: true);
      final duplicate = entries
          .where(
            (item) =>
                item.hash == hash &&
                item._type == type &&
                item.bookmarkId == bookmarkId,
          )
          .firstOrNull;
      if (duplicate == null &&
          (entries.length == _maxCount ||
              entries.fold(0, (sum, item) => sum + item.bytes) + bytes >
                  _maxMeetingBytes)) {
        throw StateError(
          'A meeting can hold 10 files and 50 MB. Remove one, then add this one again.',
        );
      }
      final target = meetingAttachmentFile(folder, item);
      final existed = target.existsSync();
      if (!keepCopy || !existed) copy.renameSync(target.path);
      if (duplicate != null) return duplicate;
      try {
        _setAttachments(metadata, [...entries, item]);
        save();
      } catch (_) {
        if (!existed &&
            !entries.any(
              (entry) => entry.hash == hash && entry._type == type,
            )) {
          try {
            target.deleteSync();
          } on FileSystemException {
            // This unreferenced local copy can be reused by a later import.
          }
        }
        rethrow;
      }
      return item;
    });
  } finally {
    if (staging.existsSync()) staging.deleteSync(recursive: true);
  }
}

/// Hydrate an already-referenced attachment without changing meeting metadata.
Future<bool> installMeetingAttachment(
  String folder,
  MeetingAttachment attachment,
  File source,
) async {
  Directory? staging;
  try {
    final current = meetingAttachmentFile(folder, attachment);
    if (await verifyMeetingAttachment(current, attachment)) {
      return _stillReferenced(folder, attachment);
    }
    staging = _attachmentDirectory(
      folder,
      create: true,
    ).createTempSync('.attachment-');
    final copy = File(p.join(staging.path, 'copy'));
    await _copyLimited(source, copy, attachment.bytes);
    if (!await verifyMeetingAttachment(copy, attachment)) return false;
    return withMeetingMetadataLock<bool>(folder, () {
      if (!_stillReferenced(folder, attachment)) return false;
      copy.renameSync(meetingAttachmentFile(folder, attachment).path);
      return true;
    });
  } on FileSystemException {
    return false;
  } on StateError {
    return false;
  } on FormatException {
    return false;
  } finally {
    if (staging != null && staging.existsSync()) {
      staging.deleteSync(recursive: true);
    }
  }
}

bool _stillReferenced(String folder, MeetingAttachment attachment) =>
    readMeetingAttachments(folder).any(
      (item) =>
          item.id == attachment.id &&
          item.hash == attachment.hash &&
          item.bytes == attachment.bytes &&
          item._type == attachment._type,
    );

/// Remove the association first; other bookmarks may still use the same bytes.
void removeMeetingAttachment(String folder, String id) {
  editMeetingMetadata(folder, (metadata, save) {
    final entries = _attachments(folder, editing: true);
    final removed = entries.where((entry) => entry.id == id).firstOrNull;
    if (removed == null) return;
    final remaining = entries.where((entry) => entry.id != id).toList();
    _setAttachments(metadata, remaining);
    save();
    if (remaining.any(
      (entry) => entry.hash == removed.hash && entry._type == removed._type,
    )) {
      return;
    }
    try {
      final file = meetingAttachmentFile(folder, removed);
      if (file.existsSync()) file.deleteSync();
    } on FileSystemException {
      // Metadata no longer refers to this optional local cache file.
    } on StateError {
      // Never follow a link or overwrite an unexpected filesystem object.
    }
  });
}
