// Python's way of writing JSON and text, so files written here are byte for byte what the desktop
// app writes: json.dumps (ASCII only, Python's float repr, its separators), str.split()/strip(),
// and write_text, which turns "\n" into "\r\n" on Windows.
import 'dart:io';

/// Python's repr() of a float: the shortest digits that read back, in exponent form below 1e-4 and
/// from 1e16 up ("1e-05", "1e+16"), otherwise plain with at least one decimal ("12.0").
String pyFloat(double x) {
  if (x.isNaN) return 'NaN';
  if (x.isInfinite) return x > 0 ? 'Infinity' : '-Infinity';
  if (x == 0) return x.isNegative ? '-0.0' : '0.0';
  final sign = x < 0 ? '-' : '';
  final e = x.abs().toStringAsExponential(); // shortest round-trip digits, e.g. 1.2345e-7
  final at = e.indexOf('e');
  final digits = e.substring(0, at).replaceAll('.', '');
  final exp = int.parse(e.substring(at + 1));
  if (exp < -4 || exp >= 16) {
    final mant = digits.length > 1 ? '${digits[0]}.${digits.substring(1)}' : digits;
    final ee = exp.abs().toString().padLeft(2, '0');
    return '$sign${mant}e${exp < 0 ? '-' : '+'}$ee';
  }
  final point = exp + 1; // digits before the decimal point
  String s;
  if (point <= 0) {
    s = '0.${'0' * -point}$digits';
  } else if (point >= digits.length) {
    s = '$digits${'0' * (point - digits.length)}.0';
  } else {
    s = '${digits.substring(0, point)}.${digits.substring(point)}';
  }
  return '$sign$s';
}

String _str(String s) {
  final b = StringBuffer('"');
  for (final c in s.codeUnits) {
    if (c == 0x22) {
      b.write(r'\"');
    } else if (c == 0x5c) {
      b.write(r'\\');
    } else if (c == 0x0a) {
      b.write(r'\n');
    } else if (c == 0x0d) {
      b.write(r'\r');
    } else if (c == 0x09) {
      b.write(r'\t');
    } else if (c == 0x08) {
      b.write(r'\b');
    } else if (c == 0x0c) {
      b.write(r'\f');
    } else if (c < 0x20 || c > 0x7e) {
      b.write('\\u${c.toRadixString(16).padLeft(4, '0')}');
    } else {
      b.writeCharCode(c);
    }
  }
  b.write('"');
  return b.toString();
}

/// json.dumps(value) (indent null: ", " and ": ") or json.dumps(value, indent=n).
String pyDumps(Object? value, {int? indent}) {
  final b = StringBuffer();
  void write(Object? v, int level) {
    if (v == null) {
      b.write('null');
    } else if (v is bool) {
      b.write(v ? 'true' : 'false');
    } else if (v is int) {
      b.write(v);
    } else if (v is double) {
      b.write(pyFloat(v));
    } else if (v is String) {
      b.write(_str(v));
    } else if (v is Map) {
      if (v.isEmpty) {
        b.write('{}');
        return;
      }
      b.write('{');
      var first = true;
      for (final e in v.entries) {
        if (!first) b.write(indent == null ? ', ' : ',');
        first = false;
        if (indent != null) b.write('\n${' ' * (indent * (level + 1))}');
        final k = e.key;
        b.write(_str(k is String ? k : (k is double ? pyFloat(k) : '$k')));
        b.write(': ');
        write(e.value, level + 1);
      }
      if (indent != null) b.write('\n${' ' * (indent * level)}');
      b.write('}');
    } else if (v is Iterable) {
      if (v.isEmpty) {
        b.write('[]');
        return;
      }
      b.write('[');
      var first = true;
      for (final x in v) {
        if (!first) b.write(indent == null ? ', ' : ',');
        first = false;
        if (indent != null) b.write('\n${' ' * (indent * (level + 1))}');
        write(x, level + 1);
      }
      if (indent != null) b.write('\n${' ' * (indent * level)}');
      b.write(']');
    } else if (v is num) {
      b.write(pyFloat(v.toDouble()));
    } else {
      throw ArgumentError('Object of type ${v.runtimeType} is not JSON serializable');
    }
  }

  write(value, 0);
  return b.toString();
}

/// Path.write_text(text, encoding="utf-8"): text mode writes "\r\n" for "\n" on Windows.
void pyWriteText(String path, String text) {
  File(path).writeAsStringSync(Platform.isWindows ? text.replaceAll('\n', '\r\n') : text);
}

/// Write text to path through path's ".partial" twin, then move it into place (as the Python app).
void pyReplaceText(String path, String partial, String text) {
  pyWriteText(partial, text);
  File(partial).renameSync(path);
}

/// Characters Python's str.isspace() accepts.
bool pyIsSpace(int c) =>
    (c >= 0x09 && c <= 0x0d) ||
    (c >= 0x1c && c <= 0x20) ||
    c == 0x85 ||
    c == 0xa0 ||
    c == 0x1680 ||
    (c >= 0x2000 && c <= 0x200a) ||
    c == 0x2028 ||
    c == 0x2029 ||
    c == 0x202f ||
    c == 0x205f ||
    c == 0x3000;

/// str.split() with no separator: runs of whitespace, no empty pieces.
List<String> pySplit(String s) {
  final out = <String>[];
  var start = -1;
  for (var i = 0; i < s.length; i++) {
    if (pyIsSpace(s.codeUnitAt(i))) {
      if (start >= 0) out.add(s.substring(start, i));
      start = -1;
    } else if (start < 0) {
      start = i;
    }
  }
  if (start >= 0) out.add(s.substring(start));
  return out;
}

/// str.split(" "): Python gives [""] for an empty string, Dart gives [].
List<String> pySplitSpace(String s) => s.isEmpty ? [''] : s.split(' ');

/// str.strip() (whitespace) or str.strip(chars).
String pyStrip(String s, [String? chars]) {
  bool drop(int c) => chars == null ? pyIsSpace(c) : chars.codeUnits.contains(c);
  var a = 0, b = s.length;
  while (a < b && drop(s.codeUnitAt(a))) {
    a++;
  }
  while (b > a && drop(s.codeUnitAt(b - 1))) {
    b--;
  }
  return s.substring(a, b);
}

/// str.lower(); Dart's toLowerCase differs for the dotted capital I, which Python lowers to "i̇".
String pyLower(String s) => s.split('İ').map((p) => p.toLowerCase()).join('i̇');

/// Python's == on JSON values: dicts equal whatever their order, 1 == 1.0.
bool pyEquals(Object? a, Object? b) {
  if (a is Map && b is Map) {
    if (a.length != b.length) return false;
    for (final e in a.entries) {
      if (!b.containsKey(e.key) || !pyEquals(e.value, b[e.key])) return false;
    }
    return true;
  }
  if (a is List && b is List) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!pyEquals(a[i], b[i])) return false;
    }
    return true;
  }
  if (a is num && b is num) return a == b;
  return a == b;
}
