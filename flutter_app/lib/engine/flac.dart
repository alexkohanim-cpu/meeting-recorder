// FLAC in pure Dart (RFC 9639): the desktop recorder's audio.flac, decoded to the same samples
// soundfile hands engine.py. Every frame's header CRC-8 and frame CRC-16 is checked; a mismatch,
// a reserved code or a truncated stream throws FormatException rather than yielding wrong audio.
import 'dart:io';
import 'dart:typed_data';

import 'audio.dart';

/// A FLAC file's first channel as 16-bit samples, like readWav. Sample sizes other than 16 bits
/// are converted the way libsndfile does for `dtype="int16"`: shifted, never rounded.
Wav readFlac(String path) {
  final d = _Decoder(File(path).readAsBytesSync(), path, all: false)..run();
  return Wav(d.first16, d.sampleRate);
}

/// Every channel at its own bit depth (sign-extended, not scaled), for tests and tools.
class FlacAudio {
  FlacAudio(this.channels, this.sampleRate, this.bitsPerSample);
  final List<Int32List> channels;
  final int sampleRate;
  final int bitsPerSample;
}

/// [stats], when given, counts what the stream used: subframe kinds (constant, verbatim, fixed0..4,
/// lpc), channel modes (independent, left_side, side_right, mid_side), rice, rice2, escape, wasted.
FlacAudio decodeFlac(Uint8List bytes, {String name = 'FLAC data', Map<String, int>? stats}) {
  final d = _Decoder(bytes, name, all: true)
    .._stats = stats
    ..run();
  return FlacAudio(d.all32, d.sampleRate, d.bitsPerSample);
}

/// One entry point for recordings: a WAV file, a FLAC file or raw 16-bit little-endian PCM (.pcm),
/// chosen by extension and, failing that, by the file's first bytes.
Int16List readAudio16(String path) {
  final lower = path.toLowerCase();
  if (lower.endsWith('.wav')) return readWav(path).samples;
  if (lower.endsWith('.flac')) return readFlac(path).samples;
  if (!lower.endsWith('.pcm')) {
    final f = File(path).openSync();
    final tag = String.fromCharCodes(f.readSync(4));
    f.closeSync();
    if (tag == 'RIFF') return readWav(path).samples;
    if (tag == 'fLaC' || tag.startsWith('ID3')) return readFlac(path).samples;
  }
  // Not readPcm: Int16List.sublistView counts its end in the source's elements (bytes), so
  // readPcm's `bytes.length ~/ 2` keeps only the first half of the file.
  final bytes = File(path).readAsBytesSync();
  return Int16List.sublistView(bytes, 0, bytes.length & ~1);
}

const _blockSizes = [0, 192, 576, 1152, 2304, 4608, 0, 0, 256, 512, 1024, 2048, 4096, 8192, 16384, 32768];
const _sampleRates = [0, 88200, 176400, 192000, 8000, 16000, 22050, 24000, 32000, 44100, 48000, 96000];
const _sampleSizes = [0, 8, 12, 0, 16, 20, 24, 32];

final Uint8List _crc8 = () {
  final t = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    var c = i;
    for (var k = 0; k < 8; k++) {
      c = (c & 0x80) != 0 ? ((c << 1) ^ 0x07) & 0xff : (c << 1) & 0xff;
    }
    t[i] = c;
  }
  return t;
}();

final Uint16List _crc16 = () {
  final t = Uint16List(256);
  for (var i = 0; i < 256; i++) {
    var c = i << 8;
    for (var k = 0; k < 8; k++) {
      c = (c & 0x8000) != 0 ? ((c << 1) ^ 0x8005) & 0xffff : (c << 1) & 0xffff;
    }
    t[i] = c;
  }
  return t;
}();

class _Decoder {
  _Decoder(this._b, this._name, {required this.all});
  final Uint8List _b;
  final String _name;
  final bool all;

  // Bit reader: the low _bits bits of _cache are the next unread bits, most significant first
  // (64-bit native ints, so not for the web).
  // Refilling stops at 56 bits, so reads of up to 49 bits always fit.
  int _cache = 0, _bits = 0, _pos = 0;

  int sampleRate = 0, channels = 0, bitsPerSample = 0, _total = 0, _maxBlock = 0;
  int _count = 0;
  Int16List first16 = Int16List(0);
  List<Int32List> all32 = [];
  List<Int32List> _work = [];
  final _coefs = Int32List(32);
  Map<String, int>? _stats;

  void _note(String what) {
    final s = _stats;
    if (s != null) s[what] = (s[what] ?? 0) + 1;
  }

  Never _bad(String why) => throw FormatException('$_name: $why');

  void _refill() {
    while (_bits <= 48 && _pos < _b.length) {
      _cache = (_cache << 8) | _b[_pos++];
      _bits += 8;
    }
  }

