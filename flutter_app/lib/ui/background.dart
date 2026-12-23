import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';

import '../record/stay_running.dart';

/// A single operation owns its progress and expiry, even when jobs overlap.
class BackgroundWork {
  static const channel = MethodChannel('meeting_recorder/background');
  static final _active = <String, BackgroundWork>{};
  static int _next = 0;
  final String _id = '${++_next}';
  final _expired = Completer<void>();
  double _sent = -1;
  bool _accepted = false;
  Future<void>? get stop => _accepted ? _expired.future : null;

  static Future<String?> run(
    String title,
    String subtitle,
    Future<String?> Function(BackgroundWork work) job, {
    bool? useIOS,
  }) async {
    final work = BackgroundWork();
    final key = 'job:$title:$subtitle';
    if (Platform.isAndroid) await StayRunning.hold(key, title);
    var success = false;
    try {
      if (useIOS ?? Platform.isIOS) await work._begin(title, subtitle);
      final error = await job(work);
      success = error == null;
      return error;
    } catch (_) {
      return 'Processing stopped. Open the meeting and try again.';
    } finally {
      if (Platform.isAndroid) StayRunning.release(key);
      if (_active.remove(work._id) != null && work._accepted) {
        await channel
            .invokeMethod<void>('end', {'id': work._id, 'success': success})
            .catchError((_) {});
      }
    }
  }

  Future<void> _begin(String title, String subtitle) async {
    channel.setMethodCallHandler((call) async {
      if (call.method == 'expired') {
        final work = _active.remove(call.arguments);
        if (work != null) work._expired.complete();
      }
    });
    _active[_id] = this;
    try {
      _accepted =
          await channel.invokeMethod<String>('begin', {
            'id': _id,
            'title': title,
            'subtitle': subtitle,
          }) ==
          'ok';
    } catch (_) {
      // Background execution is optional. Continue in the foreground.
      _accepted = false;
    }
    if (!_accepted) _active.remove(_id);
  }

  void progress(double fraction, String stage) {
    if (!_accepted || !_active.containsKey(_id)) return;
    if ((fraction - _sent).abs() < 0.01 && fraction < 1) return;
    _sent = fraction;
    channel
        .invokeMethod<void>('progress', {
          'id': _id,
          'fraction': fraction,
          'stage': stage,
        })
        .catchError((_) {});
  }
}
