// Names from introductions (intros.py): "Hi, I'm Sam, I'm with ..." suggests who a speaker is.
// The stretch of speech where someone introduces themselves is used as a sample of their voice and
// compared with every speaker's voice; the same rules, thresholds and arithmetic as intros.py.
import 'dart:typed_data';

import 'numerics.dart';
import 'pyjson.dart';
import 'voices.dart';

const introMatch = 0.50;
const introMargin = 0.10;
const introLeastSpeech = 15.0; // seconds; a speaker needs this much speech to be named
const anchorMax = 6.0; // seconds of speech after "I'm ..." used as the voice sample

// Python's \s (str patterns): every character str.isspace() accepts.
const _s = r'[\t\n\x0b\x0c\r\x1c-\x20\x85\xa0  -     　]';
const _name = r"([A-Z][a-z]+(?:[-'][A-Z][a-z]+)?)";
// intros.PATTERN without its leading \b, which is checked the way Python's re does (Unicode words)
final _pattern = RegExp("(?:I'm|I am|[Mm]y name is|[Nn]ame's|[Mm]y name's)$_s+$_name(?:$_s+$_name)?");
final _wordChar = RegExp(r'[\p{L}\p{N}_]', unicode: true);

// Words that follow "I'm" with a capital letter without being a name
const notNames = {
  'Going', 'Not', 'Just', 'So', 'Sure', 'Fine', 'Glad', 'Happy', 'Excited', 'Back', 'Done', 'Ready', 'Sorry', //
  'Good', 'Here', 'Okay', 'Gonna', 'Like', 'The', 'A', 'An', 'In', 'On', 'At', 'With', 'From', 'Still', 'Also', //
  'Really', 'Very', 'Thinking', 'Trying', 'Looking', 'Working', 'Saying', 'Talking', 'Doing', 'Getting', 'Kind', //
  'Pretty', 'Actually', 'Literally', 'Basically', 'Totally', 'Always', 'Never', 'Only', 'All', 'Over', 'Out', //
  'Up', 'Down', 'Gone', 'Old', 'New', 'Curious', 'Interested', 'Confused', 'Worried', 'Assuming', 'Guessing', //
  'Monday', 'Tuesday', 'Wednesday', 'Thursday', 'Friday', 'Saturday', 'Sunday', 'Yes', 'No', 'Yeah', 'Well', //
  'Oh', 'Um', 'Uh', 'Hi', 'Hello', 'Hey', 'And', 'But', 'Or', 'If', 'It', 'That', 'This', 'There', 'What', //
  'Part', 'One', 'Two', 'Three', 'Responsible', 'Retired', 'Teaching', 'Leaving', 'Coming', 'Moving', 'Mr', //
  'Mrs', 'Ms', 'Dr', 'Director', 'Principal', 'Teacher', 'Instructor', 'Assistant', 'Manager', 'Ok', 'Right',
};
final notSurnames = {...notNames, 'I', 'And', 'From', 'With', 'Here', 'The'};
// "say like, I'm Joe Schmo": an example, not an introduction (looked for in the same sentence only)
const quoting = {'say', 'says', 'saying', 'like', 'example', 'imagine', 'pretend', 'goes'};

bool _endsSentence(String w) => w.endsWith('.') || w.endsWith('?') || w.endsWith('!');

class Intro {
  Intro(this.name, this.first, this.start, this.end, this.index, this.quote);
  final String name, first, quote;
  final num start, end;
  final int index;
  Map<String, dynamic> toJson() =>
      {'name': name, 'first': first, 'start': start, 'end': end, 'index': index, 'quote': quote};
}

bool _boundaryBefore(String text, int pos) {
  if (pos == 0) return true;
  var c = text.codeUnitAt(pos - 1);
  if (c >= 0xdc00 && c <= 0xdfff && pos >= 2) {
    final h = text.codeUnitAt(pos - 2);
    if (h >= 0xd800 && h <= 0xdbff) c = 0x10000 + ((h - 0xd800) << 10) + (c - 0xdc00);
  }
  return !_wordChar.hasMatch(String.fromCharCode(c));
}

