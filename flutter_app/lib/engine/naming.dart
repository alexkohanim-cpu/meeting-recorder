// Naming and tidying a saved meeting (engine.py's with_guesses, label, turns, turn_words,
// tidy_words, tidy_meeting, reassign, apply_intros, introduce, render, learn and suggest).
//
// transcript.json is kept as the decoded JSON map, so keys keep their order and numbers their type,
// and it is written back with Python's json.dumps(indent=1): both apps can edit the same meeting.
// Voice prints that have to be computed from the audio come from an [Embed] (the speaker step).
import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import 'intros.dart' as intros;
import 'library.dart' show workingOn;
import 'meeting_metadata.dart';
import 'pyjson.dart';
import 'tidy.dart';
import 'voices.dart' as voices;

/// Voice prints and spans of a meeting's words, computed from its audio (speakers.embed). The
/// prints need not be unit length; they are stored as voices.save_prints stores them.
typedef Embed = FutureOr<voices.Prints> Function(String folder, List words);

Map<String, dynamic> readTranscript(String folder) =>
    jsonDecode(File(p.join(folder, 'transcript.json')).readAsStringSync()) as Map<String, dynamic>;

/// engine's "write transcript.json.partial, then move it into place", with json.dumps(indent=1).
void writeTranscript(String folder, Map<String, dynamic> data) =>
    pyReplaceText(p.join(folder, 'transcript.json'), p.join(folder, 'transcript.json.partial'), pyDumps(data, indent: 1));

// ---------------------------------------------------------------- one lock per meeting

final _chains = <String, Future<void>>{};

/// portable.locked(folder / ".learn.lock"): one change to a meeting at a time. The file lock keeps
/// other Dart processes out; the chain keeps this process's own changes in turn.
Future<T> withMeetingLock<T>(String folder, FutureOr<T> Function() body) async {
  final key = p.canonicalize(folder);
  final before = _chains[key] ?? Future<void>.value();
  final done = Completer<void>();
  _chains[key] = done.future;
  try {
    await before;
  } catch (_) {}
  RandomAccessFile? f;
  try {
    f = File(p.join(folder, '.learn.lock')).openSync(mode: FileMode.append);
    await f.lock(FileLock.blockingExclusive);
    return await body();
  } finally {
    try {
      await f?.unlock();
      await f?.close();
    } catch (_) {}
    done.complete();
    if (identical(_chains[key], done.future)) _chains.remove(key);
  }
}

T _lockedSync<T>(String folder, T Function() body) {
  final f = File(p.join(folder, '.learn.lock')).openSync(mode: FileMode.append);
  try {
    f.lockSync(FileLock.blockingExclusive);
    return body();
  } finally {
    try {
      f.unlockSync();
    } catch (_) {}
    f.closeSync();
  }
}

// ---------------------------------------------------------------- turns

bool _endsSentence(String w) => w.endsWith('.') || w.endsWith('?') || w.endsWith('!');

/// engine.turns: a passage per speaker, split at long pauses and very long sentences.
List<Map<String, dynamic>> turnsOf(List words) {
  final out = <Map<String, dynamic>>[];
  for (final w in words.cast<Map>()) {
    final last = out.isEmpty ? null : out.last;
    final t = w['t'] as num;
    final longPause = last != null && t - (last['end'] as num) > 20;
    final tooLong = last != null && t - (last['start'] as num) > 90 && _endsSentence(last['text'] as String);
    if (last == null || last['spk'] != w['spk'] || longPause || tooLong) {
      out.add({'start': w['t'], 'end': w['end'], 'spk': w['spk'], 'text': w['w']});
    } else {
      last['text'] = '${last['text']} ${w['w']}';
      last['end'] = w['end'];
    }
  }
  return out;
}

/// engine.turn_words: [(first, last)] word indexes of each turn, in the order of turnsOf(words).
List<(int, int)> turnWords(List words) {
  final out = <(int, int)>[];
  var n = 0;
  for (final t in turnsOf(words)) {
    final count = pySplitSpace(t['text'] as String).length;
    out.add((n, n + count - 1));
    n += count;
  }
  return out;
}

/// speakers.segments_of: [start, end, speaker] stretches of one speaker.
List<List<Object?>> segmentsOfWords(List words) {
  final out = <List<Object?>>[];
  for (final w in words.cast<Map>()) {
    if (out.isNotEmpty && out.last[2] == w['spk'] && (w['t'] as num) - (out.last[1] as num) < 0.6) {
      out.last[1] = w['end'];
    } else {
      out.add([w['t'], w['end'], w['spk']]);
    }
  }
  return out;
}

