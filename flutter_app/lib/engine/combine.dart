// combine.py and engine.combine in Dart: a second recording of the same meeting (a phone at the other
// end of the table) lined up on the first one's clock, each stretch's words taken from the device that
// heard it better, and speakers told apart with both devices plus where each voice sits between them.
//
// Same steps, constants and order as Python. numpy's float32 arithmetic is followed where it decides
// something (loudness, levels, seat prints), and the clock-drift fit is the same closed form as
// combine.py's. The FFT cross-correlation cannot be bit-identical and is checked by its result (only
// its best lag is used; test/combine_test.dart).
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'audio.dart';
import 'import.dart';
import 'meeting_metadata.dart';
import 'naming.dart';
import 'numerics.dart';
import 'pipeline.dart';
import 'plain_error.dart';
import 'recognizer.dart';
import 'speakers.dart' as spk;
import 'transcript.dart';
import 'wav_writer.dart';

const hop = 160; // 10 ms loudness frames for alignment
const decide = 3.0; // dB: frameChoice's loudness rule (the words are chosen by fuseStretches)
const gap = 0.3; // s of silence in both readings that ends a stretch of speech
const levelWeight = 0.03; // mean log-probability per dB the second recording is louder than usual
const countWeight = 0.05; // per word one reading heard more than the other
const noWords = -9.0; // the mean log-probability of a reading that heard nothing in a stretch
const seatWeight = 0.25; // seat vs the two voice prints (each 1)
const seatRange = 15.0; // dB of level difference that maps to opposite ends of the table
const minConfidence = 0.3; // loudness patterns must line up at least this well
const seatLooser = 1.0;

final double _eps8 = f32(1e-8), _eps9 = f32(1e-9), _eps10 = f32(1e-10);

double _log10(double x) => math.log(x) / math.ln10;

/// Mean of squares of x[lo, lo + n) in float32, as numpy's (x ** 2).mean() on float32.
double _meanSquare32(List<double> x, int lo, int n, Float64List scratch) {
  for (var i = 0; i < n; i++) {
    scratch[i] = f32(x[lo + i] * x[lo + i]);
  }
  return f32(sum32(scratch, 0, n) / n);
}

/// combine.envelope: log loudness per 10 ms, standardised (float32).
Float32List envelope(Float32List x) {
  final n = x.length ~/ hop;
  final e = Float32List(n);
  final scratch = Float64List(hop);
  for (var i = 0; i < n; i++) {
    e[i] = f32(math.log(f32(_meanSquare32(x, i * hop, hop, scratch) + _eps8)));
  }
  final mean = f32(sum32(e) / n);
  final dev = Float64List(n);
  for (var i = 0; i < n; i++) {
    final d = f32(e[i] - mean);
    dev[i] = f32(d * d);
  }
  final std = f32(math.sqrt(f32(sum32(dev) / n)));
  final div = f32(std + _eps9);
  for (var i = 0; i < n; i++) {
    e[i] = f32(f32(e[i] - mean) / div);
  }
  return e;
}

/// In-place radix-2 complex FFT ([inverse] without the 1/n).
void _fft(Float64List re, Float64List im, {bool inverse = false}) {
  final n = re.length;
  for (var i = 1, j = 0; i < n; i++) {
    var bit = n >> 1;
    for (; j & bit != 0; bit >>= 1) {
      j ^= bit;
    }
    j ^= bit;
    if (i < j) {
      var t = re[i];
      re[i] = re[j];
      re[j] = t;
      t = im[i];
      im[i] = im[j];
      im[j] = t;
    }
  }
  for (var len = 2; len <= n; len <<= 1) {
    final ang = (inverse ? 2 : -2) * math.pi / len;
    final half = len >> 1;
    final wr = Float64List(half), wi = Float64List(half);
    for (var k = 0; k < half; k++) {
      wr[k] = math.cos(ang * k);
      wi[k] = math.sin(ang * k);
    }
    for (var i = 0; i < n; i += len) {
      for (var k = 0; k < half; k++) {
        final a = i + k, b = a + half;
        final xr = re[b] * wr[k] - im[b] * wi[k];
        final xi = re[b] * wi[k] + im[b] * wr[k];
        re[b] = re[a] - xr;
        im[b] = im[a] - xi;
        re[a] += xr;
        im[a] += xi;
      }
    }
  }
}

