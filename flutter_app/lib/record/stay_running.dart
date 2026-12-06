// Android freezes an app soon after the screen locks: a recording stops hearing, a model download
// loses its connection, a transcription halts. A foreground service (WorkService.kt, with a
// notification) keeps the app running and the processor awake while anything here holds it:
// recording ("microphone" type), downloads and transcription ("dataSync" type). Elsewhere it does
// nothing (the iPad has its own background task, desktops keep running).
import 'dart:io';
import 'package:flutter/services.dart';

class StayRunning {
  static const _ch = MethodChannel('meeting_recorder/keep_alive');
  static final _held = <String, (String, bool)>{}; // key -> (what the notification says, uses the mic)

  /// The notification's "Stop and transcribe" button (Android, while recording).
  static void Function()? onStop;
  static bool _listening = false;

  /// Keep the app running for [key] (one per piece of work), showing [text] in the notification.
  static Future<void> hold(String key, String text, {bool mic = false}) async {
    if (!Platform.isAndroid) return;
    _held[key] = (text, mic);
    await _send();
  }

  static Future<void> release(String key) async {
    if (!Platform.isAndroid || _held.remove(key) == null) return;
    await _send();
  }

  static Future<void> _send() async {
    if (!_listening) {
      _listening = true;
      _ch.setMethodCallHandler((call) async {
        if (call.method == 'stopRecording') onStop?.call();
      });
    }
    try {
      if (_held.isEmpty) {
        await _ch.invokeMethod<void>('stop');
      } else {
        await _ch.invokeMethod<void>('start', {
          'text': _held.values.map((h) => h.$1).join(' · '),
          'mic': _held.values.any((h) => h.$2),
          'work': _held.values.any((h) => !h.$2),
        });
      }
    } catch (_) {} // the work still runs while the app is in front
  }
}