/// intros.find: each "I'm Name" in the words.
List<Intro> find(List words) {
  final starts = <int>[];
  final parts = <String>[];
  var pos = 0;
  for (final w in words) {
    final s = (w as Map)['w'] as String;
    starts.add(pos);
    parts.add(s);
    pos += s.length + 1;
  }
  final text = parts.join(' ');
  final out = <Intro>[];
  var at = 0;
  while (at < text.length) {
    final c = text.codeUnitAt(at);
    final m = (c == 0x49 || c == 0x4d || c == 0x6d || c == 0x4e || c == 0x6e) && _boundaryBefore(text, at)
        ? _pattern.matchAsPrefix(text, at)
        : null;
    if (m == null) {
      at++;
      continue;
    }
    at = m.end;
    final first = m.group(1)!;
    var last = m.group(2);
    if (notNames.contains(first)) continue;
    if (notSurnames.contains(last)) last = null;
    // bisect_right(starts, m.start) - 1
    var lo = 0, hi = starts.length;
    while (lo < hi) {
      final mid = (lo + hi) >> 1;
      if (m.start < starts[mid]) {
        hi = mid;
      } else {
        lo = mid + 1;
      }
    }
    final i = lo - 1;
    final before = <String>[];
    for (var k = i - 1; k >= (i - 4 < 0 ? 0 : i - 4); k--) {
      final w = (words[k] as Map)['w'] as String;
      if (_endsSentence(w)) break;
      before.add(pyStrip(pyLower(w), ',;:'));
    }
    if (before.any(quoting.contains)) continue;
    var j = i;
    num t(int k) => (words[k] as Map)['t'] as num;
    while (j + 1 < words.length &&
        t(j + 1) - t(i) < anchorMax &&
        (j < i + 2 || !_endsSentence((words[j] as Map)['w'] as String))) {
      j++;
    }
    final quoteEnd = words.length < j + 1 ? words.length : j + 1;
    out.add(Intro(first + (last != null ? ' $last' : ''), first, t(i), (words[j] as Map)['end'] as num, i,
        [for (var k = i; k < quoteEnd; k++) (words[k] as Map)['w'] as String].join(' ')));
  }
  return out;
}

/// A suggestion from an introduction.
class IntroSuggestion {
  IntroSuggestion(this.name, this.score, this.quote, this.start);
  final String name, quote;
  final double score, start;
}

/// intros.suggest: {speaker: suggestion} for unnamed speakers that introduced themselves.
/// voicesFound: voices.voicesIn(...); named: speakers that already have a name; libraryPeople:
/// voices.people().values, for full names of misheard first names; staff: voices.staffNames().
Map<int, IntroSuggestion> suggest(List words, Prints? pr, Map<int, Voice> voicesFound, Set<int> named,
    [Iterable<Person> libraryPeople = const [], List<String> staff = const []]) {
  if (pr == null || pr.length == 0) return {};
  final libraryList = libraryPeople.toList();
  final votes = <int, List<IntroSuggestion>>{};
  final n = pr.length, dim = pr.dim;
  final unitVoices = {
    for (final e in voicesFound.entries)
      if (e.value.seconds >= introLeastSpeech) e.key: unitDot32(e.value.center)
  };
  for (final intro in find(words)) {
    final end = f32(intro.end.toDouble()), start = f32(intro.start.toDouble());
    final overlap = Float32List(n);
    for (var k = 0; k < n; k++) {
      final a = pr.end(k) < end ? pr.end(k) : end;
      final b = pr.start(k) > start ? pr.start(k) : start;
      final o = f32(a - b);
      overlap[k] = o < 0 ? 0 : o;
    }
    if (sum32(overlap) < 0.5) continue;
    final acc = Float32List(dim);
    for (var k = 0; k < n; k++) {
      if (overlap[k] == 0) continue; // adds nothing
      for (var j = 0; j < dim; j++) {
        acc[j] = f32(acc[j] + f32(pr.prints[k * dim + j] * overlap[k]));
      }
    }
    final sample = unitDot32(acc);
    final scored = [for (final e in unitVoices.entries) (sdot(sample, 0, e.value, 0, dim), e.key)]
      ..sort((a, b) {
        final c = b.$1.compareTo(a.$1);
        return c != 0 ? c : b.$2.compareTo(a.$2);
      });
    if (scored.isEmpty) continue;
    final (best, spk) = scored[0];
    final runnerUp = scored.length > 1 ? scored[1].$1 : -1.0;
    if (best < introMatch || best - runnerUp < introMargin) continue;
    (votes[spk] ??= []).add(IntroSuggestion(fullName(intro, sample, libraryList, staff), pyRound(best, 3),
        intro.quote, pyRound(intro.start.toDouble(), 2)));
  }
  final out = <int, IntroSuggestion>{};
  for (final e in votes.entries) {
    final firsts = {for (final v in e.value) pyLower(pySplit(v.name)[0])};
    if (named.contains(e.key) || firsts.length > 1) continue; // named already, or several people here
    var best = e.value[0];
    for (final v in e.value.skip(1)) {
      final lv = v.name.runes.length, lb = best.name.runes.length;
      if (lv > lb || (lv == lb && v.score > best.score)) best = v;
    }
    out[e.key] = best; // the fullest form of the name
  }
  return out;
}

/// A sound-alike key; a leading vowel counts as any vowel, so Irvie and Ervey share A610.
String soundex(String word) {
  final w = pyLower(word).replaceAll(RegExp(r'[^a-z]'), '');
  if (w.isEmpty) return '';
  const codes = {
    'b': '1', 'f': '1', 'p': '1', 'v': '1', //
    'c': '2', 'g': '2', 'j': '2', 'k': '2', 'q': '2', 's': '2', 'x': '2', 'z': '2', //
    'd': '3', 't': '3', 'l': '4', 'm': '5', 'n': '5', 'r': '6',
  };
  final out = StringBuffer('aeiouy'.contains(w[0]) ? 'A' : w[0].toUpperCase());
  var last = codes[w[0]] ?? '';
  for (final ch in w.substring(1).split('')) {
    final code = codes[ch] ?? '';
    if (code.isNotEmpty && code != last) out.write(code);
    if (ch != 'h' && ch != 'w') last = code;
  }
  return '${out}000'.substring(0, 4);
}

