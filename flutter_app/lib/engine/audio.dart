// Audio the way engine.py sees it: 16 kHz mono 16-bit samples.
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

const rate = 16000;

class Wav {
  Wav(this.samples, this.rate);
  final Int16List samples;
  final int rate;
  double get seconds => samples.length / rate;
}

/// A 16-bit PCM WAV file (the iPad app's audio.wav, a test file, a converted recording).
Wav readWav(String path) {
  final plain = _plainWav(path);
  if (plain != null) return plain;
  final bytes = File(path).readAsBytesSync();
  final d = ByteData.sublistView(bytes);
  if (bytes.length < 12 || String.fromCharCodes(bytes.sublist(0, 4)) != 'RIFF') {
    throw FormatException('$path is not a WAV file');
  }
  var pos = 12, sampleRate = rate, channels = 1, bits = 16;
  while (pos + 8 <= bytes.length) {
    final id = String.fromCharCodes(bytes.sublist(pos, pos + 4));
    var size = d.getUint32(pos + 4, Endian.little);
    if (id == 'fmt ') {
      channels = d.getUint16(pos + 10, Endian.little);
      sampleRate = d.getUint32(pos + 12, Endian.little);
      bits = d.getUint16(pos + 22, Endian.little);
    } else if (id == 'data') {
      if (bits != 16) throw FormatException('$path: only 16-bit WAV is supported');
      if (size == 0 || pos + 8 + size > bytes.length) size = bytes.length - pos - 8; // header not finished
      final frames = size ~/ (2 * channels);
      final out = Int16List(frames);
      for (var i = 0; i < frames; i++) {
        out[i] = d.getInt16(pos + 8 + i * 2 * channels, Endian.little); // first channel
      }
      return Wav(out, sampleRate);
    }
    pos += 8 + size + (size & 1);
  }
  throw FormatException('$path has no audio data');
}

/// The app's own recordings (wav_writer.dart: a 44-byte header, one channel) go straight into the
/// sample buffer, without a second copy of the file in memory. null: read it the general way.
Wav? _plainWav(String path) {
  if (Endian.host != Endian.little) return null;
  final f = File(path).openSync();
  try {
    final total = f.lengthSync(), head = f.readSync(44);
    if (head.length < 44) return null;
    final d = ByteData.sublistView(head);
    String text(int at) => String.fromCharCodes(head.sublist(at, at + 4));
    if (text(0) != 'RIFF' || text(12) != 'fmt ' || text(36) != 'data') return null;
    if (d.getUint32(16, Endian.little) != 16 || d.getUint16(22, Endian.little) != 1 || d.getUint16(34, Endian.little) != 16) return null;
    var size = d.getUint32(40, Endian.little);
    if (size == 0 || 44 + size > total) size = total - 44; // header not finished
    final out = Int16List(size ~/ 2), into = Uint8List.sublistView(out);
    for (var at = 0; at < into.length;) {
      final n = f.readIntoSync(into, at);
      if (n <= 0) return null;
      at += n;
    }
    return Wav(out, d.getUint32(24, Endian.little));
  } finally {
    f.closeSync();
  }
}

/// Raw 16-bit little-endian samples (the desktop recorder's mic.pcm / computer.pcm).
Int16List readPcm(String path) {
  final bytes = File(path).readAsBytesSync();
  return Int16List.fromList(Int16List.sublistView(bytes, 0, bytes.length & ~1)); // end counts bytes
}

Float32List toFloat(Int16List q) {
  final out = Float32List(q.length);
  for (var i = 0; i < q.length; i++) {
    out[i] = q[i] / 32768;
  }
  return out;
}

/// engine.normalize: lift quiet speech to a 0.7 peak (99.9th percentile), at most 20x; leave silence alone.
/// The peak comes from whole-number samples and the gain is applied in double precision, exactly as
/// engine.py and the iPad's Swift do, so all three hand the model identical samples.
Float32List normalize(Float32List x) {
  final gain = _gain(x.length, (i) => x[i] * 32768);
  if (gain == null) return x;
  final out = Float32List(x.length);
  for (var i = 0; i < x.length; i++) {
    out[i] = max(-1.0, min(1.0, x[i] * gain)); // double multiply, rounded once into float32
  }
  return out;
}

/// The whole recording levelled as [normalize] does, but converted a stretch at a time: a 2.6-hour
/// meeting is 300 MB of samples, and holding it as floats, twice, took another 1.2 GB.
abstract interface class Audio {
  int get length;
  Float32List slice(int lo, int hi);
}

class Levelled implements Audio {
  Levelled(this._q) : _by = _gain(_q.length, (i) => _q[i].toDouble());
  final Int16List _q;
  final double? _by;
  @override
  int get length => _q.length;
  @override
  Float32List slice(int lo, int hi) {
    final out = toFloat(Int16List.sublistView(_q, lo, hi)), gain = _by;
    if (gain == null) return out;
    for (var i = 0; i < out.length; i++) {
      out[i] = max(-1.0, min(1.0, out[i] * gain));
    }
    return out;
  }
}

/// Samples already levelled and in memory (combining two recordings).
class Ready implements Audio {
  Ready(this._x);
  final Float32List _x;
  @override
  int get length => _x.length;
  @override
  Float32List slice(int lo, int hi) => Float32List.sublistView(_x, lo, hi);
}

/// [normalize]'s gain, or null to leave the sound alone. [at] gives sample i times 32768.
double? _gain(int length, double Function(int i) at) {
  if (length == 0) return null;
  // |sample| is a whole number 0..32768 (x is a 16-bit sample / 32768), so a count of each value
  // finds the exact order statistics without sorting an hour of audio.
  final counts = Int32List(32769);
  for (var i = 0; i < length; i++) {
    final v = at(i);
    var r = v.roundToDouble(); // np.rint: a half goes to the even neighbour (only off the 16-bit grid)
    if ((r - v).abs() == 0.5 && r % 2 != 0) r -= (r - v) * 2;
    counts[r.abs().toInt()]++;
  }
  int nth(int k) {
    var seen = 0;
    for (var v = 0; v < counts.length; v++) {
      seen += counts[v];
      if (seen > k) return v;
    }
    return counts.length - 1;
  }

  final pos = 0.999 * (length - 1);
  final lo = pos.floor(), hi = min(lo + 1, length - 1);
  final qlo = nth(lo).toDouble(), qhi = nth(hi).toDouble();
  final peak = (qlo + (qhi - qlo) * (pos - lo)) / 32768;
  if (peak < 0.003) return null;
  return min(0.7 / peak, 20.0);
}

/// engine.chunks: cut at the quietest 0.2 s between 18 and 28 seconds in; nothing is dropped.
/// The energy is a whole-number sum of squared samples, so Python, Swift and Dart cut identically.
List<(int, int)> cuts(List<int> q, {double low = 18, double high = 28}) {
  final out = <(int, int)>[];
  const frame = rate ~/ 5;
  var start = 0;
  while (start < q.length) {
    if (q.length - start <= (high * rate).toInt()) {
      out.add((start, q.length));
      break;
    }
    final a = start + (low * rate).toInt(), b = start + (high * rate).toInt();
    final n = (b - a) ~/ frame;
    var best = -1, at = 0;
    for (var i = 0; i < n; i++) {
      var sum = 0;
      final base = a + i * frame;
      for (var k = 0; k < frame; k++) {
        final v = q[base + k];
        sum += v * v;
      }
      if (best < 0 || sum < best) {
        best = sum;
        at = i;
      }
    }
    final cut = a + at * frame + frame ~/ 2;
    out.add((start, cut));
    start = cut;
  }
  return out;
}