/// combine._xcorr_lag: the lag L (frames) maximising sum a[t] * b[t + L] per overlapping frame, over
/// every overlap of at least 30 s. Returns (lag, score).
(int, double) xcorrLag(Float32List a, Float32List b) {
  final n = a.length + b.length;
  var size = 1; // 1 << (n - 1).bit_length(): the power of two at or above n
  while (size < n) {
    size <<= 1;
  }
  final ar = Float64List(size), ai = Float64List(size), br = Float64List(size), bi = Float64List(size);
  for (var i = 0; i < a.length; i++) {
    ar[i] = a[i];
  }
  for (var i = 0; i < b.length; i++) {
    br[i] = b[i];
  }
  _fft(ar, ai);
  _fft(br, bi);
  for (var k = 0; k < size; k++) {
    final r = br[k] * ar[k] + bi[k] * ai[k]; // b * conj(a)
    final i = bi[k] * ar[k] - br[k] * ai[k];
    br[k] = r;
    bi[k] = i;
  }
  _fft(br, bi, inverse: true);
  var bestLag = 0;
  double? best;
  void consider(int lag, double val) {
    final overlap = math.max(1, math.min(a.length, math.min(b.length, math.min(b.length - lag, a.length + lag))));
    final score = overlap > 30 * 100 ? val / size / overlap : 0.0;
    if (best == null || score > best!) {
      best = score;
      bestLag = lag;
    }
  }

  for (var l = 0; l < b.length; l++) {
    consider(l, br[l]);
  }
  for (var l = -a.length + 1; l < 0; l++) {
    consider(l, br[size + l]);
  }
  return (bestLag, best ?? 0);
}

/// numpy.linspace(start, stop, num)
List<double> _linspace(double start, double stop, int num) {
  final step = (stop - start) / (num - 1);
  return [for (var i = 0; i < num; i++) i == num - 1 ? stop : i * step + start];
}

/// combine.align: (offset_s, rate, confidence) with b's time = offset_s + a's time * rate.
(double, double, double) align(Float32List a, Float32List b, {int windows = 6, int windowS = 180}) {
  final ea = envelope(a), eb = envelope(b);
  final (lag, conf) = xcorrLag(ea, eb);
  final t0 = math.max(0, -lag), t1 = math.min(ea.length, eb.length - lag);
  final pts = <(double, int)>[];
  final w = windowS * 100;
  if (t1 - t0 > 2 * w) {
    for (final c in _linspace(t0 + w / 2, t1 - w / 2, windows)) {
      final s = (c - w / 2).toInt();
      final lo = math.max(0, s + lag - 300), hi = math.min(eb.length, s + lag + w + 300);
      double? bestScore;
      var bestLag = 0;
      for (var k = lo; k < hi - w; k++) {
        final score = sdot(ea, s, eb, k, w) / w;
        if (bestScore == null || score > bestScore || (score == bestScore && k - s > bestLag)) {
          bestScore = score;
          bestLag = k - s;
        }
      }
      if (bestScore != null && bestScore > 0.3) pts.add((c, bestLag));
    }
  }
  if (pts.length >= 3) {
    // The least-squares line as combine.py computes it (closed form, sums in order).
    final n = pts.length;
    var mc = 0.0, ml = 0.0;
    for (final (c, l) in pts) {
      mc += c;
      ml += l;
    }
    mc /= n;
    ml /= n;
    var sxy = 0.0, sxx = 0.0;
    for (final (c, l) in pts) {
      sxy += (c - mc) * (l - ml);
      sxx += (c - mc) * (c - mc);
    }
    final slope = sxy / sxx, inter = ml - slope * mc;
    return (inter / 100.0, 1.0 + slope, conf);
  }
  return (lag / 100.0, 1.0, conf);
}

/// combine.warp: b on a's timeline (np.interp, silence where b did not record), float32.
Float32List warp(Float32List b, double offsetS, double rate, int n) {
  final out = Float32List(n);
  final base = offsetS * 16000, last = b.length - 1;
  for (var i = 0; i < n; i++) {
    final x = base + i * rate;
    if (x.isNaN || x < 0 || x > last) continue; // left = right = 0
    final j = x.floor();
    if (j >= last || x == j) {
      out[i] = b[j];
      continue;
    }
    final slope = b[j + 1] - b[j]; // xp spacing is exactly 1
    out[i] = slope * (x - j) + b[j];
  }
  return out;
}

