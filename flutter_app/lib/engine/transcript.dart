// transcript.json, the format engine.py writes and the desktop app reads.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:path/path.dart' as p;

class Word {
  Word(this.t, this.end, this.w, [this.spk = 0, this.lp]);
  double t, end;
  String w;
  int spk;
  /// Mean log-probability of the word's tokens: how sure the model is (engine.words_of's "lp").
  /// Only combine uses it; it is not saved.
  double? lp;
  Map<String, dynamic> toJson() => {'t': t, 'end': end, 'w': w, 'spk': spk};
  static Word fromJson(Map<String, dynamic> j) =>
      Word((j['t'] as num).toDouble(), (j['end'] as num).toDouble(), j['w'] as String, (j['spk'] as num?)?.toInt() ?? 0);
}

/// When a word is over at the latest. The speech model gives a full stop a late time of its own, so a word can seem to
/// last for seconds, into what the next person says.
double spokenEnd(num t, num end, String w) =>
    math.min(end.toDouble(), t + 0.1 + 0.06 * math.max(3, RegExp('[A-Za-z0-9]').allMatches(w).length));

/// engine.words_of: tokens starting with "▁" begin a word; times are offset into the recording.
/// With [logProbs] (engine.words_of(scored=True)) each word gets [Word.lp], the plain mean of its
/// tokens' log-probabilities, summed in order as Python's combine._mean does.
List<Word> wordsOf(List<String> tokens, List<double> times, double offset, [List<double>? logProbs]) {
  final words = <Word>[];
  final sums = <double>[], counts = <int>[];
  for (var i = 0; i < tokens.length && i < times.length; i++) {
    final tok = tokens[i].replaceAll('▁', ' ');
    final at = offset + times[i];
    if (tok.startsWith(' ') || words.isEmpty) {
      words.add(Word(at, at + 0.08, tok.trim()));
      sums.add(0.0);
      counts.add(0);
    } else {
      words.last
        ..w += tok
        ..end = at + 0.08;
    }
    if (logProbs != null) {
      sums[sums.length - 1] += i < logProbs.length ? logProbs[i] : 0.0;
      counts[counts.length - 1] += 1;
    }
  }
  if (logProbs != null) {
    for (var k = 0; k < words.length; k++) {
      words[k].lp = sums[k] / counts[k];
    }
  }
  return words.where((w) => w.w.isNotEmpty).toList();
}

/// engine.turns: a passage per speaker, split at long pauses and very long sentences.
List<Map<String, dynamic>> turns(List<Word> words) {
  final out = <Map<String, dynamic>>[];
  for (final w in words) {
    final last = out.isEmpty ? null : out.last;
    final longPause = last != null && w.t - (last['end'] as double) > 20;
    final tooLong = last != null &&
        w.t - (last['start'] as double) > 90 &&
        RegExp(r'[.?!]$').hasMatch(last['text'] as String);
    if (last == null || last['spk'] != w.spk || longPause || tooLong) {
      out.add({'start': w.t, 'end': w.end, 'spk': w.spk, 'text': w.w});
    } else {
      last['text'] = '${last['text']} ${w.w}';
      last['end'] = w.end;
    }
  }
  return out;
}

/// speakers.segments_of
List<List<num>> segmentsOf(List<Word> words) {
  final out = <List<num>>[];
  for (final w in words) {
    if (out.isNotEmpty && out.last[2] == w.spk && w.t - out.last[1] < 0.6) {
      out.last[1] = w.end;
    } else {
      out.add([w.t, w.end, w.spk]);
    }
  }
  return out;
}

/// engine.save: keep what is already there (title, names), replace the reading.
void saveTranscript(String folder, double seconds, List<Word> words, String model) {
  final path = p.join(folder, 'transcript.json');
  final file = File(path);
  final data = file.existsSync() ? jsonDecode(file.readAsStringSync()) as Map<String, dynamic> : <String, dynamic>{};
  data.addAll({
    'seconds': seconds,
    'model': model,
    'names': data['names'] ?? {},
    'guessed': data['guessed'] ?? {},
    'turns': turns(words),
    'segments': segmentsOf(words),
    'words': [for (final w in words) w.toJson()],
    'tidied': data['tidied'] ?? 0,
  });
  final tmp = File('$path.partial');
  tmp.writeAsStringSync(const JsonEncoder.withIndent(' ').convert(data));
  tmp.renameSync(path);
}
