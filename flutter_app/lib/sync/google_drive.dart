// Google Drive as a CloudFolder (cloud_sync.dart), through the Drive REST API (v3) with the
// drive.file scope: the app sees only the files it created, in a "Meeting Recorder" folder in the
// user's Drive. Files sit flat in that folder; each carries its library path in appProperties.path
// (the name repeats it, so the folder is readable). Deleting moves a file to Drive's trash.
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../engine/cloud_sync.dart';

const driveScope = 'https://www.googleapis.com/auth/drive.file';
const _api = 'https://www.googleapis.com/drive/v3';
const _upload = 'https://www.googleapis.com/upload/drive/v3';
const folderName = 'Meeting Recorder';
const _folderType = 'application/vnd.google-apps.folder';

class DriveException implements Exception {
  DriveException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class GoogleDriveFolder implements CloudFolder {
  /// [token] gives a current access token; [refresh] true asks for a new one (the old was refused).
  GoogleDriveFolder(this._token, {http.Client? client}) : _http = client ?? http.Client();
  final Future<String> Function({bool refresh}) _token;
  final http.Client _http;
  String? _folder;
  final _ids = <String, String>{}; // path -> file id

  Future<http.Response> _send(String method, Uri uri, {Map<String, String>? headers, Object? body}) async {
    for (var attempt = 0;; attempt++) {
      final req = http.Request(method, uri)
        ..headers['Authorization'] = 'Bearer ${await _token(refresh: attempt > 0)}'
        ..headers.addAll(headers ?? {});
      if (body is String) req.body = body;
      if (body is List<int>) req.bodyBytes = body;
      final res = await http.Response.fromStream(await _http.send(req));
      if (res.statusCode == 401 && attempt == 0) continue; // an expired token: once more with a new one
      if (res.statusCode >= 400) {
        String why = res.reasonPhrase ?? '';
        try {
          why = ((jsonDecode(res.body) as Map)['error'] as Map)['message'] as String? ?? why;
        } catch (_) {}
        throw DriveException('Google Drive answered ${res.statusCode}: $why', res.statusCode);
      }
      return res;
    }
  }

  /// The app's folder, found or made.
  Future<String> folder() async {
    if (_folder != null) return _folder!;
    final q = "name = '$folderName' and mimeType = '$_folderType' and trashed = false and 'root' in parents";
    final found = jsonDecode((await _send('GET', Uri.parse('$_api/files').replace(queryParameters: {
      'q': q,
      'fields': 'files(id)',
      'spaces': 'drive',
    })))
        .body) as Map;
    final files = found['files'] as List;
    if (files.isNotEmpty) return _folder = (files.first as Map)['id'] as String;
    final made = jsonDecode((await _send('POST', Uri.parse('$_api/files?fields=id'),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode({'name': folderName, 'mimeType': _folderType})))
        .body) as Map;
    return _folder = made['id'] as String;
  }

  @override
  Future<List<RemoteFile>> list() async {
    final parent = await folder();
    final out = <RemoteFile>[];
    _ids.clear();
    String? page;
    do {
      final res = jsonDecode((await _send('GET', Uri.parse('$_api/files').replace(queryParameters: {
        'q': "'$parent' in parents and trashed = false",
        'fields': 'nextPageToken, files(id, md5Checksum, appProperties)',
        'pageSize': '1000',
        'spaces': 'drive',
        'pageToken': ?page,
      })))
          .body) as Map;
      for (final f in (res['files'] as List).cast<Map>()) {
        final path = (f['appProperties'] as Map?)?['path'] as String?;
        if (path == null) continue; // something else the user put in the folder
        _ids[path] = f['id'] as String;
        out.add(RemoteFile(path, '${f['md5Checksum'] ?? f['id']}'));
      }
      page = res['nextPageToken'] as String?;
    } while (page != null);
    return out;
  }

  Future<String> _id(String path) async {
    if (!_ids.containsKey(path)) await list();
    final id = _ids[path];
    if (id == null) throw DriveException('$path is not in Google Drive any more');
    return id;
  }

  @override
  Future<List<int>> read(String path) async =>
      (await _send('GET', Uri.parse('$_api/files/${await _id(path)}?alt=media'))).bodyBytes;

  @override
  Future<RemoteFile> write(String path, List<int> bytes) async {
    if (_ids.isEmpty) await list();
    final existing = _ids[path];
    http.Response res;
    if (existing != null) {
      res = await _send('PATCH', Uri.parse('$_upload/files/$existing?uploadType=media&fields=id,md5Checksum'),
          headers: {'Content-Type': 'application/json'}, body: bytes);
    } else {
      const boundary = 'meeting-recorder-boundary';
      final meta = jsonEncode({
        'name': path,
        'parents': [await folder()],
        'appProperties': {'path': path},
      });
      final body = <int>[
        ...utf8.encode('--$boundary\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n$meta\r\n'
            '--$boundary\r\nContent-Type: application/json\r\n\r\n'),
        ...bytes,
        ...utf8.encode('\r\n--$boundary--\r\n'),
      ];
      res = await _send('POST', Uri.parse('$_upload/files?uploadType=multipart&fields=id,md5Checksum'),
          headers: {'Content-Type': 'multipart/related; boundary=$boundary'}, body: body);
    }
    final f = jsonDecode(res.body) as Map;
    _ids[path] = f['id'] as String;
    return RemoteFile(path, '${f['md5Checksum'] ?? f['id']}');
  }

  @override
  Future<void> delete(String path) async {
    final id = _ids[path] ?? (await list().then((_) => _ids[path]));
    if (id == null) return; // already gone
    await _send('PATCH', Uri.parse('$_api/files/$id'),
        headers: {'Content-Type': 'application/json'}, body: jsonEncode({'trashed': true}));
    _ids.remove(path);
  }
}