/// engine.label: give each word the speaker whose segment overlaps it most, else the nearest one.
void label(List words, List segments) {
  for (final w in words.cast<Map>()) {
    if (segments.isEmpty) {
      w['spk'] = 0;
      continue;
    }
    var best = 0;
    var most = double.negativeInfinity;
    for (var k = 0; k < segments.length; k++) {
      final s = segments[k] as List;
      final hi = (s[1] as num) < (w['end'] as num) ? s[1] as num : w['end'] as num;
      final lo = (s[0] as num) > (w['t'] as num) ? s[0] as num : w['t'] as num;
      final overlap = (hi - lo).toDouble();
      if (overlap > most) {
        most = overlap;
        best = k;
      }
    }
    w['spk'] = (segments[best] as List)[2];
  }
}

// ---------------------------------------------------------------- names

/// Typed names win; the library fills in the rest. Returns names and the guessed scores.
(Map<String, dynamic>, Map<String, dynamic>) withGuesses(Map names, Map<int, (String, double)> guesses) {
  final out = Map<String, dynamic>.from(names);
  final guessed = <String, dynamic>{};
  for (final e in guesses.entries) {
    if (!out.containsKey('${e.key}')) {
      out['${e.key}'] = e.value.$1;
      guessed['${e.key}'] = e.value.$2;
    }
  }
  return (out, guessed);
}

Map<String, dynamic> _setDefault(Map<String, dynamic> data, String key) =>
    (data[key] ??= <String, dynamic>{}) as Map<String, dynamic>;

/// engine.apply_intros: suggest names for unnamed speakers who introduced themselves. Sets
/// data["introduced"] = {speaker: {"quote", "t"}} for those suggestions. Returns the names.
List<String> applyIntros(Map<String, dynamic> data, voices.Prints pr, {String? lib}) {
  final words = (data['words'] as List?) ?? [];
  final names = _setDefault(data, 'names');
  final guessed = _setDefault(data, 'guessed');
  final found = words.isNotEmpty ? voices.voicesIn(words, pr) : <int, voices.Voice>{};
  final taken = {for (final n in names.values) pyLower(pyStrip(n as String))};
  final introduced = <String, dynamic>{};
  final library = voices.people(lib).values;
  final staff = voices.staffNames(lib);
  final named = {for (final k in names.keys) int.parse(k)};
  for (final e in intros.suggest(words, pr, found, named, library, staff).entries) {
    final s = e.value;
    if (taken.contains(pyLower(pyStrip(s.name)))) continue; // someone else here already has that name
    names['${e.key}'] = s.name;
    guessed['${e.key}'] = s.score;
    introduced['${e.key}'] = {'quote': s.quote, 't': s.start};
    taken.add(pyLower(pyStrip(s.name)));
  }
  data['introduced'] = introduced;
  return [for (final s in introduced.keys) names[s] as String];
}

/// engine.introduce: applyIntros on a saved meeting, written back only when something changed.
List<String> introduce(String folder, {String? lib}) {
  final pr = voices.loadPrints(folder);
  if (pr == null) return [];
  final data = readTranscript(folder);
  final before = (Map<String, dynamic>.from((data['names'] as Map?) ?? {}), data['introduced']);
  final added = applyIntros(data, pr, lib: lib);
  if (!pyEquals(data['names'], before.$1) || !pyEquals(data['introduced'], before.$2)) {
    writeTranscript(folder, data);
    render(folder);
  }
  return added;
}

// ---------------------------------------------------------------- short bits

/// engine.tidy_words: give one- and two-word scraps back to the person talking on both sides.
/// Returns how many scraps moved.
int tidyWords(List words) {
  final moves = tidyMoves(words, turnsOf(words), turnWords(words));
  for (final (first, last, spk) in moves) {
    for (var i = first; i <= last; i++) {
      (words[i] as Map)['spk'] = spk;
    }
  }
  return moves.length;
}

const tidyBackup = 'transcript-before-tidy.json';

/// engine.tidy_meeting: tidy short bits in a meeting written before this was automatic. Keeps the
/// previous transcript as transcript-before-tidy.json (once), so [undoTidy] can put it back.
/// Returns how many scraps moved (0 when the meeting was tidied before).
int tidyMeeting(String folder) => _lockedSync(folder, () {
      final path = p.join(folder, 'transcript.json');
      final data = readTranscript(folder);
      final words = (data['words'] as List?) ?? [];
      if (words.isEmpty || data['tidied'] != null) return 0;
      final backup = File(p.join(folder, tidyBackup));
      if (!backup.existsSync()) {
        File(path).copySync(backup.path);
        backup.setLastModifiedSync(File(path).lastModifiedSync());
      }
      final moved = tidyWords(words);
      final left = {for (final w in words) ((w as Map)['spk'] as num).toInt()};
      for (final table in [_setDefault(data, 'names'), _setDefault(data, 'guessed')]) {
        table.removeWhere((s, _) => !left.contains(int.parse(s))); // a speaker made only of scraps is gone
      }
      data['turns'] = turnsOf(words);
      data['segments'] = segmentsOfWords(words);
      data['tidied'] = moved;
      writeTranscript(folder, data);
      render(folder);
      return moved;
    });

