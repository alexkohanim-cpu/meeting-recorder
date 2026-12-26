// "Check who said what": what a second look at the voices of a meeting leaves in its files, the questions it has
// for somebody who was there, their answers, and Undo. How voices are compared is in again.dart. Flutter only.
//
// transcript.json gets two things the Python app and older versions of this one do not know, and leave alone:
//   "hand": true         on a word whose speaker a person chose or confirmed: no check and no tidying moves it
//   "voiceCheck": {...}  what the last check did, what it still wants to ask, the answers so far (voiceCheckJson)
// Beside it, for Undo, both files as they were before the check: [checkCopy] and [checkPrintsCopy]. Meeting sync
// does not send them (it has a list of the files it sends). They go with Undo, with the next check, and when the
// speakers are sorted out anew from the sound.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart' show sha256;
import 'package:path/path.dart' as p;

import 'again.dart';
import 'naming.dart';
import 'numerics.dart' show f32, pyRound;
import 'plain_error.dart';
import 'pyjson.dart';
import 'speakers.dart' show units;
import 'transcript.dart' show Word, spokenEnd;
import 'voices.dart' as voices;

const checkCopy = 'transcript-before-voice-check.json';
const checkPrintsCopy = 'voiceprints-before-voice-check.npz';

/// Something only a person can tell. Numbers of words are positions in transcript.json's "words", [last] included;
/// a voice is a word's "spk".
class VoiceQuestion {
  /// As the check asks it. The rest is found when it is read.
  const VoiceQuestion({required this.first, required this.last, required this.voice, required this.likely, required this.atStake, this.whole = false})
      : text = '', start = 0, end = 0, people = const [];
  const VoiceQuestion._(this.first, this.last, this.voice, this.likely, this.atStake, this.whole, this.text, this.start, this.end, this.people);

  /// The words to listen to. All of them are [voice]'s now.
  final int first, last;
  final int voice;

  /// false: who said these words? true: is everything [voice] said by [like]? These words are one of its passages.
  final bool whole;

  /// The voices that fit, best first. For [whole] the first is the one it sounds like, never [voice].
  final List<int> likely;

  /// About how many words an answer puts right.
  final double atStake;

  final String text; // the words
  final double start, end; // seconds to play: from a little before the words to a little after them

  /// Everybody in the room, likeliest first, [voice] among them. Two voices with one name are one person.
  final List<int> people;

  /// The likeliest one who is not [voice].
  int get like => people.firstWhere((s) => s != voice);

  Map<String, dynamic> toJson() => {
        'first': first, 'last': last, 'voice': voice, 'likely': likely, 'words': pyRound(atStake, 1), if (whole) 'whole': true, //
      };

  /// The same question, also after the meeting was read again.
  @override
  bool operator ==(Object other) =>
      other is VoiceQuestion && (other.first, other.last, other.voice, other.whole) == (first, last, voice, whole);
  @override
  int get hashCode => Object.hash(first, last, voice, whole);
}

/// The last check of a meeting, as the screen needs it ([Meeting.voiceCheck]).
class VoiceCheck {
  const VoiceCheck._(this.stretches, this.words, this.questions, this.answered, this.canUndo);

  /// How many short passages the check gave to someone else, and the words in them.
  final int stretches, words;

  /// What is still open, in the order to ask it.
  final List<VoiceQuestion> questions;

  /// Answers and skips since the check. [takeBackVoiceAnswer] takes back the last of them.
  final int answered;

  /// Whether [undoVoiceCheck] has something to put back.
  final bool canUndo;

  /// What a transcript says about its check; null when it was not checked, or was written or sorted out again since
  /// by an app that does not know about checks. A question somebody settled in another way is left out. Reads no
  /// file: readMeeting has the transcript at hand, and [copy] says whether [checkCopy] is there.
  static VoiceCheck? of(Map<String, dynamic> data, {bool copy = false}) {
    try {
      final check = data['voiceCheck'], words = data['words'];
      if (check is! Map || check['version'] != 1 || words is! List || !_sameVoices(check['voices'] as Map, words)) return null;
      final talk = <int, double>{};
      for (final t in (data['turns'] as List).cast<Map>()) {
        talk[_spk(t)] = (talk[_spk(t)] ?? 0) + (t['end'] as num) - (t['start'] as num);
      }
      final room = talk.keys.toList()..sort((a, b) => talk[b]!.compareTo(talk[a]!));
      final answers = _answers(check);
      return VoiceCheck._((check['stretches'] as num).toInt(), (check['words'] as num).toInt(), [
        for (final q in check['questions'] as List) ?_open(q as Map, data, words, room, answers),
      ], answers.length, copy && check['undo'] is Map);
    } catch (_) {
      return null; // half of it, or something newer: the transcript itself can still be read
    }
  }

