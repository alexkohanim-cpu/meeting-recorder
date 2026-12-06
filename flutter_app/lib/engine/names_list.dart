// voices.parse_names in Dart: full names from a participant list someone imports (a plain list, a
// roster, a Teams or Zoom attendance report). They go into staff-names.json, which introductions and
// name suggestions use for spelling.
import 'dart:convert';
import 'voices.dart' as voices;

const nameHeaders = [
  'full name', 'name', 'display name', 'participant name', 'attendee name', 'name (original name)', 'user name'
];

/// A names file's text: UTF-16 with a byte-order mark (Teams attendance reports), else UTF-8.
String decodeText(List<int> data) {
  if (data.length >= 2 && ((data[0] == 0xFF && data[1] == 0xFE) || (data[0] == 0xFE && data[1] == 0xFF))) {
    final little = data[0] == 0xFF;
    final units = <int>[
      for (var i = 2; i + 1 < data.length; i += 2) little ? data[i] | (data[i + 1] << 8) : (data[i] << 8) | data[i + 1]
    ];
    return String.fromCharCodes(units);
  }
  final text = utf8.decode(data, allowMalformed: true);
  return text.startsWith('﻿') ? text.substring(1) : text;
}

/// Python's csv.reader with its defaults (quote ", doubled quotes inside quotes) and [delimiter].
List<List<String>> readCsv(String text, String delimiter) {
  final rows = <List<String>>[];
  var row = <String>[];
  final cell = StringBuffer();
  var quoted = false, inCell = false, rowStarted = false;
  void endCell() {
    row.add(cell.toString());
    cell.clear();
    inCell = false;
  }

  void endRow() {
    if (rowStarted || inCell || cell.isNotEmpty) endCell();
    rows.add(row);
    row = <String>[];
    rowStarted = false;
  }

  for (var i = 0; i < text.length; i++) {
    final c = text[i];
    if (quoted) {
      if (c == '"') {
        if (i + 1 < text.length && text[i + 1] == '"') {
          cell.write('"');
          i++;
        } else {
          quoted = false;
        }
      } else {
        cell.write(c);
      }
    } else if (c == '"' && cell.isEmpty && !inCell) {
      quoted = true;
      inCell = true;
    } else if (c == delimiter) {
      endCell();
      rowStarted = true;
    } else if (c == '\n' || c == '\r') {
      if (c == '\r' && i + 1 < text.length && text[i + 1] == '\n') i++;
      endRow();
    } else {
      cell.write(c);
      inCell = true;
    }
  }
  if (rowStarted || inCell || cell.isNotEmpty) endRow();
  return rows;
}

String? cleanName(String cell) {
  cell = cell.replaceAll(RegExp(r'<[^>]*>|\([^)]*\)|\[[^\]]*\]'), ' '); // emails in <>, "(Guest)", "[External]"
  cell = cell.replaceAll('"', ' ').trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).join(' ');
  if (cell.isEmpty || cell.contains('@') || cell.length > 60 || !cell.runes.any(_isLetter)) return null;
  return cell.split(' ').length >= 2 ? cell : null;
}

bool _isLetter(int r) {
  final s = String.fromCharCode(r);
  return s.toLowerCase() != s.toUpperCase() || r > 0x2E7F; // cased letters, and scripts without case
}

/// Full names from a participant list: a plain list (one name per line, or several separated by
/// commas), or a CSV/TSV with a name column ("First name" + "Last name" columns are joined). Names of
/// one word, emails and blanks are left out. [csvLike]: treat commas as columns (a .csv file); tabs
/// always separate columns.
List<String> parseNames(String text, {bool csvLike = false}) {
  final lines = const LineSplitter().convert(text);
  final tabs = lines.any((l) => l.contains('\t'));
  final rows = tabs ? readCsv(text, '\t') : (csvLike ? readCsv(text, ',') : null);
  final out = <String>[];
  if (rows != null) {
    int? col, first, last;
    var headed = false;
    for (final row in rows) {
      final cells = [for (final c in row) c.trim()];
      final low = [for (final c in cells) c.toLowerCase()];
      if (!cells.any((c) => c.isNotEmpty)) {
        col = first = last = null; // a blank line ends a section (Teams reports have several)
        continue;
      }
      if (low.any(nameHeaders.contains) || (low.contains('first name') && low.contains('last name'))) {
        headed = true;
        col = nameHeaders.where(low.contains).map(low.indexOf).firstOrNull;
        first = low.contains('first name') ? low.indexOf('first name') : null;
        last = low.contains('last name') ? low.indexOf('last name') : null;
        continue;
      }
      if (col == null && first == null) continue;
      if (col != null && col < cells.length && cells[col].isNotEmpty) {
        out.add(cells[col]);
      } else if (first != null && last != null && (first > last ? first : last) < cells.length) {
        out.add('${cells[first]} ${cells[last]}');
      }
    }
    if (!headed) out.addAll([for (final row in rows) if (row.isNotEmpty) row[0]]); // no header: first cells
  } else {
    for (final line in lines) {
      final parts = line.split(',');
      if (parts.length > 1 && parts.every((p) => p.trim().split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length >= 2)) {
        out.addAll(parts);
      } else {
        out.add(line);
      }
    }
  }
  final seen = <String>{};
  return [
    for (final n in out.map(cleanName).whereType<String>())
      if (seen.add(n.toLowerCase())) n
  ];
}

/// Add names to the list (an imported participant list); returns how many were new.
int addNames(List<String> names, String source, {String? lib, DateTime? now}) {
  final have = voices.staffNames(lib);
  final known = {for (final n in have) n.toLowerCase()};
  final fresh = [for (final n in names) if (!known.contains(n.toLowerCase())) n];
  voices.saveStaffNames([...have, ...fresh], source, lib: lib, now: now);
  return fresh.length;
}
