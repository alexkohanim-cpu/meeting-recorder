// dart run tool/speakers_check.dart <models folder> <audio.wav> <golden.json> [--python-prints] [--dump=out.json]
// Runs the Dart "who said what" on the words in golden.json (written by tests/speakers_golden.py)
// and compares it with Python's: voice prints, spans, grouping, per-word speakers.
// --python-prints groups Python's own prints, to check the grouping apart from the voice model.
// --dump writes the Dart similarities and speakers, for a closer look at any difference.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/recognizer.dart';
import 'package:meeting_recorder/engine/speakers.dart';
import 'package:meeting_recorder/engine/transcript.dart';

Future<void> main(List<String> a) async {
  final golden = jsonDecode(File(a[2]).readAsStringSync()) as Map<String, dynamic>;
  final usePython = a.contains('--python-prints');
  final people = golden['people'] as int;
  final words = [for (final w in golden['words'] as List) Word.fromJson(Map<String, dynamic>.from(w as Map)..remove('spk'))];
  final pyPrints = [for (final r in golden['prints'] as List) Float64List.fromList([for (final v in r as List) (v as num).toDouble()])];
  final pySpans = [for (final s in golden['spans'] as List) ((s[0] as num).toDouble(), (s[1] as num).toDouble())];
  final pyWho = [for (final w in golden['words'] as List) (w['spk'] as num).toInt()];

  await bindSherpa();
  final clock = Stopwatch()..start();
  final audio = Levelled(readWav(a[1]).samples);
  final normSeconds = clock.elapsedMilliseconds / 1000;
  clock.reset();
  final (List<Float64List> x, List<Span> spans) =
      usePython ? (pyPrints, pySpans) : embed(audio, words, voiceModelPath(a[0]), asPython: true);
  final embedSeconds = clock.elapsedMilliseconds / 1000;
  clock.reset();
  final trace = GroupTrace();
  final sim = people == 1 ? null : group(x, spans, people: people, trace: trace);
  final groupSeconds = clock.elapsedMilliseconds / 1000;
  clock.reset();
  final found = people == 1 ? List.filled(words.length, 0) : perWord(words, spans, sim!);
  final perWordSeconds = clock.elapsedMilliseconds / 1000;
  final number = <int, int>{};
  for (var i = 0; i < words.length; i++) {
    words[i].spk = number.putIfAbsent(found[i], () => number.length);
  }

  print('${a[2].split('/').last}: people=$people, ${words.length} words, ${x.length} runs'
      '${usePython ? ' (grouping Python\'s prints)' : ''}');
  print('dart: normalize ${normSeconds.toStringAsFixed(2)} s, embed ${embedSeconds.toStringAsFixed(1)} s, '
      'group ${groupSeconds.toStringAsFixed(2)} s, per_word ${perWordSeconds.toStringAsFixed(2)} s');
  final pt = golden['timing'] as Map<String, dynamic>;
  print('python: embed ${(pt['embed'] as num).toStringAsFixed(1)} s, group ${(pt['group'] as num).toStringAsFixed(2)} s, '
      'per_word ${(pt['per_word'] as num).toStringAsFixed(2)} s');

  // Voice prints
  var minCos = 2.0, sumCos = 0.0, sameBits = 0;
  for (var i = 0; i < x.length; i++) {
    var dot = 0.0, na = 0.0, nb = 0.0, same = true;
    for (var d = 0; d < x[i].length; d++) {
      dot += x[i][d] * pyPrints[i][d];
      na += x[i][d] * x[i][d];
      nb += pyPrints[i][d] * pyPrints[i][d];
      if (x[i][d] != pyPrints[i][d]) same = false;
    }
    final cos = dot / math.sqrt(na * nb);
    minCos = math.min(minCos, cos);
    sumCos += cos;
    if (same) sameBits++;
  }
  print('prints: ${x.length} vs ${pyPrints.length}, cosine min ${minCos.toStringAsFixed(9)} '
      'mean ${(sumCos / x.length).toStringAsFixed(9)}, bit-identical $sameBits/${x.length}');
  var spansSame = spans.length == pySpans.length;
  for (var i = 0; spansSame && i < spans.length; i++) {
    spansSame = spans[i].$1 == pySpans[i].$1 && spans[i].$2 == pySpans[i].$2;
  }
  print('spans identical: $spansSame');

  // Grouping
  if (sim != null) {
    final used = [for (final v in golden['used'] as List) v as int];
    print('runs used to find voices identical: ${_listEq(used, trace.used)} (${used.length})');
    final firstCut = [for (final v in golden['first_cut'] as List) v as int];
    print('first cut (fcluster at $threshold): partition identical ${_samePartition(firstCut, trace.firstCut)}, '
        'labels identical ${_listEq(firstCut, trace.firstCut)}, ${firstCut.toSet().length} groups');
    final finalLab = [for (final v in golden['final_lab'] as List) v as int];
    print('final grouping: partition identical ${_samePartition(finalLab, trace.finalLab)}, '
        'labels identical ${_listEq(finalLab, trace.finalLab)}, ${finalLab.toSet().length} voices');
    final pySim = [for (final r in golden['sim'] as List) [for (final v in r as List) (v as num).toDouble()]];
    var maxDiff = 0.0, simSame = 0, simAll = 0;
    if (pySim.length == sim.length && pySim[0].length == sim[0].length) {
      for (var i = 0; i < sim.length; i++) {
        for (var c = 0; c < sim[i].length; c++) {
          maxDiff = math.max(maxDiff, (sim[i][c] - pySim[i][c]).abs());
          simAll++;
          if (sim[i][c] == pySim[i][c]) simSame++;
        }
      }
      print('similarities: max difference $maxDiff, bit-identical $simSame/$simAll');
    } else {
      print('similarities: shapes differ (${sim.length}x${sim[0].length} vs ${pySim.length}x${pySim[0].length})');
    }
  }

  // Words
  var agree = 0;
  for (var i = 0; i < words.length; i++) {
    if (words[i].spk == pyWho[i]) agree++;
  }
  print('per-word speakers: ${(100 * agree / words.length).toStringAsFixed(3)}% agree ($agree/${words.length}), '
      'partition identical ${_samePartition(pyWho, [for (final w in words) w.spk])}, '
      'speakers ${number.length} vs ${pyWho.toSet().length}');
  final segs = segmentsOf(words);
  final pySegs = golden['segments'] as List;
  var segSame = segs.length == pySegs.length;
  for (var i = 0; segSame && i < segs.length; i++) {
    for (var j = 0; j < 3; j++) {
      if (segs[i][j] != pySegs[i][j]) segSame = false;
    }
  }
  print('segments identical: $segSame (${segs.length})');
  for (final arg in a.where((s) => s.startsWith('--dump='))) {
    File(arg.substring(7)).writeAsStringSync(jsonEncode({
      'sim': [for (final r in sim ?? <Float64List>[]) r.toList()],
      'spk': [for (final w in words) w.spk],
    }));
  }
}

bool _listEq(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// The same grouping, whatever the groups are called.
bool _samePartition(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  final ab = <int, int>{}, ba = <int, int>{};
  for (var i = 0; i < a.length; i++) {
    if ((ab.putIfAbsent(a[i], () => b[i])) != b[i] || (ba.putIfAbsent(b[i], () => a[i])) != a[i]) return false;
  }
  return true;
}
