import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart' show ChangeNotifier;

import '../engine/meeting_sync.dart';
import '../engine/plain_error.dart';
import '../ui/settings.dart';
import 'google_auth.dart';
import 'meeting_activity.dart';
import 'google_meetings.dart';

/// Google authentication is shared with voice sync. Consent to send meeting content is
/// separate and belongs to the selected Google account on this device.
class MeetingSyncController extends ChangeNotifier {
  MeetingSyncController(
    this._notes,
    this._settings,
    this._blocked,
    this._protectReplacement,
    this._refresh, {
    this.connect,
    this.hold,
  });
  /// True while a recording runs: sync waits, so the device's memory and processor go to the meeting.
  final bool Function()? hold;
  final Future<MeetingCloud> Function(String)? connect;
  static const _history = 'meeting_sync_activity';
  late MeetingActivity activity = MeetingActivity.fromJson(_settings.get<Object>(_history));
  DateTime? checkedAt;
  bool _queued = false;
  bool get pending => _queued || (_soon?.isActive ?? false);
  bool get current => enabled && !busy && !pending && !waiting && !needsAttention && checkedAt != null;
  /// What other devices changed is here: sync is off, or it got through since the app started.
  bool get caughtUp => !enabled || !busy && checkedAt != null;
  bool get waiting => (last?.deferred ?? 0) + (last?.attachmentsPending ?? 0) > 0;
  int conflicts = 0;
  bool get needsAttention => error != null || conflicts > 0 || (last?.attachmentsUnverified ?? 0) > 0;

  void updateConflicts(int count) {
    if (count == conflicts) return;
    conflicts = count;
    _notify();
  }

  String get status {
    if (busy) return 'Syncing…';
    if (!enabled) return 'Sync meetings';
    if (error != null || (last?.attachmentsUnverified ?? 0) > 0) return 'Check sync';
    if (conflicts > 0) return 'Review copies';
    if (pending) return 'Sync queued';
    if (waiting) return 'Sync pending';
    return checkedAt == null ? 'Sync meetings' : 'Up to date';
  }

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
  MeetingSyncResult? progress;

  bool get enabled => account != null;
  String? get account => (connect != null || GoogleAuth.available) ? _settings.get<String>(_setting) : null;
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
    if (_disposed || (connect == null && !GoogleAuth.available)) return;
    _periodic = Timer.periodic(const Duration(minutes: 10), (_) {
      if (!busy && !pending) syncNow();
    });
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
      error = '$e'.contains(noDriveAccess)
          ? noDriveAccess
          : plainError('You are not signed in to Google Drive.', e, next: 'Try again, and allow what the sign-in page asks for.');
    } finally {
      busy = false;
      if (enabled && error == null) {
        _queued = false;
        soon();
      }
      _notify();
    }
  }

  Future<void> enable() async {
    if (busy || enabled || _disposed) return;
    final value = signedInAccount;
    if (value == null || value.isEmpty) return;
    _settings.set(_setting, value.toLowerCase());
    _settings.set(_history, null);
    activity = MeetingActivity.fromJson(null);
    last = null;
    checkedAt = null;
    _queued = false;
    _notify();
    await syncNow();
  }

  void disable() {
    if (busy || _disposed) return;
    _settings.set(_setting, null);
    _soon?.cancel();
    error = null;
    _settings.set(_history, null);
    activity = MeetingActivity.fromJson(null);
    last = null;
    checkedAt = null;
    _queued = false;
    _notify();
  }

  void soon() {
    if (!enabled || _disposed) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 5), syncNow);
    _notify();
  }

  // The account is checked again around token renewal, even for automatic runs.
  static Future<MeetingCloud> _googleCloud(String approved, bool Function() disposed) async {
    final auth = GoogleAuth.instance;
    if (!await auth.signedIn() || auth.email?.toLowerCase() != approved) {
      throw const FormatException('Sign into the Google account selected for meeting sync.');
    }
    return GoogleMeetingCloud(({bool refresh = false}) async {
      void checkAccount() {
        if (disposed() || auth.email?.toLowerCase() != approved) {
          throw const FormatException('Google accounts changed. Start meeting sync again.');
        }
      }

      checkAccount();
      final token = await auth.token(refresh: refresh, approvedAccount: approved);
      checkAccount();
      return token;
    });
  }

  Future<void> syncNow() async {
    final approved = account;
    if (approved == null || _disposed || (hold?.call() ?? false)) return;
    _soon?.cancel();
    if (busy) {
      _queued = true;
      return;
    }
    busy = true;
    error = null;
    _notify();
    MeetingCloud? cloud;
    progress = null;
    try {
      cloud = await (connect?.call(approved) ?? _googleCloud(approved, () => _disposed));
      if (_disposed || account != approved) return;
      last = await syncMeetings(
        _notes,
        cloud,
        blocked: _blocked,
        protectReplacement: _protectReplacement,
        onProgress: (result) {
          progress = result;
          _notify();
        },
        hold: hold,
      );
      if (last!.conflicts > 0) conflicts += last!.conflicts;
      checkedAt = DateTime.now();
    } catch (e) {
      error = _message(e);
    } finally {
      if (cloud is GoogleMeetingCloud) cloud.close();
      final result = progress;
      progress = null;
      if (!_disposed && account == approved && result != null && activity.record(result, DateTime.now())) {
        _settings.set(_history, activity.toJson());
      }
      busy = false;
      if (_queued) {
        _queued = false;
        soon();
      }
      _notify();
      if (!_disposed) await _refresh();
    }
  }

  String _message(Object error) {
    if ('$error'.contains('insufficient authentication scopes')) return noDriveAccess;
    if (error is FormatException && error.message.contains('Google account')) return error.message;
    if (error is StateError && error.message.contains('sign in')) {
      return 'Sign in to Google Drive again to continue syncing.';
    }
    if (error is TimeoutException) return 'The transfer timed out. Keep Meeting Recorder open and try Sync now.';
    if (error is FileSystemException) {
      return plainError('A meeting on this device could not be read or saved.', error,
          next: 'Close other Recorder windows, then press Sync now.');
    }
    return plainError('Not all meetings were synced.', error, next: 'Check the internet, then press Sync now.');
  }
}
