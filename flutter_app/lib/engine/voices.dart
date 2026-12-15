// Voice library: people you have named, remembered by voice prints (voices.py, same files).
//
//     <library>/<person>/person.json        {"name": "Jordan Lee"}
//     <library>/<person>/<meeting>.json     that person's voice prints from one meeting
//
// Both apps read and write the same folder, so every file here is written exactly as voices.py
// writes it, and every score is computed with numpy's float32 arithmetic (numeric.dart).
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:path/path.dart' as p;

import 'npz.dart';
import 'numerics.dart';
import 'pyjson.dart';

const model = 'titanet-large'; // prints from another voice model are not comparable and are ignored
const printsFile = 'voiceprints.npz';
const staffFile = 'staff-names.json';
const match = 0.62; // a voice must be at least this close to someone's prints to get their name
const margin = 0.05; // ...and this much closer than to the next person
const liveMatch = 0.55;
const liveMargin = 0.10;
const liveLeast = 1.0; // seconds
const leastSpeech = 15.0; // seconds; quieter voices are not named automatically
const keepPrints = 24; // prints kept per person per meeting (longest stretches of speech)
const minRun = 1.0; // seconds; shorter stretches give unreliable prints

// ---------------------------------------------------------------- where things live (portable.py)

/// Folders, as portable.py chooses them. The iPad app sets [dataDirOverride] (and
/// [configDirOverride]) to its own container; tests set [env].
class Places {
  static String? dataDirOverride;
  static String? configDirOverride;
  static Map<String, String> env = Platform.environment;

  /// Statics do not cross into a new isolate: send [overrides] to it and call [useOverrides] there
  /// first, or on Android it looks for the voice library in a folder that does not exist.
  static List<String?> get overrides => [dataDirOverride, configDirOverride];
  static void useOverrides(List<String?> from) {
    dataDirOverride = from[0];
    configDirOverride = from[1];
  }

  static String get home {
    final h = Platform.isWindows ? env['USERPROFILE'] : env['HOME'];
    return h ?? Directory.current.path;
  }

  static String? _env(String k) {
    final v = env[k];
    return v == null || v.isEmpty ? null : v;
  }

  static String get dataDir {
    if (dataDirOverride != null) return dataDirOverride!;
    if (_env('MEETING_DATA') != null) return _env('MEETING_DATA')!;
    if (Platform.isWindows) return p.join(_env('LOCALAPPDATA') ?? p.join(home, 'AppData', 'Local'), 'MeetingRecorder');
    if (Platform.isMacOS || Platform.isIOS) return p.join(home, 'Library', 'Application Support', 'Meeting Recorder');
    return p.join(_env('XDG_DATA_HOME') ?? p.join(home, '.local', 'share'), 'meeting-recorder');
  }

  static String get configDir {
    if (configDirOverride != null) return configDirOverride!;
    if (Platform.isWindows) return p.join(_env('APPDATA') ?? p.join(home, 'AppData', 'Roaming'), 'MeetingRecorder');
    if (Platform.isMacOS || Platform.isIOS) return dataDir;
    return p.join(_env('XDG_CONFIG_HOME') ?? p.join(home, '.config'), 'meeting-recorder');
  }

  static String get settingsFile => p.join(configDir, 'settings.json');

  static String expandUser(String path) {
    if (path == '~') return home;
    if (path.startsWith('~/') || (Platform.isWindows && path.startsWith('~\\'))) return p.join(home, path.substring(2));
    return path;
  }
}

/// voices.library_dir: MEETING_VOICES, else "voices_dir" in settings.json, else <data>/voices.
String libraryDir() {
  final env = Places.env['MEETING_VOICES'];
  if (env != null && env.isNotEmpty) return Places.expandUser(env);
  try {
    final s = jsonDecode(File(Places.settingsFile).readAsStringSync());
    final chosen = s is Map ? s['voices_dir'] : null;
    if (chosen is String && chosen.isNotEmpty) return Places.expandUser(chosen);
  } catch (_) {}
  return p.join(Places.dataDir, 'voices');
}

