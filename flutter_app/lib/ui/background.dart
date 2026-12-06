// The iPad's continued-processing task (ios/Runner/BackgroundWork.swift): a transcription keeps
// running when you switch apps, with its progress shown by iPadOS. On Android the same calls hold
// the foreground service (StayRunning), so work goes on with the screen off. Elsewhere nothing.
import 'dart:async';
import 'dart:io';
import 'package:flutter/services.dart';
import '../record/stay_running.dart';

class BackgroundWork {
  static const _ch = MethodChannel('meeting_recorder/background');
  static Completer<void>? _expired;
  static double _sent = -1;

  /// Start one; returns a completer that completes if iPadOS stops it early, or null when there is no
  /// background task (not an iPad, iPadOS before 26, or iPadOS refused: then keep the app open).
  static Future<Completer<void>?> begin(String title, String subtitle) async {
    if (Platform.isAndroid) await StayRunning.hold('job:$title:$subtitle', title);
    if (!Platform.isIOS) return null;
    _ch.setMethodCallHandler((call) async {
      if (call.method == 'expired' && !(_expired?.isCompleted ?? true)) _expired!.complete();
    });
    try {
      final r = await _ch.invokeMethod<String>('begin', {'title': title, 'subtitle': subtitle});
      if (r != 'ok') return null;
    } catch (_) {
      return null;
    }
    _sent = -1;
    _expired = Completer<void>();
    return _expired;
  }

  static void progress(double fraction, String stage) {
    if (!Platform.isIOS || _expired == null) return;
    if ((fraction - _sent).abs() < 0.01 && fraction < 1) return; // every 1 % is plenty
    _sent = fraction;
    _ch.invokeMethod('progress', {'fraction': fraction, 'stage': stage}).catchError((_) => null);
  }

  static void end(bool success, [String title = '', String subtitle = '']) {
    if (Platform.isAndroid) StayRunning.release('job:$title:$subtitle');
    if (!Platform.isIOS || _expired == null) return;
    _expired = null;
    _ch.invokeMethod('end', {'success': success}).catchError((_) => null);
  }
}
