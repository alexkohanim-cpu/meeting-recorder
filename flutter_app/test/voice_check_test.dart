import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/combine.dart' show fuseWords;
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_sync.dart';
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/pipeline.dart' show saveReading;
import 'package:meeting_recorder/engine/transcript.dart' show spokenEnd;
import 'package:meeting_recorder/engine/voice_check.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/ui/edit.dart';
import 'package:path/path.dart' as p;

/// Who said what in the made-up meeting, a word every half second. The numbers are those of the words.
const _said = [
  (0, 'We looked at the small room today.'), //  0 to 6
  (1, 'The ladder is still outside.'), //        7 to 11
  (0, 'Is it the long one?'), //                12 to 16
  (0, 'Yes, the red one.'), //                  17 to 20: this was Sam Park
  (2, 'Please order nine chairs.'), //          21 to 24
  (0, 'Lunch is at noon.'), //                  25 to 28
  (3, 'Fine with me.'), //                      29 to 31
  (1, 'Then we will meet here again.'), //      32 to 37
  (2, 'The keys are with me.'), //              38 to 42
  (4, 'So bring them along.'), //               43 to 46: a voice that is nobody
];

const _names = {'0': 'Jordan Lee', '1': 'Sam Park', '3': 'Riley Chen'};

/// Jordan Lee was typed, the app is certain of Sam Park and only suggests Riley Chen.
Directory _meeting([List<(int, String)> said = _said]) {
  final folder = Directory(p.join(Directory.systemTemp.createTempSync('synthetic-check-').path, '2026-01-02_030405'))..createSync();
  addTearDown(() => folder.parent.deleteSync(recursive: true));
  File(p.join(folder.path, 'audio.wav')).writeAsBytesSync(List.filled(64, 1));
  final words = <Map<String, dynamic>>[];
  for (final (spk, text) in said) {
    for (final w in text.split(' ')) {
      final t = words.length * .5;
      words.add({'t': t, 'end': t + .4, 'w': w, 'spk': spk});
    }
  }
  writeTranscript(folder.path, {
    'title': 'Chairs',
    'seconds': words.length * .5,
    'names': {..._names},
    'guessed': {'1': .9, '3': .7},
    'automaticNames': {'1': 'Sam Park'},
    'introduced': {'3': {'quote': 'I am Riley', 't': 2.0}},
    'turns': turnsOf(words),
    'segments': segmentsOfWords(words),
    'words': words,
  });
  render(folder.path);
  voices.savePrints(folder.path, _prints(1));
  return folder;
}

voices.Prints _prints(int from) =>
    voices.Prints(Float32List(4 * 192)..fillRange(0, 4 * 192, 1)..[from] = 5, Float32List.fromList([for (var i = 0; i < 4; i++) ...[i * 4.0, i * 4 + 3.5]]));

File _file(Directory folder, String name) => File(p.join(folder.path, name));
String _transcript(Directory folder) => _file(folder, 'transcript.json').readAsStringSync();
VoiceCheck _check(Directory folder) => readMeeting(folder)!.voiceCheck!;
List<int> _speakers(Directory folder) => [for (final w in readTranscript(folder.path)['words'] as List) w['spk'] as int];
String _shown(Directory folder, int word) => shownName(readMeeting(folder)!, _speakers(folder)[word]);

/// A check that finds [moves] (word: its voice now) and asks [questions].
void _checked(Directory folder, {Map<int, int> moves = const {}, List<VoiceQuestion> questions = const [], voices.Prints? prints}) {
  final data = readTranscript(folder.path);
  final speakers = [for (final (i, w) in (data['words'] as List).indexed) moves[i] ?? w['spk'] as int];
  expect(saveVoiceCheck(folder.path, data, speakers, stretches: 1, questions: questions, prints: prints), moves.length);
}

/// The voice that is nobody goes to the person before it.
const _noVoice4 = {43: 2, 44: 2, 45: 2, 46: 2};
const _red = VoiceQuestion(first: 17, last: 20, voice: 0, likely: [1, 0, 2], atStake: 3.14159);
const _wholeOf2 = VoiceQuestion(first: 38, last: 42, voice: 2, likely: [1, 0], atStake: 9, whole: true);