/// app.undo_tidy: put transcript-before-tidy.json back. False when there is no backup.
bool undoTidy(String folder) {
  final backup = File(p.join(folder, tidyBackup));
  if (!backup.existsSync()) return false;
  backup.renameSync(p.join(folder, 'transcript.json'));
  render(folder);
  return true;
}

/// engine.reassign: give words first..last (inclusive) to speaker spk, or to the person called
/// name (an existing speaker of that name in this meeting, else a new speaker). Returns the speaker.
int reassign(Map<String, dynamic> data, int first, int last, {int? spk, String? name}) {
  final words = data['words'] as List;
  final names = _setDefault(data, 'names');
  final guessed = _setDefault(data, 'guessed');
  if (name != null && name.isNotEmpty) {
    final want = pyLower(pyStrip(name));
    final same = [for (final e in names.entries) if (pyLower(pyStrip(e.value as String)) == want) e.key];
    if (same.isNotEmpty) {
      spk = int.parse(same[0]);
    } else {
      var most = ((words[0] as Map)['spk'] as num).toInt();
      for (final w in words) {
        most = (((w as Map)['spk'] as num).toInt() > most) ? (w['spk'] as num).toInt() : most;
      }
      spk = most + 1;
      names['$spk'] = pyStrip(name);
    }
  }
  for (var i = first; i <= last && i < words.length; i++) {
    (words[i] as Map)['spk'] = spk;
  }
  final left = {for (final w in words) ((w as Map)['spk'] as num?)?.toInt()};
  for (final table in [names, guessed, _setDefault(data, 'introduced')]) {
    table.removeWhere((s, _) => !left.contains(int.parse(s))); // a speaker with no words left is gone
  }
  data['turns'] = turnsOf(words);
  data['segments'] = segmentsOfWords(words);
  data['edited'] = true; // Redo speakers would replace these fixes
  return spk!;
}

/// The timed words the editor displayed. Comparing these under the meeting
/// lock protects a correction from a newer edit, merge, or synced revision.
typedef SpeakerSplitWord = ({String text, num start, num end, int speaker});

/// A negative speaker ID is a temporary label for a new, unnamed person.
typedef SpeakerSplitPart = ({int firstWord, int speaker});

SpeakerSplitWord? speakerSplitWord(Object? value) {
  if (value is! Map) return null;
  final text = value['w'], start = value['t'], end = value['end'], speaker = value['spk'];
  if (text is! String || start is! num || end is! num || speaker is! num ||
      !start.isFinite || !end.isFinite || !speaker.isFinite ||
      speaker < 0 || speaker != speaker.toInt()) {
    return null;
  }
  return (text: text, start: start, end: end, speaker: speaker.toInt());
}

