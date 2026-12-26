// The meeting library: folders in the notes folder, as library.py lists them. No Flutter here.
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'package:path/path.dart' as p;
import 'audio.dart';
import 'meeting_metadata.dart';
import 'title_hint.dart' show titleHintKey;
import 'voice_check.dart';

/// One meeting as its files were when it was read. The library replaces the object when a file changes,
/// so what follows from them is worked out once: the transcript asks for it in every row it draws.
class Meeting {
  Meeting(this.folder, this.started, this.title, this.seconds, this.turns, this.names, this.guessed, [this.working, this.automatic = const {}, this.voiceCheck]);
  final Set<String> automatic;

  /// What a second look at the voices did, and what it wants to ask. Null when there was none.
  final VoiceCheck? voiceCheck;
  /// "transcribing" or "speakers" while an engine (this app, the desktop app, another computer) works on it.
  final String? working;
  final String folder;
  final DateTime started;
  final String title;
  final double? seconds;
  final List<Map<String, dynamic>> turns; // empty until transcribed
  final Map<String, String> names;
  final Map<String, double> guessed;
  String get id => p.basename(folder);
  late final bool ready = File(p.join(folder, 'transcript.json')).existsSync();

  /// There is a transcript, but not one that can be read (cut short by a sync program, say). That is not silence.
  late final bool damaged = ready && turns.isEmpty && () {
    try {
      return (jsonDecode(File(p.join(folder, 'transcript.json')).readAsStringSync()) as Map)['turns'] is! List?;
    } catch (_) {
      return true;
    }
  }();
  late final String? audioToTranscribe = _firstOf(['audio.wav', 'mic.pcm']);

  String? _firstOf(List<String> names) {
    for (final f in names) {
      if (File(p.join(folder, f)).existsSync()) return p.join(folder, f);
    }
    return null;
  }

  /// Speaker labels in order of first appearance, like engine.render.
  late final List<int> speakerOrder = List.unmodifiable({for (final t in turns) (t['spk'] as num).toInt()});

  String nameOf(int spk) {
    final n = names['$spk'];
    if (n != null && n.isNotEmpty) return n;
    return 'Speaker ${speakerOrder.indexOf(spk) + 1}';
  }

  /// The name of a voice when somebody confirmed it or the app was certain; null for a guess or none.
  String? sureName(int spk) {
    final name = names['$spk']?.trim() ?? '';
    return name.isEmpty || guessed.containsKey('$spk') && !automatic.contains('$spk') ? null : name;
  }

  String get text => turns.map((t) => t['text']).join(' ');

  /// Seconds each speaker talks (library.talk_seconds).
  late final Map<int, double> talk = () {
    final out = <int, double>{};
    for (final t in turns) {
      final s = (t['spk'] as num).toInt(), start = t['start'] as num;
      out[s] = (out[s] ?? 0) + ((t['end'] as num? ?? start) - start).toDouble();
    }
    return Map<int, double>.unmodifiable(out);
  }();

  /// An unnamed voice with under [briefSeconds] of speech: a cough or a scrap, not a person.
  bool isBrief(int spk, [Map<int, double>? t]) =>
      (names['$spk']?.isEmpty ?? true) && ((t ?? talk)[spk] ?? 0) < briefSeconds;

  /// (people, brief voices): library.people_of
  (int, int) get people {
    final t = talk;
    final brief = t.keys.where((s) => isBrief(s, t)).length;
    return (t.length - brief, brief);
  }

  /// "2 people · 3 brief voices": library.people_text
  late final String peopleText = () {
    final (n, brief) = people;
    return [
      if (n > 0) '$n ${n == 1 ? 'person' : 'people'}',
      if (brief > 0) '$brief brief ${brief == 1 ? 'voice' : 'voices'}',
    ].join(' · ');
  }();

  /// The recording to play: the desktop's audio.flac, else a recording's audio.wav.
  late final String? playable = _firstOf(['audio.flac', 'audio.wav']);

  /// Display names in order of first appearance (library.display_names).
  List<String> get displayNames => [for (final s in speakerOrder) nameOf(s)];

  List<int> get _wordCounts => [for (final t in turns) (t['text'] as String).split(' ').length];

  /// The words of each passage (engine.turn_words), for playback highlighting and click-a-word.
  List<List<Map<String, dynamic>>> passageWords() => _passageWords(folder, _wordCounts);

  /// [passageWords] read on another isolate: an hour of words takes long enough to drop frames.
  Future<List<List<Map<String, dynamic>>>> loadPassageWords() {
    final from = folder, counts = _wordCounts;
    return Isolate.run(() => _passageWords(from, counts));
  }
}

List<List<Map<String, dynamic>>> _passageWords(String folder, List<int> counts) {
  try {
    final j = jsonDecode(File(p.join(folder, 'transcript.json')).readAsStringSync()) as Map<String, dynamic>;
    final words = [for (final w in (j['words'] as List? ?? [])) w as Map<String, dynamic>];
    final out = <List<Map<String, dynamic>>>[];
    var n = 0;
    for (final count in counts) {
      out.add(words.sublist(n.clamp(0, words.length), (n + count).clamp(0, words.length)));
      n += count;
    }
    return out;
  } catch (_) {
    return [for (final _ in counts) <Map<String, dynamic>>[]];
  }
}

