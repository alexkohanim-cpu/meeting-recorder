// What happened during a recording, in the meeting's own folder: one line a minute with the length and
// the memory in use, and a line for every interruption. If the app is ever killed, the last lines say
// what it was doing. No names and no words from the meeting; meeting sync does not send this file.
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;

class RecordingLog {
  RecordingLog(String folder) : _file = File(p.join(folder, fileName));
  static const fileName = 'recording-log.jsonl';
  final File _file;

  void add(String what, {double? seconds}) {
    try {
      _file.writeAsStringSync(
          '${jsonEncode({
                'at': DateTime.now().toIso8601String().substring(0, 19),
                'what': what,
                if (seconds != null) 'seconds': seconds.round(),
                'mb': ProcessInfo.currentRss ~/ 1048576,
              })}\n',
          mode: FileMode.append);
    } catch (_) {} // never let the log get in the way of the recording
  }
}