  static VoiceQuestion? _open(Map q, Map<String, dynamic> data, List words, List<int> room, List<Map> answers) {
    final first = q['first'] as int, last = q['last'] as int, voice = q['voice'] as int, whole = q['whole'] == true;
    if (first < 0 || last < first || last >= words.length) return null;
    for (var i = first; i <= last; i++) {
      if (_spk(words[i]) != voice || _byHand(words[i])) return null; // somebody said who it is
    }
    var likely = (q['likely'] as List).cast<int>();
    for (final a in answers) {
      // "All of this voice is ..." since: it goes by the other number now.
      if (a['all'] == true) likely = [for (final s in likely) s == (a['question'] as Map)['voice'] ? a['to'] as int : s];
    }
    String person(int s) => _person(data, s);
    final other = whole ? likely.first : likely.where((s) => s != voice && room.contains(s)).firstOrNull;
    if (other == null || !room.contains(other) || person(other) == person(voice)) return null;
    if (whole && _sureName(data, voice)) return null; // it is somebody else, then
    final seen = <String>{};
    final heard = [for (var i = first; i <= last; i++) words[i] as Map];
    return VoiceQuestion._(
      first, last, voice, likely, (q['words'] as num).toDouble(), whole, //
      [for (final w in heard) w['w']].join(' '),
      math.max(0, (heard.first['t'] as num) - 1.0),
      math.min((data['seconds'] as num?)?.toDouble() ?? double.infinity,
          [for (final w in heard) spokenEnd(w['t'] as num, w['end'] as num, w['w'] as String)].reduce(math.max) + 0.5),
      [
        for (final s in [...likely.where(room.contains), ...room])
          if (seen.add(person(s))) person(s) == person(voice) ? voice : s,
      ],
    );
  }
}

// ---------------------------------------------------------------- small things about the saved transcript

int _spk(Object? of) => ((of as Map)['spk'] as num).toInt();
bool _byHand(Object? word) => (word as Map)['hand'] == true;
List<Map> _answers(Map check) => ((check['answers'] as List?) ?? const []).cast<Map>();
String _plain(Object? name) => pyLower(pyStrip('${name ?? ''}')); // as reassign compares names

/// The same for two voices with one name: they are one person.
String _person(Map data, int spk) {
  final name = _plain((data['names'] as Map?)?['$spk']);
  return name.isEmpty ? '$spk' : name;
}

/// All that is known about a voice: its name, how close a suggested one is, whether the app is certain, what they said.
const _tables = ['names', 'guessed', 'automaticNames', 'introduced'];
List _known(Map data, int spk) => [for (final t in _tables) (data[t] as Map?)?['$spk']];
void _setKnown(Map<String, dynamic> data, int spk, List known) {
  for (final (i, t) in _tables.indexed) {
    if (known[i] == null) {
      (data[t] as Map?)?.remove('$spk');
    } else {
      ((data[t] ??= <String, dynamic>{}) as Map)['$spk'] = known[i];
    }
  }
}

bool _sureName(Map data, int spk) {
  final [name, guess, certain, _] = _known(data, spk);
  return _plain(name).isNotEmpty && (guess == null || certain == name);
}

/// What follows from who said each word, as after [reassign].
void _derive(Map<String, dynamic> data) {
  final words = data['words'] as List, left = {for (final w in words) '${_spk(w)}'};
  for (final t in _tables) {
    (data[t] as Map?)?.removeWhere((s, _) => !left.contains(s));
  }
  if ((data['automaticNames'] as Map?)?.isEmpty ?? false) data.remove('automaticNames');
  data['turns'] = turnsOf(words);
  data['segments'] = segmentsOfWords(words);
}

/// For every voice a word in the middle of the longest it says at a time: where it is and when it was said. While
/// these fit, the numbers of words and voices mean what they meant at the check.
Map<String, dynamic> _marks(List words) {
  final longest = <int, (int, int)>{};
  for (var i = 1, from = 0; i <= words.length; i++) {
    if (i < words.length && _spk(words[i]) == _spk(words[from])) continue;
    if (i - from > (longest[_spk(words[from])]?.$2 ?? 0)) longest[_spk(words[from])] = (from, i - from);
    from = i;
  }
  return {for (final MapEntry(:key, value: (from, n)) in longest.entries) '$key': [from + n ~/ 2, (words[from + n ~/ 2] as Map)['t']]};
}

bool _sameVoices(Map marks, List words) => marks.entries.every((e) {
      final [at, t] = e.value as List;
      return (at as int) < words.length && (words[at] as Map)['t'] == t && (_spk(words[at]) == int.parse('${e.key}') || _byHand(words[at]));
    });