/// voices.set_library_dir: use another folder (for example a synced one); merges what is there.
String setLibraryDir(String path) {
  final old = libraryDir(), now = Places.expandUser(path);
  Directory(now).createSync(recursive: true);
  final oldDir = Directory(old);
  if (oldDir.existsSync() && oldDir.resolveSymbolicLinksSync() != Directory(now).resolveSymbolicLinksSync()) {
    for (final person in oldDir.listSync().whereType<Directory>()) {
      for (final f in person.listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
        final dest = File(p.join(now, p.basename(person.path), p.basename(f.path)));
        if (!dest.existsSync()) {
          dest.parent.createSync(recursive: true);
          f.copySync(dest.path);
          dest.setLastModifiedSync(f.lastModifiedSync());
        }
      }
    }
  }
  Map<String, dynamic> settings;
  try {
    settings = Map<String, dynamic>.from(jsonDecode(File(Places.settingsFile).readAsStringSync()) as Map);
  } catch (_) {
    settings = {};
  }
  settings['voices_dir'] = now;
  Directory(Places.configDir).createSync(recursive: true);
  pyWriteText(Places.settingsFile, pyDumps(settings, indent: 1));
  return now;
}

/// Folder name for a person: case and spacing do not make a different person.
String keyOf(String name) {
  final k = pyStrip(pyLower(name).replaceAll(RegExp(r'[^a-z0-9]+'), '-'), '-');
  return k.isEmpty ? 'unnamed' : k;
}

/// voices._write: through "`<file>.partial`", compact json.dumps.
void _write(String path, Object data) {
  Directory(p.dirname(path)).createSync(recursive: true);
  final tmp = p.setExtension(path, '.partial');
  pyReplaceText(path, tmp, pyDumps(data));
}

int _byName(String a, String b) => Platform.isWindows ? a.toLowerCase().compareTo(b.toLowerCase()) : a.compareTo(b);

// ---------------------------------------------------------------- reading the library

class Person {
  Person(this.key, this.name, this.samples, this.seconds);
  final String key; // folder name
  final String name;
  final List<Map<String, dynamic>> samples; // the meeting files, as read
  final num seconds;
  List<Float32List>? _centers;

  /// Each sample's center as voices._unit(s["center"]).
  List<Float32List> get centers =>
      _centers ??= [for (final s in samples) unit32([for (final x in s['center'] as List) (x as num).toDouble()])];
}

/// voices.people: {key: person} for everyone with at least one usable meeting, folders in order.
Map<String, Person> people([String? lib]) {
  final dir = Directory(lib ?? libraryDir());
  final out = <String, Person>{};
  if (!dir.existsSync()) return out;
  final folders = dir.listSync().whereType<Directory>().toList()
    ..sort((a, b) => _byName(p.basename(a.path), p.basename(b.path)));
  for (final folder in folders) {
    final files = folder.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
      ..sort((a, b) => _byName(p.basename(a.path), p.basename(b.path)));
    final samples = <Map<String, dynamic>>[];
    for (final f in files) {
      if (p.basename(f.path) == 'person.json') continue;
      Object? s;
      try {
        s = jsonDecode(f.readAsStringSync());
      } catch (_) {
        continue; // half-synced file: ignore until it is complete
      }
      if (s is Map<String, dynamic> && s['model'] == model && s['center'] is List && (s['center'] as List).isNotEmpty) {
        samples.add(s);
      }
    }
    String name;
    try {
      name = (jsonDecode(File(p.join(folder.path, 'person.json')).readAsStringSync()) as Map)['name'] as String;
    } catch (_) {
      name = samples.isNotEmpty ? samples[0]['name'] as String : p.basename(folder.path);
    }
    if (samples.isNotEmpty) {
      num seconds = 0;
      for (final s in samples) {
        seconds += (s['seconds'] as num?) ?? 0;
      }
      out[p.basename(folder.path)] = Person(p.basename(folder.path), name, samples, seconds);
    }
  }
  return out;
}

/// Delete everything the library knows about this person.
bool forget(String name, [String? lib]) {
  final folder = Directory(p.join(lib ?? libraryDir(), keyOf(name)));
  if (folder.existsSync()) {
    folder.deleteSync(recursive: true);
    return true;
  }
  return false;
}

List<String> names([String? lib]) => [for (final x in people(lib).values) x.name];

// ---------------------------------------------------------------- one meeting's prints

/// Voice prints of one meeting: one per stretch of speech, with the stretch's start and end.
class Prints {
  Prints(this.prints, this.spans, [this.dim = 192, this.exact]);
  final Float32List prints; // length * dim, row after row
  final List<Float64List>? exact; // the prints as computed (float64), when known: saved without double rounding
  final Float32List spans; // length * 2
  final int dim;
  int get length => spans.length ~/ 2;
  double start(int i) => spans[2 * i];
  double end(int i) => spans[2 * i + 1];
  double secs(int i) => f32(spans[2 * i + 1] - spans[2 * i]);
}

