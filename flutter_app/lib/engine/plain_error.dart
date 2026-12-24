// What a person reads when something goes wrong: what happened, why when that helps them, and what to
// do next. The error itself is for the log, and only its kind: its text can hold a path or spoken words.
import 'dart:async';
import 'dart:io';
import 'package:http/http.dart' show ClientException;

/// An error whose message was written for the person using the app: shown as it is.
class PlainError extends StateError {
  PlainError(super.message);
}

/// [what] happened, then the reason and its remedy, or [next] when there is no better advice. [what] goes
/// to the log too: no names of files or people in it.
String plainError(String what, Object error, {String next = 'Try again.'}) {
  final code = error is FileSystemException ? error.osError?.errorCode : null;
  Zone.current.print('$what ${error.runtimeType}${code == null ? '' : ' $code'}'); // debugPrint without Flutter
  if (error is PlainError) return error.message;
  final windows = Platform.isWindows;
  if (code != null && (windows ? const [39, 112] : const [28]).contains(code)) {
    return '$what There is no space left on this device. Free some space, then try again.';
  }
  if (code != null && (windows ? const [32, 33] : const [16, 26]).contains(code)) {
    return '$what Another program is using the file. Close it there, then try again.';
  }
  if (error is PathAccessException) {
    return '$what The app may not use that file or folder. Allow it in the system settings, then try again.';
  }
  if (error is SocketException || error is TlsException || error is ClientException || error is TimeoutException) {
    return '$what There is no connection right now. Check the internet, then try again.';
  }
  if (RegExp('storage quota|answered 507').hasMatch('$error')) {
    return '$what Your cloud storage is full. Free some space there, then try again.';
  }
  return '$what $next';
}
