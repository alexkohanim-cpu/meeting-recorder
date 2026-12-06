import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/flac.dart';
import 'package:meeting_recorder/engine/wav_writer.dart';
import 'package:path/path.dart' as p;

/// Fixtures written by `python tests/flac_golden.py --fixtures` from synthetic signals: name.flac,
/// name.s16 (soundfile's dtype="int16", channels interleaved) and, for sample sizes other than
/// 16 bits, name.s32 (dtype="int32", left-justified).
const dir = 'test/fixtures/flac';
const fixtures = [
  'silence', 'noise', 'tone', 'odd_length', 'quiet_steps', 'stereo', 'stereo_apart', 'mid_side', //
  'mid_side_fixed', 'deep24', 'stereo24', 'byte8', 'tiny',
];

Int16List s16(String name) => Int16List.sublistView(File('$dir/$name.s16').readAsBytesSync());

void expectChannels(FlacAudio got, List<int> interleaved, int shift) {
  final ch = got.channels.length;
  expect(got.channels[0].length * ch, interleaved.length);
  for (var c = 0; c < ch; c++) {
    final want = [for (var i = c; i < interleaved.length; i += ch) interleaved[i] >> shift];
    expect(got.channels[c], want, reason: 'channel $c');
  }
}

// ---- A FLAC writer for hand-made streams: what the fixtures' encoder never emits ----

class Bits {
  final bytes = <int>[];
  int _acc = 0, _n = 0;
  void put(int v, int width) {
    for (var i = width - 1; i >= 0; i--) {
      _acc = (_acc << 1) | ((v >> i) & 1);
      if (++_n == 8) {
        bytes.add(_acc);
        _acc = 0;
        _n = 0;
      }
    }
  }

  void unary(int q) {
    for (var i = 0; i < q; i++) {
      put(0, 1);
    }
    put(1, 1);
  }

  void align() {
    while (_n != 0) {
      put(0, 1);
    }
  }
}

int crc8(List<int> b) {
  var c = 0;
  for (final x in b) {
    c ^= x;
    for (var k = 0; k < 8; k++) {
      c = (c & 0x80) != 0 ? ((c << 1) ^ 0x07) & 0xff : (c << 1) & 0xff;
    }
  }
  return c;
}

int crc16(List<int> b) {
  var c = 0;
  for (final x in b) {
    c ^= x << 8;
    for (var k = 0; k < 8; k++) {
      c = (c & 0x8000) != 0 ? ((c << 1) ^ 0x8005) & 0xffff : (c << 1) & 0xffff;
    }
  }
  return c;
}

const fixedCoefs = [<int>[], [1], [2, -1], [3, -3, 1], [4, -6, 4, -1]];

/// One subframe. kind: 'constant', 'verbatim', 'fixed' (order) or 'lpc' (coefs, precision, shift).
/// params holds one Rice parameter per partition; the escape code means an escaped partition.
class Sub {
  Sub(this.kind, {this.order = 0, this.coefs = const [], this.precision = 15, this.shift = 0,
      this.wasted = 0, this.rice2 = false, this.po = 0, this.params = const [4]});
  final String kind;
  final int order, precision, shift, wasted, po;
  final List<int> coefs, params;
  final bool rice2;