/// [reassign] as the app does it: the words are marked as put right by a person, and a name the app is certain of
/// stays with its voice. (Python knows neither, so reassign itself forgets every such name of the meeting.)
/// [name] goes to the voice that surely has it, else to a new one.
int giveWords(Map<String, dynamic> data, int first, int last, {int? spk, String? name}) {
  final certain = data['automaticNames'];
  final to = reassign(data, first, last, spk: spk ?? _voiceOf(data, name!));
  final words = data['words'] as List;
  for (var i = first; i <= last && i < words.length; i++) {
    (words[i] as Map)['hand'] = true;
  }
  if (certain is Map) {
    final names = data['names'] as Map, guessed = data['guessed'] as Map;
    final kept = {for (final e in certain.entries) if (names[e.key] == e.value && guessed.containsKey(e.key)) e.key as String: e.value};
    if (kept.isNotEmpty) data['automaticNames'] = kept;
  }
  return to;
}

/// Not a voice the app only thinks is [name] (engine.reassign takes that one too): should it be someone else, its next
/// name would replace the one given here.
int _voiceOf(Map<String, dynamic> data, String name) {
  String same(Object? name) => _plain(name).replaceAll('\u2019', "'"); // phones write O’Neil
  final names = (data['names'] ??= <String, dynamic>{}) as Map;
  for (final spk in names.keys) {
    if (_sureName(data, int.parse('$spk')) && same(names[spk]) == same(name)) return int.parse('$spk');
  }
  final spk = 1 + (data['words'] as List).map(_spk).reduce(math.max);
  names['$spk'] = pyStrip(name);
  return spk;
}

// ---------------------------------------------------------------- for the check itself

/// The stretches (word positions, as speakers.units has them) a person has settled: more than half of the words are
/// marked. {index of the stretch: the voice they gave it}
Map<int, int> settledByHand(List words, List<List<int>> stretches) {
  final out = <int, int>{};
  for (final (n, stretch) in stretches.indexed) {
    final count = <int, int>{};
    for (final i in stretch) {
      if (_byHand(words[i])) count[_spk(words[i])] = (count[_spk(words[i])] ?? 0) + 1;
    }
    if (count.values.fold(0, (a, b) => a + b) * 2 <= stretch.length) continue;
    out[n] = count.entries.reduce((a, b) => b.value > a.value ? b : a).key;
  }
  return out;
}

/// Once the speakers were sorted out anew: words somebody has put right go back to that person. [before]: whose each
/// word was, [typed]: the names typed then, [names]: where those are now. A person the new voices do not have gets
/// a voice again, with the name they had; so does a voice nobody named, when it is part of somebody with a name now.
void keepByHand(List words, List<int> before, Map typed, Map<String, dynamic> names) {
  final theirs = {for (final (i, w) in words.indexed) if (_byHand(w)) before[i]};
  if (theirs.isEmpty) return;
  var number = [for (final w in words) _spk(w)].reduce(math.max);
  final now = <int, int>{};
  for (final v in theirs) {
    final name = typed['$v'];
    final mine = [for (final (i, w) in words.indexed) if (before[i] == v) w], others = [for (final w in mine) if (!_byHand(w)) w];
    final found = name == null
        ? _mostOf([for (final w in others.isEmpty ? mine : others) _spk(w)])
        : names.keys.where((s) => _plain(names[s]) == _plain(name)).map(int.parse).firstOrNull;
    now[v] = found == null || name == null && names.containsKey('$found') ? ++number : found;
    if (name != null) names['${now[v]}'] = name;
  }
  for (final (i, w) in words.indexed) {
    if (_byHand(w)) (w as Map)['spk'] = now[before[i]];
  }
}

int _mostOf(List<int> voices) {
  final count = <int, int>{};
  for (final v in voices) {
    count[v] = (count[v] ?? 0) + 1;
  }
  return (count.keys.toList()..sort()).reduce((a, b) => count[b]! > count[a]! ? b : a);
}

