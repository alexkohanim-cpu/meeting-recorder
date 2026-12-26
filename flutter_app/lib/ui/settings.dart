import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import '../engine/voices.dart' show Places;

/// The Flutter app's own small settings file (chosen microphone, window), beside the desktop app's.
class Settings {
  Settings._(this._file, this._data);
  final File _file;
  final Map<String, dynamic> _data;

  static Future<Settings> load() async {
    final env = Places.env;
    final home = env['HOME'] ?? env['USERPROFILE'] ?? '.';
    String dir;
    if (Platform.isIOS || Platform.isMacOS || Platform.isAndroid) {
      dir = (await getApplicationSupportDirectory()).path;
    } else if (Platform.isWindows) {
      dir = p.join(env['APPDATA'] ?? p.join(home, 'AppData', 'Roaming'), 'MeetingRecorder');
    } else {
      dir = p.join(env['XDG_CONFIG_HOME'] ?? p.join(home, '.config'), 'meeting-recorder');
    }
    final file = File(p.join(dir, 'flutter-settings.json'));
    Map<String, dynamic> data = {};
    try {
      data = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    } catch (_) {}
    return Settings._(file, data);
  }

  T? get<T>(String key) => _data[key] as T?;

  void set(String key, Object? value) {
    if (value == null) {
      _data.remove(key);
    } else {
      _data[key] = value;
    }
    try {
      _file.parent.createSync(recursive: true);
      _file.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(_data));
    } catch (_) {}
  }
}
