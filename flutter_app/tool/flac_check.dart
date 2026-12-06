// dart run tool/flac_check.dart <golden.json>
// Decodes every FLAC file named in golden.json (written by tests/flac_golden.py from soundfile)
// with the Dart decoder and compares: sample count, rate and the SHA-256 of the first channel as
// little-endian int16. Prints the decode time per file; exits 1 on any difference.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:meeting_recorder/engine/flac.dart';

void main(List<String> a) {
  final rows = jsonDecode(File(a[0]).readAsStringSync()) as List;
  var same = 0, minutes = 0.0, slowest = 0.0, total = 0.0;
  for (var i = 0; i < rows.length; i++) {
    final r = rows[i] as Map<String, dynamic>;
    final clock = Stopwatch()..start();
    final wav = readFlac(r['path'] as String);
    final secs = clock.elapsedMicroseconds / 1e6;
    final bytes = Uint8List.sublistView(wav.samples);
    final ok = wav.samples.length == r['n'] && wav.rate == r['rate'] && sha256(bytes) == r['sha256'];
    if (ok) same++;
    final min = wav.samples.length / wav.rate / 60;
    minutes += min;
    total += secs;
    if (secs > slowest) slowest = secs;
    print('${i + 1}/${rows.length} ${min.toStringAsFixed(1)} min  decode ${secs.toStringAsFixed(2)} s  '
        '${ok ? 'identical' : 'DIFFERENT (n ${wav.samples.length} vs ${r['n']})'}');
  }
  print('$same/${rows.length} bit-identical, ${minutes.toStringAsFixed(0)} min of audio, '
      'decode ${total.toStringAsFixed(1)} s in all, slowest ${slowest.toStringAsFixed(2)} s');
  if (same != rows.length) exitCode = 1;
}

const _k = [
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5, //
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
];

/// SHA-256 as a hex string (no package dependency for one check tool).
String sha256(Uint8List data) {
  final h = Uint32List.fromList(
      [0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a, 0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19]);
  final padded = Uint8List(((data.length + 9 + 63) ~/ 64) * 64)..setRange(0, data.length, data);
  padded[data.length] = 0x80;
  ByteData.sublistView(padded).setUint64(padded.length - 8, data.length * 8);
  final bd = ByteData.sublistView(padded);
  final w = Uint32List(64);
  int rotr(int x, int n) => ((x >>> n) | (x << (32 - n))) & 0xffffffff;
  for (var off = 0; off < padded.length; off += 64) {
    for (var t = 0; t < 16; t++) {
      w[t] = bd.getUint32(off + 4 * t);
    }
    for (var t = 16; t < 64; t++) {
      final x = w[t - 15], y = w[t - 2];
      final s0 = rotr(x, 7) ^ rotr(x, 18) ^ (x >>> 3), s1 = rotr(y, 17) ^ rotr(y, 19) ^ (y >>> 10);
      w[t] = w[t - 16] + s0 + w[t - 7] + s1;
    }
    var a = h[0], b = h[1], c = h[2], d = h[3], e = h[4], f = h[5], g = h[6], hh = h[7];
    for (var t = 0; t < 64; t++) {
      final t1 = (hh + (rotr(e, 6) ^ rotr(e, 11) ^ rotr(e, 25)) + ((e & f) ^ (~e & g)) + _k[t] + w[t]) & 0xffffffff;
      final t2 = ((rotr(a, 2) ^ rotr(a, 13) ^ rotr(a, 22)) + ((a & b) ^ (a & c) ^ (b & c))) & 0xffffffff;
      hh = g;
      g = f;
      f = e;
      e = (d + t1) & 0xffffffff;
      d = c;
      c = b;
      b = a;
      a = (t1 + t2) & 0xffffffff;
    }
    h[0] += a;
    h[1] += b;
    h[2] += c;
    h[3] += d;
    h[4] += e;
    h[5] += f;
    h[6] += g;
    h[7] += hh;
  }
  return [for (final v in h) v.toRadixString(16).padLeft(8, '0')].join();
}
