// Who said what (speakers.py, and the speaker half of engine.tell_apart): voice-print short runs of
// words, group the prints, give every word a speaker. Ported step for step, with numpy's and scipy's
// arithmetic spelled out in numerics.dart, so the same words and prints give the same speakers as the
// desktop app. Settings were chosen there on real meetings plus public recordings (2 to 15+ people).
// One thing is different here: which part of the sound a print is made from ([windows]). It goes together
// with the second look in again.dart, which the desktop app has not either: alone it made one meeting worse.
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;
import 'audio.dart';
import 'numerics.dart';
import 'recognizer.dart' show voiceModel;
import 'transcript.dart';

const threshold = 0.8; // automatic count: voices further apart than this (cosine) stay separate
const minLong = 1.0; // seconds; only runs at least this long are used to find the voices
const minShare = 0.005; // a group with less of the speech than this is noise, not a person
const forcedShare = 0.02; // the same bar when the number of people was given
const most = 15;
const presenceWeight = 1.0; // how much a voice's nearby speech counts when a short bit is unclear (0 = off)
const presenceWidth = 300.0; // seconds; what "nearby" means

typedef Span = (double, double);
typedef SpeakerProgress = void Function(String stage, double fraction);

bool _endsSentence(String w) => w.endsWith('.') || w.endsWith('?') || w.endsWith('!');

/// speakers.units: runs of word indexes with no real pause or sentence end; usually one speaker each.
List<List<int>> units(List<Word> words, {double gap = 0.4, double longest = 8.0}) {
  final out = <List<int>>[];
  var cur = <int>[0];
  for (var i = 1; i < words.length; i++) {
    final prev = words[i - 1];
    if (words[i].t - prev.end > gap || _endsSentence(prev.w) || words[i].t - words[cur[0]].t > longest) {
      out.add(cur);
      cur = <int>[];
    }
    cur.add(i);
  }
  out.add(cur);
  return out;
}

const _quiet = 0.3; // seconds before the first and after the last word
const _leastWindow = 1.6; // seconds; a print of less says little about a voice

/// What the voice model hears of each run of words: from just before its first word to just after the last one is
/// really over ([spokenEnd]: with a late full stop the next person was in it too), and some more around a short one.
/// [asPython]: as speakers.embed has it, only for comparing the two (tool/, test/speakers_test.dart).
List<Span> windows(List<Word> words, {bool asPython = false}) => [
      for (final run in units(words))
        if (asPython) (words[run.first].t - 0.1, words[run.last].end + 0.2) else _window(words, run),
    ];

Span _window(List<Word> words, List<int> run) {
  final from = words[run.first].t - _quiet, to = _over(words, run) + _quiet;
  if (to - from >= _leastWindow) return (from, to);
  final middle = (from + to) / 2;
  return (middle - _leastWindow / 2, middle + _leastWindow / 2);
}

double _over(List<Word> words, List<int> run) => [for (final i in run) spokenEnd(words[i].t, words[i].end, words[i].w)].reduce(math.max);

/// When each run was said. This is saved with its print: the voice library counts seconds of speech, not of quiet.
List<Span> spokenSpans(List<Word> words) => [for (final run in units(words)) (words[run.first].t - 0.1, _over(words, run) + 0.2)];

/// The voice model file in the models folder (engine.VOICE_MODEL).
String voiceModelPath(String models) => p.join(models, voiceModel);

