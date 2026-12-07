import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import 'package:http/http.dart' as http;

import '../engine/meeting_sync.dart';
import 'google_drive.dart' show DriveException;

const _host = 'www.googleapis.com';
const _folderName = 'Meeting Recorder Meetings';
const _folderType = 'application/vnd.google-apps.folder';
const _namespace = 'meeting-recorder-meetings-v1';
const _timeout = Duration(minutes: 2);
const _chunkSize = 4 * 1024 * 1024; // Drive's 256 KiB boundary, except the last chunk.
final _key = RegExp(r'^(blob|revision)-[0-9a-f]{64}$');

/// Google Drive's file-scoped OAuth grant is identical to voice sync. Meetings have a
/// different app-owned folder and an immutable object namespace.
class GoogleMeetingCloud implements MeetingCloud {
  GoogleMeetingCloud(this._token, {http.Client? client}) : _http = client ?? http.Client();

  final Future<String> Function({bool refresh}) _token;
  final http.Client _http;
  final _ids = <String, String>{};
  String? _folder;

  Uri _uri(String path, [Map<String, String>? query]) => Uri.https(_host, path, query);

  Future<http.StreamedResponse> _send(http.BaseRequest Function() request) async {
    for (var attempt = 0; ; attempt++) {
      final req = request()
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer ${await _token(refresh: attempt == 1)}';
      final res = await _http.send(req).timeout(_timeout);
      if (res.statusCode >= 200 && res.statusCode < 300) return res;
      await res.stream.drain<void>().timeout(_timeout);
      if (res.statusCode == 401 && attempt == 0) continue;
      throw DriveException(
        'Google Drive could not complete meeting sync (HTTP ${res.statusCode}).',
        res.statusCode,
      );
    }
  }

  Future<Map<String, dynamic>> _json(String method, Uri uri, [Map<String, Object>? body]) async {
    final res = await _send(() => http.Request(method, uri)
      ..headers['Content-Type'] = 'application/json'
      ..body = body == null ? '' : jsonEncode(body));
    return jsonDecode(await res.stream.bytesToString().timeout(_timeout)) as Map<String, dynamic>;
  }

  Stream<Map<String, dynamic>> _files(String query, String fields) async* {
    String? next;
    do {
      final data = await _json('GET', _uri('/drive/v3/files', {
        'q': query,
        'fields': 'nextPageToken,files($fields)',
        'pageSize': '1000',
        'spaces': 'drive',
        'pageToken': ?next,
      }));
      yield* Stream.fromIterable((data['files'] as List).cast<Map<String, dynamic>>());
      next = data['nextPageToken'] as String?;
    } while (next != null);
  }

  @override
  Future<Set<String>> list() async {
    final folders = await _files(
      "mimeType = '$_folderType' and trashed = false and appProperties has { key='namespace' and value='$_namespace' }",
      'id',
    ).map((file) => file['id'] as String).toList();
    if (folders.isEmpty) {
      final made = await _json('POST', _uri('/drive/v3/files', {'fields': 'id'}), {
        'name': _folderName,
        'mimeType': _folderType,
        'appProperties': {'namespace': _namespace},
      });
      folders.add(made['id'] as String);
    }
    folders.sort();
    _folder = folders.first;
    _ids.clear();
    // Two newly signed-in devices may create folders simultaneously. Read both so neither
    // device loses its first upload. Use the same chosen folder for subsequent writes.
    for (final folder in folders) {
      await for (final file in _files("'$folder' in parents and trashed = false", 'id,appProperties')) {
        final key = (file['appProperties'] as Map?)?['meetingObject'];
        if (key is String && _key.hasMatch(key)) _ids.putIfAbsent(key, () => file['id'] as String);
      }
    }
    return _ids.keys.toSet();
  }