  int _read(int n) {
    if (_bits < n) {
      _refill();
      if (_bits < n) _bad('truncated');
    }
    _bits -= n;
    return (_cache >>> _bits) & ((1 << n) - 1);
  }

  int _signed(int n) {
    if (n == 0) return 0;
    final v = _read(n);
    return (v << (64 - n)) >> (64 - n);
  }

  int _unary() {
    var q = 0;
    while (true) {
      if (_bits == 0) {
        _refill();
        if (_bits == 0) _bad('truncated');
      }
      final v = _cache & ((1 << _bits) - 1);
      if (v == 0) {
        q += _bits;
        _bits = 0;
        continue;
      }
      final lead = _bits - v.bitLength;
      _bits -= lead + 1;
      return q + lead;
    }
  }

  /// Index of the next unread byte; only meaningful on a byte boundary.
  int get _bytePos => _pos - (_bits >> 3);

  void run() {
    final b = _b;
    var p = 0;
    if (b.length >= 10 && b[0] == 0x49 && b[1] == 0x44 && b[2] == 0x33) {
      // An ID3v2 tag in front of the stream: its size is four 7-bit bytes.
      final size = (b[6] & 0x7f) << 21 | (b[7] & 0x7f) << 14 | (b[8] & 0x7f) << 7 | (b[9] & 0x7f);
      p = 10 + size + ((b[5] & 0x10) != 0 ? 10 : 0);
    }
    if (p + 4 > b.length || b[p] != 0x66 || b[p + 1] != 0x4c || b[p + 2] != 0x61 || b[p + 3] != 0x43) {
      _bad('not a FLAC file');
    }
    p += 4;
    var first = true, last = false;
    while (!last) {
      if (p + 4 > b.length) _bad('truncated metadata');
      last = (b[p] & 0x80) != 0;
      final type = b[p] & 0x7f;
      final len = b[p + 1] << 16 | b[p + 2] << 8 | b[p + 3];
      p += 4;
      if (p + len > b.length) _bad('truncated metadata');
      if (first != (type == 0)) _bad('STREAMINFO must be the first metadata block');
      if (type == 127) _bad('invalid metadata block type');
      if (type == 0) {
        if (len < 34) _bad('short STREAMINFO');
        _maxBlock = b[p + 2] << 8 | b[p + 3];
        sampleRate = b[p + 10] << 12 | b[p + 11] << 4 | b[p + 12] >> 4;
        channels = ((b[p + 12] >> 1) & 7) + 1;
        bitsPerSample = ((b[p + 12] & 1) << 4 | b[p + 13] >> 4) + 1;
        _total = (b[p + 13] & 0x0f) << 32 | b[p + 14] << 24 | b[p + 15] << 16 | b[p + 16] << 8 | b[p + 17];
        // 32-bit streams need 33-bit side channels, beyond the Int32List working buffers.
        if (bitsPerSample < 4 || bitsPerSample > 24) _bad('$bitsPerSample-bit FLAC is not supported');
      }
      first = false;
      p += len;
    }

    final cap = _total > 0 ? _total : (_maxBlock > 0 ? _maxBlock : 4096);
    if (all) {
      all32 = [for (var c = 0; c < channels; c++) Int32List(cap)];
    } else {
      first16 = Int16List(cap);
    }
    _work = [for (var c = 0; c < channels; c++) Int32List(_maxBlock > 16 ? _maxBlock : 4096)];
    _pos = p;
    _cache = 0;
    _bits = 0;
    while (_bytePos < b.length) {
      if (_total > 0 && _count >= _total) break; // anything after the last frame is not audio
      _frame();
    }
    if (_total > 0 && _count != _total) _bad('stream has $_count samples, STREAMINFO says $_total');
    if (all) {
      all32 = [for (final c in all32) c.length == _count ? c : Int32List.sublistView(c, 0, _count)];
    } else if (first16.length != _count) {
      first16 = Int16List.sublistView(first16, 0, _count);
    }
  }

