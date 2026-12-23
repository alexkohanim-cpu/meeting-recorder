// A 16-bit mono WAV that stays playable while it is written: the header's sizes are rewritten every
// few seconds, so a crash or a dead battery loses at most those seconds (as the iPad's Swift writer).
import 'dart:io';
import 'dart:typed_data';

class WavWriter {
  WavWriter(String path, {this.rate = 16000}) : _f = File(path).openSync(mode: FileMode.write) {
    _f.writeFromSync(header(0, rate));
  }
  final RandomAccessFile _f;
  final int rate;
  int frames = 0;
  int _since = 0;
  int? _odd; // a byte left over from a chunk of odd length
  bool _closed = false;

  double get seconds => frames / rate;

  static Uint8List header(int dataBytes, int rate) {
    final b = ByteData(44);
    void text(int at, String s) {
      for (var i = 0; i < 4; i++) {
        b.setUint8(at + i, s.codeUnitAt(i));
      }
    }

    text(0, 'RIFF');
    b.setUint32(4, 36 + dataBytes, Endian.little);
    text(8, 'WAVE');
    text(12, 'fmt ');
    b.setUint32(16, 16, Endian.little);
    b.setUint16(20, 1, Endian.little);
    b.setUint16(22, 1, Endian.little);
    b.setUint32(24, rate, Endian.little);
    b.setUint32(28, rate * 2, Endian.little);
    b.setUint16(32, 2, Endian.little);
    b.setUint16(34, 16, Endian.little);
    text(36, 'data');
    b.setUint32(40, dataBytes, Endian.little);
    return b.buffer.asUint8List();
  }

  /// Little-endian 16-bit samples, as the recorder delivers them.
  void add(Uint8List pcm) {
    if (_closed || pcm.isEmpty) return;
    var data = pcm;
    if (_odd != null) {
      data = Uint8List(pcm.length + 1)
        ..[0] = _odd!
        ..setRange(1, pcm.length + 1, pcm);
      _odd = null;
    }
    if (data.length.isOdd) {
      _odd = data.last;
      data = Uint8List.sublistView(data, 0, data.length - 1);
    }
    // Always at the end of the good sound: a write that failed (no storage left) may have stopped
    // halfway through a chunk, or in the header at the start of the file.
    _f.setPositionSync(44 + frames * 2);
    try {
      _f.writeFromSync(data);
    } on FileSystemException {
      _odd = null;
      rethrow;
    }
    frames += data.length ~/ 2;
    _since += data.length ~/ 2;
    if (_since >= rate * 5) {
      _writeHeader();
      _since = 0;
    }
  }

  void _writeHeader() {
    _f.setPositionSync(0);
    _f.writeFromSync(header(frames * 2, rate));
    _f.flushSync();
  }

  void close() {
    if (_closed) return;
    _closed = true;
    _writeHeader();
    _f.closeSync();
  }

  /// Fix the header of a WAV left behind by a crash, from the file's length. Returns its seconds.
  static double repair(String path) {
    final file = File(path);
    final size = file.lengthSync();
    if (size < 44) return 0;
    final f = file.openSync(mode: FileMode.append);
    try {
      f.setPositionSync(0);
      final head = f.readSync(44);
      var rate = 16000;
      if (head.length == 44 && String.fromCharCodes(head.sublist(0, 4)) == 'RIFF') {
        final r = ByteData.sublistView(head).getUint32(24, Endian.little);
        if (r >= 8000 && r <= 192000) rate = r;
      }
      final dataBytes = (size - 44) ~/ 2 * 2;
      if (dataBytes + 44 != size) f.truncateSync(dataBytes + 44);
      f.setPositionSync(0);
      f.writeFromSync(header(dataBytes, rate));
      return dataBytes / (rate * 2);
    } finally {
      f.closeSync();
    }
  }
}