  void write(Bits w, List<int> samples, int bps) {
    final x = [for (final v in samples) v >> wasted];
    expect([for (final v in x) v << wasted], samples, reason: 'wasted bits must be zero');
    final eb = bps - wasted;
    final type = switch (kind) {
      'constant' => 0,
      'verbatim' => 1,
      'fixed' => 8 + order,
      _ => 31 + coefs.length,
    };
    w.put(0, 1);
    w.put(type, 6);
    if (wasted > 0) {
      w.put(1, 1);
      w.unary(wasted - 1);
    } else {
      w.put(0, 1);
    }
    if (kind == 'constant') {
      expect(x.toSet().length, 1);
      w.put(x[0], eb);
      return;
    }
    if (kind == 'verbatim') {
      for (final v in x) {
        w.put(v, eb);
      }
      return;
    }
    final c = kind == 'fixed' ? fixedCoefs[order] : coefs;
    final sh = kind == 'fixed' ? 0 : shift;
    for (var i = 0; i < c.length; i++) {
      w.put(x[i], eb);
    }
    if (kind == 'lpc') {
      w.put(precision - 1, 4);
      w.put(sh, 5);
      for (final v in c) {
        expect(v, inInclusiveRange(-(1 << (precision - 1)), (1 << (precision - 1)) - 1));
        w.put(v, precision);
      }
    }
    final r = <int>[];
    for (var i = c.length; i < x.length; i++) {
      var sum = 0;
      for (var j = 0; j < c.length; j++) {
        sum += c[j] * x[i - 1 - j];
      }
      r.add(x[i] - (sum >> sh));
    }
    w.put(rice2 ? 1 : 0, 2);
    w.put(po, 4);
    final escape = rice2 ? 31 : 15, per = x.length >> po;
    expect(params.length, 1 << po);
    var at = 0;
    for (var part = 0; part < params.length; part++) {
      final n = per - (part == 0 ? c.length : 0);
      final k = params[part];
      w.put(k, rice2 ? 5 : 4);
      final values = r.sublist(at, at + n);
      at += n;
      if (k == escape) {
        var width = 0; // the fewest bits that hold every value as a signed number
        for (final v in values) {
          final need = v == 0 ? 0 : (v > 0 ? v : ~v).bitLength + 1;
          if (need > width) width = need;
        }
        w.put(width, 5);
        for (final v in values) {
          w.put(v, width);
        }
      } else {
        for (final v in values) {
          final u = v >= 0 ? 2 * v : -2 * v - 1;
          w.unary(u >> k);
          w.put(u, k);
        }
      }
    }
  }
}

/// A frame: [n] samples per channel (already decorrelated as [chCode] says), with header codes.
List<int> frame({required int chCode, required List<List<int>> coded, required List<Sub> subs,
    required int bsCode, required int srCode, required int number, int bps = 16}) {
  final n = coded[0].length, w = Bits();
  w.put(0xfff9, 16); // sync, reserved 0, variable block size: [number] is the first sample's number
  w.put(bsCode, 4);
  w.put(srCode, 4);
  w.put(chCode, 4);
  w.put(4, 3); // 16 bits
  w.put(0, 1);
  if (number < 0x80) {
    w.put(number, 8);
  } else {
    var nb = 2;
    while (number >= 1 << (5 * nb + 1)) {
      nb++;
    }
    w.put(((0xff << (8 - nb)) & 0xff) | (number >> (6 * (nb - 1))), 8);
    for (var k = nb - 2; k >= 0; k--) {
      w.put(0x80 | ((number >> (6 * k)) & 0x3f), 8);
    }
  }
  if (bsCode == 6) w.put(n - 1, 8);
  if (bsCode == 7) w.put(n - 1, 16);
  if (srCode == 12) w.put(16, 8);
  if (srCode == 13) w.put(16000, 16);
  if (srCode == 14) w.put(1600, 16);
  w.put(crc8(w.bytes), 8);
  for (var c = 0; c < coded.length; c++) {
    final side = (chCode == 8 && c == 1) || (chCode == 9 && c == 0) || (chCode == 10 && c == 1);
    subs[c].write(w, coded[c], bps + (side ? 1 : 0));
  }
  w.align();
  w.put(crc16(w.bytes), 16);
  return w.bytes;
}

List<int> streamHeader({required int channels, required int total, int rate = 16000, int maxBlock = 4096}) {
  final b = <int>[0x66, 0x4c, 0x61, 0x43];
  final si = Bits()
    ..put(16, 16)
    ..put(maxBlock, 16)
    ..put(0, 24)
    ..put(0, 24)
    ..put(rate, 20)
    ..put(channels - 1, 3)
    ..put(15, 5)
    ..put(total, 36);
  b.addAll([0, 0, 0, 34, ...si.bytes, ...List.filled(16, 0)]); // STREAMINFO, MD5 unset
  b.addAll([4, 0, 0, 5, 1, 2, 3, 4, 5]); // a VORBIS_COMMENT the decoder skips (contents irrelevant)
  b.addAll([0x81, 0, 0, 3, 0, 0, 0]); // last: PADDING
  return b;
}

