import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Where meetings and models live: the desktop app's folders (portable.py), or the iPad app's own.
class Paths {
  Paths(this.notes, this.models);
  final String notes, models;

  static Future<Paths> resolve() async {
    if (Platform.isIOS) {
      final docs = (await getApplicationDocumentsDirectory()).path;
      final support = (await getApplicationSupportDirectory()).path;
      return Paths(docs, p.join(support, 'models'));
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
