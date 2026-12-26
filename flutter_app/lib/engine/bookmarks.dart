import 'dart:math';

import 'meeting_metadata.dart';

const _key = 'recorderBookmarks';
const _maxBookmarks = 1000;
const bookmarkNoteLimit = 1000;
const bookmarkUrlLimit = 2048;
final _bookmarkIds = Random.secure();
final _validId = RegExp(r'^[0-9a-f]{24}$');

class MeetingBookmark {
  const MeetingBookmark._(this.id, this.milliseconds, this.note, this.document);

  final String id;
  final int milliseconds;
  final String note;
  final Uri? document;

  double get seconds => milliseconds / 1000;
}

Uri? bookmarkDocumentUrl(String value) {
  final text = value.trim();
  if (text.isEmpty ||
      text.length > bookmarkUrlLimit ||
      RegExp(r'\s').hasMatch(text)) {
    return null;
  }
  final uri = Uri.tryParse(text);
  if (uri == null ||
      !const {'https', 'http'}.contains(uri.scheme) ||
      !uri.hasAuthority ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty) {
    return null;
  }
  return uri;
}

List<Object?> _entriesIn(Map<String, dynamic> metadata) {
  final value = metadata[_key];
  if (value == null) return [];
  if (value is! List) throw const FormatException('Invalid meeting bookmarks.');
  return List<Object?>.of(value);
}

/// Read and written under one lock, so a note typed while something else saves is never lost.
T _change<T>(String folder, T Function(List<Object?> entries) change) =>
    editMeetingMetadata(folder, (metadata, save) {
      final entries = _entriesIn(metadata);
      final result = change(entries);
      metadata[_key] = entries;
      save();
      return result;
    });

MeetingBookmark? _parse(Object? value) {
  if (value is! Map) return null;
  final id = value['id'];
  final time = value['milliseconds'];
  final note = value['note'];
  final document = value['document'];
  if (id is! String ||
      !_validId.hasMatch(id) ||
      time is! int ||
      time < 0 ||
      (note != null && (note is! String || note.length > bookmarkNoteLimit))) {
    return null;
  }
  return MeetingBookmark._(
    id,
    time,
    (note as String?) ?? '',
    document is String ? bookmarkDocumentUrl(document) : null,
  );
}

List<MeetingBookmark> readMeetingBookmarks(String folder) {
  final bookmarks = _entriesIn(readMeetingMetadata(folder))
      .map(_parse)
      .whereType<MeetingBookmark>()
      .indexed
      .toList();
  // Several at one moment (written while paused) stay in the order they were written.
  bookmarks.sort((a, b) {
    final byTime = a.$2.milliseconds.compareTo(b.$2.milliseconds);
    return byTime != 0 ? byTime : a.$1.compareTo(b.$1);
  });
  return [for (final (_, bookmark) in bookmarks) bookmark];
}

String _cleanNote(String note) {
  final text = note.trim();
  if (text.length > bookmarkNoteLimit) {
    throw const FormatException('Bookmark note is too long.');
  }
  return text;
}

Uri? _checkedDocument(String? document) {
  if (document == null || document.trim().isEmpty) return null;
  final uri = bookmarkDocumentUrl(document);
  if (uri == null) {
    throw const FormatException('Use an HTTP or HTTPS document link.');
  }
  return uri;
}

MeetingBookmark addMeetingBookmark(
  String folder,
  double seconds, {
  String note = '',
  String? document,
}) {
  if (!seconds.isFinite || seconds < 0 || !(seconds * 1000).isFinite) {
    throw const FormatException('Invalid bookmark time.');
  }
  final id = List.generate(
    12,
    (_) => _bookmarkIds.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ).join();
  final bookmark = MeetingBookmark._(
    id,
    (seconds * 1000).round(),
    _cleanNote(note),
    _checkedDocument(document),
  );
  _add(folder, {
    'id': bookmark.id,
    'milliseconds': bookmark.milliseconds,
    'note': bookmark.note,
    if (bookmark.document != null) 'document': bookmark.document.toString(),
  });
  return bookmark;
}

void _add(String folder, Map<String, Object?> entry) => _change(folder, (entries) {
  if (entries.length >= _maxBookmarks) {
    throw StateError('This meeting has reached the bookmark limit.');
  }
  entries.add(entry);
});

int _bookmarkIndex(List<Object?> entries, String id) {
  final index = entries.indexWhere(
    (entry) => entry is Map && entry['id'] == id,
  );
  if (index == -1) throw StateError('That bookmark is no longer available.');
  return index;
}

void editMeetingBookmark(
  String folder,
  String id, {
  required String note,
  String? document,
}) {
  final text = _cleanNote(note);
  final uri = _checkedDocument(document);
  _change(folder, (entries) {
    final index = _bookmarkIndex(entries, id);
    final updated = Map<String, Object?>.from(entries[index] as Map);
    updated['note'] = text;
    if (uri == null) {
      updated.remove('document');
    } else {
      updated['document'] = uri.toString();
    }
    entries[index] = updated;
  });
}

/// Returns the bookmark as it was saved, for [restoreMeetingBookmark] (Undo).
Map<String, Object?> removeMeetingBookmark(String folder, String id) => _change(
  folder,
  (entries) => Map<String, Object?>.from(
    entries.removeAt(_bookmarkIndex(entries, id)) as Map,
  ),
);

/// Undo a removal: the same bookmark comes back, with its attachments and link.
void restoreMeetingBookmark(String folder, Map<String, Object?> removed) =>
    _add(folder, removed);