/// speakers.embed: one unit-length voice print (double precision) per run of words, and what it was made from
/// ([windows]). [audio] is already normalized (see [tellApart]). Call bindSherpa() first.
(List<Float64List>, List<Span>) embed(Audio audio, List<Word> words, String model,
    {SpeakerProgress? progress, int threads = 6, bool asPython = false}) {
  final ex = so.SpeakerEmbeddingExtractor(
      config: so.SpeakerEmbeddingExtractorConfig(model: model, numThreads: threads, debug: false));
  final prints = <Float64List>[];
  final spans = windows(words, asPython: asPython);
  try {
  for (var n = 0; n < spans.length; n++) {
    if (n % 20 == 0) progress?.call('Telling speakers apart', n / spans.length);
    final (a, b) = spans[n];
    var piece = _slice(audio, math.max((a * rate).toInt(), 0), (b * rate).toInt());
    if (piece.length < rate ~/ 2) {
      // pad very short runs from their surroundings
      final mid = ((a + b) / 2 * rate).toInt();
      piece = _slice(audio, math.max(mid - rate ~/ 4, 0), mid + rate ~/ 4);
    }
    if (piece.length > rate * 19) piece = Float32List.sublistView(piece, 0, rate * 19);
    final stream = ex.createStream();
    stream.acceptWaveform(samples: piece, sampleRate: rate);
    stream.inputFinished();
    final raw = ex.compute(stream);
    stream.free();
    final v = Float64List(raw.length);
    for (var i = 0; i < raw.length; i++) {
      v[i] = raw[i];
    }
    final norm = math.sqrt(ddotHaswell(v, v)) + 1e-9; // np.linalg.norm(v) is BLAS ddot
    for (var i = 0; i < v.length; i++) {
      v[i] = v[i] / norm;
    }
    prints.add(v);
  }
  } finally {
    ex.free(); // also when the job is stopped halfway
  }
  return (prints, spans);
}

/// Python's audio[lo:hi] (clipped to the recording).
Float32List _slice(Audio audio, int lo, int hi) {
  final s = math.min(math.max(lo, 0), audio.length);
  final e = math.min(math.max(hi, s), audio.length);
  return audio.slice(s, e);
}

/// speakers.centers: speech-weighted mean print of each group in [ids], unit length.
List<Float64List> centers(List<Float64List> x, List<int> lab, List<double> weight, List<int> ids) {
  final dim = x.isEmpty ? 0 : x[0].length;
  return [
    for (final id in ids)
      () {
        final c = Float64List(dim);
        for (var r = 0; r < x.length; r++) {
          if (lab[r] != id) continue;
          final row = x[r], w = weight[r];
          for (var d = 0; d < dim; d++) {
            c[d] += row[d] * w;
          }
        }
        final sq = Float64List(dim);
        for (var d = 0; d < dim; d++) {
          sq[d] = c[d] * c[d];
        }
        final norm = math.sqrt(pairwiseSum(sq)) + 1e-9;
        for (var d = 0; d < dim; d++) {
          c[d] = c[d] / norm;
        }
        return c;
      }(),
  ];
}

List<int> _unique(List<int> lab) => (lab.toSet().toList()..sort());

/// What group() decided, for checking it against Python and for later steps.
class GroupTrace {
  List<int> used = []; // indexes of the runs used to find the voices
  List<int> firstCut = []; // fcluster at the threshold, per used run
  List<int> finalLab = []; // the voice of each used run after the moves
}

/// speakers.group: each run's similarity to every voice found, rows = runs, columns = voices.
/// [cut] is the automatic-count threshold (combine.features passes a smaller one with the seat).
List<Float64List> group(List<Float64List> x, List<Span> spans, {int people = 0, GroupTrace? trace, double cut = threshold}) {
  final seconds = [for (final (a, b) in spans) b - a];
  var used = [
    for (var i = 0; i < x.length; i++)
      if (seconds[i] >= minLong) i,
  ];
  if (used.length < 2) used = List.generate(x.length, (i) => i);
  trace?.used = used;
  if (x.length < 2 || people == 1) return [for (var i = 0; i < x.length; i++) Float64List(1)..[0] = 1.0];
  final xl = [for (final i in used) x[i]];
  final weight = Float64List.fromList([for (final i in used) seconds[i]]);
  final tree = linkageAverage(cosineDistances(xl), xl.length);

  // Groups holding enough speech to be a person, largest first.
  List<int> big(List<int> lab, double share) {
    final all = pairwiseSum(weight);
    final ids = _unique(lab);
    final total = <int, double>{};
    for (final i in ids) {
      final mine = <double>[
        for (var r = 0; r < lab.length; r++)
          if (lab[r] == i) weight[r],
      ];
      total[i] = pairwiseSum(mine) / all;
    }
    final order = _stableSortDescending(ids, total);
    final out = [
      for (final i in order)
        if (total[i]! >= share) i,
    ];
    return out.isNotEmpty ? out : order.take(1).toList();
  }

  List<int> lab = fclusterDistance(tree, xl.length, cut);
  trace?.firstCut = List.of(lab);
  var good = big(lab, minShare);
  if (people > 0 && good.length < people) {
    // cut finer until enough groups are big enough to be people
    for (var n = people; n <= math.min(4 * people + 10, xl.length); n++) {
      final finer = fclusterMaxclust(tree, xl.length, n);
      final found = big(finer, forcedShare);
      if (found.length > good.length) {
        // never end up with fewer voices than the automatic count
        lab = finer;
        good = found;
      }
      if (good.length >= people) break;
    }
  }
  good = good.take(people > 0 ? people : most).toList(); // more voices than people: keep the ones who talk most
  final keep = [
    for (var r = 0; r < lab.length; r++)
      if (good.contains(lab[r])) r,
  ];
  final c = centers([for (final r in keep) xl[r]], [for (final r in keep) lab[r]], [for (final r in keep) weight[r]], good);
  lab = [for (final row in matmulT(xl, c)) good[argmax(row)]];
  for (var round = 0; round < 3; round++) {
    // let every run move to the nearest voice
    final ids = _unique(lab);
    lab = [for (final row in matmulT(xl, centers(xl, lab, weight, ids))) ids[argmax(row)]];
  }
  trace?.finalLab = lab;
  return matmulT(x, centers(xl, lab, weight, _unique(lab)));
}