class _Cloud implements MeetingCloud {
  _Cloud(this.folder);
  final Directory folder;
  @override
  Future<Set<String>> list() async => {for (final f in folder.listSync()) p.basename(f.path)};
  @override
  Future<void> upload(String key, File source) => source.copy(p.join(folder.path, key));
  @override
  Future<void> download(String key, File destination, {required int maxBytes}) => File(p.join(folder.path, key)).copy(destination.path);
}

void main() {
  test('a meeting nobody checked has nothing to ask', () {
    expect(readMeeting(_meeting())!.voiceCheck, isNull);
  });

  test('a question has the words, the moment to play and everybody in the room, likeliest first', () {
    final folder = _meeting();
    _checked(folder, moves: _noVoice4, questions: [_wholeOf2, _red]);
    final check = _check(folder);
    expect((check.stretches, check.words, check.canUndo, check.answered), (1, 4, true, 0));
    final [whole, red] = check.questions; // in the order of the check
    expect((whole.whole, whole.voice, whole.like, whole.text), (true, 2, 1, 'The keys are with me.'));
    expect((red.whole, red.voice, red.like, red.text), (false, 0, 1, 'Yes, the red one.'));
    expect(red.people, [1, 0, 2, 3]); // whoever is not among the likely ones by how much they say
    expect(red.start, 7.5); // a second before "Yes,"
    expect(red.end, closeTo(10.78, 1e-9)); // half a second after "one." is over
    expect(readTranscript(folder.path)['voiceCheck']['questions'], [
      {'first': 38, 'last': 42, 'voice': 2, 'likely': [1, 0], 'words': 9.0, 'whole': true},
      {'first': 17, 'last': 20, 'voice': 0, 'likely': [1, 0, 2], 'words': 3.1},
    ]);
  });

  test('a late full stop does not play what the next person says', () {
    expect(spokenEnd(10, 13.2, 'right.'), closeTo(10.4, 1e-9));
    expect(spokenEnd(10, 10.2, 'right.'), 10.2);
    final folder = _meeting(), data = readTranscript(folder.path);
    data['words'][20]['end'] = 13.9;
    writeTranscript(folder.path, data);
    _checked(folder, questions: [_red]);
    expect(_check(folder).questions.single.end, closeTo(10 + .1 + .18 + .5, 1e-9));
  });

  test('a passage somebody moved is marked, and tidying does not give it back', () {
    final folder = _meeting([(0, 'We looked at the small room.'), (1, 'Yes.'), (0, 'And at the ladder.'), (1, 'So'), (0, 'that is all.')]);
    expect(moveWords(folder.path, 6, 6, name: 'Casey Morgan'), isNull);
    final words = readTranscript(folder.path)['words'] as List;
    expect([for (final (i, w) in words.indexed) if (w['hand'] == true) i], [6]);
    expect(tidyMeeting(folder.path), 1); // "So"
    expect((_shown(folder, 6), _shown(folder, 11)), ('Casey Morgan', 'Jordan Lee'));
  });

  test('a check never takes back what a person put right', () {
    final folder = _meeting();
    moveWords(folder.path, 17, 18, spk: 0); // "Yes, the": confirmed as Jordan Lee
    moveWords(folder.path, 43, 43, spk: 4);
    final data = readTranscript(folder.path), speakers = _speakers(folder)..setAll(17, [1, 1, 1, 1])..setAll(43, [2, 2, 2, 2]);
    expect(saveVoiceCheck(folder.path, data, speakers, stretches: 2, questions: const []), 6);
    expect(_speakers(folder).sublist(17, 21), [0, 0, 1, 1]);
    expect(_speakers(folder).sublist(43), [2, 2, 2, 2]); // nothing is left of that voice, so its words go along
  });

  test('a stretch counts as settled when more than half of it was moved by hand', () {
    final words = [for (var i = 0; i < 12; i++) {'spk': i < 8 ? 0 : 3, if (i < 2 || i > 4 && i != 11) 'hand': true}];
    expect(settledByHand(words, [[0, 1, 2, 3], [4, 5, 6], [7, 8, 9, 10], [11]]), {1: 0, 2: 3});
  });

  group('an answer', () {
    test('gives the words to that person, and the next question comes', () {
      final folder = _meeting();
      _checked(folder, questions: [_red, _wholeOf2]);
      expect(answerVoiceQuestion(folder.path, _check(folder).questions.first, spk: 1), isNull);
      expect([for (var i = 16; i < 22; i++) _shown(folder, i)], ['Jordan Lee', for (var i = 0; i < 4; i++) 'Sam Park', 'Speaker 3']);
      expect([for (final w in readTranscript(folder.path)['words'] as List) if (w['hand'] == true) w['w']], ['Yes,', 'the', 'red', 'one.']);
      expect(_file(folder, 'transcript.md').readAsStringSync().replaceAll('\r\n', '\n'), contains('**Sam Park** (0:08)\nYes, the red one.'));
      expect(_check(folder).questions, [_wholeOf2]);
      expect(answerVoiceQuestion(folder.path, _red, spk: 2), contains('not saved')); // a second tap
      expect(_shown(folder, 17), 'Sam Park');
    });

    test('can be somebody nobody has named yet, who is then in the room', () {
      final folder = _meeting();
      _checked(folder, questions: [_red, _wholeOf2]);
      expect(answerVoiceQuestion(folder.path, _red, name: ' Casey Morgan '), isNull);
      expect(_shown(folder, 17), 'Casey Morgan');
      final room = _check(folder).questions.single.people;
      expect([for (final s in room) shownName(readMeeting(folder)!, s)], ['Sam Park', 'Jordan Lee', 'Speaker 4', 'Casey Morgan', 'Speaker 6', 'Riley Chen?']);
    });

    test('that the words are right marks them and moves nothing', () {
      final folder = _meeting(), before = _speakers(folder);
      _checked(folder, questions: [_red]);
      expect(answerVoiceQuestion(folder.path, _red, spk: 0), isNull);
      expect(_speakers(folder), before);
      expect(readTranscript(folder.path)['words'][17]['hand'], isTrue);
      expect(_check(folder).questions, isEmpty);
    });

    test('for a whole voice moves all it said, and names it in the questions that are left', () {
      final folder = _meeting();
      const other = VoiceQuestion(first: 43, last: 46, voice: 4, likely: [2, 0], atStake: 4);
      const inside = VoiceQuestion(first: 21, last: 24, voice: 2, likely: [0, 2], atStake: 3);
      _checked(folder, questions: [_wholeOf2, inside, other]);
      expect(answerVoiceQuestion(folder.path, _wholeOf2, spk: 1, all: true), isNull);
      expect({for (var i = 21; i < 25; i++) _shown(folder, i), for (var i = 38; i < 43; i++) _shown(folder, i)}, {'Sam Park'});
      final left = _check(folder).questions.single; // the one inside that voice is answered as well
      expect((left, left.like, left.people.first), (other, 1, 1)); // it sounded like a voice that is Sam Park now
    });

    test('that only this passage is theirs leaves the rest of the voice', () {
      final folder = _meeting();
      _checked(folder, questions: [_wholeOf2]);
      expect(answerVoiceQuestion(folder.path, _wholeOf2, spk: 1), isNull);
      expect((_shown(folder, 38), _shown(folder, 21)), ('Sam Park', 'Speaker 3'));
    });

    test('for a whole voice can be a name: of somebody here, or its own', () {
      for (final (name, person) in [('sam park', 'Sam Park'), ('Casey Morgan', 'Casey Morgan')]) {
        final folder = _meeting();
        _checked(folder, questions: [_wholeOf2, const VoiceQuestion(first: 21, last: 24, voice: 2, likely: [0, 2], atStake: 3)]);
        expect(answerVoiceQuestion(folder.path, _wholeOf2, name: name, all: true), isNull);
        expect((_shown(folder, 21), _shown(folder, 38)), (person, person));
        // With a name of its own each of its passages can still be somebody else's.
        expect(_check(folder).questions, hasLength(name == 'Casey Morgan' ? 1 : 0));
      }
    });

    test('typed for a whole voice is no guess, also when the app suggests that name for another one', () {
      final folder = _meeting();
      _checked(folder, questions: [_wholeOf2]);
      expect(_shown(folder, 29), 'Riley Chen?');
      expect(answerVoiceQuestion(folder.path, _wholeOf2, name: 'Riley Chen', all: true), isNull);
      expect((_shown(folder, 21), _shown(folder, 38), _shown(folder, 29)), ('Riley Chen', 'Riley Chen', 'Riley Chen?'));
    });

    test('leaves the names the app is certain of and suggests as they were', () {
      final folder = _meeting();
      _checked(folder, questions: [_red, _wholeOf2]);
      answerVoiceQuestion(folder.path, _red, spk: 2);
      answerVoiceQuestion(folder.path, _wholeOf2, spk: 0, all: true);
      expect([for (final i in [0, 7, 29, 38]) _shown(folder, i)], ['Jordan Lee', 'Sam Park', 'Riley Chen?', 'Jordan Lee']);
    });

    test('that cannot be saved changes nothing', () {
      final folder = _meeting();
      _checked(folder, questions: [_red]);
      final before = _transcript(folder);
      Directory(p.join(folder.path, 'transcript.json.partial')).createSync(); // nothing can be written there
      expect(answerVoiceQuestion(folder.path, _red, spk: 1), startsWith('Your answer was not saved.'));
      expect(_transcript(folder), before);
      expect(answerVoiceQuestion(folder.path, _red, spk: 9), isNotNull); // nobody has that number
    });

    test('to skip changes no words and does not come again', () {
      final folder = _meeting();
      _checked(folder, questions: [_red, _wholeOf2]);
      final words = readTranscript(folder.path)['words'];
      expect(skipVoiceQuestion(folder.path, _red), isNull);
      expect(readTranscript(folder.path)['words'], words);
      expect(_check(folder).questions, [_wholeOf2]);
      expect(_check(folder).answered, 1);
    });
  });

  group('Back', () {
    test('takes back one answer after the other', () {
      final folder = _meeting();
      const riley = VoiceQuestion(first: 29, last: 31, voice: 3, likely: [2, 3], atStake: 3);
      moveWords(folder.path, 38, 38, spk: 2); // marked before the check
      _checked(folder, questions: [_red, _wholeOf2.at(21, 24), riley, const VoiceQuestion(first: 25, last: 28, voice: 0, likely: [1], atStake: 3)]);
      final states = [readTranscript(folder.path)];
      for (final answer in [
        () => answerVoiceQuestion(folder.path, _red, name: 'Casey Morgan'),
        () => answerVoiceQuestion(folder.path, _wholeOf2.at(21, 24), spk: 1, all: true),
        () => answerVoiceQuestion(folder.path, riley, spk: 0), // all that Riley Chen said, so that name goes
        () => skipVoiceQuestion(folder.path, _check(folder).questions.single),
      ]) {
        expect(answer(), isNull);
        states.add(readTranscript(folder.path));
      }
      expect(_check(folder).questions, isEmpty);
      for (final before in states.reversed.skip(1)) {
        expect(takeBackVoiceAnswer(folder.path), isNull);
        expect(readTranscript(folder.path), before);
      }
      expect(takeBackVoiceAnswer(folder.path), 'There is no answer to take back.');
      expect(_check(folder).questions.first, _red);
    });

    test('takes a name off a whole voice again', () {
      final folder = _meeting();
      _checked(folder, questions: [_wholeOf2]);
      final before = readTranscript(folder.path);
      answerVoiceQuestion(folder.path, _wholeOf2, name: 'Casey Morgan', all: true);
      expect(takeBackVoiceAnswer(folder.path), isNull);
      expect(readTranscript(folder.path), before);
    });

    test('says so when the speakers were changed again, and leaves them', () {
      for (final change in <void Function(Directory)>[
        (folder) => moveWords(folder.path, 38, 39, spk: 0),
        (folder) => moveWords(folder.path, 0, 1, name: 'Casey Morgan'), // gets the number of the voice that is gone
      ]) {
        final folder = _meeting(_said.sublist(0, 9));
        _checked(folder, moves: {for (var i = 29; i < 32; i++) i: 0}, questions: [_wholeOf2]); // voice 2 is the last one then
        answerVoiceQuestion(folder.path, _wholeOf2, spk: 1, all: true);
        change(folder);
        final now = _transcript(folder);
        expect(takeBackVoiceAnswer(folder.path), 'The speakers were changed again since, so this was not undone.');
        expect(_transcript(folder), now);
      }
    });
  });

  group('the questions stay right after', () {
    late Directory folder;
    setUp(() {
      folder = _meeting();
      _checked(folder, questions: [_wholeOf2, _red]);
    });

    test('words are corrected', () async {
      await correctWords(folder.path, 19, ['red'], 'read');
      expect(_check(folder).questions.last.text, 'Yes, the read one.');
      expect(answerVoiceQuestion(folder.path, _red, spk: 1), isNull);
    });

    test('a voice gets a name', () {
      renameSpeaker(folder.path, 1, 'Casey Morgan');
      expect(_check(folder).questions, [_wholeOf2, _red]);
      renameSpeaker(folder.path, 2, 'Riley Chen'); // so it is not all somebody else
      expect(_check(folder).questions, [_red]);
      renameSpeaker(folder.path, 1, 'Jordan Lee'); // one person in two voices: both answers would be the same
      expect(_check(folder).questions, isEmpty);
    });

    test('a passage is given to somebody', () {
      moveWords(folder.path, 0, 3, spk: 1);
      expect(_check(folder).questions, [_wholeOf2, _red]);
      moveWords(folder.path, 20, 21, spk: 1); // the end of one question and the start of something else
      expect(_check(folder).questions, [_wholeOf2]);
      moveWords(folder.path, 38, 42, spk: 0);
      expect(_check(folder).questions, isEmpty);
      expect(_check(folder).canUndo, isFalse); // the check itself moved nothing
    });

    test('short bits are tidied in all meetings', () {
      expect(tidyMeeting(folder.path), 0); // a checked meeting is not tidied over the check
      expect(_check(folder).questions, [_wholeOf2, _red]);
    });

    test('the title changes, which writes the file in another way', () {
      setTitle(readMeeting(folder)!, 'Ladders');
      expect(_check(folder).questions, [_wholeOf2, _red]);
    });
  });

  test('a transcript written again from the sound was not checked, and what was kept for Undo is gone', () {
    final folder = _meeting();
    _checked(folder, moves: _noVoice4, questions: [_red], prints: _prints(2));
    expect(_file(folder, checkCopy).existsSync() && _file(folder, checkPrintsCopy).existsSync(), isTrue);
    final data = readTranscript(folder.path), words = data['words'] as List;
    saveReading(folder.path, 20, words, data['segments'] as List, data['names'] as Map, 'made up', {});
    expect(readMeeting(folder)!.voiceCheck, isNull);
    expect(readTranscript(folder.path).containsKey('voiceCheck'), isFalse);
    expect(_file(folder, checkCopy).existsSync() || _file(folder, checkPrintsCopy).existsSync(), isFalse);
    // Checked while it was written: the questions are there at once, without an Undo.
    saveReading(folder.path, 20, words, data['segments'] as List, data['names'] as Map, 'made up', {}, const {},
        voiceCheckJson(words, stretches: 3, moved: 9, questions: [_red]));
    expect(_check(folder).questions, [_red]);
    expect((_check(folder).stretches, _check(folder).words, _check(folder).canUndo), (3, 9, false));
  });

  test('an older version that sorts out the speakers again leaves no old questions', () {
    final folder = _meeting();
    _checked(folder, moves: _noVoice4, questions: [_red]);
    final data = readTranscript(folder.path);
    for (final w in data['words'] as List) {
      w['spk'] = const {0: 0, 1: 2, 2: 1, 3: 3}[w['spk']]; // it keeps what it does not know, with new numbers for the voices
    }
    writeTranscript(folder.path, data);
    expect(readMeeting(folder)!.voiceCheck, isNull);
    writeTranscript(folder.path, data..['voiceCheck'] = {'version': 2, 'questions': 'something newer'});
    expect((readMeeting(folder)!.voiceCheck, readMeeting(folder)!.turns.length), (null, 8));
  });

  test('adding a second recording forgets who was put right: everybody is told apart anew', () {
    final words = [{'t': 0.1, 'end': 0.2, 'w': 'Yes', 'spk': 1, 'hand': true}];
    expect(fuseWords(words, [], [false], 1), [{'t': 0.1, 'end': 0.2, 'w': 'Yes', 'spk': 1}]);
    expect(words.single['hand'], isTrue);
  });

  group('Undo', () {
    test('right after the check puts both files back byte for byte', () async {
      final folder = _meeting();
      List<List<int>> files() => [for (final f in ['transcript.json', 'voiceprints.npz', 'transcript.md']) _file(folder, f).readAsBytesSync()];
      final before = files();
      _checked(folder, moves: _noVoice4, questions: [_red, _wholeOf2], prints: _prints(2));
      expect(files()[0], isNot(before[0]));
      expect(files()[1], isNot(before[1]));
      expect(_shown(folder, 43), 'Speaker 3');
      // Looked at, skipped, answered and taken back: still nothing changed.
      skipVoiceQuestion(folder.path, _red);
      answerVoiceQuestion(folder.path, _wholeOf2, spk: 1, all: true);
      takeBackVoiceAnswer(folder.path);
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(files(), before);
      expect([for (final f in folder.listSync()) p.basename(f.path)].where((name) => name.contains('before')), isEmpty);
      expect(await undoVoiceCheck(folder.path), isNotNull); // only once
    });

    test('later puts back the speakers and keeps names, corrections, the title and what was put right', () async {
      final folder = _meeting(), before = _speakers(folder);
      // Voice 4 went to 2, and "Fine with me." with the suggestion of Riley Chen to 0.
      _checked(folder, moves: {..._noVoice4, 29: 0, 30: 0, 31: 0}, questions: [_red]);
      final summary = _file(folder, 'meeting.json')..writeAsStringSync('{"recapTitle": "Room"}');
      renameSpeaker(folder.path, 2, 'Casey Morgan');
      renameSpeaker(folder.path, 1, ''); // the app was wrong about Sam Park
      await correctWords(folder.path, 45, ['them'], 'those');
      setTitle(readMeeting(folder)!, 'Ladders');
      answerVoiceQuestion(folder.path, _red, spk: 1);
      moveWords(folder.path, 43, 44, spk: 0);
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(_speakers(folder), [...before]..setAll(17, [1, 1, 1, 1])..setAll(43, [0, 0]));
      expect([for (final i in [0, 7, 21, 29, 43, 45]) _shown(folder, i)],
          ['Jordan Lee', 'Speaker 2', 'Casey Morgan', 'Riley Chen?', 'Jordan Lee', 'Speaker 5']);
      final now = readTranscript(folder.path);
      expect((now['title'], now['words'][45]['w'], now['words'][17]['hand'], now['introduced']['3']['t']), ('Ladders', 'those', true, 2.0));
      expect((now.containsKey('voiceCheck'), now.containsKey('tidied')), (false, false));
      expect(now['turns'], turnsOf(now['words'] as List));
      expect(summary.readAsStringSync(), '{"recapTitle": "Room"}');
      expect(_file(folder, checkCopy).existsSync(), isFalse);
    });

    test('tells a person added since from the voice that comes back with the same number', () async {
      final folder = _meeting();
      _checked(folder, moves: _noVoice4);
      moveWords(folder.path, 0, 1, name: 'Casey Morgan');
      expect(_speakers(folder)[0], 4);
      expect(await undoVoiceCheck(folder.path), isNull);
      expect((_shown(folder, 0), _shown(folder, 2), _shown(folder, 43)), ('Casey Morgan', 'Jordan Lee', 'Speaker 6'));
    });

    test('also takes back words put right before the check that went with their voice', () async {
      final folder = _meeting();
      moveWords(folder.path, 43, 44, spk: 4);
      _checked(folder, moves: _noVoice4); // all of voice 4 is somebody else
      renameSpeaker(folder.path, 0, 'Jordan Leigh');
      expect(await undoVoiceCheck(folder.path), isNull);
      expect((_speakers(folder)[43], _shown(folder, 0)), (4, 'Jordan Leigh'));
    });

    test('of a second check goes back to the first one with its questions', () async {
      final folder = _meeting();
      _checked(folder, moves: _noVoice4, questions: [_red]);
      final first = _transcript(folder);
      _checked(folder, moves: {29: 0, 30: 0, 31: 0}, questions: [_wholeOf2]);
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(_transcript(folder), first);
      expect(_check(folder).questions, [_red]);
      expect(_check(folder).canUndo, isFalse);
    });

    test('of the last check that moved something is still there after one that moved nothing', () async {
      final folder = _meeting(), before = _transcript(folder);
      _checked(folder, moves: _noVoice4);
      _checked(folder, questions: [_red]);
      expect(_check(folder).canUndo, isTrue);
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(_transcript(folder), before);
    });

    test('is refused when the kept copy is missing or cut short, and nothing changes', () async {
      final folder = _meeting();
      _checked(folder, moves: _noVoice4, prints: _prints(2));
      final now = _transcript(folder), copy = _file(folder, checkCopy);
      copy.writeAsStringSync(copy.readAsStringSync().substring(0, 200));
      expect(await undoVoiceCheck(folder.path), contains('not on this device'));
      copy.deleteSync();
      expect(_check(folder).canUndo, isFalse);
      expect(await undoVoiceCheck(folder.path), contains('not on this device'));
      expect(_transcript(folder), now);
    });

    test('goes on when the app was closed halfway', () async {
      final folder = _meeting(), before = _transcript(folder);
      _checked(folder, moves: _noVoice4, prints: _prints(2));
      _file(folder, checkPrintsCopy).renameSync(_file(folder, 'voiceprints.npz').path); // the first of its two steps
      expect(_check(folder).canUndo, isTrue);
      expect(await undoVoiceCheck(folder.path), isNull);
      expect(_transcript(folder), before);
    });
  });

  test('a check that cannot be saved leaves everything as it was', () {
    final folder = _meeting(), before = _transcript(folder), prints = _file(folder, 'voiceprints.npz').readAsBytesSync();
    Directory(p.join(folder.path, 'transcript.json.partial')).createSync(); // nothing can be written there
    expect(() => _checked(folder, moves: _noVoice4, prints: _prints(2)), throwsA(isA<FileSystemException>()));
    expect(_transcript(folder), before);
    expect(_file(folder, 'voiceprints.npz').readAsBytesSync(), prints);
    expect(_file(folder, checkCopy).existsSync() || _file(folder, checkPrintsCopy).existsSync(), isFalse);
  });

  test('sync sends the questions and never the copies for Undo', () async {
    final folder = _meeting(), scratch = Directory.systemTemp.createTempSync('synthetic-check-sync-');
    addTearDown(() => scratch.deleteSync(recursive: true));
    _checked(folder, moves: _noVoice4, questions: [_red], prints: _prints(2));
    final cloud = _Cloud(Directory(p.join(scratch.path, 'cloud'))..createSync());
    final result = await syncMeetings(folder.parent.path, cloud);
    expect((result.uploaded, result.deferred), (1, 0));
    final sent = {for (final f in cloud.folder.listSync().whereType<File>()) base64Encode(f.readAsBytesSync())};
    for (final (name, there) in [('transcript.json', true), (checkCopy, false), (checkPrintsCopy, false), ('voiceprints.npz', false)]) {
      expect(sent.contains(base64Encode(_file(folder, name).readAsBytesSync())), there, reason: name);
    }
    // The other device can answer, and has nothing to undo.
    final library = Directory(p.join(scratch.path, 'other'))..createSync();
    await syncMeetings(library.path, cloud);
    final there = scanLibrary(library.path).single;
    expect(there.voiceCheck!.questions, [_red]);
    expect(there.voiceCheck!.canUndo, isFalse);
    expect(answerVoiceQuestion(there.folder, there.voiceCheck!.questions.single, spk: 1), isNull);
  });

  test('a class of 21,000 words opens as fast with questions as without', () {
    final random = Random(5);
    final folder = _meeting([
      for (var i = 0; i < 1100; i++)
        (i.isEven ? 0 : 1 + random.nextInt(4), [for (var k = 0; k < (i.isEven ? 30 : 8); k++) 'word${random.nextInt(900)}'].join(' ')),
    ]);
    Duration fastest(void Function() what) {
      var best = const Duration(minutes: 1);
      for (var i = 0; i < 9; i++) {
        final clock = Stopwatch()..start();
        what();
        if (clock.elapsed < best) best = clock.elapsed;
      }
      return best;
    }

    var data = readTranscript(folder.path);
    final ranges = turnWords(data['words'] as List);
    expect((data['words'] as List).length, 20900);
    _checked(folder, moves: {for (var i = 1; i < 1100; i += 10) ranges[i].$1: 0}, questions: [
      for (var i = 0; i < 40; i += 2)
        VoiceQuestion(first: ranges[i].$1, last: ranges[i].$1 + 5, voice: 0, likely: const [1, 0, 2, 3, 4], atStake: 6),
    ]);
    expect(_check(folder).questions, hasLength(20));
    data = readTranscript(folder.path);
    // About a sixtieth on a desktop. The library reads all of transcript.json anyway, and nothing else for this.
    final whole = fastest(() => readMeeting(folder)), questions = fastest(() => VoiceCheck.of(data));
    printOnFailure('$whole to read the meeting, $questions of it for the questions');
    expect(questions * 5, lessThan(whole));
  });
}

extension on VoiceQuestion {
  VoiceQuestion at(int first, int last) =>
      VoiceQuestion(first: first, last: last, voice: voice, likely: likely, atStake: atStake, whole: whole);
}
