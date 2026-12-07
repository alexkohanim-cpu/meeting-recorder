import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../engine/voices.dart' show Places;

/// A phone or tablet: the system gives the app its own folders, there is no Trash to restore from and
/// no computer sound to record.
bool get onMobile => Platform.isIOS || Platform.isAndroid;

/// Where meetings and models live: the desktop app's folders (portable.py), or the iPad app's own.
class Paths {
  Paths(this.notes, this.models);
  final String notes, models;

  static Future<Paths> resolve() async {
    if (Platform.isIOS) {
      final docs = (await getApplicationDocumentsDirectory()).path;
      final support = (await getApplicationSupportDirectory()).path;
      // Resolve from iOS's sandbox; keep settings and the existing voice library together.
      final recorderSupport = p.join(support, 'Meeting Recorder');
      Places.dataDirOverride = recorderSupport;
      Places.configDirOverride = recorderSupport;
      return Paths(docs, p.join(support, 'models'));
    }
    if (Platform.isAndroid) {
      // An Android app has no home folder: the voice library and settings go in its own storage too.
      final docs = (await getApplicationDocumentsDirectory()).path;
      final support = (await getApplicationSupportDirectory()).path;
      Places.dataDirOverride = support;
      Places.configDirOverride = support;
      return Paths(p.join(docs, 'meeting-notes'), p.join(support, 'models'));
    }
    final env = Platform.environment;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? '.';
    final notes = env['MEETING_NOTES_DIR'] ?? p.join(home, 'Documents', 'meeting-notes');
    String data;
    if (env['MEETING_DATA'] != null) {
      data = env['MEETING_DATA']!;
    } else if (Platform.isWindows) {
      data = p.join(env['LOCALAPPDATA'] ?? p.join(home, 'AppData', 'Local'), 'MeetingRecorder');
    } else if (Platform.isMacOS) {
      data = p.join(home, 'Library', 'Application Support', 'Meeting Recorder');
    } else {
      data = p.join(env['XDG_DATA_HOME'] ?? p.join(home, '.local', 'share'), 'meeting-recorder');
    }
    return Paths(notes, env['MEETING_MODELS'] ?? p.join(data, 'models'));
  }
}
