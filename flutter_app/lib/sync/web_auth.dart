// Phones and the iPad: open a sign-in page and wait for the redirect to the app's own URL scheme.
// Android opens the browser and gets the answer back in MainActivity (an intent filter for the
// scheme); the iPad and iPhone use Apple's sign-in sheet (AppDelegate.swift, WebAuth).
import 'package:flutter/services.dart';

const _ch = MethodChannel('meeting_recorder/web_auth');

/// The full redirect address (with ?code=...), or throws when the user backs out.
Future<String> webAuth(String url, String scheme) async {
  try {
    final back = await _ch.invokeMethod<String>('authenticate', {'url': url, 'scheme': scheme});
    if (back == null) throw StateError('Sign-in did not finish.');
    return back;
  } on PlatformException catch (e) {
    throw StateError(e.message ?? 'Sign-in was cancelled.');
  }
}
