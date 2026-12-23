import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show ChangeNotifier;

import '../engine/meeting_sync.dart';
import '../ui/settings.dart';
import 'google_auth.dart';
import 'google_drive.dart' show DriveException;
import 'google_meetings.dart';

/// Google authentication is shared with voice sync. Consent to send meeting content is
/// separate and belongs to the selected Google account on this device.
class MeetingSyncController extends ChangeNotifier {
  MeetingSyncController(this._notes, this._settings, this._blocked, this._protectReplacement, this._refresh, {this.hold});

  /// True while a recording runs: sync waits, so the device's memory and processor go to the meeting.
  final bool Function()? hold;

  final String _notes;
  final Settings _settings;
  final MeetingBlocked _blocked;
  final MeetingBlocked _protectReplacement;
  final Future<void> Function() _refresh;
  static const _setting = 'meeting_sync_google_account';
  Timer? _periodic;
  Timer? _soon;
  bool _disposed = false;
  bool busy = false;
  String? error;
  MeetingSyncResult? last;

  bool get enabled => _settings.get<String>(_setting) != null;
  String? get account => _settings.get<String>(_setting);
  String? get signedInAccount => GoogleAuth.instance.email;

  @override
  void dispose() {
    _disposed = true;
    _periodic?.cancel();
    _soon?.cancel();
    super.dispose();
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  Future<void> start() async {
    try {
      await recoverMeetingSync(_notes);
      if (!_disposed) await _refresh();
    } on FileSystemException {
      error = 'Could not restore a local meeting. Close other Recorder windows and try Sync now.';
      _notify();
    }
    if (_disposed || !GoogleAuth.available) return;
    _periodic = Timer.periodic(const Duration(minutes: 10), (_) => syncNow());
    await syncNow();
  }

  Future<void> signIn() async {
    if (busy || _disposed) return;
    busy = true;
    error = null;
    _notify();
    try {
      if (!await GoogleAuth.instance.signedIn()) await GoogleAuth.instance.signIn();
    } catch (e) {
      error = _message(e);
    } finally {
      busy = false;
      _notify();
    }
  }

  Future<void> enable() async {
    if (busy || _disposed) return;
    final value = signedInAccount;
    if (value == null || value.isEmpty) return;
    _settings.set(_setting, value.toLowerCase());
    last = null;
    _notify();
    await syncNow();
  }

  void disable() {
    if (busy || _disposed) return;
    _settings.set(_setting, null);
    _soon?.cancel();
    error = null;
    last = null;
    _notify();
  }

  void soon() {
    if (!enabled || _disposed) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 8), () => syncNow());
  }

  Future<void> syncNow() async {
    final approved = account;
    if (approved == null || busy || _disposed || (hold?.call() ?? false)) return;
    busy = true;
    error = null;
    _notify();
    GoogleMeetingCloud? cloud;
    try {
      final auth = GoogleAuth.instance;
      if (!await auth.signedIn() || auth.email?.toLowerCase() != approved) {
        throw const FormatException('Sign into the Google account selected for meeting sync.');
      }
      cloud = GoogleMeetingCloud(({bool refresh = false}) async {
        if (_disposed || auth.email?.toLowerCase() != approved) {
          throw const FormatException('Google accounts changed. Start meeting sync again.');
        }
        final token = await auth.token(refresh: refresh);
        if (_disposed || auth.email?.toLowerCase() != approved) {
          throw const FormatException('Google accounts changed. Start meeting sync again.');
        }
        return token;
      });
      last = await syncMeetings(_notes, cloud, blocked: _blocked, protectReplacement: _protectReplacement);
    } catch (e) {
      error = _message(e);
    } finally {
      cloud?.close();
      busy = false;
      if (!_disposed) await _refresh();
      _notify();
    }
  }

  String _message(Object error) {
    if (error is FormatException) return error.message;
    if (error is DriveException) return error.message;
    if (error is TimeoutException) return 'The transfer timed out. Keep Meeting Recorder open and try Sync now.';
    if (error is FileSystemException) return 'A local meeting file is unavailable. Free space or close other Recorder windows, then retry.';
    return 'Meeting sync could not finish. Check the connection and Google Drive access, then retry.';
  }
}