/// The second look at a transcript (again.dart). [data]: its "words" with the speakers they have now, and "names" with
/// what else is known about them; [prints]: one for each of [stretches] (word positions, by default units()).
/// [people]: how many there are, when somebody has said so.
///
/// Returns the voice of every word from now on, in how many stretches one is new, and what to ask somebody who was
/// there. Changes no words. When two voices turn out to be one person, the name goes along in [data].
({List<int> speakers, int stretches, List<VoiceQuestion> questions}) lookAtVoices(Map<String, dynamic> data, List<Float64List> prints,
    {List<List<int>>? stretches, int people = 0}) {
  final words = (data['words'] as List).cast<Map<String, dynamic>>(), runs = stretches ?? units([for (final w in words) Word.fromJson(w)]);
  if (runs.length != prints.length) throw ArgumentError('A voice print for every stretch is needed.');
  final fixed = settledByHand(words, runs);
  final voice = [for (final (n, run) in runs.indexed) fixed[n] ?? _mostOf([for (final i in run) _spk(words[i])])];
  final all = _stretchesOf(words, runs, prints);

  // Two people with different names are never joined. Neither is a voice somebody has given a passage to: that is
  // somebody else than the person they took it from, and who it is can be asked.
  final names = {for (final w in words) if (_byHand(w)) _spk(w): '\u0000${_spk(w)}'}, typed = <int>{};
  for (final v in {for (final w in words) _spk(w)}) {
    if (!_sureName(data, v)) continue;
    names[v] = _person(data, v);
    if (_known(data, v)[1] == null) typed.add(v);
  }
  // Somebody who was given a few words in the middle of a stretch has no stretch, but does have a number.
  final taken = [for (final w in words) _spk(w), for (final v in ((data['names'] as Map?) ?? {}).keys) int.parse('$v')].fold(-1, math.max);
  SecondLook look({required bool regroup}) =>
      lookAgain(all, voice, names: names, typed: typed, fixed: fixed, held: {...names.keys}, taken: taken, regroup: regroup);
  var found = look(regroup: true);
  int off(List<int> voices) => ({...voices}.length - people).abs();
  if (people > 0 && off(found.voice) > off(voice)) found = look(regroup: false);

  final speakers = [for (final w in words) _spk(w)];
  var moved = 0;
  for (final (n, run) in runs.indexed) {
    final to = found.voice[n], stays = to == found.into(voice[n]);
    var any = false;
    for (final i in run) {
      final now = found.into(speakers[i]); // somebody else's word in the middle of a stretch
      final then = _byHand(words[i]) || stays && !found.gone.contains(now) ? now : to;
      any = any || then != speakers[i];
      speakers[i] = then;
    }
    if (any) moved++;
  }
  for (final (from, to) in found.joined) {
    if (!_sureName(data, to) && (_sureName(data, from) || _person(data, to) == '$to')) _setKnown(data, to, _known(data, from));
    _setKnown(data, from, const [null, null, null, null]);
  }
  return (speakers: speakers, stretches: moved, questions: _questions(data, speakers, runs, all, found));
}

Stretches _stretchesOf(List<Map<String, dynamic>> words, List<List<int>> runs, List<Float64List> prints) {
  final talk = Float64List(runs.length), pause = Float64List(runs.length), mid = Float64List(runs.length), mark = <String>[];
  double t(int i) => (words[i]['t'] as num).toDouble();
  for (final (n, run) in runs.indexed) {
    final last = words[run.last]['w'] as String;
    talk[n] = [for (final i in run) spokenEnd(t(i), words[i]['end'] as num, words[i]['w'] as String)].reduce(math.max) - t(run.first) + .3;
    mid[n] = (t(run.first) + t(run.last)) / 2;
    if (n + 1 < runs.length) pause[n] = math.max(0, t(runs[n + 1].first) - t(run.last) - .06 * last.length);
    mark.add(last.endsWith('?') ? '?' : last.endsWith('.') || last.endsWith('!') ? '.' : '');
  }
  return Stretches(prints: prints, talk: talk, mark: mark, pause: pause, mid: mid);
}