/// voices.save_prints: float16 prints, float32 spans and the model name, in voiceprints.npz.
void savePrints(String folder, Prints raw) {
  final exact = raw.exact;
  // [exact]: the prints as computed (float64). Python casts those straight to float16; going
  // through float32 first rounds twice and moved 20 of 334,272 values by one float16 step.
  final half = Uint16List(raw.prints.length);
  if (exact != null) {
    for (var i = 0; i < exact.length; i++) {
      for (var j = 0; j < raw.dim; j++) {
        half[i * raw.dim + j] = doubleToHalf(exact[i][j]);
      }
    }
  } else {
    for (var i = 0; i < half.length; i++) {
      half[i] = doubleToHalf(raw.prints[i]);
    }
  }
  writeNpz(p.join(folder, printsFile), {
    'prints': npyBytes('<f2', [raw.length, raw.dim], half),
    'spans': npyBytes('<f4', [raw.length, 2], raw.spans),
    'model': npyBytes('<U${model.length}', [], model),
  });
}

/// voices.load_prints: unit-length prints and spans, or null (missing, unreadable, another model).
Prints? loadPrints(String folder) {
  try {
    final z = readNpz(p.join(folder, printsFile));
    if (z['model']?.data != model) return null;
    final pr = z['prints']!, sp = z['spans']!;
    final dim = pr.shape.length == 2 ? pr.shape[1] : 192;
    final prints = Float32List.fromList(pr.data as Float64List);
    unitRows32(prints, pr.shape.isEmpty ? 0 : pr.shape[0], dim);
    return Prints(prints, Float32List.fromList(sp.data as Float64List), dim);
  } catch (_) {
    return null;
  }
}

/// Which speaker each stretch belongs to: the one with most of its words (-1 if none).
List<int> runsBySpeaker(List words, Prints prints) {
  final t = [for (final w in words) (((w as Map)['t'] as num) + (w['end'] as num)) / 2];
  final who = [for (final w in words) ((w as Map)['spk'] as num?)?.toInt() ?? -1];
  final out = List<int>.filled(prints.length, -1);
  for (var i = 0; i < prints.length; i++) {
    final lh = searchSortedLeft(t, [prints.start(i), prints.end(i)]);
    final lo = lh[0], hi = lh[1];
    if (hi > lo) {
      final counts = <int, int>{};
      for (var k = lo; k < hi; k++) {
        counts[who[k]] = (counts[who[k]] ?? 0) + 1;
      }
      var best = -1, most = -1;
      for (final s in counts.keys.toList()..sort()) {
        if (counts[s]! > most) {
          most = counts[s]!;
          best = s;
        }
      }
      out[i] = best;
    }
  }
  return out;
}

/// One voice in a meeting: the unit center of its prints, its seconds of speech, its stretches.
class Voice {
  Voice(this.center, this.seconds, this.idx);
  final Float32List center;
  final double seconds;
  final List<int> idx;
}

/// numpy (prints[idx] * secs[idx, None]).sum(0), then voices._unit.
Float32List weightedCenter(Prints pr, List<int> idx) {
  final acc = Float32List(pr.dim);
  for (final i in idx) {
    final w = pr.secs(i);
    for (var j = 0; j < pr.dim; j++) {
      acc[j] = f32(acc[j] + f32(pr.prints[i * pr.dim + j] * w));
    }
  }
  unitRows32(acc, 1, pr.dim);
  return acc;
}

/// voices.voices_in: {speaker: voice} for one meeting, speakers in order.
Map<int, Voice> voicesIn(List words, Prints pr) {
  final owner = runsBySpeaker(words, pr);
  final speakers = owner.where((s) => s >= 0).toSet().toList()..sort();
  final out = <int, Voice>{};
  for (final s in speakers) {
    var idx = [for (var i = 0; i < owner.length; i++) if (owner[i] == s && pr.secs(i) >= minRun) i];
    if (idx.isEmpty) idx = [for (var i = 0; i < owner.length; i++) if (owner[i] == s) i];
    final mine = [for (var i = 0; i < owner.length; i++) if (owner[i] == s) pr.secs(i)];
    out[s] = Voice(weightedCenter(pr, idx), sum32(mine), idx);
  }
  return out;
}

// ---------------------------------------------------------------- recognising

double _mean2(List<double> sortedDesc) => sortedDesc.length == 1 ? sortedDesc[0] : (sortedDesc[0] + sortedDesc[1]) / 2;

/// How close a voice is to a person: mean of its two best matches with their meetings.
double personScore(Float32List center, Person person) {
  final sims = [for (final c in person.centers) sdot(center, 0, c, 0, center.length)]..sort((a, b) => b.compareTo(a));
  return _mean2(sims);
}

