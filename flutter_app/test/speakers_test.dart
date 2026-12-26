import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart' hide group;
import 'package:flutter_test/flutter_test.dart' as tests show group;
import 'package:meeting_recorder/engine/numerics.dart';
import 'package:meeting_recorder/engine/speakers.dart';
import 'package:meeting_recorder/engine/transcript.dart';

/// Known answers from numpy / scipy / speakers.py: python tests/speakers_golden.py --fixture
final Map<String, dynamic> g = jsonDecode(File('test/fixtures/speakers.json').readAsStringSync());

List<double> d1(Object? v) => [for (final x in v as List) (x as num).toDouble()];
List<int> i1(Object? v) => [for (final x in v as List) (x as num).toInt()];
List<Float64List> d2(Object? v) => [for (final r in v as List) Float64List.fromList(d1(r))];
List<Word> wordsOf(Object? v) => [for (final w in v as List) Word.fromJson(Map<String, dynamic>.from(w as Map))];
/// Rows equal to Python's. Bit for bit on Linux, whose math library numpy shares; Windows' and macOS'
/// exp() can round the last of 16 digits differently, so there a difference that small is allowed.
Matcher rowsLike(List<List<double>> want) => Platform.isLinux
    ? equals(want)
    : pairwiseCompare<List<double>, List<double>>(want, (a, b) {
        if (a.length != b.length) return false;
        for (var i = 0; i < a.length; i++) {
          if ((a[i] - b[i]).abs() > 1e-13 * (1 + a[i].abs())) return false;
        }
        return true;
      }, 'rows within the last digits of');

List<Span> spansOf(Object? v) => [for (final s in v as List) ((s[0] as num).toDouble(), (s[1] as num).toDouble())];

void main() {
  test('units cut at pauses, sentence ends and long runs', () {
    final words = wordsOf(g['words']);
    expect(units(words), g['units']);
    expect(units(words, gap: 0.7, longest: 30), g['units_long']);
  });

  tests.group('what the voice model hears of a stretch', () {
    Matcher near(double from, double to) => predicate<Span>((s) => (s.$1 - from).abs() < 1e-9 && (s.$2 - to).abs() < 1e-9, 'from $from to $to');

    test('is what was said and a little quiet around it', () {
      final words = [Word(10, 10.3, 'Nine'), Word(10.4, 10.7, 'red'), Word(10.8, 12.5, 'chairs.')];
      expect(windows(words).single, near(9.7, 10.8 + .1 + .36 + .3));
    });

    test('stops where the last word does, however late its full stop is', () {
      final words = [Word(10, 13.2, 'Right.'), Word(12.1, 12.4, 'Which'), Word(12.5, 12.9, 'one?')];
      expect(windows(words).first, near(9.4, 11.0)); // "Right." is over at 10.4, and "Which" is somebody else
      expect(windows(words, asPython: true).first, near(9.9, 13.4));
    });

    test('is at least 1.6 seconds, as much before as after', () {
      expect(windows([Word(10, 10.2, 'Yes.')]).single, near(10.1 - .8, 10.1 + .8));
    });

    test('is what speakers.embed hears when it is compared with Python', () {
      expect(windows(wordsOf(g['words']), asPython: true), spansOf(g['spans']));
    });

    test('is not what the voice library counts as speech', () {
      expect(spokenSpans([Word(10, 13.2, 'Right.')]).single, near(9.9, 10.6));
    });
  });

  test('numpy sums, BLAS dot and FMA give the same doubles', () {
    for (final s in g['sums'] as List) {
      expect(pairwiseSum(d1(s['a'])), (s['sum'] as num).toDouble());
    }
    for (final s in g['dots'] as List) {
      final v = d1(s['v']);
      expect(ddotHaswell(v, v), (s['dot'] as num).toDouble());
    }
    var wrong = 0;
    for (final t in g['fma'] as List) {
      final v = d1(t);
      if (fma(v[0], v[1], v[2]) != v[3]) wrong++;
    }
    expect(wrong, 0);
  });

  test('searchsorted probes like numpy, so out-of-order times land the same way', () {
    final arr = d1(g['search_arr']), keys = d1(g['search_keys']);
    final want = g['search_left'] as List;
    for (var i = 0; i < want.length; i++) {
      expect(searchSortedLeft(arr, [keys[2 * i], keys[2 * i + 1]]), want[i], reason: 'pair $i');
    }
  });

  test('average linkage with tied distances matches scipy, numbering included', () {
    final tied = Float64List.fromList(d1(g['tied_condensed']));
    final z = linkageAverage(tied, 8);
    expect([for (final r in z) r.toList()], [for (final r in g['tied_z'] as List) d1(r)]);
    expect(fclusterDistance(z, 8, 2.5), g['tied_distance_2_5']);
    (g['tied_maxclust'] as Map).forEach((n, lab) => expect(fclusterMaxclust(z, 8, int.parse(n as String)), lab, reason: 'maxclust $n'));
  });

  test('cosine distances and linkage of voice-like prints match scipy', () {
    final pts = d2(g['points']);
    final dist = cosineDistances(pts);
    expect(dist.toList(), d1(g['points_pdist']));
    final z = linkageAverage(dist, pts.length);
    expect([for (final r in z) r.toList()], [for (final r in g['points_z'] as List) d1(r)]);
    expect(fclusterDistance(z, pts.length, 0.8), g['points_distance_0_8']);
    expect(fclusterDistance(z, pts.length, 0.5), g['points_distance_0_5']);
    (g['points_maxclust'] as Map).forEach((n, lab) => expect(fclusterMaxclust(z, pts.length, int.parse(n as String)), lab, reason: 'maxclust $n'));
  });

  test('group gives the same similarities as speakers.group', () {
    final pts = d2(g['points']);
    final spans = spansOf(g['group_spans']);
    for (final people in [0, 2, 5]) {
      expect([for (final r in group(pts, spans, people: people)) r.toList()], [for (final r in g['group_$people'] as List) d1(r)],
          reason: 'people=$people');
    }
    expect([for (final r in group(pts, spans, people: 1)) r.toList()], List.filled(pts.length, [1.0]));
  });

  test('presence, per-word blending and smoothing match speakers.py', () {
    final words = wordsOf(g['words']);
    final spans = spansOf(g['spans']);
    final sim = d2(g['sim']);
    final t = [for (final w in words) (w.t + w.end) / 2];
    expect([for (final r in presence(spans, sim, t)) r.toList()], rowsLike([for (final r in g['presence'] as List) d1(r)]));
    expect(perWord(words, spans, sim), g['per_word']);
    expect(smooth(words, i1(g['smooth_in'])), g['smooth_out']);
  });

  test('segments join one speaker\'s words across short pauses', () {
    final words = wordsOf(g['spk_words']);
    expect(segmentsOf(words), [for (final s in g['segments'] as List) s]);
  });
}