/// What only somebody who was there can tell: first whether all of a voice is somebody who is here, then who said the
/// passages the app is least sure of.
List<VoiceQuestion> _questions(Map<String, dynamic> data, List<int> speakers, List<List<int>> runs, Stretches all, SecondLook look) {
  final words = data['words'] as List, sounds = soundsOf(all, look.voice), room = sounds.keys.toList()..sort();
  if ({for (final v in room) _person(data, v)}.length < 2) return const [];
  // Only of one voice, and nobody has said whose they are.
  final open = [for (final (n, run) in runs.indexed) run.every((i) => speakers[i] == look.voice[n] && !_byHand(words[i]))];
  VoiceQuestion ask(int n, List<int> likely, double atStake, {bool whole = false}) =>
      VoiceQuestion(first: runs[n].first, last: runs[n].last, voice: look.voice[n], likely: likely, atStake: atStake, whole: whole);

  final voices = <VoiceQuestion>[];
  for (final v in room) {
    if (_sureName(data, v)) continue;
    final said = speakers.where((s) => s == v).length, mine = [for (final (n, s) in look.voice.indexed) if (s == v && open[n]) n];
    if (said < 3 || mine.isEmpty) continue;
    final others = [for (final o in room) if (_person(data, o) != _person(data, v)) o]
      ..sort((a, b) => alike(sounds[v]!, sounds[b]!).compareTo(alike(sounds[v]!, sounds[a]!)));
    // Part of somebody with a name that turned out to be somebody else: it was all theirs until now.
    final was = [for (final (from, to) in look.split) if (to == v) look.into(from)].where((o) => others.contains(o) && _sureName(data, o)).firstOrNull;
    if (was == null && alike(sounds[v]!, sounds[others.first]!) < joinAlike) continue;
    final like = was ?? others.first;
    if (_person(data, like) == '$like' && speakers.where((s) => s == like).length < said) continue; // asked the other way round
    double typical(int n) => math.min(all.talk[n], 5) * alike(all.prints[n], sounds[v]!);
    voices.add(ask(mine.reduce((a, b) => typical(b) > typical(a) ? b : a), [like, ...others.where((o) => o != like)], said.toDouble(), whole: true));
  }
  voices.sort((a, b) => a.atStake != b.atStake ? b.atStake.compareTo(a.atStake) : a.first - b.first);

  // Two voices with one name are one person: no doubt between those.
  final same = {for (final v in look.voices) v: look.voices.firstWhere((o) => _person(data, o) == _person(data, v))};
  final best = <int>[], sure = <double>[];
  for (final chance in look.chance) {
    final sum = <int, double>{};
    for (final (j, v) in look.voices.indexed) {
      sum[same[v]!] = (sum[same[v]!] ?? 0) + chance[j];
    }
    best.add(sum.keys.reduce((a, b) => sum[b]! > sum[a]! ? b : a));
    sure.add(sum[best.last]!);
  }
  final wrong = doubt(all, [for (final v in look.voice) same[v]!], best, sure);
  for (var n = 0; n < wrong.length; n++) {
    if (!open[n] || voices.any((q) => q.first == runs[n].first)) wrong[n] = 0;
  }
  return [
    ...voices,
    for (final n in worthAsking(wrong, [for (final run in runs) run.length]))
      ask(n, () {
        final chance = {for (final (j, v) in look.voices.indexed) v: look.chance[n][j]}, own = look.voice[n];
        return [for (final v in room) if (v == own || same[v] != same[own]) v]
          ..sort((a, b) => chance[a] != chance[b] ? chance[b]!.compareTo(chance[a]!) : a - b);
      }(), wrong[n] * runs[n].length),
  ];
}

/// The value of "voiceCheck" for a transcript with these [words], their speakers set: for saveReading, when the check
/// is part of a new transcription or of Redo speakers. There is no Undo then: nobody saw what was there before.
/// [moved]: words, [stretches]: how many stretches they were in. [questions] in the order to ask them.
Map<String, dynamic> voiceCheckJson(List words, {required int stretches, required int moved, required List<VoiceQuestion> questions}) => {
      'version': 1,
      'stretches': stretches,
      'words': moved,
      'voices': _marks(words),
      'questions': [for (final q in questions) q.toJson()],
      'answers': <Object>[],
    };

/// Save what a check of a finished transcript found: all of it or, when something goes wrong, nothing.
/// [data]: the transcript as readTranscript gives it now, with the speakers it has; names in it may be changed.
/// [speakers]: the voice of every word from now on. A marked word stays with its voice whatever they say, unless
/// nothing is left of that voice. [prints]: when they were made again. Returns how many words moved.
int saveVoiceCheck(String folder, Map<String, dynamic> data, List<int> speakers,
    {required int stretches, required List<VoiceQuestion> questions, voices.Prints? prints}) {
  final words = data['words'] as List, earlier = data['voiceCheck'];
  if (speakers.length != words.length) throw ArgumentError('A speaker for every word is needed.');
  final left = {...speakers};
  var moved = 0;
  for (final (i, w) in words.indexed) {
    if (_spk(w) == speakers[i] || _byHand(w) && left.contains(_spk(w))) continue;
    (w as Map)['spk'] = speakers[i];
    moved++;
  }
  _derive(data);
  data['tidied'] ??= 0; // tidying gives short answers back to whoever talks around them
  final check = data['voiceCheck'] = voiceCheckJson(words, stretches: stretches, moved: moved, questions: questions);
  final transcript = File(p.join(folder, 'transcript.json')), copy = File(p.join(folder, checkCopy));
  final now = File(p.join(folder, voices.printsFile)), printsCopy = File(p.join(folder, checkPrintsCopy));
  void keep(File file, File as) {
    file.copySync(as.path);
    as.setLastModifiedSync(file.lastModifiedSync());
  }

  var whole = false; // the copies: a full disk can cut one short
  try {
    if (moved > 0) {
      forgetCheckCopies(folder);
      keep(transcript, copy);
      if (prints != null && now.existsSync()) keep(now, printsCopy);
      whole = true;
      check['undo'] = {
        'copy': _sum(copy.readAsBytesSync()),
        'state': _state(data),
        'voices': {for (final s in (check['voices'] as Map).keys) s: _known(data, int.parse('$s'))},
      };
    } else if (earlier is Map && earlier['undo'] != null) {
      check['undo'] = earlier['undo']; // nothing new to take back
    }
    if (prints != null) voices.savePrints(folder, prints);
    writeTranscript(folder, data);
  } catch (_) {
    if (whole && printsCopy.existsSync()) printsCopy.renameSync(now.path);
    if (moved > 0) forgetCheckCopies(folder);
    rethrow;
  }
  render(folder);
  return moved;
}

