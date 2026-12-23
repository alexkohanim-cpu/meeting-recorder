// The meeting list without re-reading the whole library. The window looks for changes every few
// seconds (a synced folder, another app); parsing every transcript each time cost a core on a Mac
// with 65 meetings. Here a pass compares file sizes and times, and reads only the meetings that changed.
import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as p;
import 'library.dart';

typedef LibraryChanges = ({Map<String, String> signatures, List<Meeting> changed, Map<String, String> previews});

/// What readMeeting depends on, as text: equal signatures mean an identical Meeting.
String meetingSignature(Directory d) {
  final out = StringBuffer();
  void add(String name, {bool size = true}) {
    final s = FileStat.statSync(p.join(d.path, name));
    if (s.type == FileSystemEntityType.notFound) return;
    out.write('$name:${size ? '${s.size}:${s.modified.microsecondsSinceEpoch}' : ''};');
  }

  add('transcript.json');
  final transcribed = out.isNotEmpty;
  add('meeting.json');
  // Without a transcript the length comes from the audio's size.
  for (final name in ['audio.wav', 'mic.pcm']) {
    add(name, size: !transcribed);
  }
  for (final name in ['audio.flac', 'computer.pcm']) {
    add(name, size: false);
  }
  // Whether another app still works on it depends on that process, not on the file: always look.
  if (File(p.join(d.path, workingFile)).existsSync()) out.write('working:${DateTime.now().microsecondsSinceEpoch}');
  return out.toString();
}

/// Read the meetings whose signature differs from [known] (folder name -> signature),
/// and with [previewOf] (a top-level function) the line shown under each of them.
LibraryChanges scanChanges(String notes, Map<String, String> known, [String? Function(Meeting)? previewOf]) {
  final signatures = <String, String>{};
  final changed = <Meeting>[], previews = <String, String>{};
  final dir = Directory(notes);
  if (!dir.existsSync()) return (signatures: signatures, changed: changed, previews: previews);
  for (final e in dir.listSync()) {
    final id = p.basename(e.path);
    if (e is! Directory || id.startsWith('.')) continue;
    final signature = meetingSignature(e); // taken before reading: a write in between is seen next time
    if (known[id] == signature) {
      signatures[id] = signature;
      continue;
    }
    final m = readMeeting(e);
    if (m == null) continue;
    signatures[id] = signature;
    changed.add(m);
    final preview = previewOf?.call(m);
    if (preview != null) previews[m.id] = preview;
  }
  return (signatures: signatures, changed: changed, previews: previews);
}

class LibraryIndex {
  LibraryIndex(this.notes, {this.previewOf});
  final String notes;
  final String? Function(Meeting)? previewOf;
  Map<String, String> previews = const {}; // meeting id -> the line under it

  /// Newest first. A meeting that did not change stays the same object, so an open one is not rebuilt.
  List<Meeting> meetings = const [];
  Map<String, String> _signatures = const {};
  Future<bool>? _running, _next;

  /// Look for changes; true when [meetings] is different. Never two passes at once: a call during a
  /// pass gets the one after it, which sees everything written before the call.
  Future<bool> refresh() {
    final next = _next;
    if (next != null) return next;
    final running = _running;
    if (running == null) return _start();
    return _next = running.then((_) {}, onError: (_) {}).then((_) {
      _next = null;
      return _start();
    });
  }

  Future<bool> _start() => _running = _pass().whenComplete(() => _running = null);

  Future<bool> _pass() async {
    final result = await _scan(notes, _signatures, previewOf);
    final gone = _signatures.keys.any((id) => !result.signatures.containsKey(id));
    _signatures = result.signatures;
    if (result.changed.isEmpty && !gone) return false;
    final fresh = {for (final m in result.changed) m.id: m};
    previews = {
      for (final e in previews.entries)
        if (_signatures.containsKey(e.key) && !fresh.containsKey(e.key)) e.key: e.value,
      ...result.previews,
    };
    meetings = [
      for (final m in meetings)
        if (_signatures.containsKey(m.id) && !fresh.containsKey(m.id)) m,
      ...result.changed,
    ]..sort((a, b) => b.started.compareTo(a.started));
    return true;
  }

  // Static: the closure must not carry this object (and every meeting) into the isolate.
  static Future<LibraryChanges> _scan(String notes, Map<String, String> known, String? Function(Meeting)? previewOf) =>
      Isolate.run(() => scanChanges(notes, known, previewOf));
}
