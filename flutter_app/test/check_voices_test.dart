// "Check who said what" on whole transcripts, with made-up voices instead of the speech models: what moves, what is
// asked, and what happens to names, to passages somebody moved, and to a check that cannot be finished.
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/combine.dart' show bothPrints;
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/pipeline.dart';
import 'package:meeting_recorder/engine/plain_error.dart';
import 'package:meeting_recorder/engine/speakers.dart' show Speakers, spokenSpans, units;
import 'package:meeting_recorder/engine/transcript.dart' show Word;
import 'package:meeting_recorder/engine/voice_check.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/ui/edit.dart';
import 'package:path/path.dart' as p;

import 'made_up_voices.dart';

final _people = people(4), _talk = Talk.of(_people);
List<int> get _who => _talk.who;

/// What the app made of [_talk]: many a short answer went to the person who talks most.
final _wrong = [for (var i = 0; i < _who.length; i++) _who[i] > 0 && _talk.seconds[i] < 1.5 && i % 3 > 0 ? 0 : _who[i]];
final _moved = [for (var i = 0; i < _who.length; i++) if (_wrong[i] != _who[i]) i];

const _names = {'0': 'Jordan Lee', '1': 'Sam Park', '2': 'Riley Chen'};

Speakers _speakers(Talk talk, List<Map<String, dynamic>> words) =>
    Speakers(const [], talk.prints, spokenSpans([for (final w in words) Word.fromJson(w)]));

/// A finished transcript of [talk] with these [voice]s. Jordan Lee was typed, the app is certain of Sam Park and
/// only suggests Riley Chen.
Directory _meeting(Talk talk, List<int> voice,
    {Map<String, String> names = _names, Map<String, double> guessed = const {'1': .9, '2': .7}, bool sound = true, bool prints = true}) {
  final folder = Directory(p.join(Directory.systemTemp.createTempSync('synthetic-look-').path, '2026-01-02_030405'))..createSync();
  addTearDown(() => folder.parent.deleteSync(recursive: true));
  if (sound) File(p.join(folder.path, 'audio.wav')).writeAsBytesSync(List.filled(64, 1));
  final words = talk.words(voice);
  writeTranscript(folder.path, {
    'seconds': (words.last['end'] as double) + 1,
    'names': {...names},
    'guessed': {...guessed},
    if (guessed.containsKey('1')) 'automaticNames': {'1': names['1']},
    'introduced': <String, dynamic>{},
    'turns': turnsOf(words),
    'segments': segmentsOfWords(words),
    'words': words,
  });
  render(folder.path);
  if (prints) voices.savePrints(folder.path, printsOf(_speakers(talk, words)));
  return folder;
}

voices.Prints _embed(Talk talk, List words) => printsOf(_speakers(talk, words.cast<Map<String, dynamic>>()));

/// Who each stretch belongs to in the saved transcript: the voice of its first word.
List<int> _voices(Directory folder) {
  final words = (readTranscript(folder.path)['words'] as List).cast<Map<String, dynamic>>();
  return [for (final run in units([for (final w in words) Word.fromJson(w)])) words[run.first]['spk'] as int];
}

double _right(List<int> voice, [List<int>? who]) => [for (var i = 0; i < voice.length; i++) if (voice[i] == (who ?? _who)[i]) 1].length / voice.length;
VoiceCheck _check(Directory folder) => readMeeting(folder)!.voiceCheck!;
Map<String, List<int>> _files(Directory folder) =>
    {for (final f in folder.listSync().whereType<File>()) if (!f.path.endsWith('.lock')) p.basename(f.path): f.readAsBytesSync()};

/// The words of stretch [i], in the transcript.
(int, int) _wordsOf(Talk talk, int i) {
  final run = units([for (final w in talk.words(_who)) Word.fromJson(w)])[i];
  return (run.first, run.last);
}