/// Look again at who said what in the finished transcript of [folder] and save what comes out ([saveVoiceCheck]).
/// Returns what moved; 0 and 0 when everything stays, which is saved as well (there may be questions).
///
/// [embed] makes the voice prints from the recording and tells its own progress; [report] is for the rest, and stops
/// the check when it throws. The saved prints are used when there is no recording any more. Voices keep their numbers,
/// so typed names stay where they are, and the library learns them again from the words they have now.
/// Throws a [PlainError] when there is something the person can do about it; nothing has changed then.
Future<({int stretches, int words})> checkVoices(String folder,
    {required Embed embed, void Function(String stage, double fraction)? report}) async {
  final heard = (readTranscript(folder)['words'] as List?) ?? const [];
  if (heard.isEmpty) return (stretches: 0, words: 0);
  final sound = ['audio.flac', 'audio.wav', 'mic.pcm', 'computer.pcm'].any((name) => File(p.join(folder, name)).existsSync());
  // This takes a minute or more. Not under the lock: nobody has to wait with a correction until it is done.
  final made = sound ? await embed(folder, heard) : null;
  final moved = await withMeetingLock(folder, () {
    final data = readTranscript(folder); // somebody may have typed a name meanwhile
    final prints = made ?? voices.loadPrints(folder), stretches = prints == null ? null : _stretchesWith(prints, data['words'] as List);
    if (stretches == null) {
      throw PlainError(sound
          ? 'The transcript was changed while it was checked, so nobody was moved. Try again.'
          : 'This meeting has no recording, so who said what cannot be checked. If another device recorded it, share the recording from there.');
    }
    final look = lookAtVoices(data, _rows(prints!), stretches: stretches);
    report?.call('Checking who said what', .98); // the last moment to stop: from here on it is saved
    final words = saveVoiceCheck(folder, data, look.speakers, stretches: look.stretches, questions: look.questions, prints: made);
    return (stretches: look.stretches, words: words);
  });
  try {
    await learnMeeting(folder);
  } catch (_) {} // the check is done and saved; the library learns from this meeting again with the next name
  return moved;
}

/// The words of each print: from where it begins to where the next one does. Not units(), which cuts in other places
/// once a word at the end of a sentence was corrected. null when the prints are not those of these words.
List<List<int>>? _stretchesWith(voices.Prints prints, List words) {
  final out = <List<int>>[];
  for (final (i, w) in words.indexed) {
    if (out.length < prints.length && prints.start(out.length) == f32((w['t'] as num) - .1)) out.add([]);
    if (out.isEmpty) return null;
    out.last.add(i);
  }
  return out.length == prints.length ? out : null;
}

List<Float64List> _rows(voices.Prints of) =>
    of.exact ?? [for (var i = 0; i < of.length; i++) Float64List.fromList(Float32List.sublistView(of.prints, i * of.dim, (i + 1) * of.dim))];

// ---------------------------------------------------------------- answers

const _settled = 'These words were changed in the meantime, so your answer was not saved.';
const _changedSince = 'The speakers were changed again since, so this was not undone.'; // as undoable says it