/// Python's sorted(ids, key=total.get, reverse=True): largest first, ties keep their order.
List<int> _stableSortDescending(List<int> ids, Map<int, double> total) {
  final idx = List.generate(ids.length, (i) => i);
  idx.sort((a, b) {
    final x = total[ids[a]]!, y = total[ids[b]]!;
    if (x > y) return -1;
    if (y > x) return 1;
    return a - b;
  });
  return [for (final i in idx) ids[i]];
}

/// speakers.per_word: blend the runs covering each word, then let each sentence agree on one speaker.
List<int> perWord(List<Word> words, List<Span> spans, List<Float64List> sim) {
  final k = sim.isEmpty ? 1 : sim[0].length;
  final t = [for (final w in words) (w.t + w.end) / 2];
  final score = List.generate(words.length, (_) => Float64List(k));
  final mid = [for (final (a, b) in spans) (a + b) / 2];
  final soft = [
    for (final row in sim)
      () {
        final e = Float64List(k);
        for (var c = 0; c < k; c++) {
          e[c] = math.exp(10 * row[c]);
        }
        final s = pairwiseSum(e);
        for (var c = 0; c < k; c++) {
          e[c] = e[c] / s;
        }
        return e;
      }(),
  ];
  for (var u = 0; u < spans.length; u++) {
    final (a, b) = spans[u];
    final lohi = searchSortedLeft(t, [a, b]);
    final lo = lohi[0], hi = lohi[1];
    if (hi > lo) {
      final reach = (b - a) / 2 + 0.3;
      for (var i = lo; i < hi; i++) {
        final near = math.max(1 - (t[i] - mid[u]).abs() / reach, 0.1);
        final row = score[i], s = soft[u];
        for (var c = 0; c < k; c++) {
          row[c] += s[c] * near;
        }
      }
    }
  }
  for (var i = 0; i < words.length; i++) {
    if (pairwiseSum(score[i]) == 0) {
      var best = 0;
      for (var u = 1; u < mid.length; u++) {
        if ((mid[u] - t[i]).abs() < (mid[best] - t[i]).abs()) best = u;
      }
      score[i].setAll(0, soft[best]);
    }
  }
  if (presenceWeight != 0) {
    final near = presence(spans, sim, t);
    for (var i = 0; i < words.length; i++) {
      final row = score[i];
      final s = pairwiseSum(row) + 1e-9;
      for (var c = 0; c < k; c++) {
        row[c] = row[c] / s * _power(near[i][c], presenceWeight);
      }
    }
  }
  for (final run in units(words, gap: 0.7, longest: 30)) {
    final sum = Float64List(k);
    for (final i in run) {
      for (var c = 0; c < k; c++) {
        sum[c] += score[i][c];
      }
    }
    for (final i in run) {
      score[i].setAll(0, sum);
    }
  }
  return smooth(words, [for (final row in score) argmax(row)]);
}