/// combine.level_db: each span's level in dB.
Float64List levelDb(Float32List x, List<spk.Span> spans) {
  final out = Float64List(spans.length);
  for (var k = 0; k < spans.length; k++) {
    final (s, e) = spans[k];
    final lo = math.min((s * 16000).toInt(), x.length), hi = math.min((e * 16000).toInt(), x.length);
    if (hi <= lo) {
      out[k] = -100.0;
      continue;
    }
    out[k] = 10 * _log10(_meanSquare32(x, lo, hi - lo, Float64List(hi - lo)) + 1e-10);
  }
  return out;
}

/// numpy.percentile(x, q), method 'linear', as numpy 2 computes it.
double _percentile32(List<double> x, double q) {
  final s = List<double>.of(x)..sort();
  final n = s.length;
  final qq = q / 100;
  final virtual = n * qq + (1 + qq * (1 - 1 - 1)) - 1;
  final prev = virtual.floorToDouble();
  final gamma = virtual - prev;
  final i = prev.toInt().clamp(0, n - 1), j = (prev.toInt() + 1).clamp(0, n - 1);
  final a = s[i], b = s[j];
  final diff = f32(b - a);
  return gamma >= 0.5 ? b - diff * (1 - gamma) : a + diff * gamma;
}

/// numpy.median of float32 values.
double _median32(List<double> x) {
  final s = List<double>.of(x)..sort();
  final n = s.length;
  if (n.isOdd) return s[n ~/ 2];
  return f32(f32(s[n ~/ 2 - 1] + s[n ~/ 2]) / 2);
}

/// combine.frame_choice: per 0.2 s frame, true where the second recording is DECIDE dB louder than
/// usual, smoothed over about a second. Returns (choice, frame).
(List<bool>, double) frameChoice(Float32List a, Float32List b2, {double frame = 0.2, double smooth = 1.0}) {
  final h = (frame * 16000).toInt();
  final n = math.min(a.length, b2.length) ~/ h;
  final scratch = Float64List(h);
  double level(Float32List x, int i) => f32(10 * f32(_log10(f32(_meanSquare32(x, i * h, h, scratch) + _eps10))));
  final la = [for (var i = 0; i < n; i++) level(a, i)], lb = [for (var i = 0; i < n; i++) level(b2, i)];
  final loud = [for (var i = 0; i < n; i++) math.max(la[i], lb[i])];
  final bar = n == 0 ? 0.0 : _percentile32(loud, 40);
  var d = [for (var i = 0; i < n; i++) f32(lb[i] - la[i])];
  final speech = [for (var i = 0; i < n; i++) if (loud[i] > bar) d[i]];
  if (speech.isNotEmpty) {
    final m = _median32(speech);
    d = [for (final v in d) f32(v - m)];
  }
  final k = math.max(1, (smooth / frame).toInt());
  final kernel = List<double>.filled(k, 1 / k);
  final left = k ~/ 2;
  final out = <bool>[];
  for (var i = 0; i < n; i++) {
    final lo = math.max(0, i - left), hi = math.min(n, i - left + k);
    final v = ddotHaswell(d.sublist(lo, hi), kernel.sublist(lo - (i - left), hi - (i - left)));
    out.add(v > decide);
  }
  return (out, frame);
}

/// combine.fuse_words: words of a, except where the second recording is clearly better.
List<Map<String, dynamic>> fuseWords(List<Map<String, dynamic>> wordsA, List<Map<String, dynamic>> wordsB, List<bool> choice, double frame) {
  bool pick(Map<String, dynamic> w) {
    final i = (((w['t'] as num) + (w['end'] as num)) / 2 / frame).floor();
    return i >= 0 && i < choice.length && choice[i];
  }

  final out = [
    for (final w in wordsA)
      if (!pick(w)) Map<String, dynamic>.of(w)..remove('hand'), // everybody is told apart anew (see voice_check.dart)
    for (final w in wordsB)
      if (pick(w)) Map<String, dynamic>.of(w),
  ];
  final order = List<int>.generate(out.length, (i) => i)
    ..sort((x, y) {
      final c = (out[x]['t'] as num).compareTo(out[y]['t'] as num);
      return c != 0 ? c : x.compareTo(y); // Python's sort is stable
    });
  return [for (final i in order) out[i]];
}

/// v / (np.linalg.norm(v, axis=1) + 1e-9) for one row (float64, pairwise sum of squares).
Float64List _unit(List<double> v) {
  final sq = Float64List.fromList([for (final x in v) x * x]);
  final d = math.sqrt(pairwiseSum(sq)) + 1e-9;
  return Float64List.fromList([for (final x in v) x / d]);
}