/// Deterministic test audio: a slow wobble plus noise from a linear congruential generator.
List<int> wave(int n, int seed, {int amp = 9000}) {
  var x = seed;
  return [
    for (var i = 0; i < n; i++)
      (amp * ((i * 37 % 200) - 100) / 100).round() + ((x = (1103515245 * x + 12345) & 0x7fffffff) >> 20) - 1024
  ];
}

/// Four stereo frames that use every channel mode, Rice2, escapes, fixed orders 0-4, LPC orders 3,
/// 8 and 32, wasted bits, a constant side channel and every explicit block-size/sample-rate code.
(List<int>, List<int>, Uint8List) handMade() {
  final left = <int>[], right = <int>[], body = <int>[];
  var number = 0;
  void add(List<int> l, List<int> r, int chCode, List<Sub> subs, int bsCode, int srCode) {
    final coded = switch (chCode) {
      8 => [l, [for (var i = 0; i < l.length; i++) l[i] - r[i]]],
      9 => [[for (var i = 0; i < l.length; i++) l[i] - r[i]], r],
      10 => [[for (var i = 0; i < l.length; i++) (l[i] + r[i]) >> 1], [for (var i = 0; i < l.length; i++) l[i] - r[i]]],
      _ => [l, r],
    };
    body.addAll(frame(chCode: chCode, coded: coded, subs: subs, bsCode: bsCode, srCode: srCode, number: number));
    left.addAll(l);
    right.addAll(r);
    number += l.length;
  }

  // Mid/side, 100 samples (8-bit block size), rate from STREAMINFO: LPC 3 with Rice2 and an escaped
  // partition; side is even (wasted bit) and FIXED order 2.
  final l0 = wave(100, 1), d0 = [for (var i = 0; i < 100; i++) 2 * ((i * 7) % 50 - 25)];
  add(l0, [for (var i = 0; i < 100; i++) l0[i] - d0[i]], 10, [
    Sub('lpc', coefs: [1500, -700, 150], precision: 12, shift: 10, rice2: true, po: 2, params: [3, 31, 17, 9]),
    Sub('fixed', order: 2, wasted: 1, params: [2]),
  ], 6, 0);
  // Side/right, 300 samples (16-bit block size), rate in Hz: FIXED 3 with an escape, FIXED 4.
  final l1 = wave(300, 2), r1 = wave(300, 3, amp: 4000);
  add(l1, r1, 9, [
    Sub('fixed', order: 3, po: 1, params: [15, 12]),
    Sub('fixed', order: 4, po: 2, params: [14, 13, 15, 12]),
  ], 7, 13);
  // Left/side, 192 samples, rate in tens of Hz: FIXED 0 in Rice2 over 8 partitions, constant side.
  final l2 = wave(192, 4);
  add(l2, [for (final v in l2) v - 7], 8, [
    Sub('fixed', order: 0, rice2: true, po: 3, params: [12, 13, 14, 31, 11, 12, 13, 18]),
    Sub('constant'),
  ], 1, 14);
  // Independent, 256 samples, rate in kHz: LPC 8 and LPC 32.
  final l3 = wave(256, 5), r3 = wave(256, 6, amp: 20000);
  add(l3, r3, 1, [
    Sub('lpc', coefs: [3000, -1000, 200, 0, -50, 10, 0, 1], precision: 14, shift: 11, params: [11]),
    Sub('lpc', coefs: [for (var j = 0; j < 32; j++) j.isEven ? 900 - 20 * j : -300 + 9 * j], precision: 15,
        shift: 12, po: 3, params: [13, 13, 13, 13, 13, 15, 13, 13]),
  ], 8, 12);
  return (left, right, Uint8List.fromList([...streamHeader(channels: 2, total: left.length, maxBlock: 300), ...body]));
}

