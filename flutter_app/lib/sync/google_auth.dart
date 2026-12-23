// Signing in to Google Drive for voice-library sync. Computers (Linux, Windows, macOS): Google's
// installed-app flow, the browser opens, the user agrees, Google sends the code to a one-time
// listener on 127.0.0.1, and the app keeps a refresh token in the settings folder (readable by the
// user only). Phones and the iPad: Google's own sign-in (google_sign_in). Only the drive.file scope
// is asked for: the app sees nothing in Drive but the files it made.
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'package:crypto/crypto.dart';
import 'package:google_sign_in/google_sign_in.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:url_launcher/url_launcher.dart';
import '../engine/voices.dart' show Places;
import 'google_config.dart';
import 'google_drive.dart' show driveScope;

bool get _mobile => Platform.isAndroid || Platform.isIOS;

const noDriveAccess = 'Google Drive access was not allowed. Sign in again and, on Google\'s page, tick '
    '"See, edit, create, and delete only the specific Google Drive files that you use with this app".';

class GoogleAuth {
  GoogleAuth._();
  static final instance = GoogleAuth._();

  String? _access;
  String? _accessAccount;
  DateTime _expires = DateTime(0);
  String? email;
  Future<void>? _mobileInit;
  GoogleSignInAccount? _account;

  File get _store => File(p.join(Places.configDir, 'google-drive.json'));

  /// Configured in this build (the client IDs are set)?
  static bool get available => _mobile
      ? (Platform.isIOS ? googleIosClientId.isNotEmpty : googleWebClientId.isNotEmpty)
      : googleDesktopClientId.isNotEmpty && googleDesktopSecret.isNotEmpty;

  /// Signed in on this device (a token is kept, or the phone's Google sign-in remembers us)?
  Future<bool> signedIn() async {
    if (_mobile) {
      await _initMobile();
      _account ??= await GoogleSignIn.instance.attemptLightweightAuthentication();
      email = _account?.email;
      return _account != null;
    }
    final s = _saved();
    email = s?['email'] as String?;
    return s?['refresh_token'] != null;
  }

  Future<void> _initMobile() async {
    try {
      await (_mobileInit ??= GoogleSignIn.instance.initialize(
          clientId: Platform.isIOS ? googleIosClientId : null,
          serverClientId: Platform.isAndroid ? googleWebClientId : null));
    } catch (_) {
      _mobileInit = null;
      rethrow;
    }
  }

  /// Ask the user to sign in (opens the browser or the phone's account picker).
  Future<void> signIn() async {
    if (_mobile) {
      await _initMobile();
      _account = await GoogleSignIn.instance.authenticate(scopeHint: [driveScope]);
      email = _account!.email;
      final a = await _account!.authorizationClient.authorizeScopes([driveScope]);
      _accessAccount = _account!.email.toLowerCase();
      _access = a.accessToken;
      _expires = DateTime.now().add(const Duration(minutes: 50));
      return;
    }
    await _desktopSignIn();
  }

  Future<void> signOut() async {
    _access = null;
    _accessAccount = null;
    email = null;
    if (_mobile) {
      await _initMobile();
      await GoogleSignIn.instance.signOut();
      _account = null;
      return;
    }
    final refresh = _saved()?['refresh_token'];
    if (refresh != null) {
      try {
        await http.post(Uri.parse('https://oauth2.googleapis.com/revoke'), body: {'token': refresh});
      } catch (_) {}
    }
    if (_store.existsSync()) _store.deleteSync();
  }

  /// A current access token; [refresh] forces a new one (Drive refused the old).
  Future<String> token({bool refresh = false, String? approvedAccount}) async {
    // Another window can replace the desktop sign-in. Read the account and
    // refresh credential from one snapshot, including on cached-token hits.
    final saved = _mobile ? null : _saved();
    final owner = (_mobile ? _account?.email : saved?['email'] as String?)?.toLowerCase();
    if (approvedAccount != null && owner != approvedAccount) {
      throw const FormatException('Google accounts changed. Start meeting sync again.');
    }
    if (!refresh && _access != null && _accessAccount == owner && DateTime.now().isBefore(_expires)) return _access!;
    if (_mobile) {
      await _initMobile();
      _account ??= await GoogleSignIn.instance.attemptLightweightAuthentication();
      if (_account == null) throw StateError('Not signed in to Google Drive.');
      if (refresh && _access != null) {
        await GoogleSignIn.instance.authorizationClient.clearAuthorizationToken(accessToken: _access!);
      }
      final account = _account!;
      if (approvedAccount != null && account.email.toLowerCase() != approvedAccount) {
        throw const FormatException('Google accounts changed. Start meeting sync again.');
      }
      final a = await account.authorizationClient.authorizationForScopes([driveScope]);
      if (a == null) throw StateError('Google Drive needs you to sign in again.');
      _accessAccount = account.email.toLowerCase();
      _access = a.accessToken;
      _expires = DateTime.now().add(const Duration(minutes: 50));
      return _access!;
    }
    final refreshToken = saved?['refresh_token'] as String?;
    if (refreshToken == null) throw StateError('Not signed in to Google Drive.');
    final res = await http.post(Uri.parse('https://oauth2.googleapis.com/token'), body: {
      'client_id': googleDesktopClientId,
      'client_secret': googleDesktopSecret,
      'refresh_token': refreshToken,
      'grant_type': 'refresh_token',
    });
    final j = jsonDecode(res.body) as Map;
    if (res.statusCode != 200) {
      if (j['error'] == 'invalid_grant') {
        if (_saved()?['refresh_token'] == refreshToken) _store.deleteSync();
        throw StateError('Google Drive needs you to sign in again.');
      }
      throw StateError('Google sign-in failed: ${j['error_description'] ?? j['error'] ?? res.statusCode}');
    }
    _accessAccount = owner;
    _access = j['access_token'] as String;
    _expires = DateTime.now().add(Duration(seconds: (j['expires_in'] as num).toInt() - 60));
    return _access!;
  }