void main() {
  late Directory library;
  setUp(() {
    final env = voices.Places.env;
    library = Directory.systemTemp.createTempSync('synthetic-look-voices-');
    voices.Places.env = {...env, 'MEETING_VOICES': library.path};
    addTearDown(() {
      voices.Places.env = env;
      library.deleteSync(recursive: true);
    });
  });

  test('the made-up meeting is cut where its people stop talking', () {
    final runs = units([for (final w in _talk.words(_who)) Word.fromJson(w)]);
    expect(runs.length, _who.length);
    expect(_moved.length, greaterThan(20));
  });

  group('the check', () {
    test('gives short answers back to who said them, and Undo puts everything back byte for byte', () async {
      final folder = _meeting(_talk, _wrong), before = _files(folder);
      final stages = <String>[];
      final moved = await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words), report: (stage, _) => stages.add(stage));
      expect(_right(_voices(folder)), greaterThan(.97));
      final changed = [for (var i = 0; i < _who.length; i++) if (_voices(folder)[i] != _wrong[i]) i];
      expect(moved.stretches, changed.length);
      expect((_check(folder).stretches, _check(folder).words), (moved.stretches, moved.words));
      expect(stages, ['Checking who said what']);
      expect(readMeeting(folder)!.turns, turnsOf(readTranscript(folder.path)['words'] as List));
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(_files(folder), before);
    });

    test('keeps the names: typed ones, the ones the app is certain of, and its suggestions', () async {
      final folder = _meeting(_talk, _wrong);
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      final m = readMeeting(folder)!;
      expect([for (final v in [0, 1, 2]) shownName(m, v)], ['Jordan Lee', 'Sam Park', 'Riley Chen?']);
    });

    test('does not give half of a voice to somebody who was given a few words by hand', () async {
      // Voice 1 is two people, so one of them needs a new number. Casey, with three words, already has the next one.
      final folder = _meeting(_talk, [for (final w in _who) const [0, 1, 1, 2][w]], names: {'0': 'Jordan Lee'}, guessed: {});
      final i = [for (var i = 0; i < _who.length; i++) if (_who[i] == 0 && _talk.seconds[i] > 5) i].first;
      final (first, _) = _wordsOf(_talk, i);
      moveWords(folder.path, first + 1, first + 3, name: 'Casey Morgan');
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      final m = readMeeting(folder)!, words = readTranscript(folder.path)['words'] as List;
      expect({..._voices(folder)}, hasLength(4)); // it was cut in two
      expect([for (final w in words) if (shownName(m, w['spk'] as int) == 'Casey Morgan') w], hasLength(3));
    });

    test('Undo keeps a typed name when the last words of that voice were given away meanwhile', () async {
      final folder = _meeting(_talk, _who, names: {'0': 'Jordan Lee', '2': 'Riley Chen'}, guessed: {});
      final data = readTranscript(folder.path), words = data['words'] as List;
      final mine = [for (final (i, w) in words.indexed) if (w['spk'] == 2) i];
      // A check leaves one passage of Riley's.
      var last = mine.length - 1;
      while (mine[last - 1] == mine[last] - 1) {
        last--;
      }
      final (from, to) = (mine[last], mine.last);
      saveVoiceCheck(folder.path, data, [for (final (i, w) in words.indexed) w['spk'] == 2 && i < from ? 0 : w['spk'] as int], stretches: 1, questions: const []);
      moveWords(folder.path, from, to, spk: 0);
      expect(await undoVoiceCheck(folder.path), isNull);
      final m = readMeeting(folder)!;
      expect(shownName(m, (readTranscript(folder.path)['words'] as List)[mine.first]['spk'] as int), 'Riley Chen');
    });

    test('keeps a name somebody types while it listens, and Undo later does too', () async {
      final folder = _meeting(_talk, _wrong);
      await checkVoices(folder.path, embed: (_, words) {
        renameSpeaker(folder.path, 3, 'Casey Morgan');
        return _embed(_talk, words);
      });
      expect(shownName(readMeeting(folder)!, 3), 'Casey Morgan');
      renameSpeaker(folder.path, 2, 'Riley Chan');
      expect(await undoVoiceCheck(folder.path), isNull);
      expect([for (final v in [2, 3]) shownName(readMeeting(folder)!, v)], ['Riley Chan', 'Casey Morgan']);
      expect(_voices(folder), _wrong);
    });

    test('never moves a passage somebody moved, also one that sounds like another person', () async {
      final folder = _meeting(_talk, _wrong);
      final mine = [for (var i = 0; i < _who.length; i++) if (_who[i] == 0 && _talk.seconds[i] > 5) i].take(3).toList();
      for (final (i, name) in [(mine[0], 'Sam Park'), (mine[1], 'Casey Morgan')]) {
        final (first, last) = _wordsOf(_talk, i);
        moveWords(folder.path, first, last, name: name);
      }
      final (first, last) = _wordsOf(_talk, mine[2]);
      moveWords(folder.path, first, last, spk: 3); // whoever that is
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      final now = _voices(folder), m = readMeeting(folder)!;
      expect([for (final i in mine) shownName(m, now[i])], ['Sam Park', 'Casey Morgan', m.nameOf(3)]);
      expect(_right(now), greaterThan(.96));
    });

    test('that is stopped, at any moment, leaves nothing behind', () async {
      final folder = _meeting(_talk, _wrong), before = _files(folder);
      Future<void> stopped(Embed embed, void Function(String, double)? report) =>
          expectLater(checkVoices(folder.path, embed: embed, report: report), throwsStateError);
      await stopped((_, _) => throw StateError('Stopped.'), null);
      await stopped((_, words) => _embed(_talk, words), (_, _) => throw StateError('Stopped.'));
      expect(_files(folder), before);
      expect(library.listSync(), isEmpty);
    });

    test('uses the saved voice prints when the recording is gone, also after a word was corrected', () async {
      final folder = _meeting(_talk, _wrong, sound: false);
      final last = _wordsOf(_talk, 4).$2, words = readTranscript(folder.path)['words'] as List;
      await correctWords(folder.path, last, [words[last]['w'] as String], 'ladders'); // no full stop any more
      final prints = File(p.join(folder.path, voices.printsFile)).readAsBytesSync();
      final moved = await checkVoices(folder.path, embed: (_, _) => throw StateError('there is nothing to listen to'));
      expect(moved.stretches, greaterThan(20));
      expect(File(p.join(folder.path, voices.printsFile)).readAsBytesSync(), prints);
      final now = readTranscript(folder.path)['words'] as List, runs = units([for (final w in _talk.words(_who)) Word.fromJson(w)]);
      expect(_right([for (final run in runs) now[run.first]['spk'] as int]), greaterThan(.97));
    });

    test('says what to do when there is neither a recording nor voice prints', () async {
      final folder = _meeting(_talk, _wrong, sound: false, prints: false), before = _files(folder);
      await expectLater(checkVoices(folder.path, embed: (_, _) => throw StateError('there is nothing to listen to')),
          throwsA(isA<PlainError>().having((e) => e.message, 'message', contains('has no recording'))));
      expect(_files(folder), before);
    });

    test('moves nobody when the transcript was written again meanwhile', () async {
      final folder = _meeting(_talk, _wrong);
      late Map<String, List<int>> before;
      await expectLater(checkVoices(folder.path, embed: (_, words) {
        final prints = _embed(_talk, words), data = readTranscript(folder.path);
        writeTranscript(folder.path, data..['words'] = [for (final w in data['words'] as List) {...w as Map, 't': (w['t'] as double) + .01}]);
        before = _files(folder);
        return prints;
      }), throwsA(isA<PlainError>().having((e) => e.message, 'message', contains('Try again'))));
      expect(_files(folder), before);
    });

    test('has nothing to do in a recording without words', () async {
      final folder = _meeting(_talk, _wrong), data = readTranscript(folder.path);
      writeTranscript(folder.path, {...data, 'words': <Object>[], 'turns': <Object>[], 'segments': <Object>[]});
      expect(await checkVoices(folder.path, embed: (_, _) => throw StateError('there is nothing to listen to')), (stretches: 0, words: 0));
    });

    test('teaches the library the typed voices as they are now', () async {
      final folder = _meeting(_talk, _wrong);
      await learnMeeting(folder.path);
      final before = voices.people().values.single;
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      final after = voices.people().values.single; // only Jordan Lee was typed
      expect((after.name, after.samples.length), ('Jordan Lee', 1));
      expect(after.seconds, lessThan(before.seconds)); // without the others' answers
    });

    test('is done although the library cannot be reached', () async {
      final folder = _meeting(_talk, _wrong);
      voices.Places.env = {...voices.Places.env, 'MEETING_VOICES': p.join(folder.path, 'audio.wav')}; // not a folder
      expect((await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words))).stretches, greaterThan(20));
    });

    test('done twice moves next to nothing the second time', () async {
      final folder = _meeting(_talk, _wrong);
      final first = await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      final again = await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      expect(again.stretches, lessThan(first.stretches / 10));
      expect(_check(folder).canUndo, isTrue);
    });
  });

  group('voices', () {
    test('the name of a person the app is certain of goes along when a larger voice is the same person', () async {
      final voice = [for (var i = 0; i < _who.length; i++) _who[i] == 1 && i % 4 > 0 ? 7 : _who[i]];
      final folder = _meeting(_talk, voice);
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      expect(_voices(folder), isNot(contains(1)));
      expect(shownName(readMeeting(folder)!, 7), 'Sam Park');
      expect(readTranscript(folder.path)['automaticNames'], {'7': 'Sam Park'});
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(readTranscript(folder.path)['automaticNames'], {'1': 'Sam Park'});
    });

    test('one that somebody gave a passage to is not joined with anybody, but asked about', () async {
      final voice = [for (var i = 0; i < _who.length; i++) _who[i] == 0 && i % 5 == 0 ? 7 : _who[i]];
      final folder = _meeting(_talk, voice), i = _who.indexOf(2);
      final (first, last) = _wordsOf(_talk, i);
      moveWords(folder.path, first, last, spk: 7);
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      expect(_voices(folder)[i], 7);
      final ask = _check(folder).questions.first;
      expect((ask.whole, ask.voice, ask.like), (true, 7, 0));
      expect(ask.atStake, [for (final w in readTranscript(folder.path)['words'] as List) if (w['spk'] == 7) w].length);
    });
  });

  group('the questions', () {
    /// Voice 4 sounds like person 0, but not so much that a name typed for it is given to everything person 0 said.
    /// In some passages two people sound equally likely.
    final similar = Talk([for (var i = 0; i < _who.length; i++) _who[i] == 0 && i % 7 == 0 ? 4 : _who[i]], _talk.seconds,
        [..._people, soundsLike(_people[0], .78)]);
    for (final (i, w) in similar.who.indexed) {
      if (w > 0 && w < 4 && similar.seconds[i] > 2 && i % 3 == 0) {
        similar.prints[i] = heard([0], [4], [Float64List.fromList([for (var d = 0; d < 192; d++) _people[w][d] + _people[w % 3 + 1][d]])], noise: .1).single;
      }
    }

    test('begin with the voice that may be all somebody\'s who is here, and then come the passages', () async {
      final folder = _meeting(similar, similar.who, names: {'4': 'Casey Morgan', '1': 'Sam Park'}, guessed: {});
      await checkVoices(folder.path, embed: (_, words) => _embed(similar, words));
      final [whole, ...passages] = _check(folder).questions;
      expect((whole.whole, whole.voice, whole.like), (true, 0, 4)); // is all of Speaker 1 Casey Morgan?
      expect(whole.text.split(' ').length, greaterThan(8)); // enough to hear who it is
      expect(passages, isNotEmpty);
      expect(passages.length, lessThanOrEqualTo(20));
      expect(passages.any((q) => q.whole), isFalse);
      final stakes = [for (final q in passages) q.atStake];
      expect(stakes, [...stakes]..sort((a, b) => b.compareTo(a)));
      expect(stakes.last, greaterThanOrEqualTo(3));
      expect((readTranscript(folder.path)['voiceCheck'] as Map)['questions'], hasLength(passages.length + 1)); // all are still open
      expect(answerVoiceQuestion(folder.path, whole, spk: 4, all: true), isNull);
      expect({..._voices(folder)}, {1, 2, 3, 4});
    });

    test('ask about the part of a named voice that turned out to be somebody else', () async {
      final folder = _meeting(_talk, [for (final w in _who) w == 3 ? 1 : w]);
      await checkVoices(folder.path, embed: (_, words) => _embed(_talk, words));
      final ask = _check(folder).questions.first;
      expect((ask.whole, ask.voice, ask.like), (true, 3, 1));
      expect(shownName(readMeeting(folder)!, 3), startsWith('Speaker'));
    });

    test('are not about which of two voices with one name it is', () async {
      final voice = [for (var i = 0; i < _who.length; i++) _who[i] == 0 && i.isEven ? 8 : _who[i]];
      final other = Talk(voice.map((v) => v == 8 ? 4 : v).toList(), _talk.seconds, [..._people, soundsLike(_people[0], .6)], noise: 1.1);
      final folder = _meeting(other, voice, names: {'0': 'Jordan Lee', '8': 'jordan lee'}, guessed: {});
      await checkVoices(folder.path, embed: (_, words) => _embed(other, words));
      for (final q in _check(folder).questions) {
        expect({0, 8}.containsAll([q.voice, q.like]), isFalse);
      }
      expect((readTranscript(folder.path)['voiceCheck'] as Map)['questions'], hasLength(_check(folder).questions.length));
    });

    test('there are none when one person talks', () async {
      final alone = Talk(List.filled(60, 0), _talk.seconds.sublist(0, 60), _people);
      final folder = _meeting(alone, alone.who);
      expect(await checkVoices(folder.path, embed: (_, words) => _embed(alone, words)), (stretches: 0, words: 0));
      expect(_check(folder).questions, isEmpty);
    });
  });

  group('a new transcript', () {
    Directory written(Talk talk, List<int> voice, {int people = 0}) {
      final folder = _meeting(talk, voice), words = talk.words(voice);
      File(p.join(folder.path, 'transcript.json')).deleteSync();
      saveSpeakers(folder.path, words, _speakers(talk, words), seconds: 100, model: 'made up', people: people);
      return folder;
    }

    test('is checked at once, and has questions but nothing to undo', () {
      final folder = written(_talk, _wrong);
      expect(_right(_voices(folder)), greaterThan(.97));
      expect(_check(folder).canUndo, isFalse);
      expect(_check(folder).stretches, greaterThan(20));
      expect(readTranscript(folder.path)['tidied'], 0); // so that nobody tidies it later
      expect(readMeeting(folder)!.turns, turnsOf(readTranscript(folder.path)['words'] as List));
    });

    test('has the names the library knows, from the voices after the check', () async {
      for (final day in ['2026-01-05_090000', '2026-01-06_090000']) {
        final taught = _meeting(_talk, _who, names: {'1': 'Sam Park'}, guessed: {});
        voices.learn(taught.path, readTranscript(taught.path));
        File(p.join(library.path, 'sam-park', '2026-01-02_030405.json')).renameSync(p.join(library.path, 'sam-park', '$day.json'));
      }
      final folder = written(_talk, _wrong);
      expect(readTranscript(folder.path)['names'], {'1': 'Sam Park'});
    });

    test('has as many people as somebody said there were', () {
      final folder = written(_talk, [for (final w in _who) w == 3 ? 2 : w], people: 3);
      expect({..._voices(folder)}, {0, 1, 2});
      expect({..._voices(written(_talk, [for (final w in _who) w == 3 ? 2 : w]))}, hasLength(4)); // when nobody said so
      expect({..._voices(written(_talk, [for (final w in _who) w == 3 ? 2 : w], people: 4))}, hasLength(4));
      expect({..._voices(written(_talk, List.filled(_who.length, 0), people: 1))}, {0});
    });
  });

  group('Redo speakers', () {
    /// [after]: the voices as they are sorted out this time.
    Directory again(Directory folder, Talk talk, List<int> after) {
      final old = readTranscript(folder.path), words = [for (final w in old['words'] as List) {...w as Map<String, dynamic>}];
      final before = [for (final w in words) w['spk'] as int], now = talk.words(after);
      for (final (i, w) in words.indexed) {
        w['spk'] = now[i]['spk'];
      }
      resort(folder.path, words, before, old, _speakers(talk, words), seconds: 100);
      return folder;
    }

    /// The same people with other numbers.
    int other(int v) => const [2, 0, 3, 1][v];
    final sorted = [for (final v in _wrong) other(v)];

    test('keeps typed names with their voices, and looks again', () {
      final folder = again(_meeting(_talk, _wrong), _talk, sorted);
      expect(shownName(readMeeting(folder)!, 2), 'Jordan Lee');
      expect(_right(_voices(folder), [for (final w in _who) other(w)]), greaterThan(.97));
      expect(_check(folder).canUndo, isFalse);
    });

    test('gives a name back to its own voice when two people were heard as one at first', () {
      // Two people come back as one voice. The larger part of it is not the one with the name.
      double said(int who) => [for (final (i, w) in _who.indexed) if (w == who) _talk.seconds[i]].fold(0, (a, b) => a + b);
      final [few, many] = [1, 2]..sort((a, b) => said(a).compareTo(said(b)));
      final folder = _meeting(_talk, _who, names: {'0': 'Jordan Lee', '$few': 'Sam Park'}, guessed: {});
      again(folder, _talk, [for (final w in _who) w == few ? many : w]);
      final now = _voices(folder), m = readMeeting(folder)!;
      Set<String> called(int who) => {for (final (i, w) in _who.indexed) if (w == who) shownName(m, now[i])};
      expect(called(few), {'Sam Park'});
      expect(called(many), isNot(contains('Sam Park')));
    });

    test('names follow the words again after a voice was split, and stay with words given by hand', () {
      List<Map<String, dynamic>> said(List<int> voices) => [for (final v in voices) {'spk': v}];
      final before = [1, 1, 1, 3, 3, 3, 3, null, 2], typed = {'1': 'Sam Park', '3': 'Riley Chen', '2': 'Jordan Lee'};
      expect(namesByWords(before, said([5, 5, 5, 5, 5, 5, 5, 5, 6]), typed), {'5': 'Riley Chen', '6': 'Jordan Lee'});
      expect(namesByWords(before, said([7, 7, 7, 5, 5, 5, 5, 5, 6]), typed), {'5': 'Riley Chen', '7': 'Sam Park', '6': 'Jordan Lee'});
      expect(namesByWords(before, said([7, 7, 7, 5, 5, 5, 5, 5, 6]), typed, keep: {'5': 'Sam Park'}), {'5': 'Sam Park', '6': 'Jordan Lee'});
    });

    test('keeps passages somebody moved with the person they were given to', () {
      final folder = _meeting(_talk, _wrong);
      final mine = [for (var i = 0; i < _who.length; i++) if (_who[i] == 0 && _talk.seconds[i] > 5) i].take(3).toList();
      final to = <int, void Function(int, int)>{
        mine[0]: (first, last) => moveWords(folder.path, first, last, name: 'Casey Morgan'), // nobody else said anything as Casey
        mine[1]: (first, last) => moveWords(folder.path, first, last, spk: 3), // a voice without a name
        mine[2]: (first, last) => moveWords(folder.path, first, last, spk: 0), // it was right
      };
      to.forEach((i, move) {
        final (first, last) = _wordsOf(_talk, i);
        move(first, last);
      });
      again(folder, _talk, sorted);
      final now = _voices(folder), m = readMeeting(folder)!;
      expect([for (final i in mine) shownName(m, now[i])], ['Casey Morgan', m.nameOf(other(3)), 'Jordan Lee']);
      expect(_right(now, [for (final w in _who) other(w)]), greaterThan(.96));
      expect([for (final w in readTranscript(folder.path)['words'] as List) if (w['hand'] == true) w].length,
          [for (final i in mine) _wordsOf(_talk, i)].fold(0, (sum, run) => sum + run.$2 - run.$1 + 1));
    });

    test('a name typed for one passage does not go to all of the voice it was taken from', () {
      final folder = _meeting(_talk, _who, names: {'0': 'Jordan Lee'}, guessed: {});
      final i = [for (var i = 0; i < _who.length; i++) if (_who[i] == 3 && _talk.seconds[i] > 2) i].first;
      final (first, last) = _wordsOf(_talk, i);
      moveWords(folder.path, first, last, name: 'Casey Morgan');
      again(folder, _talk, _who);
      final now = _voices(folder), m = readMeeting(folder)!;
      expect([for (final (n, v) in now.indexed) if (shownName(m, v) == 'Casey Morgan') n], [i]);
    });

    test('names do not go to a voice without one that somebody has given words to', () {
      List<Map<String, dynamic>> said(List<int> voices) => [for (final v in voices) {'spk': v}];
      final words = said([5, 5, 5, 6]), typed = {'1': 'Sam Park'};
      expect(namesByWords([1, 1, 1, 1], words, typed, unnamed: {'5'}), {'6': 'Sam Park'});
      words[0]['hand'] = words[1]['hand'] = words[2]['hand'] = true;
      expect(namesByWords([1, 1, 1, 1], words, typed), {'6': 'Sam Park'});
    });

    test('does not give a passage back to the person it was taken from when that voice is gone', () {
      // What was Speaker 4 is all Jordan Lee this time.
      final folder = _meeting(_talk, _who), i = [for (var i = 0; i < _who.length; i++) if (_who[i] == 0 && _talk.seconds[i] > 5) i].first;
      final (first, last) = _wordsOf(_talk, i);
      moveWords(folder.path, first, last, spk: 3);
      again(folder, _talk, [for (final w in _who) w == 3 ? 0 : w]);
      expect(shownName(readMeeting(folder)!, _voices(folder)[i]), startsWith('Speaker'));
    });
  });

  test('with a second recording both devices are heard, and one that was not running counts for nothing', () {
    Float64List d(List<double> v) => Float64List.fromList(v);
    final a = [d([1, 0]), d([1, 0]), d([0, 1])], b = [d([0, 1]), d([0, 1]), d([1, 0])];
    final both = bothPrints(a, b, d([-40, -40, -100]), d([-45, -100, -50]));
    const half = .7071067811865475;
    for (final (i, want) in [[half, 0, 0, half], [half, 0, half, 0], [half, 0, half, 0]].indexed) {
      for (final (j, v) in want.indexed) {
        expect(both[i][j], closeTo(v, 1e-9), reason: 'stretch $i');
      }
    }
  });
}