void main() {
  for (final name in fixtures) {
    test('$name.flac decodes to what soundfile reads', () {
      final bytes = File('$dir/$name.flac').readAsBytesSync();
      final audio = decodeFlac(bytes);
      final want16 = s16(name);
      final wav = readFlac('$dir/$name.flac');
      expect(wav.rate, 16000);
      expect(wav.samples, [for (var i = 0; i < want16.length; i += audio.channels.length) want16[i]]);
      if (audio.bitsPerSample == 16) {
        expectChannels(audio, want16, 0);
      } else {
        final s32 = Int32List.sublistView(File('$dir/$name.s32').readAsBytesSync());
        expectChannels(audio, s32, 32 - audio.bitsPerSample);
      }
    });
  }

  test('the fixtures cover every kind of subframe and channel mode the encoder chose', () {
    Map<String, int> stats(String name) {
      final s = <String, int>{};
      decodeFlac(File('$dir/$name.flac').readAsBytesSync(), stats: s);
      return s;
    }

    expect(stats('silence').keys, contains('constant'));
    expect(stats('noise').keys, contains('verbatim'));
    expect(stats('tone').keys, contains('lpc'));
    expect(stats('quiet_steps').keys, containsAll(['wasted', 'fixed1']));
    expect(stats('stereo').keys, contains('left_side'));
    expect(stats('stereo24').keys, contains('side_right'));
    expect(stats('mid_side').keys, contains('mid_side'));
    expect(stats('mid_side_fixed').keys, contains('fixed0'));
    expect(decodeFlac(File('$dir/byte8.flac').readAsBytesSync()).bitsPerSample, 8);
  });

  test('hand-made stream: every channel mode, Rice2, escapes, fixed 0-4, LPC 3/8/32, header codes', () {
    final (left, right, bytes) = handMade();
    final stats = <String, int>{};
    final audio = decodeFlac(bytes, stats: stats);
    expect(audio.sampleRate, 16000);
    expect(audio.channels[0], left);
    expect(audio.channels[1], right);
    expect(stats.keys, containsAll(['mid_side', 'side_right', 'left_side', 'independent', 'rice', 'rice2', 'escape',
        'wasted', 'constant', 'fixed0', 'fixed2', 'fixed3', 'fixed4', 'lpc']));

    // An ID3v2 tag in front is skipped.
    final tagged = Uint8List.fromList([0x49, 0x44, 0x33, 4, 0, 0, 0, 0, 0, 5, 1, 2, 3, 4, 5, ...bytes]);
    expect(decodeFlac(tagged).channels[0], left);
  });

  test('a changed byte fails the CRC instead of returning wrong audio', () {
    final bytes = File('$dir/tone.flac').readAsBytesSync();
    final body = Uint8List.fromList(bytes)..[bytes.length - 500] ^= 0x10;
    expect(() => decodeFlac(body), throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('CRC'))));

    // In a frame header: 16-bit becomes 20-bit, same header length, so only CRC-8 can tell.
    final (_, _, made) = handMade();
    const first = 4 + (4 + 34) + (4 + 5) + (4 + 3); // after fLaC and three metadata blocks
    expect(made.sublist(first, first + 2), [0xff, 0xf9]);
    final header = Uint8List.fromList(made)..[first + 3] ^= 0x02;
    expect(() => decodeFlac(header),
        throwsA(isA<FormatException>().having((e) => e.message, 'message', contains('header CRC'))));
  });

  test('truncated or foreign data throws FormatException', () {
    final bytes = File('$dir/tone.flac').readAsBytesSync();
    expect(() => decodeFlac(Uint8List.sublistView(bytes, 0, bytes.length - 100)), throwsFormatException);
    expect(() => decodeFlac(Uint8List.fromList('RIFF0000WAVE'.codeUnits)), throwsFormatException);
  });

  test('readAudio16 reads WAV, FLAC and raw PCM by extension or by first bytes', () {
    final tmp = Directory.systemTemp.createTempSync('flac_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final want = readFlac('$dir/tone.flac').samples;
    final pcm = Uint8List.sublistView(want);
    final wav = File(p.join(tmp.path, 'a.wav'))..writeAsBytesSync([...WavWriter.header(pcm.length, rate), ...pcm]);
    final raw = File(p.join(tmp.path, 'a.pcm'))..writeAsBytesSync(pcm);
    final flacCopy = File('$dir/tone.flac').copySync(p.join(tmp.path, 'audio'));
    final wavCopy = wav.copySync(p.join(tmp.path, 'audio2'));
    expect(readAudio16('$dir/tone.flac'), want);
    expect(readAudio16(wav.path), want);
    expect(readAudio16(raw.path), want);
    expect(readAudio16(flacCopy.path), want);
    expect(readAudio16(wavCopy.path), want);
  });
}