  void _frame() {
    final start = _bytePos;
    if (start + 2 > _b.length || _b[start] != 0xff || (_b[start + 1] & 0xfe) != 0xf8) {
      _bad('lost frame sync at byte $start');
    }
    _read(15); // 14 sync bits and a reserved 0
    _read(1); // blocking strategy: the coded number below is a frame or a sample number
    final bsCode = _read(4), srCode = _read(4), chCode = _read(4), ssCode = _read(3);
    if (_read(1) != 0) _bad('reserved frame header bit set');
    final lead = _read(8);
    var extra = 0;
    if (lead >= 0x80) {
      if (lead < 0xc0 || lead == 0xff) _bad('bad coded number');
      extra = 7 - (lead ^ 0xff).bitLength; // leading ones minus one: 110xxxxx -> 1 ... 11111110 -> 6
      for (var i = 0; i < extra; i++) {
        if (_read(8) & 0xc0 != 0x80) _bad('bad coded number');
      }
    }
    int n;
    if (bsCode == 0) _bad('reserved block size');
    if (bsCode == 6) {
      n = _read(8) + 1;
    } else if (bsCode == 7) {
      n = _read(16) + 1;
    } else {
      n = _blockSizes[bsCode];
    }
    var frameRate = srCode < 12 ? _sampleRates[srCode] : 0;
    if (srCode == 12) {
      frameRate = _read(8) * 1000;
    } else if (srCode == 13) {
      frameRate = _read(16);
    } else if (srCode == 14) {
      frameRate = _read(16) * 10;
    } else if (srCode == 15) {
      _bad('invalid sample rate code');
    }
    if (sampleRate == 0) sampleRate = frameRate; // STREAMINFO may leave the rate unknown
    var bps = bitsPerSample;
    if (ssCode != 0) {
      bps = _sampleSizes[ssCode];
      if (bps == 0) _bad('reserved sample size');
      if (bps > 24) _bad('$bps-bit FLAC is not supported');
    }
    final crcAt = _bytePos;
    final crc = _read(8);
    var c8 = 0;
    for (var i = start; i < crcAt; i++) {
      c8 = _crc8[c8 ^ _b[i]];
    }
    if (c8 != crc) _bad('frame header CRC mismatch at byte $start');

    final nch = chCode < 8 ? chCode + 1 : 2;
    if (chCode > 10) _bad('reserved channel assignment');
    if (nch != channels) _bad('frame has $nch channels, STREAMINFO says $channels');
    if (_stats != null) _note(chCode < 8 ? 'independent' : const ['left_side', 'side_right', 'mid_side'][chCode - 8]);
    if (n > _work[0].length) _work = [for (var c = 0; c < channels; c++) Int32List(n)];
    for (var ch = 0; ch < nch; ch++) {
      final side = (chCode == 8 && ch == 1) || (chCode == 9 && ch == 0) || (chCode == 10 && ch == 1);
      _subframe(_work[ch], n, bps + (side ? 1 : 0));
    }
    _bits -= _bits & 7; // zero padding to a byte boundary
    final end = _bytePos;
    final crc16 = _read(16);
    var c16 = 0;
    final b = _b;
    for (var i = start; i < end; i++) {
      c16 = ((c16 << 8) & 0xffff) ^ _crc16[(c16 >> 8) ^ b[i]];
    }
    if (c16 != crc16) _bad('frame CRC mismatch at byte $start');

    final a = _work[0], s = nch > 1 ? _work[1] : a;
    if (chCode == 8) {
      for (var i = 0; i < n; i++) {
        s[i] = a[i] - s[i]; // right = left - side
      }
    } else if (chCode == 9) {
      for (var i = 0; i < n; i++) {
        a[i] = a[i] + s[i]; // left = side + right
      }
    } else if (chCode == 10) {
      for (var i = 0; i < n; i++) {
        final side = s[i], mid = (a[i] << 1) | (side & 1);
        a[i] = (mid + side) >> 1;
        s[i] = (mid - side) >> 1;
      }
    }
    _append(n);
  }

  void _append(int n) {
    final at = _count;
    if (all) {
      if (at + n > all32[0].length) {
        all32 = [for (final c in all32) Int32List(2 * (at + n))..setRange(0, at, c)];
      }
      for (var ch = 0; ch < channels; ch++) {
        all32[ch].setRange(at, at + n, _work[ch]);
      }
    } else {
      if (at + n > first16.length) first16 = Int16List(2 * (at + n))..setRange(0, at, first16);
      final out = first16, w = _work[0];
      final shift = bitsPerSample - 16;
      if (shift == 0) {
        for (var i = 0; i < n; i++) {
          out[at + i] = w[i];
        }
      } else if (shift > 0) {
        for (var i = 0; i < n; i++) {
          out[at + i] = w[i] >> shift;
        }
      } else {
        for (var i = 0; i < n; i++) {
          out[at + i] = w[i] << -shift;
        }
      }
    }
    _count += n;
  }

