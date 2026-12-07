// Keeps the voice library in step with the user's cloud storage while the app runs: Google Drive or
// OneDrive, one per device (chosen at sign-in). Syncs at start, a few seconds after the library
// changes (a name learned, someone forgotten, the Names list edited, an import), every 10 minutes,
// and on Sync now. One sync at a time; failures are shown, never fatal.
import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart' show ChangeNotifier;
import 'package:path/path.dart' as p;
import '../engine/cloud_sync.dart';
import '../engine/voices.dart' as voices;
import 'google_auth.dart';
import 'google_drive.dart';
import 'microsoft_auth.dart';
import 'onedrive.dart';

enum CloudProvider {
  google('Google Drive'),
  onedrive('OneDrive');

  const CloudProvider(this.label);
  final String label;
}

class VoiceSync extends ChangeNotifier {
  VoiceSync._();
  static final instance = VoiceSync._();

  bool busy = false, signedIn = false;
  CloudProvider? provider; // the one this device signed in to
  DateTime? last;
  String? error;
  SyncResult? lastResult;

  /// Called after a sync brought changes to this device (the window refreshes its names).
  void Function()? onChanged;
  Timer? _timer, _soon;

  File get _choice => File(p.join(voices.Places.configDir, 'sync', 'provider'));

  /// The providers this build can offer.
  List<CloudProvider> get offered => [
        if (GoogleAuth.available) CloudProvider.google,
        if (MicrosoftAuth.available) CloudProvider.onedrive,
      ];
  bool get available => offered.isNotEmpty;

  String? get email => switch (provider) {
        CloudProvider.google => GoogleAuth.instance.email,
        CloudProvider.onedrive => MicrosoftAuth.instance.email,
        null => null,
      };

  Future<void> start() async {
    if (!available) return;
    final saved = _choice.existsSync() ? _choice.readAsStringSync().trim() : '';
    // a device signed in to Google Drive before OneDrive existed has no choice saved: Google
    provider = CloudProvider.values.where((x) => x.name == saved).firstOrNull ??
        (GoogleAuth.available && await GoogleAuth.instance.signedIn() ? CloudProvider.google : null);
    try {
      signedIn = switch (provider) {
        CloudProvider.google => await GoogleAuth.instance.signedIn(),
        CloudProvider.onedrive => await MicrosoftAuth.instance.signedIn(),
        null => false,
      };
    } catch (_) {
      signedIn = false;
    }
    notifyListeners();
    _timer ??= Timer.periodic(const Duration(minutes: 10), (_) => syncNow());
    if (signedIn) await syncNow();
  }

  Future<void> signIn(CloudProvider which) async {
    error = null;
    notifyListeners();
    try {
      if (which == CloudProvider.google) {
        await GoogleAuth.instance.signIn();
      } else {
        await MicrosoftAuth.instance.signIn();
      }
      provider = which;
      signedIn = true;
      _choice.parent.createSync(recursive: true);
      _choice.writeAsStringSync(which.name);
    } catch (e) {
      error = '$e';
    }
    notifyListeners();
    if (signedIn) await syncNow();
  }

  Future<void> signOut() async {
    if (provider == CloudProvider.google) await GoogleAuth.instance.signOut();
    if (provider == CloudProvider.onedrive) await MicrosoftAuth.instance.signOut();
    signedIn = false;
    last = null;
    if (_choice.existsSync()) _choice.deleteSync();
    provider = null;
    notifyListeners();
  }

  /// The library changed here: sync in a few seconds (several changes in a row become one sync).
  void soon() {
    if (!signedIn) return;
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 5), syncNow);
  }

  Future<void> syncNow() async {
    final which = provider;
    if (!signedIn || busy || which == null) return;
    busy = true;
    notifyListeners();
    try {
      final account = (email ?? which.name).replaceAll(RegExp(r'[^A-Za-z0-9@._-]'), '_');
      final state = SyncState.load(File(p.join(voices.Places.configDir, 'sync', '${which.name}-$account.json')));
      final CloudFolder folder = which == CloudProvider.google
          ? GoogleDriveFolder(GoogleAuth.instance.token)
          : OneDriveFolder(MicrosoftAuth.instance.token);
      lastResult = await syncLibrary(folder, lib: voices.libraryDir(), state: state);
      last = DateTime.now();
      error = null;
      if (lastResult!.changedHere) onChanged?.call();
    } catch (e) {
      error = '$e';
      if ('$e'.contains('insufficient authentication scopes')) {
        error = noDriveAccess; // signed in earlier without the Drive box ticked
        await signOut();
      } else if ('$e'.contains('sign in again')) {
        signedIn = false;
      }
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
