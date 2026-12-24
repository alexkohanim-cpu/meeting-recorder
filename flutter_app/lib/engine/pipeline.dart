// engine.process and engine.respeak in Dart: the whole transcription, and Redo speakers, with the
// same steps in the same order as the Python app, so both write the same transcript.json.
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'audio.dart';
import 'flac.dart';
import 'naming.dart';
import 'plain_error.dart';
import 'recognizer.dart';
import 'speakers.dart';
import 'transcript.dart';
import 'voice_check.dart' show forgetCheckCopies;
import 'voices.dart' as voices;

typedef Report = void Function(String stage, double fraction);

/// engine.load: the meeting's audio as 16-bit samples (audio.flac, audio.wav, or raw recorder tracks).
Int16List loadAudio16(String folder) {
  final wav = File(p.join(folder, 'audio.wav'));
  final flac = File(p.join(folder, 'audio.flac'));
  if (flac.existsSync()) return readAudio16(flac.path);
  if (wav.existsSync()) return readWav(wav.path).samples;
  final tracks = [
    for (final name in ['mic.pcm', 'computer.pcm'])
      if (File(p.join(folder, name)).existsSync()) readPcm(p.join(folder, name))
  ];
  if (tracks.isEmpty) throw PlainError('This meeting has no recording, so it cannot get a transcript. If another device recorded it, share the recording from there.');
  final n = tracks.map((t) => t.length).reduce((a, b) => a > b ? a : b);
  final mix = Int16List(n);
  for (var i = 0; i < n; i++) {
    var s = 0;
    for (final t in tracks) {
      if (i < t.length) s += t[i];
    }
    mix[i] = s.clamp(-32768, 32767);
  }
  return mix;
}

voices.Prints printsOf(Speakers s) {
  final dim = s.prints.isEmpty ? 192 : s.prints.first.length;
  final flat = Float32List(s.prints.length * dim);
  for (var i = 0; i < s.prints.length; i++) {
    for (var j = 0; j < dim; j++) {
      flat[i * dim + j] = s.prints[i][j];
    }
  }
  final spans = Float32List(s.spans.length * 2);
  for (var i = 0; i < s.spans.length; i++) {
    spans[2 * i] = s.spans[i].$1;
    spans[2 * i + 1] = s.spans[i].$2;
  }
  return voices.Prints(flat, spans, dim, s.prints);
}

List<Map<String, dynamic>> wordMaps(List<Word> words) =>
    [for (final w in words) {'t': w.t, 'end': w.end, 'w': w.w, 'spk': w.spk}];

/// engine.save: keep what is there (title etc.), replace the reading. [voiceCheck]: from voiceCheckJson, when these
/// speakers were checked. An earlier check was about the speakers that are replaced here, and so was its Undo.
void saveReading(String folder, double seconds, List words, List segments, Map names, String model, Map guessed, [Map<String, String> automatic = const {}, Map<String, dynamic>? voiceCheck]) {
  final path = p.join(folder, 'transcript.json');
  final data = File(path).existsSync() ? readTranscript(folder) : <String, dynamic>{};
  data.remove('automaticNames');
  data.remove('voiceCheck');
  data.addAll({
    if (automatic.isNotEmpty) 'automaticNames': automatic,
    'seconds': seconds,
    'model': model,
    'names': names,
    'guessed': guessed,
    'turns': turnsOf(words),
    'segments': segments,
    'words': words,
    'tidied': data['tidied'] ?? 0,
    'voiceCheck': ?voiceCheck,
  });
  writeTranscript(folder, data);
  forgetCheckCopies(folder);
}

/// The naming half of engine.tell_apart after the speakers are set: tidy short bits, save the voice
/// prints, recognise unnamed voices from the library (from the prints as saved).
(List, Map<int, (String, double)>) _afterSpeakers(String folder, List words, Speakers s, Map<String, dynamic> typed, Map<String, String> automatic) {
  List segments = s.segments;
  if (tidyWords(words) > 0) segments = segmentsOfWords(words);
  voices.savePrints(folder, printsOf(s));
  final pr = voices.loadPrints(folder)!;
  final found = voices.voicesIn(words, pr);
  final unnamed = {for (final e in found.entries) if (!typed.containsKey('${e.key}')) e.key: e.value};
  return (segments, voices.recognize(unnamed, automatic: automatic, meeting: p.basename(folder), skipNames: typed.values.cast<String>()));
}

