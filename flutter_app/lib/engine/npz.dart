// numpy's .npz files (a zip of .npy arrays), enough for voiceprints.npz: float16/32/64 arrays and a
// unicode string, read from what numpy.savez_compressed writes (zip64 headers included) and written
// so numpy.load reads them back.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'numerics.dart';

class NpyArray {
  NpyArray(this.descr, this.shape, this.data);
  final String descr; // '<f2', '<f4', '<f8', '<U13', ...
  final List<int> shape;
  final Object data; // Float64List of the values (floats), or String (unicode)

  int get size => shape.fold(1, (a, b) => a * b);
}

// ---------------------------------------------------------------- crc32

final Uint32List _crcTable = () {
  final t = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xedb88320 ^ (c >> 1) : c >> 1;
    }
    t[n] = c;
  }
  return t;
}();

int crc32(List<int> bytes) {
  var c = 0xffffffff;
  for (final b in bytes) {
    c = _crcTable[(c ^ b) & 0xff] ^ (c >> 8);
  }
  return c ^ 0xffffffff;
}

// ---------------------------------------------------------------- reading

Map<String, NpyArray> readNpz(String path) {
  final b = File(path).readAsBytesSync();
  final d = ByteData.sublistView(b);
  // end of central directory
  var eocd = -1;
  for (var i = b.length - 22; i >= 0 && i >= b.length - 22 - 65535; i--) {
    if (d.getUint32(i, Endian.little) == 0x06054b50) {
      eocd = i;
      break;
    }
  }
  if (eocd < 0) throw const FormatException('not a zip file');
  var count = d.getUint16(eocd + 10, Endian.little);
  var cdOffset = d.getUint32(eocd + 16, Endian.little);
  if ((count == 0xffff || cdOffset == 0xffffffff) && eocd >= 20 && d.getUint32(eocd - 20, Endian.little) == 0x07064b50) {
    final z64 = d.getUint64(eocd - 12, Endian.little);
    count = d.getUint64(z64 + 32, Endian.little);
    cdOffset = d.getUint64(z64 + 48, Endian.little);
  }
  final out = <String, NpyArray>{};
  var p = cdOffset;
  for (var n = 0; n < count; n++) {
    if (d.getUint32(p, Endian.little) != 0x02014b50) throw const FormatException('bad zip directory');
    final method = d.getUint16(p + 10, Endian.little);
    var csize = d.getUint32(p + 20, Endian.little);
    var usize = d.getUint32(p + 24, Endian.little);
    final nameLen = d.getUint16(p + 28, Endian.little);
    final extraLen = d.getUint16(p + 30, Endian.little);
    final commentLen = d.getUint16(p + 32, Endian.little);
    var local = d.getUint32(p + 42, Endian.little);
    final name = utf8.decode(b.sublist(p + 46, p + 46 + nameLen));
    // zip64 sizes and offset live in an extra field when the 32-bit ones are full
    var e = p + 46 + nameLen;
    final eEnd = e + extraLen;
    while (e + 4 <= eEnd) {
      final id = d.getUint16(e, Endian.little), len = d.getUint16(e + 2, Endian.little);
      if (id == 0x0001) {
        var q = e + 4;
        if (usize == 0xffffffff) {
          usize = d.getUint64(q, Endian.little);
          q += 8;
        }
        if (csize == 0xffffffff) {
          csize = d.getUint64(q, Endian.little);
          q += 8;
        }
        if (local == 0xffffffff) local = d.getUint64(q, Endian.little);
      }
      e += 4 + len;
    }
    p = eEnd + commentLen;
    final start = local + 30 + d.getUint16(local + 26, Endian.little) + d.getUint16(local + 28, Endian.little);
    final raw = Uint8List.sublistView(b, start, start + csize);
    final List<int> bytes = switch (method) {
      0 => raw,
      8 => ZLibDecoder(raw: true).convert(raw),
      _ => throw FormatException('zip method $method'),
    };
    final key = name.endsWith('.npy') ? name.substring(0, name.length - 4) : name;
    out[key] = readNpy(Uint8List.fromList(bytes));
  }
  return out;
}

NpyArray readNpy(Uint8List b) {
  if (b.length < 10 || b[0] != 0x93 || String.fromCharCodes(b.sublist(1, 6)) != 'NUMPY') {
    throw const FormatException('not a .npy array');
  }
  final d = ByteData.sublistView(b);
  final major = b[6];
  final hlen = major == 1 ? d.getUint16(8, Endian.little) : d.getUint32(8, Endian.little);
  final hstart = major == 1 ? 10 : 12;
  final header = latin1.decode(b.sublist(hstart, hstart + hlen));
  final descr = RegExp(r"""'descr':\s*'([^']*)'""").firstMatch(header)!.group(1)!;
  final fortran = RegExp(r"'fortran_order':\s*True").hasMatch(header);
  final shapeText = RegExp(r"'shape':\s*\(([^)]*)\)").firstMatch(header)!.group(1)!;
  final shape = [for (final s in shapeText.split(',')) if (s.trim().isNotEmpty) int.parse(s.trim())];
  if (fortran && shape.length > 1) throw const FormatException('Fortran-ordered arrays are not supported');
  final at = hstart + hlen;
  final size = shape.fold(1, (a, b) => a * b);
  if (descr.startsWith('<U')) {
    final chars = int.parse(descr.substring(2));
    final codes = <int>[];
    for (var i = 0; i < chars * size; i++) {
      final c = d.getUint32(at + 4 * i, Endian.little);
      if (c != 0) codes.add(c);
    }
    return NpyArray(descr, shape, String.fromCharCodes(codes));
  }
  final values = Float64List(size);
  switch (descr) {
    case '<f2':
      for (var i = 0; i < size; i++) {
        values[i] = halfToDouble(d.getUint16(at + 2 * i, Endian.little));
      }
    case '<f4':
      for (var i = 0; i < size; i++) {
        values[i] = d.getFloat32(at + 4 * i, Endian.little);
      }
    case '<f8':
      for (var i = 0; i < size; i++) {
        values[i] = d.getFloat64(at + 8 * i, Endian.little);
      }
    default:
      throw FormatException('unsupported array type $descr');
  }
  return NpyArray(descr, shape, values);
}