  @override
  Future<void> download(String key, File destination, {required int maxBytes}) async {
    final id = _ids[key];
    if (id == null) throw const FormatException('A meeting file is missing from Google Drive.');
    final res = await _send(() => http.Request('GET', _uri('/drive/v3/files/$id', {'alt': 'media'})));
    var bytes = 0;
    final sink = destination.openWrite();
    try {
      await sink.addStream(res.stream.timeout(_timeout).map((chunk) {
        bytes += chunk.length;
        if (bytes > maxBytes) throw const FormatException('A meeting download exceeded its expected size.');
        return chunk;
      }));
    } finally {
      await sink.close();
    }
  }

  @override
  Future<void> upload(String key, File source) async {
    if (!_key.hasMatch(key)) throw const FormatException('Invalid meeting object key.');
    if (_ids.containsKey(key)) return;
    if (_folder == null) throw StateError('Load the Google Drive meeting folder before uploading.');
    final bytes = await source.length();
    // Use a resumable session for large recordings and stream the file in the PUT.
    // A later sync lists content-addressed objects first before retrying a failed transfer.
    final session = await _send(() => http.Request(
        'POST', _uri('/upload/drive/v3/files', {'uploadType': 'resumable', 'fields': 'id'}))
      ..headers['Content-Type'] = 'application/json'
      ..headers['X-Upload-Content-Type'] = 'application/octet-stream'
      ..headers['X-Upload-Content-Length'] = '$bytes'
      ..body = jsonEncode({
        'name': key,
        'parents': [_folder],
        'appProperties': {'meetingObject': key},
      }));
    final uri = Uri.tryParse(session.headers['location'] ?? '');
    await session.stream.drain<void>().timeout(_timeout);
    if (uri == null || uri.scheme != 'https' || uri.host != _host || uri.port != 443 ||
        uri.userInfo.isNotEmpty || uri.path != '/upload/drive/v3/files') {
      throw const FormatException('Google Drive returned an invalid meeting upload location.');
    }

    var offset = 0;
    while (true) {
      final end = min(offset + _chunkSize, bytes);
      final uploaded = await _putChunk(uri, source, offset, end, bytes);
      if (uploaded.statusCode == 308) {
        final range = RegExp(r'^bytes=0-([0-9]+)$').firstMatch(uploaded.headers['range'] ?? '');
        await uploaded.stream.drain<void>().timeout(_timeout);
        final accepted = range == null ? offset : int.parse(range[1]!) + 1;
        if (accepted <= offset || accepted > end || accepted >= bytes) {
          throw const FormatException('Google Drive did not confirm an upload chunk. Try Sync now.');
        }
        offset = accepted;
        continue;
      }
      if (uploaded.statusCode < 200 || uploaded.statusCode >= 300) {
        await uploaded.stream.drain<void>().timeout(_timeout);
        throw DriveException(
          'Google Drive could not save a meeting file (HTTP ${uploaded.statusCode}).',
          uploaded.statusCode,
        );
      }
      if (end != bytes) {
        await uploaded.stream.drain<void>().timeout(_timeout);
        throw const FormatException('Google Drive ended a meeting upload before the final chunk.');
      }
      final file = jsonDecode(await uploaded.stream.bytesToString().timeout(_timeout)) as Map;
      _ids[key] = file['id'] as String;
      return;
    }
  }

  Future<http.StreamedResponse> _putChunk(Uri uri, File source, int start, int end, int total) async {
    // The scoped resumable URI accepts chunks with no OAuth header.
    final req = http.StreamedRequest('PUT', uri)
      ..followRedirects = false
      ..contentLength = end - start
      ..headers['Content-Type'] = 'application/octet-stream';
    if (total > 0) req.headers['Content-Range'] = 'bytes $start-${end - 1}/$total';
    final send = _http.send(req).timeout(_timeout);
    // Both request bytes and response have deadlines. A later pass lists completed objects
    // first, so retrying after a lost final response cannot publish a partial meeting.
    unawaited(send.then<void>((_) {}, onError: (Object _, StackTrace _) {}));
    try {
      await req.sink.addStream(source.openRead(start, end)).timeout(_timeout);
    } finally {
      unawaited(req.sink.close());
    }
    return send;
  }

  void close() => _http.close();
}
