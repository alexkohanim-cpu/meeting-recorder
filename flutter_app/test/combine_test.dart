import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/combine.dart';
import 'package:meeting_recorder/engine/numerics.dart' show f32;

/// Speech-like loudness: bursts of noise of random length and level, with pauses.
Float32List talk(int seconds, int seed) {
  final r = math.Random(seed);
  final x = Float32List(seconds * 16000);
  var i = 0;
  while (i < x.length) {
    final len = (16000 * (0.2 + r.nextDouble() * 2.5)).toInt();
    final level = r.nextDouble() < 0.3 ? 0.002 : 0.05 + r.nextDouble() * 0.3;
    for (var k = 0; k < len && i < x.length; k++, i++) {
      x[i] = (r.nextDouble() * 2 - 1) * level;
    }
  }
  return x;
}

void main() {
  test('align finds where the second recording sits and how fast its clock runs', () {
    final a = talk(720, 1);
    const offset = 3.21, rate = 1.0002; // 0.02 %: 14 frames over 12 minutes (the window lags are whole 10 ms frames)
    // b started 3.21 s before a (b's time = 3.21 + a's time * rate) and runs on a slightly fast clock
    final b = warp(a, -offset / rate, 1 / rate, ((a.length + offset * 16000) / 1).toInt());
    final noise = math.Random(2);
    for (var i = 0; i < b.length; i++) {
      b[i] = b[i] * 0.6 + (noise.nextDouble() * 2 - 1) * 0.003;
    }
    final (off, r, conf) = align(a, b);
    // Python's combine.align on these same samples (dumped and run 2026-12-06, np.polyfit then; both
    // now fit the line by the same closed form): (3.2319035271768013, 1.0001058338250197, 0.969197309113386).
    expect(off, closeTo(3.2319035271768013, 1e-9));
    expect(r, closeTo(1.0001058338250197, 1e-12));
    expect(conf, closeTo(0.969197309113386, 1e-6));
    // It finds about half of this 0.02 % drift (Python too): mid-meeting it is still within 25 ms.
    expect(off + 360 * r, closeTo(offset + 360 * rate, 0.025));
    expect(conf, greaterThan(0.5));
    // Another recording altogether: Python finds a chance match of 0.384 at 688 s, where only ~31 s
    // overlap (combine.py accepts any overlap from 30 s), above MIN_CONFIDENCE. Kept identical here;
    // a longer minimum overlap would be a change to both apps.
    final (badOff, _, chance) = align(a, talk(720, 3));
    expect(badOff, closeTo(688.16, 1e-9));
    expect(chance, closeTo(0.3839830561498901, 1e-6));
  });

  test('fuse: words of a except where b is chosen, in time order, ties kept in order', () {
    final a = [
      {'t': 0.0, 'end': 0.1, 'w': 'a1'},
      {'t': 0.3, 'end': 0.35, 'w': 'a2'},
      {'t': 0.5, 'end': 0.6, 'w': 'a3'},
    ];
    final b = [
      {'t': 0.3, 'end': 0.35, 'w': 'b2'},
      {'t': 0.5, 'end': 0.6, 'w': 'b3'},
    ];
    final out = fuseWords(a, b, [false, true, false], 0.2);
    expect([for (final w in out) w['w']], ['a1', 'b2', 'a3']);
  });

  // tests/test_combine_words.py: the same input, the same words expected from Python.
  Map<String, dynamic> w(double t, String word, double lp) => {'t': t, 'end': t + 0.08, 'w': word, 'lp': lp};
  final wa = [
    w(0.0, 'a1', -0.1), w(0.2, 'a2', -0.1), // a surer: a
    w(1.0, 'ten', -0.6), w(1.2, 'seconds', -0.2), // b surer: b
    w(2.0, 'a5', -0.01), // b heard 3 more words: b
    w(3.0, 'a6', -0.3), w(3.2, 'a7', -0.3), // b heard nothing: a
    w(4.0, 'a8', -0.2), w(4.2, 'a9', -0.2), // same, b 10 dB louder: b
  ];
  final wb = [
    w(0.0, 'b1', -0.5), w(0.2, 'b2', -0.5),
    w(1.0, 'ninety', -0.05), w(1.2, 'seconds', -0.05),
    w(2.0, 'b5', -0.15), w(2.1, 'b6', -0.15), w(2.2, 'b7', -0.15), w(2.3, 'b8', -0.15),
    w(4.0, 'b9', -0.2), w(4.2, 'b10', -0.2),
  ];
  (Float32List, Float32List) squareWaves() {
    final a = Float32List(5 * 16000);
    for (var i = 0; i < a.length; i++) {
      a[i] = (i ~/ 40).isEven ? 0.1 : -0.1;
    }
    final b = Float32List.fromList(a);
    final louder = f32(3.1622777);
    for (var i = 4 * 16000; i < (4.5 * 16000).toInt(); i++) {
      b[i] = f32(b[i] * louder);
    }
    return (a, b);
  }

  test('stretches of speech, as Python finds them', () {
    expect(stretches(wa, wb), [
      [0.0, 0.28], [1.0, 1.28], [2.0, 2.38], [3.0, 3.2800000000000002], [4.0, 4.28]
    ]);
  });

  test('fuseStretches keeps the surer reading, helped by loudness and word count', () {
    final (a, b) = squareWaves();
    final out = fuseStretches(wa, wb, a, b);
    expect([for (final x in out) x['w']], ['a1', 'a2', 'ninety', 'seconds', 'b5', 'b6', 'b7', 'b8', 'a6', 'a7', 'b9', 'b10']);
    expect([for (final x in out) x['src']], ['a', 'a', 'b', 'b', 'b', 'b', 'b', 'b', 'a', 'a', 'b', 'b']);
    expect(fuseStretches([], [], a, b), isEmpty);
  });

  test('words corrected by hand stay, as in Python', () {
    final (a, b) = squareWaves();
    final heard = [for (final x in wa) {...x}..remove('lp')];
    final saved = [for (final x in heard) x['w'] == 'ten' ? {...x, 'w': 'twenty'} : x];
    final corrected = corrections(saved, heard);
    expect([for (final x in corrected) x['w']], ['twenty']);
    final out = fuseStretches(keepCorrections(wa, corrected), wb, a, b);
    expect([for (final x in out) x['w']], ['a1', 'a2', 'twenty', 'seconds', 'b5', 'b6', 'b7', 'b8', 'a6', 'a7', 'b9', 'b10']);
  });
}