/// The answer to [question]: a voice in the room ([spk]; its own to say it is right) or a [name] ("Someone else").
/// The words go there as with "Someone else said this", are marked as put right by a person, and the question is gone.
/// [all], for a question about a whole voice: everything it said, not only these words. A [name] nobody here has is
/// then the voice's own name. Returns null when saved, else what to tell the person; nothing has changed then.
String? answerVoiceQuestion(String folder, VoiceQuestion question, {int? spk, String? name, bool all = false}) =>
    _edit(folder, 'Your answer was not saved.', (data, check) {
      final answer = _take(data, check, question);
      if (answer == null) return _settled;
      final words = data['words'] as List, voice = question.voice, before = _known(data, voice), typed = pyStrip(name ?? '');
      if (typed.isNotEmpty && all) {
        // Not a voice the app only thinks is that person: the typed name would be lost in a guess.
        spk = [
          for (final e in ((data['names'] as Map?) ?? {}).entries)
            if (_plain(e.value) == _plain(typed) && _sureName(data, int.parse(e.key as String))) int.parse(e.key as String)
        ].where((s) => s != voice).firstOrNull;
        if (spk == null) {
          _setKnown(data, voice, [typed, null, null, null]); // as renameSpeaker does
          answer.addAll({'name': typed, 'was': before});
          return null;
        }
      }
      if (spk == null && typed.isEmpty) throw ArgumentError('Who is it?');
      if (spk != null && !words.any((w) => _spk(w) == spk)) return _settled; // left the room since
      if (all && spk == voice) return null; // somebody of their own: nothing to move, and not to be asked again
      final given = <List<Object>>[]; // [first, last, whose they were, whether a person had said so]
      for (var i = all ? 0 : question.first; i < (all ? words.length : question.last + 1); i++) {
        if (_spk(words[i]) != voice) continue;
        final hand = _byHand(words[i]);
        if (given.isNotEmpty && given.last[1] == i - 1 && given.last[3] == hand) {
          given.last[1] = i;
        } else {
          given.add([i, i, voice, hand]);
        }
        if (!all) continue; // giveWords does these
        (words[i] as Map)['spk'] = spk;
        (words[i] as Map)['hand'] = true;
      }
      final to = giveWords(data, question.first, question.last, spk: spk, name: spk == null ? typed : null);
      final gone = !words.any((w) => _spk(w) == voice);
      answer.addAll({'to': to, 'words': given, if (all) 'all': true, if (gone) 'gone': true, if (gone) 'was': before});
      return null;
    });

/// Leave [question] unanswered and do not ask it again. Changes no words. Returns as [answerVoiceQuestion] does.
String? skipVoiceQuestion(String folder, VoiceQuestion question) =>
    _edit(folder, 'This was not saved.', (data, check) => _take(data, check, question) == null ? _settled : null);

/// Take back the last answer or skip: the words, names and marks as they were before it, and its question is the
/// first one again. Can be used until there is none left. Returns null when done, else what to tell the person.
String? takeBackVoiceAnswer(String folder) => _edit(folder, 'This was not undone.', (data, check) {
      final answer = _answers(check).lastOrNull;
      if (answer == null) return 'There is no answer to take back.';
      final words = data['words'] as List, question = answer['question'] as Map, voice = question['voice'] as int;
      final given = [for (final run in (answer['words'] as List?) ?? const []) run as List];
      for (final [first, last, _, _] in given) {
        for (var i = first as int; i <= (last as int); i++) {
          if (_spk(words[i]) != answer['to'] || !_byHand(words[i])) return _changedSince;
        }
      }
      if (answer['gone'] == true && words.any((w) => _spk(w) == voice)) return _changedSince; // somebody new has its number
      if (answer['name'] case final name? when !pyEquals(_known(data, voice), [name, null, null, null])) return _changedSince;
      for (final [first, last, spk, hand] in given) {
        for (var i = first as int; i <= (last as int); i++) {
          final word = words[i] as Map;
          word['spk'] = spk;
          if (hand != true) word.remove('hand');
        }
      }
      if (answer['was'] case final List was) _setKnown(data, voice, was);
      _derive(data);
      (check['answers'] as List).removeLast();
      (check['questions'] as List).insert(0, question);
      return null;
    });

/// Move [question] from what is open to the answers. Null when it is not open any more.
Map<String, dynamic>? _take(Map<String, dynamic> data, Map check, VoiceQuestion question) {
  if (!(VoiceCheck.of(data)?.questions.contains(question) ?? false)) return null;
  final open = check['questions'] as List;
  final at = open.indexWhere((q) => (q['first'], q['last'], q['voice'], q['whole'] == true) == (question.first, question.last, question.voice, question.whole));
  final answer = <String, dynamic>{'question': open.removeAt(at)};
  ((check['answers'] ??= <Object>[]) as List).add(answer);
  return answer;
}

/// Changes the transcript in one go, so an answer is there with everything that belongs to it or not at all.
String? _edit(String folder, String failed, String? Function(Map<String, dynamic> data, Map check) change) {
  try {
    final data = readTranscript(folder), check = data['voiceCheck'];
    if (check is! Map) return _settled;
    if (change(data, check) case final problem?) return problem;
    writeTranscript(folder, data);
    render(folder);
    return null;
  } catch (e) {
    return plainError(failed, e);
  }
}