Future<void> splitSpeakerPassage(
  String folder, {
  required int passage,
  required int firstWord,
  required List<SpeakerSplitWord> expected,
  required List<SpeakerSplitPart> parts,
}) => withMeetingLock(folder, () {
  // Sync uses this same lock immediately before replacing a meeting folder.
  withMeetingMetadataLock(folder, () {
    if (workingOn(folder) != null || readMeetingMetadata(folder)['finished'] == false) {
      throw const FormatException('Finish processing this meeting before splitting a passage.');
    }
    final data = readTranscript(folder);
    final words = data['words'] as List?, turns = data['turns'] as List?;
    if (words == null || turns == null || passage < 0 || passage >= turns.length ||
        firstWord < 0 || expected.length < 2 || firstWord + expected.length > words.length ||
        !Iterable<int>.generate(expected.length).every(
          (i) => speakerSplitWord(words[firstWord + i]) == expected[i],
        )) {
      throw const FormatException('The transcript changed. Reopen this passage and try again.');
    }
    final currentTurn = turns[passage] as Map;
    final offset = turns.take(passage).fold<int>(
      0, (total, turn) => total + pySplitSpace(turn['text'] as String).length,
    );
    if (offset != firstWord ||
        pySplitSpace(currentTurn['text'] as String).join(' ') !=
            expected.map((word) => word.text).join(' ')) {
      throw const FormatException('The transcript changed. Reopen this passage and try again.');
    }
    final active = {for (final word in words) (word['spk'] as num).toInt()};
    if (parts.length < 2 || parts.first.firstWord != 0 ||
        parts.last.firstWord >= expected.length ||
        parts.any((part) => part.speaker >= 0 && !active.contains(part.speaker))) {
      throw const FormatException('Choose a speaker for each part. Reopen the passage if a speaker changed.');
    }
    for (var i = 1; i < parts.length; i++) {
      if (parts[i].firstWord <= parts[i - 1].firstWord ||
          parts[i].speaker == parts[i - 1].speaker) {
        throw const FormatException('Choose different speakers on either side of each split.');
      }
    }
    var next = active.reduce((a, b) => a > b ? a : b) + 1;
    final newSpeakers = <int, int>{};
    for (var i = 0; i < parts.length; i++) {
      final part = parts[i];
      final nextWord = i + 1 == parts.length ? expected.length : parts[i + 1].firstWord;
      final speaker = part.speaker < 0 ? newSpeakers.putIfAbsent(part.speaker, () => next++) : part.speaker;
      for (var j = part.firstWord; j < nextWord; j++) {
        words[firstWord + j]['spk'] = speaker;
      }
    }

    final splitTurns = turnsOf(words.sublist(firstWord, firstWord + expected.length));
    turns.replaceRange(passage, passage + 1, splitTurns);
    final remaining = {for (final word in words) (word['spk'] as num).toInt().toString()};
    for (final key in ['names', 'guessed', 'introduced']) {
      (data[key] as Map?)?.removeWhere((speaker, _) => !remaining.contains(speaker));
    }
    data['segments'] = segmentsOfWords(words);
    data['edited'] = true;
    final original = File(p.join(folder, 'transcript.json'));
    final backup = File(p.join(folder, 'transcript-before-speaker-split.json'));
    if (!backup.existsSync()) original.copySync(backup.path);
    writeTranscript(folder, data);
    render(folder);
  });
});

// ---------------------------------------------------------------- transcript.md

/// engine.clock: 1:02:03 or 2:03.
String pyClock(num t) {
  final s = t.toInt(); // int() truncates toward zero
  final h = s ~/ 3600, rest = s.remainder(3600);
  final m = rest ~/ 60, sec = rest.remainder(60);
  String two(int v) => v.toString().padLeft(2, '0');
  return h != 0 ? '$h:${two(m)}:${two(sec)}' : '$m:${two(sec)}';
}

String _pyStr(Object? v) => v is double ? pyFloat(v) : '$v';

/// The text engine.render writes to transcript.md for this transcript.json.
String renderText(Map<String, dynamic> data, String folderName) {
  final names = (data['names'] as Map?) ?? {};
  final turns = data['turns'] as List;
  final order = <Object?>[];
  for (final t in turns) {
    final s = (t as Map)['spk'];
    if (!order.contains(s)) order.add(s);
  }
  final who = <Object?, String>{};
  for (var i = 0; i < order.length; i++) {
    final n = names[_pyStr(order[i])];
    who[order[i]] = n is String && n.isNotEmpty ? n : 'Speaker ${i + 1}';
  }
  final title = data['title'];
  final lines = <String>[
    '# ${title is String && title.isNotEmpty ? title : 'Meeting $folderName'}',
    '',
    'Length ${pyClock(data['seconds'] as num)}, ${order.length} speaker(s).',
    '',
  ];
  final how = layout(turns);
  for (var k = 0; k < turns.length; k++) {
    final t = turns[k] as Map;
    if (how[k] == 'aside') {
      lines[lines.length - 2] += ' [${who[t['spk']]}: ${t['text']}]';
    } else if (how[k] == 'continue') {
      lines[lines.length - 2] += ' ${t['text']}';
    } else {
      lines.addAll(['**${who[t['spk']]}** (${pyClock(t['start'] as num)})', t['text'] as String, '']);
    }
  }
  if (turns.isEmpty) lines.add('No speech was recognised. Play the audio file to check the microphone.');
  return lines.join('\n');
}

/// engine.render: write transcript.md from transcript.json. Returns its path.
String render(String folder) {
  final out = p.join(folder, 'transcript.md');
  pyWriteText(out, renderText(readTranscript(folder), p.basename(folder)));
  return out;
}