/// combine.seat_prints: both voice prints and the seat, so cosine similarity is
/// (voice on a + voice on b + SEAT_WEIGHT * seat agreement) / (2 + SEAT_WEIGHT).
List<Float64List> seatPrints(List<Float64List> pa, List<Float64List> pb, Float64List la, Float64List lb) {
  final d = [for (var i = 0; i < la.length; i++) la[i] - lb[i]];
  final s = List<double>.of(d)..sort();
  final n = s.length;
  final med = n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
  final w = math.sqrt(seatWeight);
  return [
    for (var i = 0; i < d.length; i++)
      () {
        final theta = ((d[i] - med) / seatRange).clamp(-1.0, 1.0) * (math.pi / 2);
        return _unit([..._unit(pa[i]), ..._unit(pb[i]), w * math.cos(theta), w * math.sin(theta)]);
      }(),
  ];
}

/// combine.features (MODE "seat"): the vectors to group and the grouping threshold.
(List<Float64List>, double) features(List<Float64List> pa, List<Float64List> pb, Float64List la, Float64List lb) =>
    (seatPrints(pa, pb, la, lb), spk.threshold * 2 / (2 + seatWeight) * seatLooser);

/// What the second look at the voices hears: both devices, half each. Where one of them has no sound, because it was
/// started later or stopped earlier, the other counts for both: silence sounds the same whoever is talking.
List<Float64List> bothPrints(List<Float64List> pa, List<Float64List> pb, Float64List la, Float64List lb) {
  const silent = -90.0; // dB; the quietest room is above -70
  return [
    for (var i = 0; i < la.length; i++) _unit([...(la[i] > silent ? pa : pb)[i], ...(lb[i] > silent ? pb : pa)[i]]),
  ];
}

/// The first half of engine.combine, on the app's main isolate (the system decoders answer there):
/// [second] (any recording, or a phone's .zip download) as raw 16 kHz samples in [folder]/second.raw.
Future<String> decodeSecond(String folder, String second, {NativeDecode? native}) async {
  final source = audioIn(second, folder, name: 'second-source');
  final raw = p.join(folder, 'second.raw');
  try {
    await decodeAudio(source, raw, native: native);
  } finally {
    if (source != second) File(source).deleteSync(); // unpacked from a .zip just for this
  }
  return raw;
}

/// combine.stretches: [start, end] of runs of words from either reading with no silence of more
/// than [gapS] seconds between them (sorted by start, then end, as Python sorts the pairs).
List<List<double>> stretches(List<Map<String, dynamic>> wordsA, List<Map<String, dynamic>> wordsB, {double gapS = gap}) {
  final pairs = [
    for (final w in [...wordsA, ...wordsB]) ((w['t'] as num).toDouble(), (w['end'] as num).toDouble())
  ]..sort((x, y) {
      final c = x.$1.compareTo(y.$1);
      return c != 0 ? c : x.$2.compareTo(y.$2);
    });
  final out = <List<double>>[];
  for (final (t, end) in pairs) {
    if (out.isNotEmpty && t - out.last[1] <= gapS) {
      out.last[1] = math.max(out.last[1], end);
    } else {
      out.add([t, end]);
    }
  }
  return out;
}

/// combine._mean: summed in order, as plain Python does.
double _plainMean(List<double> xs) {
  var total = 0.0;
  for (final x in xs) {
    total += x;
  }
  return total / xs.length;
}

/// combine._median of doubles.
double _plainMedian(List<double> xs) {
  final s = List<double>.of(xs)..sort();
  final n = s.length;
  return n.isOdd ? s[n ~/ 2] : (s[n ~/ 2 - 1] + s[n ~/ 2]) / 2;
}

/// combine.corrections: the words of [saved] that somebody corrected by hand: at the same time as in [first], the
/// transcript kept before the first correction, but with another text.
List<Map<String, dynamic>> corrections(List<Map<String, dynamic>> saved, List first) {
  final heard = {for (final w in first) (w as Map)['t']: w['w']};
  return [for (final w in saved) if (heard.containsKey(w['t']) && heard[w['t']] != w['w']) w];
}

