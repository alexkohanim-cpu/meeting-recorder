// OneDrive as a CloudFolder (cloud_sync.dart), through Microsoft Graph with the
// Files.ReadWrite.AppFolder permission: the app sees only its own folder, Apps/Local Meeting Recorder
// in the user's OneDrive (personal or work/school). Paths map directly: voices/<person>/<file>.json.
// Deleting moves a file to OneDrive's recycle bin.
import 'dart:convert';
import 'package:http/http.dart' as http;
import '../engine/cloud_sync.dart';

const _root = 'https://graph.microsoft.com/v1.0/me/drive/special/approot';

class OneDriveException implements Exception {
  OneDriveException(this.message, [this.status]);
  final String message;
  final int? status;
  @override
  String toString() => message;
}

class OneDriveFolder implements CloudFolder {
  OneDriveFolder(this._token, {http.Client? client}) : _http = client ?? http.Client();
  final Future<String> Function({bool refresh}) _token;
  final http.Client _http;

  static String _enc(String path) => path.split('/').map(Uri.encodeComponent).join('/');

  Future<http.Response> _send(String method, String url, {List<int>? body, Map<String, String>? headers}) async {
    for (var attempt = 0;; attempt++) {
      final req = http.Request(method, Uri.parse(url))
        ..headers['Authorization'] = 'Bearer ${await _token(refresh: attempt > 0)}'
        ..headers.addAll(headers ?? {});
      if (body != null) req.bodyBytes = body;
      final res = await http.Response.fromStream(await _http.send(req));
      if (res.statusCode == 401 && attempt == 0) continue;
      if (res.statusCode == 429 || res.statusCode == 503) {
        if (attempt < 4) {
          final wait = int.tryParse(res.headers['retry-after'] ?? '') ?? (2 << attempt);
          await Future<void>.delayed(Duration(seconds: wait.clamp(1, 30)));
          continue;
        }
      }
      return res;
    }
  }

  Never _fail(http.Response res) {
    var why = res.reasonPhrase ?? '';
    try {
      why = ((jsonDecode(res.body) as Map)['error'] as Map)['message'] as String? ?? why;
    } catch (_) {}
    throw OneDriveException('OneDrive answered ${res.statusCode}: $why', res.statusCode);
  }

  /// The children of [folder] (below the app folder), following paging. Empty when it does not exist.
  Future<List<Map<String, dynamic>>> _children(String folder) async {
    final out = <Map<String, dynamic>>[];
    String? url = '$_root:/${_enc(folder)}:/children?\$select=name,folder,file,cTag&\$top=200';
    while (url != null) {
      final res = await _send('GET', url);
      if (res.statusCode == 404) return out;
      if (res.statusCode >= 400) _fail(res);
      final j = jsonDecode(res.body) as Map<String, dynamic>;
      out.addAll((j['value'] as List).cast<Map<String, dynamic>>());
      url = j['@odata.nextLink'] as String?;
    }
    return out;
  }

  @override
  Future<List<RemoteFile>> list() async {
    final out = <RemoteFile>[];
    for (final item in await _children('voices')) {
      final name = item['name'] as String;
      if (item['folder'] != null) {
        for (final f in await _children('voices/$name')) {
          if (f['file'] != null) out.add(RemoteFile('voices/$name/${f['name']}', '${f['cTag']}'));
        }
      } else if (item['file'] != null) {
        out.add(RemoteFile('voices/$name', '${item['cTag']}'));
      }
    }
    return out;
  }

  @override
  Future<List<int>> read(String path) async {
    final res = await _send('GET', '$_root:/${_enc(path)}:/content');
    if (res.statusCode >= 400) _fail(res);
    return res.bodyBytes;
  }

  @override
  Future<RemoteFile> write(String path, List<int> bytes) async {
    final res = await _send('PUT', '$_root:/${_enc(path)}:/content',
        body: bytes, headers: {'Content-Type': 'application/octet-stream'});
    if (res.statusCode >= 400) _fail(res);
    final j = jsonDecode(res.body) as Map;
    return RemoteFile(path, '${j['cTag']}');
  }

  @override
  Future<void> delete(String path) async {
    final res = await _send('DELETE', '$_root:/${_enc(path)}');
    if (res.statusCode >= 400 && res.statusCode != 404) _fail(res);
  }
}
