// Keeps the voice library in step with the user's cloud storage while the app runs: Google Drive or
// OneDrive, one per device (chosen at sign-in). Syncs at start, a few seconds after the library
// changes (a name learned, someone forgotten, the Names list edited, an import), every 10 minutes,
// and on Sync now. One sync at a time; failures are shown, never fatal.
import 'dart:async';
import 'dart:io';
import 'package:material_ui/material_ui.dart' show ChangeNotifier;
import 'package:path/path.dart' as p;
import '../engine/cloud_sync.dart';
import '../engine/plain_error.dart';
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

File _voiceState(Directory directory, CloudProvider provider, String? email) {
  final account = (email ?? provider.name).replaceAll(RegExp(r'[^A-Za-z0-9@._-]'), '_');
  return File(p.join(directory.path, '${provider.name}-$account.json'));
}

/// Connecting Google for meeting sync does not also turn on voice sync. Recover a
/// pre-provider-picker Google choice only if this exact account already synced voices.
CloudProvider? savedVoiceProvider(Directory directory, {String? googleEmail}) {
  final choice = File(p.join(directory.path, 'provider'));
  final saved = choice.existsSync() ? choice.readAsStringSync().trim() : '';
  if (saved == 'off') return null;
  final explicit = CloudProvider.values.where((provider) => provider.name == saved).firstOrNull;
  if (explicit != null) return explicit;
  if (googleEmail != null && _voiceState(directory, CloudProvider.google, googleEmail).existsSync()) {
    return CloudProvider.google;
  }
  return null;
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
    try {
      provider = savedVoiceProvider(_choice.parent);
      if (provider == null && GoogleAuth.available && await GoogleAuth.instance.signedIn()) {
        provider = savedVoiceProvider(_choice.parent, googleEmail: GoogleAuth.instance.email);
      }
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
        if (!await GoogleAuth.instance.signedIn()) await GoogleAuth.instance.signIn();
      } else {
        await MicrosoftAuth.instance.signIn();
      }
      provider = which;
      signedIn = true;
      _choice.parent.createSync(recursive: true);
      _choice.writeAsStringSync(which.name);
    } catch (e) {
      error = '$e'.contains(noDriveAccess)
          ? noDriveAccess
          : plainError('You are not signed in to ${which.label}.', e, next: 'Try again, and allow what the sign-in page asks for.');
    }
    notifyListeners();
    if (signedIn) await syncNow();
  }

  Future<void> signOut() async {
    if (provider == CloudProvider.google) await GoogleAuth.instance.signOut();
    if (provider == CloudProvider.onedrive) await MicrosoftAuth.instance.signOut();
    signedIn = false;
    last = null;
    _choice.parent.createSync(recursive: true);
    _choice.writeAsStringSync('off');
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
      final state = SyncState.load(_voiceState(_choice.parent, which, email));
      final CloudFolder folder = which == CloudProvider.google
          ? GoogleDriveFolder(GoogleAuth.instance.token)
          : OneDriveFolder(MicrosoftAuth.instance.token);
      lastResult = await syncLibrary(folder, lib: voices.libraryDir(), state: state);
      last = DateTime.now();
      error = null;
      if (lastResult!.changedHere) onChanged?.call();
    } catch (e) {
      error = plainError('The voices were not synced.', e, next: 'The app tries again by itself. You can also press Sync now.');
      if ('$e'.contains('insufficient authentication scopes')) {
        error = noDriveAccess; // signed in earlier without the Drive box ticked
        await signOut();
      } else if ('$e'.contains('sign in again')) {
        error = '${which.label} needs you to sign in again.';
        signedIn = false;
      }
    } finally {
      busy = false;
      notifyListeners();
    }
  }
}
