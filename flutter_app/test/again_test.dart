import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/again.dart';

import 'made_up_voices.dart';

/// Expected answers: python tests/again_golden.py
final Map<String, dynamic> g = jsonDecode(File('test/fixtures/again.json').readAsStringSync());

Float64List _doubles(Object? v) => Float64List.fromList([for (final x in v as List) (x as num).toDouble()]);
List<List<Object>> _changed(SecondLook look) => [look.split, look.joined, look.gone];
double _right(List<int> voice, List<int> who) => [for (var i = 0; i < who.length; i++) if (voice[i] == who[i]) 1].length / who.length;

void main() {
  test('the second look finds what the numpy version finds', () {
    final stretches = Stretches(
      prints: [for (final p in g['prints'] as List) _doubles(p)],
      talk: _doubles(g['talk']),
      mark: (g['mark'] as List).cast(),
      pause: _doubles(g['pause']),
      mid: _doubles(g['mid']),
    );
    Map<int, T> byVoice<T>(Object? v) => {for (final e in (v as Map).entries) int.parse(e.key as String): e.value as T};
    for (final c in g['cases'] as List) {
      final want = c['expected'] as Map, title = c['name'] as String;
      final got = lookAgain(stretches, (c['voice'] as List).cast(),
          names: byVoice(c['names']), typed: {...(c['typed'] as List).cast<int>()}, fixed: byVoice(c['fixed']));
      expect(got.voice, want['voice'], reason: title);
      expect([for (final (a, b) in got.split) [a, b]], want['split'], reason: title);
      expect([for (final (a, b) in got.joined) [a, b]], want['joined'], reason: title);
      expect(got.gone, want['gone'], reason: title);
      final wrong = doubt(stretches, got.voice, got.best, got.sure);
      for (var i = 0; i < got.voice.length; i++) {
        expect(got.sure[i], closeTo((want['sure'] as List)[i] as num, 1e-6), reason: '$title, stretch $i');
        expect(wrong[i], closeTo((want['wrong'] as List)[i] as num, 1e-6), reason: '$title, stretch $i');
      }
      expect(worthAsking(wrong, (g['words'] as List).cast()), want['questions'], reason: title);
    }
  });

  final voices = people(4), talk = Talk.of(voices), who = talk.who, n = who.length;
  bool now(int i, double chance) => Random(i * 7919).nextDouble() < chance;

  test('a short answer between two of the leader\'s sentences goes to the person who gave it', () {
    final before = [for (var i = 0; i < n; i++) who[i] > 0 && talk.seconds[i] < 1.5 && now(i, .6) ? 0 : who[i]];
    final after = lookAgain(talk.stretches, before);
    expect(_right(before, who), lessThan(.92));
    expect(_right(after.voice, who), greaterThan(.97));
    expect(_changed(after), everyElement(isEmpty));
  });

  test('two people in one voice become two', () {
    final after = lookAgain(talk.stretches, [for (final w in who) w == 3 ? 2 : w]);
    expect(after.split, [(2, 3)]);
    final theirs = {for (var i = 0; i < n; i++) if (talk.seconds[i] > 1.5 && who[i] >= 2) (who[i], after.voice[i])};
    expect(theirs, anyOf({(2, 2), (3, 3)}, {(2, 3), (3, 2)}));
  });

  test('one person alone stays one voice', () {
    final alone = Talk([for (var i = 0; i < 80; i++) 0], talk.seconds.sublist(0, 80), voices);
    final after = lookAgain(alone.stretches, List.filled(80, 0));
    expect(after.split, isEmpty);
    expect(after.voice.toSet(), {0});
  });

  group('one person in two voices', () {
    final before = [for (var i = 0; i < n; i++) who[i] == 0 && i.isEven ? 9 : who[i]];
    test('becomes one', () {
      final after = lookAgain(talk.stretches, before);
      expect(after.joined, hasLength(1));
      expect({for (var i = 0; i < n; i++) if (who[i] == 0 && talk.seconds[i] > 1.5) after.voice[i]}, hasLength(1));
    });

    test('takes the name along, whichever of the two had it', () {
      for (final named in [0, 9]) {
        expect(lookAgain(talk.stretches, before, names: {named: 'Jordan Lee'}).joined.single, (9 - named, named));
      }
    });

    test('stays two when they have different names, also when the app put one of them there', () {
      const names = {0: 'Jordan Lee', 9: 'Sam Park'};
      for (final typed in [{0, 9}, {9}, {0}, <int>{}]) {
        final after = lookAgain(talk.stretches, before, names: names, typed: typed);
        expect(after.joined, isEmpty);
        expect(after.voice, containsAll([0, 9]));
      }
    });
  });

  test('a name typed on a small mixed voice never becomes the leader\'s name', () {
    final half = Talk([for (var i = 0; i < n; i++) who[i] == 0 && now(i, .1) ? 4 : who[i]], talk.seconds, [...voices, soundsLike(voices[0], .75)]);
    final before = [for (final w in half.who) w == 4 ? 8 : w];
    expect(lookAgain(half.stretches, before).joined, [(8, 0)]); // so alike that they would be one person
    final after = lookAgain(half.stretches, before, names: {8: 'Riley Chen'});
    expect(after.joined, isEmpty);
    expect(_right([for (var i = 0; i < n; i++) if (who[i] == half.who[i]) after.voice[i]], [for (var i = 0; i < n; i++) if (who[i] == half.who[i]) who[i]]), greaterThan(.95));
  });

  group('a voice made of everybody\'s scraps', () {
    final talk = Talk.of(people(4, like: .1));
    final before = [for (var i = 0; i < n; i++) who[i] > 0 && talk.seconds[i] < 1.6 && now(i, .5) ? 8 : who[i]];
    test('goes, and its words go to who said them', () {
      final after = lookAgain(talk.stretches, before);
      expect(_changed(after), [isEmpty, isEmpty, [8]]);
      expect(after.voice, isNot(contains(8)));
      expect(_right(after.voice, who), greaterThan(.97));
    });

    test('stays when somebody typed a name for it', () {
      final after = lookAgain(talk.stretches, before, names: {0: 'Jordan Lee', 8: 'Riley Chen'});
      expect(_changed(after), everyElement(isEmpty));
      expect(after.voice, contains(8));
    });

    test('stays when the app is certain of its name, or somebody put a passage there', () {
      expect(lookAgain(talk.stretches, before, names: {8: 'Riley Chen'}, typed: {}, held: {8}).voice, contains(8));
      final moved = before.indexOf(8);
      expect(lookAgain(talk.stretches, before, fixed: {moved: 8}, held: {8}).voice[moved], 8);
    });
  });

  test('a stretch that could be either keeps the voice it has', () {
    final unsure = Talk(who, talk.seconds, voices), i = who.lastIndexOf(1);
    unsure.prints[i] = heard([0], [4], [Float64List.fromList([for (var d = 0; d < 192; d++) voices[1][d] + voices[2][d]])], noise: .1).single;
    for (final has in [1, 2]) {
      final after = lookAgain(unsure.stretches, [...who]..[i] = has);
      expect(after.voice[i], has);
      expect(after.sure[i], lessThan(.9));
    }
  });

  group('a passage somebody moved', () {
    final i = who.indexOf(0, 20);
    test('stays where they put it', () {
      expect(lookAgain(talk.stretches, who).voice[i], 0);
      expect(lookAgain(talk.stretches, who, fixed: {i: 2}, held: {2}).voice[i], 2);
    });

    test('goes along when its voice turns out to be somebody else\'s', () {
      final before = [for (var k = 0; k < n; k++) who[k] == 0 && k.isEven ? 9 : who[k]]..[i] = 9;
      final after = lookAgain(talk.stretches, before, fixed: {i: 9}, held: {9});
      expect(after.joined, hasLength(1));
      expect(after.voice[i], after.into(9));
      expect(after.into(9), after.into(0));
    });

    test('keeps the number, and so the name, with the person it was given to', () {
      // Voice 2 is two people. Whoever a person gave a passage to is the one the number belongs to.
      final before = [for (final w in who) w == 3 ? 2 : w];
      for (final person in [2, 3]) {
        final given = [for (var k = 0; k < n; k++) if (who[k] == person && talk.seconds[k] > 2) k].first;
        final after = lookAgain(talk.stretches, before, names: {2: 'Sam Park'}, fixed: {given: 2}, held: {2});
        expect(after.split, hasLength(1));
        expect({for (var k = 0; k < n; k++) if (who[k] == person && talk.seconds[k] > 1.5) after.voice[k]}, {2});
      }
    });
  });

  test('a voice with a name never loses its last words', () {
    // What somebody called Sam Park is one passage of everybody.
    final four = [for (final w in [0, 1, 2, 3]) [for (var k = 0; k < n; k++) if (who[k] == w && talk.seconds[k] > 2.5) k].first];
    final before = [for (var k = 0; k < n; k++) four.contains(k) ? 5 : who[k]];
    expect(lookAgain(talk.stretches, before).voice, isNot(contains(5)));
    final after = lookAgain(talk.stretches, before, names: {5: 'Sam Park'});
    expect([for (final k in four) after.voice[k]], everyElement(5));
    expect([for (final k in four) after.best[k]], [0, 1, 2, 3]); // four good questions
  });

  test('with the voices left as they are, only passages move', () {
    final before = [for (var i = 0; i < n; i++) who[i] == 3 ? 2 : who[i] == 0 && i.isEven ? 9 : who[i]];
    final after = lookAgain(talk.stretches, before, regroup: false);
    expect(_changed(after), everyElement(isEmpty));
    expect(after.voice.toSet(), {0, 1, 2, 9});
  });

  group('questions', () {
    test('come with the most words at stake first, and none is about fewer than three', () {
      expect(worthAsking([.1, .5, .65, .02, .3, .5], [10, 20, 4, 100, 10, 20]), [1, 5, 4]);
    });

    test('are twenty at most', () {
      expect(worthAsking(List.filled(50, .5), [for (var i = 0; i < 50; i++) 10 + i]), [for (var i = 49; i >= 30; i--) i]);
    });

    test('are about the passages where the voice is wrong', () {
      final wrong = [for (var i = 0; i < n; i++) if (who[i] > 0 && talk.seconds[i] < 1) i];
      final before = [for (var i = 0; i < n; i++) wrong.contains(i) ? 0 : who[i]];
      final after = lookAgain(talk.stretches, before);
      final chance = doubt(talk.stretches, after.voice, after.best, after.sure);
      double mean(Iterable<int> of) => [for (final i in of) chance[i]].reduce((a, b) => a + b) / of.length;
      final left = [for (var i = 0; i < n; i++) if (after.voice[i] != who[i]) i], good = [for (var i = 0; i < n; i++) if (after.voice[i] == who[i]) i];
      expect(left, isNotEmpty);
      expect(mean(left), greaterThan(4 * mean(good)));
    });
  });

  test('one voice, one stretch, or none is nothing to compare', () {
    Stretches first(int count) => Talk(who.sublist(0, count), talk.seconds.sublist(0, count), voices).stretches;
    expect(lookAgain(first(0), []).voice, isEmpty);
    expect(lookAgain(first(1), [3]).voice, [3]);
    expect(doubt(first(1), [3], [3], [1]).single, lessThan(.05));
    expect(lookAgain(first(2), [3, 7], fixed: {0: 3, 1: 7}, held: {3, 7}).voice, [3, 7]);
  });
}
