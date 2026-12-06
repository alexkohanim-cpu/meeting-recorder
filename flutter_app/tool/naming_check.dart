// Side-by-side check of naming and tidying against the Python app on copies of real meetings.
//
//   python tests/naming_golden.py --work DIR --voices LIB --meeting FOLDER ...   (Python's side)
//   dart run tool/naming_check.dart DIR                                         (this: Dart's side)
//   python tests/naming_golden.py --check-npz DIR                                (numpy reads Dart's npz)
//
// Prints one line per meeting with what matched; names and words are never printed.
// ignore_for_file: avoid_print
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:meeting_recorder/engine/intros.dart' as intros;
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/npz.dart';
import 'package:meeting_recorder/engine/pyjson.dart';
import 'package:meeting_recorder/engine/tidy.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:path/path.dart' as p;

Object? plainJson(Object? x) => jsonDecode(jsonEncode(x, toEncodable: (o) {
      if (o is (int, int, int)) return [o.$1, o.$2, o.$3];
      if (o is intros.Intro) return o.toJson();
      return o;
    }));

bool same(Object? a, Object? b) => jsonEncode(plainJson(a)) == jsonEncode(plainJson(b));

double maxDiff(List<double> a, List b) {
  if (a.length != b.length) return double.infinity;
  var d = 0.0;
  for (var i = 0; i < a.length; i++) {
    final x = (a[i] - (b[i] as num).toDouble()).abs();
    if (x > d) d = x;
  }
  return d;
}

bool sameFile(String a, String b) {
  final fa = File(a), fb = File(b);
  if (!fa.existsSync() || !fb.existsSync()) return fa.existsSync() == fb.existsSync();
  final x = fa.readAsBytesSync(), y = fb.readAsBytesSync();
  if (x.length != y.length) return false;
  for (var i = 0; i < x.length; i++) {
    if (x[i] != y[i]) return false;
  }
  return true;
}

bool sameFiles(String a, String b, List<String> names) => names.every((n) => sameFile(p.join(a, n), p.join(b, n)));

Map<String, String> tree(String dir) => {
      for (final f in Directory(dir).listSync(recursive: true).whereType<File>())
        if (f.path.endsWith('.json')) p.relative(f.path, from: dir): f.readAsStringSync()
    };

/// Learned files that differ only in which of equally long stretches were kept at the cut of 24, or in
/// the order of equally long ones: every other field the same, and the same list of lengths.
bool tiesOnly(String a, String b) {
  final x = jsonDecode(a), y = jsonDecode(b);
  if (x is! Map || y is! Map || x.length != y.length) return false;
  for (final k in x.keys) {
    if (k != 'prints' && k != 'spans' && jsonEncode(x[k]) != jsonEncode(y[k])) return false;
  }
  List<int> lengths(Map j) =>
      [for (final s in j['spans'] as List) ((((s as List)[1] as num) - (s[0] as num)) * 100).round()]..sort();
  return jsonEncode(lengths(x)) == jsonEncode(lengths(y));
}