/// Rename a meeting: transcript.json's title when transcribed, else meeting.json's.
void setTitle(Meeting m, String title) {
  final t = title.trim();
  final tj = File(p.join(m.folder, 'transcript.json'));
  if (!tj.existsSync()) {
    writeMeetingMetadataValue(m.folder, 'title', t);
    return;
  }
  withMeetingMetadataLock(m.folder, () {
    // A damaged transcript must never be replaced by a title-only file.
    final data = jsonDecode(tj.readAsStringSync()) as Map<String, dynamic>;
    data['title'] = t;
    final tmp = File('${tj.path}.ui-partial');
    tmp.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(data), flush: true);
    tmp.renameSync(tj.path);
  });
}

/// library.export_markdown with each passage on its own (asides arrive with tidy.dart's layout).
String exportMarkdown(Meeting m, String Function(DateTime) longDate, String Function(DateTime) hour12,
    {List<String>? layout}) {
  final who = m.displayNames;
  final shown = who.take(12).join(', ') + (who.length > 12 ? ' and ${who.length - 12} more' : '');
  final lines = <String>[];
  for (var i = 0; i < m.turns.length; i++) {
    final t = m.turns[i];
    final name = m.nameOf((t['spk'] as num).toInt());
    final how = layout == null ? 'new' : layout[i];
    if (how == 'aside' && lines.length >= 2) {
      lines[lines.length - 2] += ' [$name: ${t['text']}]';
    } else if (how == 'continue' && lines.length >= 2) {
      lines[lines.length - 2] += ' ${t['text']}';
    } else {
      lines.addAll(['**$name** (${clock((t['start'] as num).toDouble())})', t['text'] as String, '']);
    }
  }
  if (lines.isEmpty) lines.addAll(['No speech was recognised.', '']);
  return '# ${m.title}\n${longDate(m.started)}, ${hour12(m.started)}, ${clock(m.seconds ?? 0)}, speakers: ${shown.isEmpty ? 'none' : shown}\n\n${lines.join('\n')}';
}

/// library.BRIEF_SECONDS
const briefSeconds = 30.0;

final _stamp = RegExp(r'^(\d{4})-(\d{2})-(\d{2})_(\d{2})(\d{2})(\d{2})');

DateTime _started(Directory d) {
  try {
    final j = jsonDecode(File(p.join(d.path, 'meeting.json')).readAsStringSync());
    return DateTime.parse(j['started'] as String);
  } catch (_) {}
  final m = _stamp.firstMatch(p.basename(d.path));
  if (m != null) {
    final g = [for (var i = 1; i <= 6; i++) int.parse(m.group(i)!)];
    return DateTime(g[0], g[1], g[2], g[3], g[4], g[5]);
  }
  return d.statSync().modified;
}

String defaultTitle(String folderName, DateTime started) {
  if (folderName.length > 18 &&
      !RegExp(r'^-(?:conflict|synced)-[0-9a-f]{10}(?:-[0-9]+)?$').hasMatch(folderName.substring(17))) {
    final t = folderName.substring(18).replaceAll(RegExp(r'[-_]'), ' ').trim();
    if (t.isNotEmpty) return t;
  }
  const months = ['Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec'];
  final h = started.hour % 12 == 0 ? 12 : started.hour % 12;
  final m = started.minute.toString().padLeft(2, '0');
  return 'Meeting ${months[started.month - 1]} ${started.day}, $h:$m ${started.hour < 12 ? 'AM' : 'PM'}';
}

final _onlyWhen = RegExp(
  r'^(?:(?:jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec|mon|tue|wed|thu|fri|sat|sun)[a-z]*|at|am|pm|new|voice|audio|memo|recording|meeting|\d+)$',
  caseSensitive: false,
);

/// The name a recorder gives a file ("Oct 21 at 15 20", "Recording 7") says nothing about the meeting.
bool _isOnlyWhen(String title) => title.split(RegExp(r'[\s.,:]+')).where((w) => w.isNotEmpty).every(_onlyWhen.hasMatch);