// ---------------------------------------------------------------- writing

/// One .npy file. values: float16 bit patterns (Uint16List, descr '<f2'), Float32List ('<f4'), or a
/// String (descr '`<U<n>`', a 0-d array).
Uint8List npyBytes(String descr, List<int> shape, Object values) {
  final shapeText = shape.isEmpty ? '()' : (shape.length == 1 ? '(${shape[0]},)' : '(${shape.join(', ')})');
  var header = "{'descr': '$descr', 'fortran_order': False, 'shape': $shapeText, }";
  final pad = 64 - (10 + header.length + 1) % 64;
  header = '$header${' ' * (pad % 64)}\n';
  final body = BytesBuilder();
  if (values is Uint16List) {
    final bd = ByteData(values.length * 2);
    for (var i = 0; i < values.length; i++) {
      bd.setUint16(2 * i, values[i], Endian.little);
    }
    body.add(bd.buffer.asUint8List());
  } else if (values is Float32List) {
    final bd = ByteData(values.length * 4);
    for (var i = 0; i < values.length; i++) {
      bd.setFloat32(4 * i, values[i], Endian.little);
    }
    body.add(bd.buffer.asUint8List());
  } else if (values is String) {
    final chars = int.parse(descr.substring(2));
    final runes = values.runes.toList();
    final bd = ByteData(chars * 4);
    for (var i = 0; i < runes.length && i < chars; i++) {
      bd.setUint32(4 * i, runes[i], Endian.little);
    }
    body.add(bd.buffer.asUint8List());
  }
  final hl = ByteData(2)..setUint16(0, header.length, Endian.little);
  return (BytesBuilder()
        ..add([0x93, ...'NUMPY'.codeUnits, 1, 0])
        ..add(hl.buffer.asUint8List())
        ..add(latin1.encode(header))
        ..add(body.takeBytes()))
      .takeBytes();
}

/// A compressed zip of named .npy files (numpy.savez_compressed), written through a ".partial" file.
void writeNpz(String path, Map<String, Uint8List> arrays) {
  final out = BytesBuilder();
  final central = BytesBuilder();
  // numpy's savez stamps every entry 1980-01-01 00:00 (zipfile.ZipInfo's default), so the same
  // arrays give the same file bytes in both apps.
  const time = 0;
  const date = (1 << 5) | 1;
  for (final e in arrays.entries) {
    final name = utf8.encode('${e.key}.npy');
    final data = ZLibEncoder(raw: true, level: 6).convert(e.value);
    final crc = crc32(e.value);
    final offset = out.length;
    ByteData h(int n) => ByteData(n);
    final local = h(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 0, Endian.little)
      ..setUint16(8, 8, Endian.little)
      ..setUint16(10, time, Endian.little)
      ..setUint16(12, date, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, e.value.length, Endian.little)
      ..setUint16(26, name.length, Endian.little)
      ..setUint16(28, 0, Endian.little);
    out
      ..add(local.buffer.asUint8List())
      ..add(name)
      ..add(data);
    final cd = h(46)
      ..setUint32(0, 0x02014b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      ..setUint16(6, 20, Endian.little)
      ..setUint16(8, 0, Endian.little)
      ..setUint16(10, 8, Endian.little)
      ..setUint16(12, time, Endian.little)
      ..setUint16(14, date, Endian.little)
      ..setUint32(16, crc, Endian.little)
      ..setUint32(20, data.length, Endian.little)
      ..setUint32(24, e.value.length, Endian.little)
      ..setUint16(28, name.length, Endian.little)
      ..setUint32(38, 0x01800000, Endian.little) // -rw------- like Python's zipfile
      ..setUint32(42, offset, Endian.little);
    central
      ..add(cd.buffer.asUint8List())
      ..add(name);
  }
  final cdBytes = central.takeBytes();
  final cdOffset = out.length;
  out.add(cdBytes);
  final end = ByteData(22)
    ..setUint32(0, 0x06054b50, Endian.little)
    ..setUint16(8, arrays.length, Endian.little)
    ..setUint16(10, arrays.length, Endian.little)
    ..setUint32(12, cdBytes.length, Endian.little)
    ..setUint32(16, cdOffset, Endian.little);
  out.add(end.buffer.asUint8List());
  final tmp = File('$path.partial');
  tmp.writeAsBytesSync(out.takeBytes(), flush: true);
  tmp.renameSync(path);
}