/// engine.process: words, the second reading that fills skipped phrases, who said what, tidying,
/// the voice library's suggestions, introductions, transcript.md.
void process(String folder, String models, {int people = 0, int threads = 6, Report? report}) {
  final q = loadAudio16(folder);
  final seconds = q.length / rate;
  final fill = missingModels(models, fillFolder).isEmpty;
  final share = fill ? 0.45 : 0.8;
  var rec = Recognizer(models, threads: threads);
  List<Word> ws;
  try {
    ws = rec.words(q, (f) {
      report?.call('Writing the transcript', f * share);
      return true;
    })!;
  } finally {
    rec.free(); // also when the job is stopped halfway (report throws)
  }
  var model = asrName;
  if (fill) {
    rec = Recognizer(models, threads: threads, folder: fillFolder);
    final List<Word> other;
    try {
      other = rec.words(q, (f) {
        report?.call('Checking for missed words', share + f * 0.35);
        return true;
      })!;
    } finally {
      rec.free();
    }
    ws = fillGaps(ws, other);
    model += '+gaps-from-v2';
  }
  final s = tellApart(q, ws, models, people: people, threads: threads,
      progress: (stage, f) => report?.call(stage, 0.8 + f * 0.18));
  final words = wordMaps(ws);
  if (words.isEmpty) {
    saveReading(folder, seconds, words, s.segments, {}, model, {});
  } else {
    final automatic = <String, String>{};
    final (segments, guesses) = _afterSpeakers(folder, words, s, {}, automatic);
    final (names, guessed) = withGuesses({}, guesses);
    saveReading(folder, seconds, words, segments, names, model, guessed, automatic);
  }
  report?.call('Finding introductions', 0.99);
  introduce(folder);
  render(folder);
}

/// engine.respeak (Redo speakers): keep the words, sort out the speakers again (for example with
/// the real head count); a typed name follows the voice that has most of its words.
void respeak(String folder, String models, {int people = 0, int threads = 6, Report? report}) {
  final old = readTranscript(folder);
  if (((old['words'] as List?) ?? []).isEmpty) return process(folder, models, people: people, threads: threads, report: report);
  for (final name in ['transcript.json', 'transcript.md']) {
    final keep = File(p.join(folder, name.replaceFirst('.', '-first.')));
    final src = File(p.join(folder, name));
    if (src.existsSync() && !keep.existsSync()) {
      src.copySync(keep.path);
      keep.setLastModifiedSync(src.lastModifiedSync());
    }
  }
  final q = loadAudio16(folder);
  final words = [for (final w in old['words'] as List) Map<String, dynamic>.from(w as Map)];
  final before = [for (final w in words) (w['spk'] as num).toInt()];
  final ws = [for (final w in words) Word((w['t'] as num).toDouble(), (w['end'] as num).toDouble(), w['w'] as String)];
  final s = tellApart(q, ws, models, people: people, threads: threads,
      progress: (stage, f) => report?.call(stage, f * 0.98));
  for (var i = 0; i < words.length; i++) {
    words[i]['spk'] = ws[i].spk;
  }
  // _afterSpeakers tidies first, as respeak does before counting shared words.
  List segments = s.segments;
  if (tidyWords(words) > 0) segments = segmentsOfWords(words);
  voices.savePrints(folder, printsOf(s));
  final pr = voices.loadPrints(folder)!;
  final shared = <(int, int), int>{}; // (old speaker, new speaker) -> words in common
  for (var i = 0; i < words.length; i++) {
    final key = (before[i], (words[i]['spk'] as num).toInt());
    shared[key] = (shared[key] ?? 0) + 1;
  }
  final guessedOld = (old['guessed'] as Map?) ?? {};
  final typed = {
    for (final e in ((old['names'] as Map?) ?? {}).entries)
      if (!guessedOld.containsKey(e.key)) '${e.key}': e.value
  };
  final names = <String, dynamic>{};
  final taken = <Object?>{};
  final order = shared.entries.toList();
  // Python: sorted(shared.items(), key=lambda kv: -kv[1]), stable over insertion order
  final idx = List<int>.generate(order.length, (i) => i)
    ..sort((a, b) {
      final c = order[b].value.compareTo(order[a].value);
      return c != 0 ? c : a.compareTo(b);
    });
  for (final i in idx) {
    final (a, b) = order[i].key;
    final name = typed['$a'];
    if (name != null && !taken.contains(name) && !names.containsKey('$b')) {
      names['$b'] = name;
      taken.add(name);
    }
  }
  final found = voices.voicesIn(words, pr);
  final unnamed = {for (final e in found.entries) if (!names.containsKey('${e.key}')) e.key: e.value};
  final automatic = <String, String>{};
  final (named, guessed) = withGuesses(names, voices.recognize(unnamed, automatic: automatic, meeting: p.basename(folder), skipNames: names.values.cast<String>()));
  saveReading(folder, q.length / rate, words, segments, named, (old['model'] as String?) ?? asrName, guessed, automatic);
  report?.call('Finding introductions', 0.99);
  introduce(folder);
  render(folder);
}