// ---------------------------------------------------------------- Undo

/// Take the whole check back. When nothing was changed since, both files are again what they were, byte for byte.
/// Otherwise only the speakers go back: words somebody gave to a person since stay with them (answers too), and so do
/// corrected words, a title and names given since (one given to a voice the check had made goes with that voice).
/// A summary is never touched. Prints made by the check stay when there were none before: they would come out the
/// same again. Returns null when done, else what to tell the person; nothing has changed then.
Future<String?> undoVoiceCheck(String folder) async {
  try {
    return await withMeetingLock(folder, () {
      final data = readTranscript(folder), check = data['voiceCheck'];
      if (check is! Map || VoiceCheck.of(data) == null) return _changedSince;
      final undo = check['undo'], copy = File(p.join(folder, checkCopy));
      final bytes = undo is Map && copy.existsSync() ? copy.readAsBytesSync() : null;
      if (bytes == null || _sum(bytes) != (undo as Map)['copy']) {
        return 'The transcript from before the check is not on this device, so this was not undone.';
      }
      final untouched = _state(data) == undo['state'];
      if (!untouched) _speakersBack(data, jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>, undo['voices'] as Map);
      // The prints first: if the app is closed in between, Undo is still offered and does the rest.
      final prints = File(p.join(folder, checkPrintsCopy));
      if (prints.existsSync()) prints.renameSync(p.join(folder, voices.printsFile));
      untouched ? copy.renameSync(p.join(folder, 'transcript.json')) : writeTranscript(folder, data);
      forgetCheckCopies(folder);
      render(folder);
      return null;
    });
  } catch (e) {
    return plainError('This was not undone.', e);
  }
}

/// Undo in a transcript that was changed since the check. [was]: before it. [left]: the voices it left, with what was
/// known about them.
void _speakersBack(Map<String, dynamic> data, Map<String, dynamic> was, Map left) {
  final words = data['words'] as List, old = was['words'] as List;
  bool stays(int i) => _byHand(words[i]) && !(_byHand(old[i]) && !left.containsKey('${_spk(old[i])}')); // else it went with its voice
  final before = {for (final w in old) _spk(w)}, here = {for (final w in words) _spk(w)};
  final now = {for (var i = 0; i < words.length; i++) if (stays(i)) _spk(words[i])};
  var most = [...before, ...now, for (final s in left.keys) int.parse('$s')].reduce(math.max);
  // Somebody added since can have the number of a voice that comes back.
  final number = {for (final s in now) if (before.contains(s) && !left.containsKey('$s')) s: ++most};
  final known = {
    // A voice nobody named, renamed or confirmed since is known as it was before the check.
    // One without any words left has no name for that reason only.
    for (final s in before) s: here.contains(s) && left.containsKey('$s') && !pyEquals(_known(data, s), left['$s']) ? _known(data, s) : _known(was, s),
    for (final s in now) if (number[s] ?? s case final n when !before.contains(n)) n: _known(data, s),
  };
  for (final (i, w) in words.indexed) {
    (w as Map)['spk'] = stays(i) ? number[_spk(w)] ?? _spk(w) : _spk(old[i]);
  }
  for (final t in _tables) {
    (data[t] as Map?)?.clear();
  }
  known.forEach((s, about) => _setKnown(data, s, about));
  _derive(data);
  if (!was.containsKey('tidied')) data.remove('tidied');
  data.remove('voiceCheck');
  if (was['voiceCheck'] case final Map earlier) data['voiceCheck'] = {...earlier}..remove('undo');
}

/// Remove what is kept for Undo. A copy that cannot be removed does no harm, so nothing fails because of it.
void forgetCheckCopies(String folder) {
  for (final name in [checkCopy, checkPrintsCopy]) {
    try {
      File(p.join(folder, name)).deleteSync();
    } on FileSystemException catch (_) {} // mostly: there is none
  }
}

String _sum(List<int> bytes) => '${sha256.convert(bytes)}';

/// Tells whether a transcript is still as the check left it, however the file is written. Without what follows from
/// the words, and without the check itself: a skipped question changes nothing.
String _state(Map<String, dynamic> data) {
  Object? sorted(Object? v) => switch (v) {
        Map() => {for (final k in v.keys.toList()..sort()) k: sorted(v[k])},
        List() => [for (final x in v) sorted(x)],
        _ => v,
      };
  const without = {'voiceCheck', 'turns', 'segments', 'edited'};
  return _sum(utf8.encode(pyDumps(sorted({
    for (final e in data.entries)
      if (!without.contains(e.key) && e.value != null && !(e.value is Map && (e.value as Map).isEmpty)) e.key: e.value,
  }))));
}