/// combine.keep_corrections: a new reading with the [corrected] words in place of what was heard there, marked "kept".
List<Map<String, dynamic>> keepCorrections(List<Map<String, dynamic>> words, List<Map<String, dynamic>> corrected) {
  bool replaced(Map<String, dynamic> w) {
    final t = w['t'] as num, middle = (t + (w['end'] as num)) / 2;
    return corrected.any((c) => t == c['t'] || (c['t'] as num) <= middle && middle < (c['end'] as num));
  }

  final out = [
    for (final w in words) if (!replaced(w)) w,
    for (final c in corrected) {'t': c['t'], 'end': c['end'], 'w': c['w'], 'lp': 0.0, 'kept': true},
  ];
  final order = List<int>.generate(out.length, (i) => i)
    ..sort((x, y) {
      final c = (out[x]['t'] as num).compareTo(out[y]['t'] as num);
      return c != 0 ? c : x.compareTo(y);
    });
  return [for (final i in order) out[i]];
}

/// combine.fuse_stretches: for each stretch of speech, all the words of the reading that heard it
/// better: the one the speech model is surer of ("lp"), helped a little by being louder than usual
/// and by having heard more words. A stretch with a corrected word ("kept") stays as it is in [wordsA]. Words must be in time order; each keeps "src" ("a" or "b").
List<Map<String, dynamic>> fuseStretches(List<Map<String, dynamic>> wordsA, List<Map<String, dynamic>> wordsB, Float32List a, Float32List b2) {
  final spans = stretches(wordsA, wordsB);
  if (spans.isEmpty) return [];
  final asSpans = <spk.Span>[for (final s in spans) (s[0], s[1])];
  final la = levelDb(a, asSpans), lb = levelDb(b2, asSpans);
  final gaps = [for (var k = 0; k < spans.length; k++) lb[k] - la[k]];
  final usual = _plainMedian(gaps);
  final out = <Map<String, dynamic>>[];
  var i = 0, j = 0;
  for (var k = 0; k < spans.length; k++) {
    final e = spans[k][1];
    final xa = <Map<String, dynamic>>[], xb = <Map<String, dynamic>>[];
    while (i < wordsA.length && (wordsA[i]['t'] as num) <= e) {
      xa.add(wordsA[i++]);
    }
    while (j < wordsB.length && (wordsB[j]['t'] as num) <= e) {
      xb.add(wordsB[j++]);
    }
    double meanLp(List<Map<String, dynamic>> ws) =>
        ws.isEmpty ? noWords : _plainMean([for (final w in ws) ((w['lp'] as num?) ?? 0.0).toDouble()]);
    final score = (meanLp(xb) - meanLp(xa)) + levelWeight * (gaps[k] - usual) + countWeight * (xb.length - xa.length);
    if (score > 0 && !xa.any((w) => w['kept'] == true)) {
      out.addAll([for (final w in xb) {...w, 'src': 'b'}]);
    } else {
      out.addAll([for (final w in xa) {...w, 'src': 'a'}]);
    }
  }
  return out;
}

