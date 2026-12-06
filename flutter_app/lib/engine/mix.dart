// Online call: the microphone and the computer's own sound in one track, as engine.load mixes the
// desktop's mic.pcm and computer.pcm (summed, clipped). Mixing while recording keeps audio.wav the
// one crash-safe file both apps read, and lets the live preview hear the other side of the call.
import 'dart:typed_data';

class SoundMixer {
  SoundMixer({this.rate = 16000, double keep = 1.0}) : _keep = (rate * keep).round();
  final int rate;
  final int _keep; // most computer sound held back while the microphone is slow (the clocks drift)
  final _queue = <Int16List>[];
  int _queued = 0, _head = 0; // samples waiting; how far into _queue.first
  final _micOdd = _Odd(), _computerOdd = _Odd(); // a chunk may end halfway through a sample

  /// Computer sound arrives: hold it until the microphone's next chunk.
  void addComputer(Uint8List pcm) {
    final s = _computerOdd.samples(pcm);
    if (s.isEmpty) return;
    _queue.add(s);
    _queued += s.length;
    while (_queued > _keep) {
      _take(_queued - _keep, null); // the oldest goes: the mic fell behind (switching, stalled)
    }
  }

  /// Forget held computer sound (pause: nothing from before Resume may slip into the recording).
  void clear() {
    _queue.clear();
    _queued = 0;
    _head = 0;
  }

  /// A microphone chunk becomes the mixed chunk to write: mic + computer, clipped to 16 bits.
  Uint8List mix(Uint8List mic) {
    final out = _micOdd.samples(mic);
    _take(out.length, out);
    return out.buffer.asUint8List();
  }

  /// Take [n] samples off the queue, adding them into [into] when given.
  void _take(int n, Int16List? into) {
    var at = 0;
    while (at < n && _queue.isNotEmpty) {
      final first = _queue.first;
      final k = (first.length - _head) < (n - at) ? first.length - _head : n - at;
      if (into != null) {
        for (var i = 0; i < k; i++) {
          final s = into[at + i] + first[_head + i];
          into[at + i] = s > 32767 ? 32767 : (s < -32768 ? -32768 : s);
        }
      }
      at += k;
      _head += k;
      _queued -= k;
      if (_head == first.length) {
        _queue.removeAt(0);
        _head = 0;
      }
    }
  }
}

/// Little-endian 16-bit samples from byte chunks of any length and alignment.
class _Odd {
  int? _byte;
  Int16List samples(Uint8List chunk) {
    var bytes = chunk;
    if (_byte != null) {
      bytes = Uint8List(chunk.length + 1)
        ..[0] = _byte!
        ..setRange(1, chunk.length + 1, chunk);
      _byte = null;
    }
    final n = bytes.length ~/ 2;
    if (bytes.length.isOdd) _byte = bytes.last;
    final d = ByteData.sublistView(bytes);
    final out = Int16List(n);
    for (var i = 0; i < n; i++) {
      out[i] = d.getInt16(2 * i, Endian.little);
    }
    return out;
  }
}