void main(List<String> args) async {
  final work = args.isEmpty ? (stderr..writeln('usage: naming_check.dart DIR')).hashCode.toString() : args[0];
  final golden = jsonDecode(File(p.join(work, 'golden.json')).readAsStringSync()) as Map<String, dynamic>;
  final lib = p.join(work, 'src', 'voices');
  voices.Places.env = {...Platform.environment, 'MEETING_VOICES': lib};
  final now = DateTime.parse(golden['now'] as String);
  final computer = golden['computer'] as String;
  var failures = 0;
  void check(List<String> line, String what, bool ok) {
    line.add('$what ${ok ? 'ok' : 'DIFFERENT'}');
    if (!ok) failures++;
  }

  for (final m in (golden['meetings'] as List).cast<String>()) {
    final res = (golden['results'] as Map)[m] as Map<String, dynamic>;
    final src = p.join(work, 'src', 'meetings', m);
    final line = <String>[];
    final data = readTranscript(src);
    final words = (data['words'] as List?) ?? [];
    check(line, 'layout', same(layout((data['turns'] as List?) ?? []), res['layout']));
    check(line, 'tidy_moves', same(tidyMoves(words, turnsOf(words), turnWords(words)), res['tidy_moves']));
    final before = File(p.join(src, tidyBackup));
    if (res.containsKey('tidy_moves_before')) {
      final bw = (readTranscriptFile(before.path)['words'] as List?) ?? [];
      final moves = tidyMoves(bw, turnsOf(bw), turnWords(bw));
      check(line, 'tidy_moves(before tidy) ${moves.length}', same(moves, res['tidy_moves_before']));
    }
    check(line, 'intros.find ${(res['find'] as List).length}', same(intros.find(words), res['find']));
    final pr = voices.loadPrints(src);
    if (pr != null) {
      check(line, 'prints', pr.length == res['n_prints']);
      check(line, 'owner', same(voices.runsBySpeaker(words, pr), res['owner']));
      final found = voices.voicesIn(words, pr);
      final want = res['voices'] as Map;
      var exact = 0;
      for (final e in found.entries) {
        final w = want['${e.key}'] as Map?;
        if (w != null &&
            maxDiff(e.value.center, w['center'] as List) == 0 &&
            e.value.seconds == w['seconds'] &&
            same(e.value.idx, w['idx'])) {
          exact++;
        }
      }
      check(line, 'voices $exact/${want.length}', exact == want.length && found.length == want.length);
      final people = voices.people(lib);
      check(line, 'people', same(people.keys.toList(), res['people']));
      var d = 0.0;
      for (final e in found.entries) {
        final got = [for (final x in people.values) voices.personScore(e.value.center, x)];
        final x = maxDiff(got, (res['scores'] as Map)['${e.key}'] as List);
        if (x > d) d = x;
      }
      check(line, 'scores max|diff| $d', d <= 1e-9);
      final guessed = (data['guessed'] as Map?) ?? {};
      final typed = {
        for (final e in ((data['names'] as Map?) ?? {}).entries)
          if (!guessed.containsKey(e.key)) e.key as String: e.value
      };
      final unnamed = {for (final e in found.entries) if (!typed.containsKey('${e.key}')) e.key: e.value};
      final rec = voices.recognize(unnamed, skipNames: typed.values.cast<String>(), lib: lib);
      Map<String, List> asJson(Map<int, (String, double)> r) => {for (final e in r.entries) '${e.key}': [e.value.$1, e.value.$2]};
      check(line, 'recognize ${rec.length}', same(asJson(rec), res['recognize']));
      final all = voices.recognize(found, lib: lib);
      check(line, 'recognize(all) ${all.length}', same(asJson(all), res['recognize_all']));
      final (names, g) = withGuesses(typed, rec);
      check(line, 'with_guesses', same([names, g], res['with_guesses']));
      final staff = voices.staffNames(lib);
      Map<String, List> sj(Map<int, intros.IntroSuggestion> s) =>
          {for (final e in s.entries) '${e.key}': [e.value.name, e.value.score, e.value.quote, e.value.start]};
      final named = {for (final k in typed.keys) int.parse(k)};
      final sug = intros.suggest(words, pr, found, named, people.values, staff);
      check(line, 'intros ${sug.length}', same(sj(sug), res['intros']));
      final sug0 = intros.suggest(words, pr, found, {}, people.values, staff);
      check(line, 'intros(all) ${sug0.length}', same(sj(sug0), res['intros_unnamed']));
      final live = voices.LiveNames(lib);
      final wantLive = res['live'] as List;
      var agree = 0;
      for (var i = 0; i < pr.length; i++) {
        if (live.name(Float32List.sublistView(pr.prints, i * pr.dim, (i + 1) * pr.dim), pr.secs(i)) == wantLive[i]) {
          agree++;
        }
      }
      check(line, 'live $agree/${wantLive.length}', agree == wantLive.length);
      var edits = 0;
      for (final e in res['reassign'] as List) {
        final dd = readTranscript(src);
        final a = e['args'] as List;
        final spk = reassign(dd, a[0] as int, a[1] as int, spk: (a[2] as num?)?.toInt(), name: a[3] as String?);
        if (spk == e['spk'] && pyDumps(dd, indent: 1) == e['json']) edits++;
      }
      check(line, 'reassign $edits/${(res['reassign'] as List).length}', edits == (res['reassign'] as List).length);
    }
    // the steps that write, on Dart's own copies
    final dart = p.join(work, 'dart'), py = p.join(work, 'py');
    check(line, 'render', renderText(readTranscript(p.join(dart, 'plain', m)), m) == res['render_md']);
    render(p.join(dart, 'plain', m));
    final added = introduce(p.join(dart, 'plain', m), lib: lib);
    check(line, 'introduce ${added.length}',
        same(added, res['introduce']) && sameFiles(p.join(dart, 'plain', m), p.join(py, 'plain', m), ['transcript.json', 'transcript.md']));
    final newNames = await suggestMeeting(p.join(dart, 'suggest', m), lib: lib);
    final pyLine = (res['suggest_line'] as String).split('\t');
    final pyNew = pyLine.length > 2 && pyLine[2] != '-' ? pyLine[2].split(', ') : <String>[];
    check(line, 'suggest ${newNames?.length ?? 0}',
        same(newNames ?? [], pyNew) && sameFiles(p.join(dart, 'suggest', m), p.join(py, 'suggest', m), ['transcript.json', 'transcript.md']));
    final moved = tidyMeeting(p.join(dart, 'tidy', m));
    check(line, 'tidy $moved',
        moved == res['tidied'] && sameFiles(p.join(dart, 'tidy', m), p.join(py, 'tidy', m), ['transcript.json', 'transcript.md', tidyBackup]));
    // voiceprints.npz written by Dart from the source arrays, for numpy to read (--check-npz)
    if (File(p.join(src, voices.printsFile)).existsSync()) {
      final z = readNpz(p.join(src, voices.printsFile));
      final raw = z['prints']!;
      voices.savePrints(
          p.join(dart, 'npz', m),
          voices.Prints(Float32List.fromList(raw.data as Float64List),
              Float32List.fromList(z['spans']!.data as Float64List), raw.shape[1]));
    }
    print('$m: ${line.join(', ')}');
  }

  // learning every meeting in turn into a copy of the library
  final learnLib = p.join(work, 'dart', 'voices_learn');
  var sameLearned = 0;
  for (final m in (golden['meetings'] as List).cast<String>()) {
    final folder = p.join(work, 'dart', 'learn', m);
    final learned = voices.learn(folder, readTranscript(folder), lib: learnLib, computer: computer, now: now);
    if (same(learned, ((golden['results'] as Map)[m] as Map)['learned_voices_learn_stable'])) sameLearned++;
  }
  final mine = tree(learnLib);
  final stable = tree(p.join(work, 'py', 'voices_learn_stable'));
  final numpy = tree(p.join(work, 'py', 'voices_learn'));
  var exact = 0, ties = 0, other = 0;
  final keys = {...mine.keys, ...numpy.keys};
  for (final k in keys) {
    if (mine[k] == numpy[k]) {
      exact++;
    } else if (mine[k] != null && numpy[k] != null && tiesOnly(mine[k]!, numpy[k]!)) {
      ties++;
    } else {
      other++;
    }
  }
  final stableSame = mine.length == stable.length && mine.keys.every((k) => mine[k] == stable[k]);
  print('learn: names learned same in $sameLearned/${(golden['meetings'] as List).length} meetings; '
      'library files ${mine.length}: byte-identical to Python with stable argsort: ${stableSame ? 'all' : 'NO'}; '
      'to Python as it is: $exact identical, $ties differ only in which or in what order equally long stretches were kept, $other different');
  if (!stableSame || other > 0) failures++;
  print(failures == 0 ? 'ALL SAME' : '$failures DIFFERENT');
  exit(failures == 0 ? 0 : 1);
}

Map<String, dynamic> readTranscriptFile(String path) => jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;