Meeting? readMeeting(Directory d) {
  final has = ['transcript.json', 'audio.flac', 'audio.wav', 'mic.pcm', 'computer.pcm']
      .any((f) => File(p.join(d.path, f)).existsSync());
  if (!has) return null;
  final started = _started(d);
  var title = defaultTitle(p.basename(d.path), started);
  try {
    final mj = jsonDecode(File(p.join(d.path, 'meeting.json')).readAsStringSync()) as Map<String, dynamic>;
    // Explicit titles in either file always win, including renames from older clients.
    // Earlier versions saved the suggestion only inside the recap.
    final notes = mj['recorderNotes'];
    final suggestion = mj['recapTitle'] ?? (notes is Map && notes['version'] == 1 ? notes['suggestedTitle'] : null);
    // Recordings from before titles knew about calendars keep the name of their file.
    final unnamed = title == defaultTitle('', started) || mj[titleHintKey] != null && _isOnlyWhen(title);
    if (unnamed && suggestion is String && suggestion.trim().isNotEmpty) {
      title = suggestion.trim();
    }
    if ((mj['title'] as String?)?.trim().isNotEmpty ?? false) title = (mj['title'] as String).trim();
  } catch (_) {}
  double? seconds;
  var turns = <Map<String, dynamic>>[];
  var names = <String, String>{};
  var guessed = <String, double>{};
  final automatic = <String>{};
  VoiceCheck? check;
  final tj = File(p.join(d.path, 'transcript.json'));
  if (tj.existsSync()) {
    try {
      final j = jsonDecode(tj.readAsStringSync()) as Map<String, dynamic>;
      if ((j['title'] as String?)?.trim().isNotEmpty ?? false) title = (j['title'] as String).trim();
      seconds = (j['seconds'] as num?)?.toDouble();
      turns = [for (final t in (j['turns'] as List? ?? [])) Map<String, dynamic>.from(t as Map)];
      names = {for (final e in ((j['names'] as Map?) ?? {}).entries) '${e.key}': '${e.value}'};
      guessed = {for (final e in ((j['guessed'] as Map?) ?? {}).entries) '${e.key}': (e.value as num).toDouble()};
      final labels = j['automaticNames'];
      if (labels is Map) {
        for (final key in guessed.keys) {
          if (names[key] != null && labels[key] == names[key]) automatic.add(key);
        }
      }
      if (j['voiceCheck'] != null) check = VoiceCheck.of(j, copy: File(p.join(d.path, checkCopy)).existsSync());
    } catch (_) {}
  }
  if (seconds == null) {
    final wav = File(p.join(d.path, 'audio.wav'));
    final pcm = File(p.join(d.path, 'mic.pcm'));
    if (wav.existsSync()) seconds = (wav.lengthSync() - 44) / (2 * rate);
    if (pcm.existsSync()) seconds = pcm.lengthSync() / (2 * rate);
  }
  return Meeting(d.path, started, title, seconds, turns, names, guessed, workingOn(d.path), automatic, check);
}

/// Every meeting folder, newest first.
List<Meeting> scanLibrary(String notes) {
  final dir = Directory(notes);
  if (!dir.existsSync()) return [];
  final out = <Meeting>[];
  for (final e in dir.listSync()) {
    if (e is Directory && !p.basename(e.path).startsWith('.')) {
      final m = readMeeting(e);
      if (m != null) out.add(m);
    }
  }
  out.sort((a, b) => b.started.compareTo(a.started));
  return out;
}

String clock(double? s) {
  if (s == null) return '';
  final t = s.floor(), h = t ~/ 3600, m = t ~/ 60 % 60, sec = t % 60;
  final mm = h > 0 ? m.toString().padLeft(2, '0') : '$m';
  return h > 0 ? '$h:$mm:${sec.toString().padLeft(2, '0')}' : '$mm:${sec.toString().padLeft(2, '0')}';
}

const workingFile = '.working';

/// portable.working_on: a marker from this computer counts while its process lives, one from
/// another computer (a synced folder) for [maxAge].
String? workingOn(String folder, {Duration maxAge = const Duration(hours: 6)}) {
  final f = File(p.join(folder, workingFile));
  try {
    final data = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
    final what = (data['what'] as String?) ?? 'transcribing';
    if (data['host'] == Platform.localHostname) {
      final pid = (data['pid'] as num).toInt();
      if (pid == pidNow) return null; // this app's own work: it shows its own progress
      if (!_alive(pid)) {
        try {
          f.deleteSync(); // left behind by a run that ended (crashed, killed, or an earlier app run)
        } catch (_) {}
        return null;
      }
      return what;
    }
    return DateTime.now().difference(f.lastModifiedSync()) < maxAge ? what : null;
  } catch (_) {
    return null;
  }
}

int get pidNow => pid;

/// Is process [p] on this computer still running? On the iPad and Android only one copy of the app can run, so
/// a marker from another process is always left over from an earlier run.
bool _alive(int p) {
  try {
    if (Platform.isIOS || Platform.isAndroid) return false;
    if (Platform.isLinux) return Directory('/proc/$p').existsSync();
    if (Platform.isWindows) {
      final r = Process.runSync('tasklist', ['/FI', 'PID eq $p', '/NH']);
      return r.stdout.toString().contains(' $p ');
    }
    return Process.runSync('kill', ['-0', '$p']).exitCode == 0; // macOS
  } catch (_) {
    return true; // cannot tell: leave the marker to its age limit elsewhere
  }
}

/// portable.working: mark a meeting while this app works on it.
Future<T> whileWorking<T>(String folder, String what, Future<T> Function() body) async {
  final f = File(p.join(folder, workingFile));
  try {
    f.writeAsStringSync(jsonEncode({'pid': pid, 'host': Platform.localHostname, 'what': what, 'since': DateTime.now().toIso8601String().substring(0, 19)}));
  } catch (_) {}
  try {
    return await body();
  } finally {
    try {
      f.deleteSync();
    } catch (_) {}
  }
}