  Map<String, dynamic>? _saved() {
    try {
      return jsonDecode(_store.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  /// Google's installed-app flow with PKCE and a loopback listener.
  Future<void> _desktopSignIn() async {
    final rnd = Random.secure();
    final verifier = base64UrlEncode(List<int>.generate(48, (_) => rnd.nextInt(256))).replaceAll('=', '');
    final challenge = base64UrlEncode(sha256.convert(ascii.encode(verifier)).bytes).replaceAll('=', '');
    final stateTag = base64UrlEncode(List<int>.generate(16, (_) => rnd.nextInt(256))).replaceAll('=', '');
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final redirect = 'http://127.0.0.1:${server.port}';
    try {
      final auth = Uri.https('accounts.google.com', '/o/oauth2/v2/auth', {
        'client_id': googleDesktopClientId,
        'redirect_uri': redirect,
        'response_type': 'code',
        'scope': '$driveScope openid email',
        'code_challenge': challenge,
        'code_challenge_method': 'S256',
        'access_type': 'offline',
        'prompt': 'consent',
        'state': stateTag,
      });
      if (!await launchUrl(auth, mode: LaunchMode.externalApplication)) {
        throw StateError('Could not open the browser to sign in.');
      }
      String? code, error;
      await for (final req in server.timeout(const Duration(minutes: 5))) {
        final q = req.uri.queryParameters;
        if (q['state'] != stateTag) {
          req.response.statusCode = 404;
          await req.response.close();
          continue;
        }
        code = q['code'];
        error = q['error'];
        req.response.headers.contentType = ContentType.html;
        req.response.write('<html><body style="font-family:sans-serif;margin:3em">'
            '<h2>${code != null ? 'Signed in.' : 'Not signed in.'}</h2>'
            '<p>You can close this tab and go back to Meeting Recorder.</p></body></html>');
        await req.response.close();
        break;
      }
      if (code == null) throw StateError(error == null ? 'Sign-in did not finish.' : 'Sign-in was cancelled ($error).');
      final res = await http.post(Uri.parse('https://oauth2.googleapis.com/token'), body: {
        'client_id': googleDesktopClientId,
        'client_secret': googleDesktopSecret,
        'code': code,
        'code_verifier': verifier,
        'grant_type': 'authorization_code',
        'redirect_uri': redirect,
      });
      final j = jsonDecode(res.body) as Map;
      if (res.statusCode != 200 || j['refresh_token'] == null) {
        throw StateError('Google sign-in failed: ${j['error_description'] ?? j['error'] ?? res.statusCode}');
      }
      if (!'${j['scope'] ?? ''}'.split(' ').contains(driveScope)) {
        // Google's consent page has a box per permission; signing in with the Drive one unticked
        // succeeds, then every Drive request is refused (403).
        try {
          await http.post(Uri.parse('https://oauth2.googleapis.com/revoke'), body: {'token': j['refresh_token'] as String});
        } catch (_) {}
        throw StateError(noDriveAccess);
      }
      email = _emailOf(j['id_token'] as String?);
      _accessAccount = email?.toLowerCase();
      _access = j['access_token'] as String;
      _expires = DateTime.now().add(Duration(seconds: (j['expires_in'] as num).toInt() - 60));
      _store.parent.createSync(recursive: true);
      _store.writeAsStringSync(jsonEncode({'refresh_token': j['refresh_token'], 'email': email}));
      if (!Platform.isWindows) await Process.run('chmod', ['600', _store.path]);
    } finally {
      await server.close(force: true);
    }
  }

  static String? _emailOf(String? idToken) {
    if (idToken == null) return null;
    try {
      final part = idToken.split('.')[1];
      return (jsonDecode(utf8.decode(base64Url.decode(base64Url.normalize(part)))) as Map)['email'] as String?;
    } catch (_) {
      return null;
    }
  }
}
