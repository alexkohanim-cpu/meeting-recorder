import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/transcript.dart';
import 'package:path/path.dart' as p;

/// The same deterministic test signal as tests/test_exact_engine.py: noise from a linear
/// congruential generator, with a loud stretch and a near-silent 0.2 s gap every 25 s.
Int16List signal(int seconds) {
  final q = Int16List(seconds * rate);
  var x = 12345;
  for (var i = 0; i < q.length; i++) {
    x = (1103515245 * x + 12345) & 0x7fffffff;
    final noise = ((x >> 16) & 0x7fff) - 16384;
    final t = i % (25 * rate);
    final quiet = t >= 21 * rate && t < 21 * rate + 3200;
    final loud = (i ~/ rate) % 7 == 3;
    q[i] = quiet ? noise ~/ 1000 : (loud ? noise : noise ~/ 8);
  }
  return q;
}

void main() {
  test('cuts match engine.py on the shared test signal', () {
    final golden = jsonDecode(File('test/fixtures/exact_engine.json').readAsStringSync());
    final q = signal(95);
    expect([for (final (a, _) in cuts(q)) a], golden['cuts']);
  });

  test('normalize matches engine.py sample for sample', () {
    final golden = jsonDecode(File('test/fixtures/exact_engine.json').readAsStringSync());
    final x = toFloat(Int16List.sublistView(signal(95), 0, 4 * rate));
    final out = normalize(x);
    final want = (golden['normalized_first'] as List).cast<num>();
    for (var i = 0; i < want.length; i++) {
      expect(out[i], want[i].toDouble(), reason: 'sample $i');
    }
  });

  test('silence is left alone', () {
    final x = Float32List.fromList(List.filled(16000, 0.001));
    expect(identical(normalize(x), x), isTrue);
  });

  test('words join tokens like engine.words_of', () {
    final w = wordsOf(['▁Hel', 'lo', '▁there', '.'], [0.1, 0.2, 0.5, 0.7], 30);
    expect(w.map((e) => e.w), ['Hello', 'there.']);
    expect(w[0].t, closeTo(30.1, 1e-9));
    expect(w[1].end, closeTo(30.78, 1e-9));
  });

  test('turns split at a new speaker and at long pauses', () {
    final w = [Word(0, 0.5, 'Hi.', 0), Word(1, 1.5, 'Yes', 1), Word(2, 2.5, 'sure.', 1), Word(30, 30.5, 'Later', 1)];
    expect(turns(w).map((t) => t['text']), ['Hi.', 'Yes sure.', 'Later']);
  });

  test('library reads a desktop meeting and an iPad recording', () {
    final dir = Directory.systemTemp.createTempSync('mr');
    final a = Directory(p.join(dir.path, '2026-12-05_143012_Weekly-sync'))..createSync();
    File(p.join(a.path, 'transcript.json')).writeAsStringSync(jsonEncode({
      'seconds': 61.0, 'names': {'1': 'Robin Hart'}, 'guessed': {'1': 0.8},
      'turns': [{'start': 0, 'end': 1, 'spk': 3, 'text': 'Hello'}, {'start': 2, 'end': 3, 'spk': 1, 'text': 'Hi'}],
    }));
    final b = Directory(p.join(dir.path, '2026-12-06_090000'))..createSync();
    File(p.join(b.path, 'audio.wav')).writeAsBytesSync(Uint8List(44 + 32000));
    final list = scanLibrary(dir.path);
    expect(list.map((m) => m.id), ['2026-12-06_090000', '2026-12-05_143012_Weekly-sync']);
    final m = list[1];
    expect(m.title, 'Weekly sync');
    expect(m.nameOf(3), 'Speaker 1');
    expect(m.nameOf(1), 'Robin Hart');
    expect(list[0].ready, isFalse);
    expect(list[0].seconds, 1.0);
    expect(list[0].title, 'Meeting Dec 6, 9:00 AM');
    dir.deleteSync(recursive: true);
  });

  test('brief voices are not counted as people (library.people_of)', () {
    final m = Meeting('/x/2026-12-04_082441', DateTime(2026, 12, 4), 'Monica', 1900, [
      {'start': 0.0, 'end': 800.0, 'spk': 0, 'text': 'a'},
      {'start': 800.0, 'end': 1800.0, 'spk': 1, 'text': 'b'},
      {'start': 1800.0, 'end': 1804.0, 'spk': 2, 'text': 'c'},
      {'start': 1804.0, 'end': 1821.0, 'spk': 3, 'text': 'd'},
      {'start': 1821.0, 'end': 1850.0, 'spk': 4, 'text': 'e'},
    ], {'0': 'Casey Rivera', '1': 'Morgan Ellis', '3': 'Pat'}, {});
    expect(m.people, (3, 2)); // a named voice counts however briefly it spoke
    expect(m.peopleText, '3 people · 2 brief voices');
  });

  test('readPcm reads every sample of a raw track', () {
    final f = File(p.join(Directory.systemTemp.createTempSync('pcm').path, 'mic.pcm'));
    final q = Int16List.fromList([for (var i = 0; i < 1001; i++) i - 500]);
    f.writeAsBytesSync(q.buffer.asUint8List());
    expect(readPcm(f.path), q);
  });

  test('a busy marker: own process ignored, a dead one cleared, another computer counts', () {
    final dir = Directory.systemTemp.createTempSync('busy');
    final f = File(p.join(dir.path, workingFile));
    String marker(int id, String host) => jsonEncode({'pid': id, 'host': host, 'what': 'transcribing'});
    f.writeAsStringSync(marker(pid, Platform.localHostname));
    expect(workingOn(dir.path), isNull); // this app's own job
    f.writeAsStringSync(marker(999999, Platform.localHostname));
    expect(workingOn(dir.path), isNull); // its process is gone
    expect(f.existsSync(), isFalse); // and the leftover is cleared
    f.writeAsStringSync(marker(1, 'another-computer'));
    expect(workingOn(dir.path), 'transcribing'); // a synced folder: another computer is on it
  });
}