/// engine.combine: rewrite [folder]'s transcript from its audio and the second recording decoded by
/// [decodeSecond] ([raw]; [name] is the file it came from). Keeps transcript-before-combine.json and
/// the lined-up second.wav.
void combineMeeting(String folder, String raw, String name, String models, {int people = 0, int threads = 6, Report? report}) {
  final path = p.join(folder, 'transcript.json');
  final old = File(path).existsSync() ? readTranscript(folder) : <String, dynamic>{};
  final a = toFloat(loadAudio16(folder));
  report?.call('Lining up the second recording', 0.0);
  final b = toFloat(readPcm(raw));
  File(raw).deleteSync();
  final (offset, rate_, conf) = align(a, b);
  if (conf < minConfidence) {
    throw PlainError('The second recording does not sound like this meeting, so nothing was changed. '
        'Choose the recording the other device made of the same meeting.');
  }
  final b2 = warp(b, offset, rate_, a.length);
  final q2 = Int16List(b2.length);
  for (var i = 0; i < b2.length; i++) {
    q2[i] = rint(b2[i] * 32768).clamp(-32768, 32767).toInt(); // soundfile's PCM_16: x 32768, halves to even, clipped
  }
  final wav = File(p.join(folder, 'second.wav')).openSync(mode: FileMode.write)
    ..writeFromSync(WavWriter.header(q2.length * 2, 16000))
    ..writeFromSync(q2.buffer.asUint8List());
  wav.closeSync();
  writeMeetingMetadataValue(folder, 'second', {
    'file': name, 'offset': pyRound(offset, 3), 'rate': rate_, 'match': pyRound(conf, 3),
  });
  final before = File(p.join(folder, 'transcript-before-combine.json'));
  if (File(path).existsSync() && !before.existsSync()) {
    File(path).copySync(before.path);
    before.setLastModifiedSync(File(path).lastModifiedSync());
  }

  List<Map<String, dynamic>> maps(List<Word> ws) => [for (final w in ws) {'t': w.t, 'end': w.end, 'w': w.w, 'lp': w.lp ?? 0.0}];
  List<Word> read(Float32List x, String folderName, String stage, double from, double share) {
    final rec = Recognizer(models, threads: threads, folder: folderName);
    try {
      return rec.wordsFloat(x, (f) {
        report?.call(stage, from + f * share);
        return true;
      })!;
    } finally {
      rec.free();
    }
  }

  final oldWords = [for (final w in (old['words'] as List?) ?? []) Map<String, dynamic>.from(w as Map)];
  final first = File(p.join(folder, 'transcript-before-corrections.json'));
  final corrected = first.existsSync() ? corrections(oldWords, (jsonDecode(first.readAsStringSync()) as Map)['words'] as List? ?? []) : <Map<String, dynamic>>[];
  // both read again with how sure the model is of each word (the saved words do not keep that)
  var wa = read(a, asrFolder, 'Reading this recording again', 0.02, 0.2);
  var wb = read(b2, asrFolder, 'Reading the second recording', 0.22, 0.2);
  if (missingModels(models, fillFolder).isEmpty) {
    wa = fillGaps(wa, read(a, fillFolder, 'Checking this recording for missed words', 0.42, 0.2));
    wb = fillGaps(wb, read(b2, fillFolder, 'Checking the second recording for missed words', 0.62, 0.2));
  }
  final words = [
    for (final w in fuseStretches(keepCorrections(maps(wa), corrected), maps(wb), a, b2))
      {for (final e in w.entries) if (!const {'src', 'lp', 'kept'}.contains(e.key)) e.key: e.value}
  ];
  final ws = [for (final w in words) Word((w['t'] as num).toDouble(), (w['end'] as num).toDouble(), w['w'] as String)];
  final voice = spk.voiceModelPath(models);
  final (pa, windows) = spk.embed(Ready(normalize(a)), ws, voice, threads: threads,
      progress: (_, f) => report?.call('Telling speakers apart', 0.82 + f * 0.07));
  final (pb, _) = spk.embed(Ready(normalize(b2)), ws, voice, threads: threads,
      progress: (_, f) => report?.call('Telling speakers apart', 0.89 + f * 0.07));
  final spans = spk.spokenSpans(ws);
  final la = levelDb(a, spans), lb = levelDb(b2, spans);
  final (x, cut) = features(pa, pb, la, lb);
  final found = spk.perWord(ws, windows, spk.group(x, windows, people: people, cut: cut));
  final number = <int, int>{};
  for (var i = 0; i < words.length; i++) {
    words[i]['spk'] = number.putIfAbsent(found[i], () => number.length);
  }
  final prints = [for (var i = 0; i < spans.length; i++) la[i] >= lb[i] ? pa[i] : pb[i]];
  // names typed before follow the voice that has most of their words (matched by time)
  final guessedOld = (old['guessed'] as Map?) ?? {};
  final typed = {
    for (final e in ((old['names'] as Map?) ?? {}).entries)
      if (!guessedOld.containsKey(e.key)) '${e.key}': e.value
  };
  List<int?>? whose;
  if (typed.isNotEmpty && oldWords.isNotEmpty) {
    final ot = [for (final w in oldWords) (w['t'] as num).toDouble()];
    final at = searchSortedLeft(ot, [for (final w in words) (w['t'] as num).toDouble()]);
    whose = [
      for (var k = 0; k < words.length; k++)
        () {
          final t = (words[k]['t'] as num).toDouble(), i = at[k].clamp(0, ot.length - 1);
          final j = i == 0 || (ot[i] - t).abs() <= (ot[i - 1] - t).abs() ? i : i - 1;
          return (ot[j] - t).abs() < 0.5 ? (oldWords[j]['spk'] as num).toInt() : null;
        }()
    ];
  }
  final names = whose == null ? <String, dynamic>{} : namesByWords(whose, words, typed);
  final model = '${(old['model'] as String?) ?? asrName}+second-recording';
  saveSpeakers(folder, words, spk.Speakers(const [], prints, spans),
      seconds: a.length / 16000, model: model, typed: names, people: people, heard: bothPrints(pa, pb, la, lb),
      before: whose, namesBefore: typed, report: report);
  report?.call('Finding introductions', 0.99);
  introduce(folder);
  render(folder);
}
