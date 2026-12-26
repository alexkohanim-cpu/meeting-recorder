// engine.process and engine.respeak in Dart: the whole transcription, and Redo speakers, with the same steps in
// the same order as the Python app, except for one: where that tidies short bits, this one looks again at who said
// what (voice_check.dart), so its transcript.json has other speakers here and there. The words are the same.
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
import 'voice_check.dart' show forgetCheckCopies, keepByHand, lookAtVoices, voiceCheckJson;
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

/// The rest of engine.tell_apart once every word has a speaker: a second look at them, the voice prints for the
/// library, names for the voices it knows (from the prints as saved), and it is all in the transcript. Not yet the
/// introductions. [typed]: names a person typed, with the voices they have now. [heard]: the prints to look at, when
/// those of [s] are not all there is. [look] false: only for comparing with the Python app, which has tidied then.
void saveSpeakers(String folder, List<Map<String, dynamic>> words, Speakers s,
    {required double seconds, required String model, Map<String, dynamic> typed = const {}, int people = 0,
    List<Float64List>? heard, bool look = true, Report? report}) {
  final data = {'words': words, 'names': {...typed}};
  Map<String, dynamic>? check;
  if (look) {
    report?.call('Checking who said what', 0.98);
    final found = lookAtVoices(data, heard ?? s.prints, people: people);
    var moved = 0;
    for (final (i, w) in words.indexed) {
      if (w['spk'] != found.speakers[i]) moved++;
      w['spk'] = found.speakers[i];
    }
    check = voiceCheckJson(words, stretches: found.stretches, moved: moved, questions: found.questions);
  }
  voices.savePrints(folder, printsOf(s));
  final pr = voices.loadPrints(folder)!, names = data['names'] as Map<String, dynamic>;
  final unnamed = {for (final e in voices.voicesIn(words, pr).entries) if (!names.containsKey('${e.key}')) e.key: e.value};
  final automatic = <String, String>{};
  final (named, guessed) = withGuesses(names, voices.recognize(unnamed, automatic: automatic, meeting: p.basename(folder), skipNames: names.values.cast<String>()));
  saveReading(folder, seconds, words, segmentsOfWords(words), named, model, guessed, automatic, check);
}

/// engine.process: words, the second reading that fills skipped phrases, who said what,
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
    saveSpeakers(folder, words, s, seconds: seconds, model: model, people: people, report: report);
  }
  report?.call('Finding introductions', 0.99);
  introduce(folder);
  render(folder);
}

/// engine.respeak (Redo speakers): keep the words, sort out the speakers again (for example with
/// the real head count); a typed name follows the voice that has most of its words, and words a person has put
/// right stay with whoever they were given to. [asPython]: only for comparing the two (tool/respeak_check.dart).
void respeak(String folder, String models, {int people = 0, int threads = 6, Report? report, bool asPython = false}) {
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
  final s = tellApart(q, ws, models, people: people, threads: threads, asPython: asPython,
      progress: (stage, f) => report?.call(stage, f * 0.98));
  for (var i = 0; i < words.length; i++) {
    words[i]['spk'] = ws[i].spk;
  }
  if (asPython) tidyWords(words);
  resort(folder, words, before, old, s, seconds: q.length / rate, people: people, look: !asPython, report: report);
  report?.call('Finding introductions', 0.99);
  introduce(folder);
  render(folder);
}

/// The names of Redo speakers, and saving it. [words] have their new speakers, [before] are those of [old].
void resort(String folder, List<Map<String, dynamic>> words, List<int> before, Map<String, dynamic> old, Speakers s,
    {required double seconds, int people = 0, bool look = true, Report? report}) {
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
  keepByHand(words, before, typed, names);
  saveSpeakers(folder, words, s, seconds: seconds, model: (old['model'] as String?) ?? asrName, typed: names, people: people, look: look, report: report);
}