double _power(double x, double e) => e == 1.0 ? x : math.pow(x, e).toDouble();

/// speakers.presence: for each time in t, each voice's share of the clear speech (runs of 1.5 s or
/// more) around it, so someone in the room for two minutes doesn't collect a stray "yeah" far away.
List<Float64List> presence(List<Span> spans, List<Float64List> sim, List<double> t) {
  final k = sim.isEmpty ? 1 : sim[0].length;
  final secs = [for (final (a, b) in spans) b - a];
  final who = [for (final row in sim) argmax(row)];
  final mid = [for (final (a, b) in spans) (a + b) / 2];
  final near = List.generate(t.length, (_) => Float64List(k));
  for (var c = 0; c < k; c++) {
    final m = [
      for (var u = 0; u < spans.length; u++)
        if (secs[u] >= 1.5 && who[u] == c) u,
    ];
    if (m.isEmpty) continue;
    final terms = Float64List(m.length);
    for (var i = 0; i < t.length; i++) {
      for (var j = 0; j < m.length; j++) {
        final d = (t[i] - mid[m[j]]) / presenceWidth;
        terms[j] = math.exp(-0.5 * d * d) * secs[m[j]];
      }
      near[i][c] = pairwiseSum(terms);
    }
  }
  for (final row in near) {
    for (var c = 0; c < k; c++) {
      row[c] += 1.0; // about a second of speech each: nobody is ruled out completely
    }
    final s = pairwiseSum(row);
    for (var c = 0; c < k; c++) {
      row[c] = row[c] / s;
    }
  }
  return near;
}

/// speakers.smooth: a word or two flipping to another voice inside someone's sentence is noise.
List<int> smooth(List<Word> words, List<int> who) {
  final cuts = [
    0,
    for (var i = 1; i < who.length; i++)
      if (who[i] != who[i - 1]) i,
    who.length,
  ];
  for (var j = 1; j + 2 < cuts.length; j++) {
    final a = cuts[j], b = cuts[j + 1];
    if (b - a <= 2 &&
        who[a - 1] == who[b] &&
        words[b - 1].end - words[a].t < 1.5 &&
        !_endsSentence(words[a - 1].w) &&
        words[a].t - words[a - 1].end < 1.5 &&
        words[b].t - words[b - 1].end < 1.5) {
      for (var i = a; i < b; i++) {
        who[i] = who[b];
      }
    }
  }
  return who;
}

/// What assignWithPrints found: the segments, and the voice prints with when each was said
/// (for the voice library, introductions and the second look, as engine.tell_apart passes them on).
class Speakers {
  Speakers(this.segments, this.prints, this.spans);
  final List<List<num>> segments;
  final List<Float64List> prints;
  final List<Span> spans;
}

/// speakers.assign_with_prints: set every word's speaker (people = 0 lets the voices decide how many).
Speakers assignWithPrints(Audio audio, List<Word> words, String model,
    {int people = 0, SpeakerProgress? progress, int threads = 6, GroupTrace? trace, bool asPython = false}) {
  if (words.isEmpty) return Speakers([], [], []);
  final (x, spans) = embed(audio, words, model, progress: progress, threads: threads, asPython: asPython);
  final found = people == 1 ? List.filled(words.length, 0) : perWord(words, spans, group(x, spans, people: people, trace: trace));
  final number = <int, int>{}; // in order of appearance
  for (var i = 0; i < words.length; i++) {
    words[i].spk = number.putIfAbsent(found[i], () => number.length);
  }
  return Speakers(segmentsOf(words), x, asPython ? spans : spokenSpans(words));
}

/// The speaker half of engine.tell_apart: level the whole recording as engine.normalize does, then
/// assign speakers. The second look, the voice library and introductions run on the result (voice_check/voices/intros).
Speakers tellApart(Int16List audio, List<Word> words, String models,
    {int people = 0, SpeakerProgress? progress, int threads = 6, GroupTrace? trace, bool asPython = false}) {
  return assignWithPrints(Levelled(audio), words, voiceModelPath(models),
      people: people, progress: progress, threads: threads, trace: trace, asPython: asPython);
}
