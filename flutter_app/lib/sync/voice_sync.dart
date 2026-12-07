// Keeps the voice library in step with Google Drive while the app runs: at start, a few seconds
// after the library changes (a name learned, someone forgotten, the Names list edited, an import),
// every 10 minutes, and on Sync now. One sync at a time; failures are shown, never fatal.
import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart' show ChangeNotifier;
import 'package:path/path.dart' as p;
import '../engine/cloud_sync.dart';
import '../engine/voices.dart' as voices;
import 'google_auth.dart';
import 'google_drive.dart';

class VoiceSync extends ChangeNotifier {
  VoiceSync._();
  static final instance = VoiceSync._();

  bool busy = false, signedIn = false;
  DateTime? last;
  String? error;
  SyncResult? lastResult;

  /// Called after a sync brought changes to this device (the window refreshes its names).
  void Function()? onChanged;
  Timer? _timer, _soon;

  bool get available => GoogleAuth.available;
  String? get email => GoogleAuth.instance.email;

  Future<void> start() async {
    if (!available) return;
    try {
      signedIn = await GoogleAuth.instance.signedIn();
    } catch (_) {
      signedIn = false;
    }
    notifyListeners();
    _timer ??= Timer.periodic(const Duration(minutes: 10), (_) => syncNow());
    if (signedIn) await syncNow();
  }

  Future<void> signIn() async {
    error = null;
    notifyListeners();
    try {
      await GoogleAuth.instance.signIn();
      signedIn = true;
    } catch (e) {
      error = '$e';
    }
    notifyListeners();
    if (signedIn) await syncNow();
  }

  Future<void> signOut() async {
    await GoogleAuth.instance.signOut();
    signedIn = false;
    last = null;
    notifyListeners();
  }

  /// The library changed here: sync in a few seconds (several changes in a row become one sync).
  void soon() {
    if (!signedIn) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 5), syncNow);
  }

  Future<void> syncNow() async {
    if (!signedIn || busy) return;
    busy = true;
    notifyListeners();
    try {
      final account = (email ?? 'google').replaceAll(RegExp(r'[^A-Za-z0-9@._-]'), '_');
      final state = SyncState.load(File(p.join(voices.Places.configDir, 'sync', 'google-$account.json')));
      lastResult = await syncLibrary(GoogleDriveFolder(GoogleAuth.instance.token), lib: voices.libraryDir(), state: state);
      last = DateTime.now();
      error = null;
      if (lastResult!.changedHere) onChanged?.call();
    } catch (e) {
      error = '$e';
      if ('$e'.contains('insufficient authentication scopes')) {
        error = noDriveAccess; // signed in earlier without the Drive box ticked
        await GoogleAuth.instance.signOut();
        signedIn = false;
      } else if ('$e'.contains('sign in again')) {
        signedIn = false;
      }
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
