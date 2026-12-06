// Naming and tidying against Python's answers on made-up data (test/fixtures/naming_units.json,
// written by tests/naming_golden.py --units). Real meetings: tool/naming_check.dart.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/intros.dart' as intros;
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/numerics.dart';
import 'package:meeting_recorder/engine/pyjson.dart';
import 'package:meeting_recorder/engine/tidy.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:path/path.dart' as p;

List<double> dl(Object? x) => [for (final v in x as List) (v as num).toDouble()];

Object? plainJson(Object? x) => jsonDecode(jsonEncode(x, toEncodable: (o) {
      if (o is (int, int, int)) return [o.$1, o.$2, o.$3];
      if (o is (int, int)) return [o.$1, o.$2];
      if (o is intros.Intro) return o.toJson();
      return o;
    }));

void main() {
  final u = jsonDecode(File('test/fixtures/naming_units.json').readAsStringSync()) as Map<String, dynamic>;

  group('Python text and numbers', () {
    test('float repr', () {
      for (final c in u['repr'] as List) {
        expect(pyFloat((c[0] as num).toDouble()), c[1]);
      }
    });
    test('round()', () {
      for (final c in u['round'] as List) {
        expect(pyRound((c[0] as num).toDouble(), c[1] as int), (c[2] as num).toDouble(), reason: '$c');
      }
    });
    test('np.round on float32', () {
      for (final c in u['np_round32'] as List) {
        expect(npRound32((c[0] as num).toDouble(), c[1] as int), (c[2] as num).toDouble(), reason: '$c');
      }
    });
    test('json.dumps', () {
      final d = u['dumps'] as Map;
      expect(pyDumps(d['obj']), d['compact']);
      expect(pyDumps(d['obj'], indent: 1), d['indent1']);
    });
    test('split and strip', () {
      for (final c in u['split'] as List) {
        final s = c[0] as String;
        expect(pySplit(s), c[1]);
        expect(pySplitSpace(s), c[2]);
        expect(pyStrip(s), c[3]);
        expect(pyStrip(s, '.,?!;:"\'…-'), c[4]);
      }
    });
    test('key_of', () {
      for (final c in u['key_of'] as List) {
        expect(voices.keyOf(c[0] as String), c[1]);
      }
    });
  });

  group('numpy and OpenBLAS arithmetic', () {
    test('float32 sum', () {
      for (final c in u['sum32'] as List) {
        expect(sum32(Float32List.fromList(dl(c[0]))), (c[1] as num).toDouble());
      }
    });
    test('sdot and ddot', () {
      for (final c in u['dots'] as List) {
        final x = Float32List.fromList(dl(c['x'])), y = Float32List.fromList(dl(c['y']));
        expect(sdot(x, 0, y, 0, x.length), (c['sdot'] as num).toDouble());
        expect(ddotHaswell(dl(c['x']), dl(c['yd'])), (c['ddot'] as num).toDouble());
      }
    });
    test('sgemv', () {
      for (final c in u['sgemv'] as List) {
        final rows = (c['m'] as List).length;
        final m = Float32List.fromList([for (final r in c['m'] as List) ...dl(r)]);
        expect(sgemv(m, rows, 192, Float32List.fromList(dl(c['x']))), dl(c['out']));
      }
    });
    test('unit vectors', () {
      for (final c in u['units'] as List) {
        final v = dl(c['v']);
        expect(unit32(v), dl(c['unit']));
        expect(unitDot32(v), dl(c['unit_dot']));
        expect(unitDot64(v), dl(c['unit64']));
      }
    });
    test('linear_sum_assignment', () {
      for (final c in u['lsap'] as List) {
        final got = linearSumAssignment([for (final r in c['cost'] as List) dl(r)]);
        expect([for (final x in got) x.$1], c['rows'], reason: '${c['cost']}');
        expect([for (final x in got) x.$2], c['cols'], reason: '${c['cost']}');
      }
    });
    test('searchsorted', () {
      for (final c in u['searchsorted'] as List) {
        expect(searchSortedLeft(dl(c['arr']), dl(c['keys'])), c['out']);
      }
    });
    test('float16', () {
      for (final c in [...u['half'] as List, ...u['half64'] as List]) {
        expect(doubleToHalf((c[0] as num).toDouble()), c[1], reason: '$c');
        final back = halfToDouble(c[1] as int);
        if (back.isFinite) expect(doubleToHalf(back), c[1]);
      }
    });
  });

  group('introductions', () {
    test('soundex', () {
      for (final c in u['soundex'] as List) {
        expect(intros.soundex(c[0] as String), c[1]);
      }
    });
    test('difflib ratio', () {
      for (final c in u['ratio'] as List) {
        expect(intros.sequenceRatio(c[0] as String, c[1] as String), (c[2] as num).toDouble());
      }
    });
    test('staff spelling', () {
      final s = u['staff_spelling'] as Map;
      final staff = (s['staff'] as List).cast<String>();
      for (final c in s['cases'] as List) {
        final heard = c[0] as String;
        final intro = intros.Intro(heard, pySplit(heard)[0], 0, 0, 0, '');
        expect(intros.staffSpelling(intro, staff), c[1], reason: heard);
      }
    });
  });

  group('a made-up conversation', () {
    final c = u['conversation'] as Map<String, dynamic>;
    final words = c['words'] as List;
    test('turns, turn words, segments', () {
      expect(plainJson(turnsOf(words)), c['turns']);
      expect(plainJson(turnWords(words)), c['turn_words']);
      expect(plainJson(segmentsOfWords(words)), c['segments']);
    });
    test('short bits and layout', () {
      expect(plainJson(tidyMoves(words, turnsOf(words), turnWords(words))), c['tidy_moves']);
      expect(layout(c['turns'] as List), c['layout']);
      for (final r in c['replies'] as List) {
        expect([plain(r[0] as String), isReply([r[0] as String])], [r[1], r[2]]);
      }
    });
    test('introductions found', () {
      expect(plainJson(intros.find(words)), c['find']);
    });
    test('transcript.md', () {
      final r = u['render'] as Map;
      expect(renderText(Map<String, dynamic>.from(r['data'] as Map), r['folder'] as String), r['md']);
    });
    test('reassign', () {
      for (final k in ['reassign_spk', 'reassign_new', 'reassign_same']) {
        final r = u[k] as Map;
        final d = jsonDecode(jsonEncode((u['render'] as Map)['data'])) as Map<String, dynamic>;
        final a = r['args'] as List;
        expect(reassign(d, a[0] as int, a[1] as int, spk: a[2] as int?, name: a[3] as String?), r['spk']);
        expect(pyDumps(d, indent: 1), r['json'], reason: k);
      }
    });
    test('with_guesses', () {
      final w = u['with_guesses'] as Map;
      final g = {for (final e in (w['guesses'] as Map).entries) int.parse(e.key): ((e.value as List)[0] as String, ((e.value as List)[1] as num).toDouble())};
      final (n, gs) = withGuesses(w['names'] as Map, g);
      expect([n, gs], w['out']);
    });
  });

  group('a made-up voice library', () {
    final l = u['library'] as Map<String, dynamic>;
    late Directory tmp;
    late String lib, folder;
    setUp(() {
      tmp = Directory.systemTemp.createTempSync('naming');
      lib = p.join(tmp.path, 'voices');
      folder = p.join(tmp.path, l['meeting'] as String);
      for (final e in (l['files'] as Map).entries) {
        File(p.join(lib, e.key))
          ..createSync(recursive: true)
          ..writeAsStringSync(e.value as String);
      }
      Directory(folder).createSync();
      File(p.join(folder, voices.printsFile)).writeAsBytesSync((l['npz'] as List).cast<int>());
    });
    tearDown(() => tmp.deleteSync(recursive: true));

    test('prints, voices, people, scores, recognize', () {
      final pr = voices.loadPrints(folder)!;
      expect(pr.prints.sublist(0, 192), dl(l['unit_prints_first']));
      expect(pr.spans, [for (final s in l['spans'] as List) ...dl(s)]);
      final words = (l['data'] as Map)['words'] as List;
      expect(voices.runsBySpeaker(words, pr), l['owner']);
      final found = voices.voicesIn(words, pr);
      expect(found.keys.map((k) => '$k'), (l['voices'] as Map).keys);
      for (final e in found.entries) {
        final want = (l['voices'] as Map)['${e.key}'] as Map;
        expect(e.value.center, dl(want['center']));
        expect(e.value.seconds, want['seconds']);
        expect(e.value.idx, want['idx']);
      }
      final people = voices.people(lib);
      expect([for (final x in people.values) [x.key, x.name, x.seconds, x.samples.length]], l['people']);
      for (final e in found.entries) {
        expect([for (final x in people.values) voices.personScore(e.value.center, x)], dl((l['scores'] as Map)['${e.key}']));
      }
      final rec = voices.recognize(found, lib: lib, least: 1.0);
      expect({for (final e in rec.entries) '${e.key}': [e.value.$1, e.value.$2]}, l['recognize']);
      final live = voices.LiveNames(lib);
      expect([for (var i = 0; i < pr.length; i++) live.name(pr.prints.sublist(i * 192, i * 192 + 192), pr.secs(i))], l['live']);
    });

    test('learn writes the same files', () {
      final learned = voices.learn(folder, Map<String, dynamic>.from(l['data'] as Map),
          lib: lib, computer: 'conformance', now: DateTime(2026, 12, 5, 12));
      expect(learned, l['learned']);
      final after = {
        for (final f in Directory(lib).listSync(recursive: true).whereType<File>().where((f) => f.path.endsWith('.json')))
          p.split(p.relative(f.path, from: lib)).join('/'): f.readAsStringSync()
      };
      expect(after, l['after']);
    });

    test('save_prints writes what load_prints reads', () {
      final pr = voices.loadPrints(folder)!;
      final again = p.join(tmp.path, 'again');
      Directory(again).createSync();
      voices.savePrints(again, pr);
      final back = voices.loadPrints(again)!;
      expect(back.spans, pr.spans);
      // float16 storage: within half precision of the unit prints, renormalised
      for (var i = 0; i < pr.prints.length; i++) {
        expect((back.prints[i] - pr.prints[i]).abs() < 2e-3, isTrue);
      }
    });
  });
}
