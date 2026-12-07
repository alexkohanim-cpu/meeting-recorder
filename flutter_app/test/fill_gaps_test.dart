// Joining the two speech models' readings (engine.fill_gaps); tests/test_fill_gaps.py checks the
// Python side against the same cases.
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/recognizer.dart';
import 'package:meeting_recorder/engine/transcript.dart';

void main() {
  List<Word> read(Object? l) =>
      [for (final [t as num, w as String] in (l as List).cast<List>()) Word(t.toDouble(), t + 0.08, w)];
  for (final c in jsonDecode(File('test/fixtures/fill_gaps.json').readAsStringSync()) as List) {
    test(c['name'] as String,
        () => expect(fillGaps(read(c['words']), read(c['other'])).map((w) => w.w).join(' '), c['want']));
  }
}