/// Change the spelling of existing words without invalidating timing or voice
/// prints. The expected words prevent overwriting a newer edit from another view.
Future<void> correctWords(String folder, int first, List<String> expected, String replacement) {
  final updated = pySplitSpace(replacement);
  if (expected.isEmpty || updated.length != expected.length) {
    throw const FormatException('Keep the same number of words to preserve the audio timing.');
  }
  return withMeetingLock(folder, () {
    final data = readTranscript(folder);
    final words = data['words'] as List;
    if (first < 0 || first + expected.length > words.length ||
        !Iterable<int>.generate(expected.length).every((i) => words[first + i]['w'] == expected[i])) {
      throw const FormatException('The transcript changed. Reopen this passage and try again.');
    }
    if (Iterable<int>.generate(expected.length).every((i) => updated[i] == expected[i])) return;
    final original = File(p.join(folder, 'transcript.json'));
    final backup = File(p.join(folder, 'transcript-before-corrections.json'));
    if (!backup.existsSync()) original.copySync(backup.path);
    for (var i = 0; i < updated.length; i++) {
      words[first + i]['w'] = updated[i];
    }
    data['turns'] = turnsOf(words);
    writeTranscript(folder, data);
    render(folder);
  });
}

// ---------------------------------------------------------------- library

Future<voices.Prints?> _printsFor(String folder, List words, Embed? embed) async {
  final have = voices.loadPrints(folder);
  if (have != null || embed == null) return have;
  voices.savePrints(folder, await embed(folder, words));
  return voices.loadPrints(folder);
}

/// engine.learn: teach the voice library the names typed or confirmed in this meeting. Meetings
/// from before the library get their prints from [embed]. Returns the names learned.
Future<List<String>> learnMeeting(String folder,
        {Embed? embed, String? lib, String? computer, DateTime? now}) =>
    withMeetingLock(folder, () async {
      var data = readTranscript(folder);
      if (voices.loadPrints(folder) == null && ((data['words'] as List?) ?? []).isNotEmpty && embed != null) {
        await _printsFor(folder, data['words'] as List, embed);
        data = readTranscript(folder); // names typed meanwhile
      }
      return voices.learn(folder, data, lib: lib, computer: computer, now: now);
    });

/// engine.suggest: name the unnamed voices the library knows, and those who introduced themselves,
/// as suggestions ("?"). Speakers and typed names stay. Returns the new suggestions (null when the
/// meeting has no words or no prints).
Future<List<String>?> suggestMeeting(String folder, {Embed? embed, String? lib}) =>
    withMeetingLock(folder, () async {
      var data = readTranscript(folder);
      if (((data['words'] as List?) ?? []).isEmpty) return null;
      final pr = await _printsFor(folder, data['words'] as List, embed);
      if (pr == null) return null;
      data = readTranscript(folder); // names typed meanwhile
      final oldNames = (data['names'] as Map?) ?? {};
      final oldGuessed = (data['guessed'] as Map?) ?? {};
      final typed = <String, dynamic>{
        for (final e in oldNames.entries)
          if (!oldGuessed.containsKey(e.key)) e.key as String: e.value
      };
      final found = voices.voicesIn(data['words'] as List, pr);
      final unnamed = {
        for (final e in found.entries)
          if (!typed.containsKey('${e.key}')) e.key: e.value
      };
      var (names, guessed) =
          withGuesses(typed, voices.recognize(unnamed, skipNames: typed.values.cast<String>(), lib: lib));
      final trial = Map<String, dynamic>.from(data)
        ..['names'] = Map<String, dynamic>.from(names)
        ..['guessed'] = Map<String, dynamic>.from(guessed);
      applyIntros(trial, pr, lib: lib); // then introductions name the unnamed ones left
      names = trial['names'] as Map<String, dynamic>;
      guessed = trial['guessed'] as Map<String, dynamic>;
      final added = [
        for (final s in guessed.keys)
          if (oldNames[s] != names[s]) names[s] as String
      ];
      if (!pyEquals(names, oldNames) ||
          !pyEquals(guessed, oldGuessed) ||
          !pyEquals(trial['introduced'], data.containsKey('introduced') ? data['introduced'] : {})) {
        data['names'] = names;
        data['guessed'] = guessed;
        data['introduced'] = trial['introduced'];
        writeTranscript(folder, data);
        render(folder);
      }
      return added;
    });

/// Meeting folders in the notes folder that have a transcript, in the order engine.py goes through
/// them for "--suggest all" and "--tidy all".
List<String> transcribedMeetings(String notes) {
  final dir = Directory(notes);
  if (!dir.existsSync()) return [];
  return [
    for (final d in dir.listSync().whereType<Directory>())
      if (File(p.join(d.path, 'transcript.json')).existsSync()) d.path
  ]..sort((a, b) => Platform.isWindows ? a.toLowerCase().compareTo(b.toLowerCase()) : a.compareTo(b));
}