/// difflib.SequenceMatcher(None, a, b).ratio(), on Unicode code points.
double sequenceRatio(String a0, String b0) {
  final a = a0.runes.toList(), b = b0.runes.toList();
  final la = a.length, lb = b.length;
  if (la + lb == 0) return 1.0;
  // b2j with autojunk: characters in more than 1% of a b of 200+ are dropped ("popular")
  final b2j = <int, List<int>>{};
  for (var j = 0; j < lb; j++) {
    (b2j[b[j]] ??= []).add(j);
  }
  if (lb >= 200) {
    final ntest = lb ~/ 100 + 1;
    b2j.removeWhere((_, v) => v.length > ntest);
  }
  (int, int, int) longest(int alo, int ahi, int blo, int bhi) {
    var besti = alo, bestj = blo, bestsize = 0;
    var j2len = <int, int>{};
    for (var i = alo; i < ahi; i++) {
      final newj2len = <int, int>{};
      for (final j in b2j[a[i]] ?? const <int>[]) {
        if (j < blo) continue;
        if (j >= bhi) break;
        final k = newj2len[j] = (j2len[j - 1] ?? 0) + 1;
        if (k > bestsize) {
          besti = i - k + 1;
          bestj = j - k + 1;
          bestsize = k;
        }
      }
      j2len = newj2len;
    }
    // popular characters were left out above; extend the match over equal ones on both sides
    while (besti > alo && bestj > blo && a[besti - 1] == b[bestj - 1]) {
      besti--;
      bestj--;
      bestsize++;
    }
    while (besti + bestsize < ahi && bestj + bestsize < bhi && a[besti + bestsize] == b[bestj + bestsize]) {
      bestsize++;
    }
    return (besti, bestj, bestsize);
  }

  var matches = 0;
  final queue = [(0, la, 0, lb)];
  while (queue.isNotEmpty) {
    final (alo, ahi, blo, bhi) = queue.removeLast();
    final (i, j, k) = longest(alo, ahi, blo, bhi);
    if (k > 0) {
      matches += k;
      if (alo < i && blo < j) queue.add((alo, i, blo, j));
      if (i + k < ahi && j + k < bhi) queue.add((i + k, ahi, j + k, bhi));
    }
  }
  return 2.0 * matches / (la + lb);
}

bool _alike(String said, String known) {
  final s = pyLower(said), k = pyLower(known);
  return s == k ||
      (soundex(s) == soundex(k) && sequenceRatio(s, k) >= 0.5 && (s.runes.length - k.runes.length).abs() <= 2);
}

/// intros._voice_score: float64 voice score of a sample against a person.
double voiceScore(Float32List sample, Person person) {
  final s = [for (final x in sample) x];
  final sims = [
    for (final smp in person.samples) ddotHaswell(s, unitDot64([for (final x in smp['center'] as List) (x as num).toDouble()]))
  ]..sort((a, b) => b.compareTo(a));
  return sims.length == 1 ? sims[0] : (sims[0] + sims[1]) / 2;
}

/// The one colleague whose name fits what was heard, or null.
String? staffSpelling(Intro intro, List<String> staff) {
  final said = pySplit(intro.name);
  List<String> fits;
  if (said.length >= 2) {
    fits = [
      for (final n in staff)
        if (pyLower(pySplit(n).last) == pyLower(said.last) && _alike(said[0], pySplit(n)[0])) n
    ];
  } else {
    fits = [for (final n in staff) if (pyLower(pySplit(n)[0]) == pyLower(said[0])) n];
    if (fits.isEmpty) fits = [for (final n in staff) if (_alike(said[0], pySplit(n)[0])) n];
  }
  return fits.length == 1 ? fits[0] : null;
}

/// The name to suggest: the library's when the first name sounds alike and the voice agrees; else
/// the staff list's spelling unless the library knows that colleague and the voice is clearly not
/// theirs; else the name as heard.
String fullName(Intro intro, Float32List sample, List<Person> libraryPeople, List<String> staff,
    {double close = 0.75, double voice = 0.45, double veto = 0.30}) {
  final first = pyLower(intro.first);
  for (final x in libraryPeople) {
    final libFirst = pyLower(pySplit(x.name)[0]);
    if (sequenceRatio(first, libFirst) >= close && voiceScore(sample, x) >= voice) return x.name;
  }
  final spelled = staff.isNotEmpty ? staffSpelling(intro, staff) : null;
  if (spelled != null) {
    Person? known;
    for (final x in libraryPeople) {
      if (pyLower(x.name) == pyLower(spelled)) {
        known = x;
        break;
      }
    }
    if (known == null || voiceScore(sample, known) >= veto) return spelled;
  }
  return intro.name;
}
