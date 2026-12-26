// Signing in to OneDrive (Microsoft identity platform v2, the "common" endpoint: work/school and
// personal Microsoft accounts) for voice-library sync. A public client with PKCE, no secret:
// computers open the browser and receive the code on http://localhost; phones and the iPad use the
// browser (Android) or Apple's sign-in sheet with the app's own URL scheme (web_auth.dart). The refresh token is
// kept in the settings folder, readable by the user only; Microsoft rotates it on every refresh.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import '../engine/plain_error.dart';
import '../engine/voices.dart' show Places;
import 'microsoft_config.dart';
import 'web_auth.dart';

const _authority = 'https://login.microsoftonline.com/common/oauth2/v2.0';

class MicrosoftAuth {
  MicrosoftAuth._(this._scopes, this._needs, this._file, this._what);

  /// OneDrive for sync: the app's own folder and nothing else.
  static final instance = MicrosoftAuth._(
      'Files.ReadWrite.AppFolder offline_access User.Read openid profile email', 'files.readwrite.appfolder', 'onedrive.json', 'OneDrive');

  /// The Outlook calendar, to read only. Asked for on its own, when somebody turns it on: signing in to
  /// OneDrive never mentions a calendar, and turning one off leaves the other as it was.
  static final calendar = MicrosoftAuth._(
      'https://graph.microsoft.com/Calendars.Read offline_access User.Read openid profile email', 'calendars.read', 'outlook-calendar.json', 'Outlook');

  final String _scopes, _needs, _file, _what;

  String? _access;
  DateTime _expires = DateTime(0);
  String? email;

  static bool get available => microsoftClientId.isNotEmpty;
  File get _store => File(p.join(Places.configDir, _file));

  static String get _mobileRedirect =>
      Platform.isIOS ? 'msauth.com.alexkohanim.meetingRecorder://auth' : 'com.alexkohanim.meetingrecorder://auth';

  Future<bool> signedIn() async {
    final s = _saved();
    email = s?['email'] as String?;
    return s?['refresh_token'] != null;
  }

  Future<void> signIn() async {
    final rnd = Random.secure();
    String random(int n) => base64UrlEncode(List<int>.generate(n, (_) => rnd.nextInt(256))).replaceAll('=', '');
    final verifier = random(48), state = random(16);
    final challenge = base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
    Uri authorize(String redirect) => Uri.parse('$_authority/authorize').replace(queryParameters: {
          'client_id': microsoftClientId,
          'response_type': 'code',
          'redirect_uri': redirect,
          'scope': _scopes,
          'code_challenge': challenge,
          'code_challenge_method': 'S256',
          'prompt': 'select_account',
          'state': state,
        });
    String redirect;
    Map<String, String> answer;
    if (Platform.isAndroid || Platform.isIOS) {
      redirect = _mobileRedirect;
      final back = await webAuth(authorize(redirect).toString(), redirect.split(':').first);
      answer = Uri.parse(back).queryParameters;
    } else {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      redirect = 'http://localhost:${server.port}';
      try {
        if (!await launchUrl(authorize(redirect), mode: LaunchMode.externalApplication)) {
          throw StateError('Could not open the browser to sign in.');
        }
        answer = {};
        await for (final req in server.timeout(const Duration(minutes: 5))) {
          if (req.uri.queryParameters['state'] != state) {
            req.response.statusCode = 404;
            await req.response.close();
            continue;
          }
          answer = req.uri.queryParameters;
          req.response.headers.contentType = ContentType.html;
          req.response.write('<html><body style="font-family:sans-serif;margin:3em">'
              '<h2>${answer['code'] != null ? 'Signed in.' : 'Not signed in.'}</h2>'
              '<p>You can close this tab and go back to Meeting Recorder.</p></body></html>');
          await req.response.close();
          break;
        }
      } finally {
        await server.close(force: true);
      }
    }
    if (answer['state'] != state || answer['code'] == null) {
      final said = answer['error_description'] ?? answer['error'];
      if (blockedByWork(said)) throw PlainError(_blocked);
      throw StateError(said ?? 'Sign-in did not finish.');
    }
    await _token({
      'grant_type': 'authorization_code',
      'code': answer['code']!,
      'redirect_uri': redirect,
      'code_verifier': verifier,
    });
  }

  Future<void> signOut() async {
    _access = null;
    email = null;
    if (_store.existsSync()) _store.deleteSync();
  }

  /// A current access token; [refresh] forces a new one (OneDrive refused the old).
  Future<String> token({bool refresh = false}) async {
    if (!refresh && _access != null && DateTime.now().isBefore(_expires)) return _access!;
    final refreshToken = _saved()?['refresh_token'] as String?;
    if (refreshToken == null) throw StateError('Not signed in to $_what.');
    await _token({'grant_type': 'refresh_token', 'refresh_token': refreshToken, 'scope': _scopes});
    return _access!;
  }

  Future<void> _token(Map<String, String> form) async {
    final res = await http.post(Uri.parse('$_authority/token'), body: {'client_id': microsoftClientId, ...form});
    final j = jsonDecode(res.body) as Map;
    if (res.statusCode != 200) {
      if (j['error'] == 'invalid_grant' && form['grant_type'] == 'refresh_token') {
        await signOut();
        throw PlainError('$_what needs you to sign in again.');
      }
      if (blockedByWork('${j['error_description']}')) throw PlainError(_blocked);
      throw StateError('Microsoft sign-in failed: ${j['error_description'] ?? j['error'] ?? res.statusCode}');
    }
    if (!'${j['scope'] ?? ''}'.toLowerCase().contains(_needs)) {
      throw PlainError('$_what access was not allowed. Sign in again and accept the permission request.');
    }
    _access = j['access_token'] as String;
    _expires = DateTime.now().add(Duration(seconds: (j['expires_in'] as num).toInt() - 60));
    email = _emailOf(j['id_token'] as String?) ?? email ?? _saved()?['email'] as String?;
    _store.parent.createSync(recursive: true);
    _store.writeAsStringSync(jsonEncode({'refresh_token': j['refresh_token'] ?? _saved()?['refresh_token'], 'email': email}));
    if (!Platform.isWindows) await Process.run('chmod', ['600', _store.path]);
  }

  Map<String, dynamic>? _saved() {
    try {
      return jsonDecode(_store.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  String get _blocked => 'Your school or work does not let this app use $_what. '
      'Ask the people who manage your account to allow it${_what == 'Outlook' ? ', or add your calendar with a link' : ''}.';

  /// Microsoft's answers when only an administrator may allow an app.
  static bool blockedByWork(String? answer) =>
      answer != null && RegExp(r'AADSTS(?:65001|65005|90094|90093|90095|50105|700016|53003|530\d\d)\b|admin(?:istrator)?[ _](?:consent|approval)', caseSensitive: false).hasMatch(answer);

  static String? _emailOf(String? idToken) {
    if (idToken == null) return null;
    try {
      final c = jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(idToken.split('.')[1])))) as Map;
      return (c['email'] ?? c['preferred_username']) as String?;
    } catch (_) {
      return null;
    }
  }
}