  void _subframe(Int32List dst, int n, int bps) {
    if (_read(1) != 0) _bad('subframe padding bit set');
    final type = _read(6);
    var wasted = 0;
    if (_read(1) == 1) wasted = _unary() + 1;
    final eb = bps - wasted;
    if (eb <= 0) _bad('too many wasted bits');
    if (_stats != null) {
      if (wasted > 0) _note('wasted');
      _note(type == 0 ? 'constant' : type == 1 ? 'verbatim' : type >= 32 ? 'lpc' : 'fixed${type - 8}');
    }
    if (type == 0) {
      final v = _signed(eb);
      for (var i = 0; i < n; i++) {
        dst[i] = v;
      }
    } else if (type == 1) {
      for (var i = 0; i < n; i++) {
        dst[i] = _signed(eb);
      }
    } else if (type >= 8 && type <= 12) {
      final order = type - 8;
      if (order > n) _bad('predictor order exceeds block size');
      for (var i = 0; i < order; i++) {
        dst[i] = _signed(eb);
      }
      _residual(dst, n, order);
      _fixed(dst, n, order);
    } else if (type >= 32) {
      final order = type - 31;
      if (order > n) _bad('predictor order exceeds block size');
      for (var i = 0; i < order; i++) {
        dst[i] = _signed(eb);
      }
      final precision = _read(4) + 1;
      if (precision == 16) _bad('invalid LPC precision');
      final shift = _signed(5);
      if (shift < 0) _bad('negative LPC shift');
      for (var i = 0; i < order; i++) {
        _coefs[i] = _signed(precision);
      }
      _residual(dst, n, order);
      _lpc(dst, n, order, shift);
    } else {
      _bad('reserved subframe type $type');
    }
    if (wasted > 0) {
      for (var i = 0; i < n; i++) {
        dst[i] = dst[i] << wasted;
      }
    }
  }

  void _fixed(Int32List x, int n, int order) {
    switch (order) {
      case 1:
        for (var i = 1; i < n; i++) {
          x[i] += x[i - 1];
        }
      case 2:
        for (var i = 2; i < n; i++) {
          x[i] += 2 * x[i - 1] - x[i - 2];
        }
      case 3:
        for (var i = 3; i < n; i++) {
          x[i] += 3 * x[i - 1] - 3 * x[i - 2] + x[i - 3];
        }
      case 4:
        for (var i = 4; i < n; i++) {
          x[i] += 4 * x[i - 1] - 6 * x[i - 2] + 4 * x[i - 3] - x[i - 4];
        }
    }
  }

  void _lpc(Int32List x, int n, int order, int shift) {
    final c = _coefs;
    if (order == 8) {
      final c0 = c[0], c1 = c[1], c2 = c[2], c3 = c[3], c4 = c[4], c5 = c[5], c6 = c[6], c7 = c[7];
      for (var i = 8; i < n; i++) {
        final sum = c0 * x[i - 1] + c1 * x[i - 2] + c2 * x[i - 3] + c3 * x[i - 4] +
            c4 * x[i - 5] + c5 * x[i - 6] + c6 * x[i - 7] + c7 * x[i - 8];
        x[i] += sum >> shift;
      }
      return;
    }
    for (var i = order; i < n; i++) {
      var sum = 0;
      for (var j = 0; j < order; j++) {
        sum += c[j] * x[i - 1 - j];
      }
      x[i] += sum >> shift;
    }
  }

  /// Partitioned Rice (4-bit parameters) or Rice2 (5-bit) residuals into x[order..n).
  void _residual(Int32List x, int n, int order) {
    final method = _read(2);
    if (method > 1) _bad('reserved residual coding method');
    final paramBits = method == 0 ? 4 : 5, escape = method == 0 ? 15 : 31;
    final po = _read(4);
    final per = n >> po;
    if (per << po != n || per < order) _bad('bad partition order');
    final b = _b, len = b.length;
    var i = order;
    for (var part = 0; part < 1 << po; part++) {
      final end = (part + 1) * per;
      final k = _read(paramBits);
      if (_stats != null) _note(k == escape ? 'escape' : method == 0 ? 'rice' : 'rice2');
      if (k == escape) {
        final eb = _read(5);
        while (i < end) {
          x[i++] = _signed(eb);
        }
        continue;
      }
      // The hot loop: the reader's state lives in locals.
      var cache = _cache, bits = _bits, pos = _pos;
      final mask = (1 << k) - 1;
      while (i < end) {
        if (bits < 40) {
          while (bits <= 48 && pos < len) {
            cache = (cache << 8) | b[pos++];
            bits += 8;
          }
        }
        var q = 0;
        var v = cache & ((1 << bits) - 1);
        while (v == 0) {
          q += bits;
          bits = 0;
          while (bits <= 48 && pos < len) {
            cache = (cache << 8) | b[pos++];
            bits += 8;
          }
          if (bits == 0) _bad('truncated residual');
          v = cache & ((1 << bits) - 1);
        }
        final zeros = bits - v.bitLength;
        q += zeros;
        bits -= zeros + 1;
        if (bits < k) {
          while (bits <= 48 && pos < len) {
            cache = (cache << 8) | b[pos++];
            bits += 8;
          }
          if (bits < k) _bad('truncated residual');
        }
        bits -= k;
        final u = (q << k) | ((cache >>> bits) & mask);
        x[i++] = (u >>> 1) ^ -(u & 1);
      }
      _cache = cache;
      _bits = bits;
      _pos = pos;
    }
  }
}
