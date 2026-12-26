// The words pass: sherpa-onnx (the same version, 2.0.3, and model files as the desktop's Python).
import 'dart:io';
import 'dart:typed_data';
import 'package:path/path.dart' as p;
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;
import 'audio.dart';
import 'numerics.dart' show rint;
import 'exact_result.dart';
import 'transcript.dart';

const asrFolder = 'sherpa-onnx-nemo-parakeet-unified-en-0.6b-int8-non-streaming';
const asrName = 'parakeet-unified-en-0.6b';
/// engine.FILL_NAME: the older model reads the recording again to fill phrases the newer one skips.
const fillFolder = 'sherpa-onnx-nemo-parakeet-tdt-0.6b-v2-int8';
const fillName = 'parakeet-tdt-0.6b-v2';
const voiceModel = 'nemo_en_titanet_large.onnx';
const asrFiles = ['encoder.int8.onnx', 'decoder.int8.onnx', 'joiner.int8.onnx', 'tokens.txt'];

List<String> missingModels(String models, [String folder = asrFolder]) => [
      for (final f in asrFiles)
        if (!File(p.join(models, folder, f)).existsSync()) '$folder/$f',
    ];

bool _bound = false;
Future<void> bindSherpa() async {
  if (!_bound) {
    await so.initBindingsAsync();
    _bound = true;
  }
}

class Recognizer {
  Recognizer(String models, {int threads = 6, String folder = asrFolder}) {
    final dir = p.join(models, folder);
    _rec = so.OfflineRecognizer(so.OfflineRecognizerConfig(
        model: so.OfflineModelConfig(
            transducer: so.OfflineTransducerModelConfig(
                encoder: p.join(dir, 'encoder.int8.onnx'),
                decoder: p.join(dir, 'decoder.int8.onnx'),
                joiner: p.join(dir, 'joiner.int8.onnx')),
            tokens: p.join(dir, 'tokens.txt'),
            numThreads: threads,
            modelType: 'nemo_transducer')));
  }
  late final so.OfflineRecognizer _rec;

  /// engine.read_words. progress(fraction) returns false to stop.
  List<Word>? words(Int16List q, bool Function(double) progress) =>
      _words((a, b) => toFloat(Int16List.sublistView(q, a, b)), q, progress);

  /// engine.read_words on audio off the 16-bit grid (a second recording lined up by combine.warp):
  /// the cuts come from np.rint(audio * 32768), as engine.chunks does.
  List<Word>? wordsFloat(Float32List audio, bool Function(double) progress) {
    final q = Int32List(audio.length);
    for (var i = 0; i < audio.length; i++) {
      q[i] = rint(audio[i] * 32768).toInt();
    }
    return _words((a, b) => Float32List.sublistView(audio, a, b), q, progress);
  }

  List<Word>? _words(Float32List Function(int, int) audio, List<int> q, bool Function(double) progress) {
    final words = <Word>[];
    for (final (a, b) in cuts(q)) {
      if (!progress(a / (q.isEmpty ? 1 : q.length))) return null;
      final stream = _rec.createStream();
      stream.acceptWaveform(samples: normalize(audio(a, b)), sampleRate: rate);
      _rec.decode(stream);
      final exact = ExactResults.open();
      if (exact != null) {
        final (tokens, times, logProbs) = exact.read(stream);
        words.addAll(wordsOf(tokens, times, a / rate, logProbs));
      } else {
        final r = _rec.getResult(stream);
        words.addAll(wordsOf(r.tokens, [for (final t in r.timestamps) t.toDouble()], a / rate));
      }
      stream.free();
    }
    progress(1);
    return words;
  }

  /// engine.decode: one stretch of speech, levelled, as text (the live preview).
  String text(Float32List samples) {
    final stream = _rec.createStream();
    stream.acceptWaveform(samples: normalize(samples), sampleRate: rate);
    _rec.decode(stream);
    final t = _rec.getResult(stream).text.trim();
    stream.free();
    return t;
  }

  void free() => _rec.free();
}

/// engine.same_word: the same spoken word in two readings; the models time it up to about 0.4 s apart.
bool sameWord(Word a, Word b, {double near = 0.5}) {
  String plain(Word w) => w.w.replaceAll(RegExp(r'^[.,?!;:]+|[.,?!;:]+$'), '').toLowerCase();
  return plain(a) == plain(b) && (a.t - b.t).abs() < near;
}

/// engine.fill_gaps: keep every word; where there is a silence of [gap] seconds but the other
/// reading heard at least [least] words there, add them, without the word at either edge when it is
/// the one already there ("So So tell us"). Sorted by time, stably, as Python's sorted.
List<Word> fillGaps(List<Word> words, List<Word> other, {double gap = 1.5, double pad = 0.3, int least = 3}) {
  final edges = [-1e9, for (final w in words) w.t, 1e9];
  final added = <Word>[];
  for (var i = 0; i + 1 < edges.length; i++) {
    final lo = edges[i], hi = edges[i + 1];
    if (hi - lo >= gap) {
      final heard = [for (final w in other) if (lo + pad < w.t && w.t < hi - pad) w];
      if (heard.length >= least) {
        if (i < words.length && sameWord(heard.last, words[i])) heard.removeLast();
        if (heard.isNotEmpty && i > 0 && sameWord(heard.first, words[i - 1])) heard.removeAt(0);
        added.addAll(heard);
      }
    }
  }
  final all = [...words, ...added];
  final order = List<int>.generate(all.length, (i) => i)
    ..sort((a, b) {
      final c = all[a].t.compareTo(all[b].t);
      return c != 0 ? c : a.compareTo(b);
    });
  return [for (final i in order) all[i]];
}