/// Colleagues' full names (for spelling names heard in introductions), from staff-names.json.
List<String> staffNames([String? lib]) {
  try {
    final j = jsonDecode(File(p.join(lib ?? libraryDir(), staffFile)).readAsStringSync());
    final list = (j as Map)['names'] ?? [];
    return [for (final n in list as List) if (pySplit(n as String).length >= 2) n];
  } catch (_) {
    return [];
  }
}

String isoSeconds(DateTime t) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${t.year.toString().padLeft(4, '0')}-${two(t.month)}-${two(t.day)}T${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

void saveStaffNames(Iterable<String> names, String source, {String? lib, DateTime? now}) {
  final path = p.join(lib ?? libraryDir(), staffFile);
  final kept = {for (final n in names) if (pySplit(n).length >= 2) pyStrip(n)}.toList()
    ..sort((a, b) {
      final c = pyLower(a).compareTo(pyLower(b));
      return c != 0 ? c : a.compareTo(b);
    });
  _write(path, {'source': source, 'saved': isoSeconds(now ?? DateTime.now()), 'names': kept});
}

/// Names for single stretches of speech while a meeting is being recorded. Only a clear match gets
/// a name; anyone else stays unnamed (the final transcript sorts them out).
class LiveNames {
  LiveNames([String? lib]) {
    for (final person in people(lib).values) {
      final cs = person.centers;
      final m = Float32List(cs.length * cs[0].length);
      for (var i = 0; i < cs.length; i++) {
        m.setAll(i * cs[0].length, cs[i]);
      }
      _people.add((person.name, m, cs.length, cs[0].length));
    }
  }
  final _people = <(String, Float32List, int, int)>[];

  bool get isNotEmpty => _people.isNotEmpty;

  String? name(List<double> voicePrint, double seconds) {
    if (seconds < liveLeast || _people.isEmpty) return null;
    final x = unit32(voicePrint);
    final ranked = <(double, String)>[];
    for (final (n, m, rows, dim) in _people) {
      final sims = sgemv(m, rows, dim, x)..sort((a, b) => b.compareTo(a));
      ranked.add((sims.length == 1 ? sims[0] : f32(f32(sims[0] + sims[1]) / 2), n));
    }
    ranked.sort((a, b) {
      final c = b.$1.compareTo(a.$1);
      return c != 0 ? c : b.$2.compareTo(a.$2);
    });
    final best = ranked[0].$1;
    final runnerUp = ranked.length > 1 ? ranked[1].$1 : -1.0;
    return best >= liveMatch && best - runnerUp >= liveMargin ? ranked[0].$2 : null;
  }
}

/// Flutter can use a repeated, unambiguous match without asking for confirmation.
/// Keep the score in guessed so no app can learn from its own predictions.
bool _automatic(Voice voice, Person person, Iterable<Person> library, String meeting) {
  if (voice.seconds < 30 || voice.idx.length < 3) return false;
  final support = <String, double>{};
  for (var i = 0; i < person.samples.length; i++) {
    final sample = person.samples[i];
    final id = sample['meeting'];
    if (id is! String || id.isEmpty || id == meeting ||
        sample['seconds'] is! num || (sample['seconds'] as num) < leastSpeech) {
      continue;
    }
    final sim = sdot(voice.center, 0, person.centers[i], 0, voice.center.length);
    if (sim.isFinite && sim >= .78 && sim > (support[id] ?? 0)) support[id] = sim;
  }
  if (support.length < 2) return false;
  final scores = support.values.toList()..sort((a, b) => b.compareTo(a));
  final mean = _mean2(scores);
  if (mean < .84) return false;
  // Also check already named people. A split speaker can sound like a second person.
  for (final other in library) {
    if (identical(person, other)) continue;
    final rival = personScore(voice.center, other);
    if (!rival.isFinite || mean - rival < .12) return false;
  }
  return true;
}

/// voices.recognize: {speaker: (name, score)} for voices that clearly belong to someone in the
/// library. Each person gets at most one voice, only voices with enough speech are named, and
/// skipNames (people already named in this meeting) are left out.
Map<int, (String, double)> recognize(Map<int, Voice> voices,
    {Iterable<String> skipNames = const [],
    String? lib,
    Map<String, Person>? library,
    Map<String, String>? automatic,
    String? meeting,
    double match = match,
    double margin = margin,
    double least = leastSpeech}) {
  final skip = skipNames.toSet();
  final all = (library ?? people(lib)).values;
  final known = [for (final x in all) if (!skip.contains(x.name)) x];
  final spk = [for (final e in voices.entries) if (e.value.seconds >= least) e.key];
  if (known.isEmpty || spk.isEmpty) return {};
  final score = [for (final s in spk) [for (final x in known) personScore(voices[s]!.center, x)]];
  final out = <int, (String, double)>{};
  for (final (r, c) in linearSumAssignment([for (final row in score) [for (final v in row) -v]])) {
    var runnerUp = -1.0;
    var any = false;
    for (var k = 0; k < score[r].length; k++) {
      if (k == c) continue;
      if (!any || score[r][k] > runnerUp) runnerUp = score[r][k];
      any = true;
    }
    if (score[r][c] >= match && score[r][c] - runnerUp >= margin) {
      out[spk[r]] = (known[c].name, pyRound(score[r][c], 3));
      if (automatic != null && meeting != null &&
          _automatic(voices[spk[r]]!, known[c], all, meeting)) {
        automatic['${spk[r]}'] = known[c].name;
      }
    }
  }
  return out;
}

// ---------------------------------------------------------------- learning

/// voices.learn: bring the library in line with this meeting's names: add or update everyone named
/// or confirmed, and drop this meeting from anyone no longer named in it. Returns names learned.
/// [prints] defaults to the meeting's voiceprints.npz; [now] and [computer] are for tests.
List<String> learn(String folder, Map<String, dynamic> data,
    {String? lib, String? computer, DateTime? now, Prints? prints}) {
  final library = lib ?? libraryDir();
  final got = prints ?? loadPrints(folder);
  final meeting = p.basename(folder);
  final guessed = (data['guessed'] as Map?) ?? {};
  final named = <int, String>{};
  for (final e in ((data['names'] as Map?) ?? {}).entries) {
    final n = e.value as String?;
    if (n != null && pyStrip(n).isNotEmpty && !guessed.containsKey(e.key)) named[int.parse(e.key as String)] = pyStrip(n);
  }
  final learned = <String>[];
  if (got != null && named.isNotEmpty) {
    final voices = voicesIn((data['words'] as List?) ?? [], got);
    final byName = <String, List<int>>{};
    for (final e in named.entries) {
      if (voices.containsKey(e.key)) (byName[e.value] ??= []).add(e.key); // one person split over two speakers
    }
    for (final e in byName.entries) {
      final name = e.key, group = e.value;
      final idx = [for (final s in group) ...voices[s]!.idx];
      var seconds = 0.0;
      for (final s in group) {
        seconds += voices[s]!.seconds;
      }
      final long = idx.where((i) => got.secs(i) >= minRun).toList();
      final center = weightedCenter(got, long.isNotEmpty ? long : idx);
      // longest first; ties in the order of idx (numpy's default argsort may order ties otherwise)
      final order = List<int>.generate(idx.length, (k) => k);
      final neg = [for (final i in idx) -got.secs(i)];
      order.sort((a, b) {
        final c = neg[a].compareTo(neg[b]);
        return c != 0 ? c : a.compareTo(b);
      });
      final keep = [for (final k in order.take(keepPrints)) idx[k]];
      final person = p.join(library, keyOf(name));
      if (!File(p.join(person, 'person.json')).existsSync()) _write(p.join(person, 'person.json'), {'name': name});
      _write(p.join(person, '$meeting.json'), {
        'version': 1,
        'name': name,
        'meeting': meeting,
        'title': data.containsKey('title') ? data['title'] : '',
        'model': model,
        'seconds': pyRound(seconds, 1),
        'runs': idx.length,
        'center': [for (final x in center) npRound32(x, 5)],
        'prints': [
          for (final i in keep) [for (var j = 0; j < got.dim; j++) npRound32(got.prints[i * got.dim + j], 4)]
        ],
        'spans': [
          for (final i in keep) [npRound32(got.start(i), 2), npRound32(got.end(i), 2)]
        ],
        'saved': isoSeconds(now ?? DateTime.now()),
        'computer': computer ?? Platform.localHostname,
      });
      learned.add(name);
    }
  }
  final current = {for (final n in learned) keyOf(n)};
  final libDir = Directory(library);
  if (libDir.existsSync()) {
    for (final person in libDir.listSync().whereType<Directory>()) {
      final f = File(p.join(person.path, '$meeting.json'));
      if (!f.existsSync() || current.contains(p.basename(person.path))) continue;
      f.deleteSync();
      final left = person
          .listSync()
          .whereType<File>()
          .where((x) => x.path.endsWith('.json') && p.basename(x.path) != 'person.json');
      if (left.isEmpty) {
        try {
          person.deleteSync(recursive: true);
        } catch (_) {}
      }
    }
  }
  return learned;
}
