// A second look at who said what, once speakers.dart has found the voices. A voice that is really two people becomes
// two, two voices that sound the same become one, a small voice that is made of scraps goes, and then every stretch is
// decided again from its sound and from who spoke before and after it. Flutter only (see PARITY.md): the rules and
// numbers come from a study of real meetings with known speakers, and tests/again_golden.py has them in numpy.
//
// Only numbers in here. A stretch is a run of words from units(): one breath, usually one person. Voices keep their
// numbers, so names stay where they are. What it means for a transcript is in voice_check.dart.
import 'dart:math' as math;
import 'dart:typed_data';

const _clearTalk = 1.2; // seconds; only such stretches say what a voice sounds like...
const _clearGap = 0.15; // ...and only when the best voice beats the second by this much
const _split = 0.65, _splitLeast = 20.0, _splitOwn = 0.55; // two people are at most .61 alike, one person .68 and more
const joinAlike = 0.70; // different people are at most .54 alike
const _joinLeast = 10.0; // seconds
const _joinLarger = 0.85; // a name typed on a small voice takes a larger one without asking only from here
const _small = 90.0, _tiny = 10.0, _alikeLeast = 0.25; // two by two, real people are .29 and more alike, mixtures up to .25
const _weight = 30.0, _weightPerSecond = 10.0; // how much the sound counts, up to 4 seconds of it
const _nearby = 300.0, _floor = 10.0; // who talks a lot nearby is a little likelier; nobody is ruled out
const sureEnough = 0.9; // anything less keeps the voice it has
const _kept = 0.65; // a stretch that kept its voice although another is likelier was wrong this often
const _worth = 3.0, _mostQuestions = 20;

/// The stretches of a meeting in order, one entry each in every list.
class Stretches {
  Stretches({required this.prints, required this.talk, required this.mark, required this.pause, required this.mid});
  final List<Float64List> prints; // unit length
  final Float64List talk; // seconds from its first word to where the last one is over, + .3
  final List<String> mark; // how its last word ends: '?', '.' or ''
  final Float64List pause; // seconds of quiet until the next one
  final Float64List mid; // its middle, in seconds
}

class SecondLook {
  const SecondLook(this.voice, this.best, this.sure, this.voices, this.chance, this.split, this.joined, this.gone);

  /// The voice of every stretch: [best] where that is [sureEnough] or its voice is gone, else the one it had.
  final List<int> voice;
  final List<int> best; // the likeliest voice
  final List<double> sure; // the chance that it is [best]
  final List<int> voices;
  final List<Float64List> chance; // per stretch, of each of [voices]

  final List<(int, int)> split; // (voice, the new voice that part of it became)
  final List<(int, int)> joined; // (the voice that is gone, the one it belongs to)
  final List<int> gone; // voices that were nobody

  /// The voice that [voice] is part of now, if it was one of the [joined].
  int into(int voice) => _into(joined, voice);
}

int _into(List<(int, int)> joined, int voice) => joined.fold(voice, (v, pair) => pair.$1 == v ? pair.$2 : v);

/// [voice]: who each stretch belongs to so far. [names] of voices a person typed or the app is certain of: two
/// different ones are never joined. [typed]: those a person typed (all of them when not given). [fixed]: stretches a
/// person has given to a voice. [held]: more voices that must not disappear; typed ones never do.
/// [taken]: the highest number that is somebody's, also of one who has no whole stretch: a new voice gets a higher one.
/// Without [regroup] the voices are left as they are, and only the stretches are decided again.
SecondLook lookAgain(Stretches s, List<int> voice,
    {Map<int, String> names = const {}, Set<int>? typed, Map<int, int> fixed = const {}, Set<int> held = const {}, int taken = -1, bool regroup = true}) {
  if (voice.isEmpty) return const SecondLook([], [], [], [], [], [], [], []);
  final now = [...voice], byHand = typed ?? {...names.keys};
  final split = regroup ? _splitVoices(s, now, fixed, taken) : <(int, int)>[];
  final joined = regroup ? _joinVoices(s, now, {...names}, byHand) : <(int, int)>[];
  final before = [...now], stay = {for (final v in {...byHand, ...held}) _into(joined, v)};
  final gone = regroup ? _dissolve(s, now, stay) : <int>[];
  final (voices, chance) = _decide(s, now, {for (final e in fixed.entries) e.key: _into(joined, e.value)});
  final best = <int>[], sure = <double>[];
  for (final row in chance) {
    final j = _largest(row);
    best.add(voices[j]);
    sure.add(row[j]);
  }
  final after = [for (var i = 0; i < now.length; i++) sure[i] >= sureEnough || gone.contains(before[i]) ? best[i] : before[i]];
  for (final v in stay.difference({...after})) {
    for (var i = 0; i < after.length; i++) {
      if (before[i] == v) after[i] = v; // the last words of somebody with a name
    }
  }
  return SecondLook(after, best, sure, voices, chance, split, joined, gone);
}

/// The chance that a stretch has the wrong [voice] after the second look, measured where the speakers are known.
List<double> doubt(Stretches s, List<int> voice, List<int> best, List<double> sure) {
  final voices = {...voice}.toList(), sounds = [for (final v in voices) _soundOf(s, voice, v)];
  return [
    for (var i = 0; i < voice.length; i++)
      if (voice[i] != best[i])
        _kept
      else
        () {
          var own = 0.0, other = double.negativeInfinity;
          for (var j = 0; j < voices.length; j++) {
            final alike = _dot(s.prints[i], sounds[j]);
            voices[j] == voice[i] ? own = alike : other = math.max(other, alike);
          }
          final lead = (own - other).clamp(-.3, .4);
          final unsure = (math.log(1 - math.min(sure[i], 1) + 1e-6) / math.ln10).clamp(-6, 0);
          return 1 / (1 + math.exp(-(.56 + .76 * unsure - 1.68 * lead)));
        }(),
  ];
}

/// The stretches to ask about, the most wrong words first. [wrong]: the chance of each, [words]: how many it has.
List<int> worthAsking(List<double> wrong, List<int> words) {
  final out = [for (var i = 0; i < wrong.length; i++) if (wrong[i] * words[i] >= _worth) i];
  out.sort((a, b) {
    final c = (wrong[b] * words[b]).compareTo(wrong[a] * words[a]);
    return c != 0 ? c : a - b;
  });
  return out.take(_mostQuestions).toList();
}

/// What each voice sounds like, and how alike two of them are.
Map<int, Float64List> soundsOf(Stretches s, List<int> voice) => {for (final v in {...voice}) v: _soundOf(s, voice, v)};
double alike(Float64List a, Float64List b) => _dot(a, b);

// ---------------------------------------------------------------- small sums, without a new list for each

double _dot(Float64List a, Float64List b) {
  var p = 0.0, q = 0.0, r = 0.0, s = 0.0, i = 0; // four at a time: a third of the time
  for (; i + 3 < a.length; i += 4) {
    p += a[i] * b[i];
    q += a[i + 1] * b[i + 1];
    r += a[i + 2] * b[i + 2];
    s += a[i + 3] * b[i + 3];
  }
  for (; i < a.length; i++) {
    p += a[i] * b[i];
  }
  return p + q + r + s;
}

void _add(Float64List to, Float64List x, double times) {
  for (var i = 0; i < to.length; i++) {
    to[i] += x[i] * times;
  }
}

/// [v] itself, made unit length.
Float64List _unit(Float64List v) {
  final norm = math.sqrt(_dot(v, v)) + 1e-9;
  for (var i = 0; i < v.length; i++) {
    v[i] /= norm;
  }
  return v;
}

int _largest(Float64List row) {
  var best = 0;
  for (var j = 1; j < row.length; j++) {
    if (row[j] > row[best]) best = j;
  }
  return best;
}

double _seconds(Stretches s, Iterable<int> of) => of.fold(0, (sum, i) => sum + s.talk[i]);

Float64List _total(Stretches s, Iterable<int> of) {
  final out = Float64List(s.prints.first.length);
  for (final i in of) {
    _add(out, s.prints[i], s.talk[i]);
  }
  return out;
}

Float64List _centre(Stretches s, Iterable<int> of) => _unit(_total(s, of));

/// The stretches that say what [v] sounds like: the long ones, or all when there are not two of them.
List<int> _solid(Stretches s, List<int> voice, int v) {
  final long = [for (var i = 0; i < voice.length; i++) if (voice[i] == v && s.talk[i] >= _clearTalk) i];
  return long.length >= 2 ? long : [for (var i = 0; i < voice.length; i++) if (voice[i] == v) i];
}

Float64List _soundOf(Stretches s, List<int> voice, int v) => _centre(s, _solid(s, voice, v));

/// How alike the stretches of one voice are: each against all the others together, on average.
double _own(Stretches s, List<int> of) {
  if (of.length < 2) return 0;
  final total = _total(s, of), square = _dot(total, total);
  var sum = 0.0;
  for (final i in of) {
    final x = s.prints[i], w = s.talk[i], along = _dot(total, x), self = _dot(x, x);
    sum += (along - w * self) / (math.sqrt(math.max(0, square - 2 * w * along + w * w * self)) + 1e-9);
  }
  return sum / of.length;
}

/// The same two by two, which does not depend on how many there are.
double _twoByTwo(Stretches s, List<int> of) {
  if (of.length < 2) return 0;
  final total = _total(s, of), all = _seconds(s, of);
  final self = of.fold(0.0, (sum, i) => sum + s.talk[i] * s.talk[i]);
  return (_dot(total, total) - self) / (all * all - self);
}

// ---------------------------------------------------------------- the voices

/// The stretches in two groups, begun along the direction in which they differ most.
List<int> _halves(Stretches s, List<int> of) {
  final mean = _total(s, of), all = _seconds(s, of);
  for (var d = 0; d < mean.length; d++) {
    mean[d] /= all;
  }
  final meanSquare = _dot(mean, mean);
  var far = of.first, most = -1.0;
  for (final i in of) {
    final x = s.prints[i], away = (_dot(x, x) - 2 * _dot(x, mean) + meanSquare) * s.talk[i];
    if (away > most) (far, most) = (i, away);
  }
  var way = Float64List.fromList(s.prints[far]);
  _add(way, mean, -1);
  _unit(way);
  var next = Float64List(way.length);
  for (var round = 0; round < 100; round++) {
    next.fillRange(0, next.length, 0);
    final middle = _dot(mean, way);
    var sum = 0.0;
    for (final i in of) {
      final pull = (_dot(s.prints[i], way) - middle) * s.talk[i];
      _add(next, s.prints[i], pull);
      sum += pull;
    }
    _add(next, mean, -sum);
    _unit(next);
    (way, next) = (next, way);
  }
  final middle = _dot(mean, way);
  var half = [for (final i in of) _dot(s.prints[i], way) > middle ? 1 : 0];
  for (var round = 0; round < 20 && half.contains(0) && half.contains(1); round++) {
    final [a, b] = [for (final j in [0, 1]) _centre(s, [for (var k = 0; k < of.length; k++) if (half[k] == j) of[k]])];
    final moved = [for (final i in of) _dot(s.prints[i], b) > _dot(s.prints[i], a) ? 1 : 0];
    var same = true;
    for (var k = 0; k < of.length; k++) {
      same = same && moved[k] == half[k];
    }
    if (same) break;
    half = moved;
  }
  return half;
}

/// One voice that is really two people becomes two. The new number goes to the one who talks less, unless a person
/// has given more to that one: a name belongs to whoever it was typed for.
List<(int, int)> _splitVoices(Stretches s, List<int> voice, Map<int, int> fixed, int taken) {
  final todo = {...voice}.toList()..sort(), made = <(int, int)>[];
  var number = math.max(todo.last, taken) + 1;
  while (todo.isNotEmpty) {
    final v = todo.removeLast();
    final clear = [for (var i = 0; i < voice.length; i++) if (voice[i] == v && s.talk[i] >= _clearTalk) i];
    if (clear.length < 6 || _seconds(s, clear) < 2 * _splitLeast) continue;
    final half = _halves(s, clear);
    final two = [for (final j in [0, 1]) [for (var k = 0; k < clear.length; k++) if (half[k] == j) clear[k]]];
    final [a, b] = [for (final part in two) _seconds(s, part)];
    if (math.min(a, b) < _splitLeast || two.any((part) => part.length < 3)) continue;
    final [soundA, soundB] = [for (final part in two) _centre(s, part)];
    if (_dot(soundA, soundB) >= _split || two.any((part) => _own(s, part) < _splitOwn)) continue;
    final mine = [for (var i = 0; i < voice.length; i++) if (voice[i] == v) i];
    final inB = {for (final i in mine) if (_dot(s.prints[i], soundB) > _dot(s.prints[i], soundA)) i};
    final settledB = _seconds(s, [for (final i in inB) if (fixed[i] == v) i]);
    final settledA = _seconds(s, [for (final i in mine) if (fixed[i] == v && !inB.contains(i)) i]);
    final leavesB = settledA != settledB ? settledB < settledA : b < a;
    for (final i in mine) {
      if (inB.contains(i) == leavesB) voice[i] = number;
    }
    made.add((v, number));
    todo.addAll([v, number++]);
  }
  return made;
}

/// Two voices that sound the same are one person, unless they have different names. The name goes with the person.
List<(int, int)> _joinVoices(Stretches s, List<int> voice, Map<int, String> names, Set<int> typed) {
  final out = <(int, int)>[];
  while (true) {
    final voices = {...voice}.toList()..sort(), sound = <int, Float64List>{}, clear = <int, double>{}, all = <int, double>{};
    for (final v in voices) {
      final solid = _solid(s, voice, v);
      sound[v] = _centre(s, solid);
      clear[v] = _seconds(s, solid);
      all[v] = _seconds(s, [for (var i = 0; i < voice.length; i++) if (voice[i] == v) i]);
    }
    (double, int, int)? best;
    for (final (n, a) in voices.indexed) {
      for (final b in voices.skip(n + 1)) {
        final how = _dot(sound[a]!, sound[b]!);
        final (small, large) = all[b]! < all[a]! ? (b, a) : (a, b);
        if (how < joinAlike || how < (best?.$1 ?? 0) || math.min(clear[a]!, clear[b]!) < _joinLeast) continue;
        if (names.containsKey(a) && names.containsKey(b) && names[a] != names[b]) continue;
        if (typed.contains(small) && !names.containsKey(large) && how < _joinLarger) continue;
        best = (how, a, b);
      }
    }
    if (best == null) return out;
    var (_, into, from) = best;
    if (!typed.contains(into) && (typed.contains(from) || all[from]! > all[into]!)) (into, from) = (from, into);
    for (var i = 0; i < voice.length; i++) {
      if (voice[i] == from) voice[i] = into;
    }
    out.add((from, into));
    if (names[from] case final name? when !names.containsKey(into)) names[into] = name;
  }
}

/// A small voice whose stretches are not alike, or are nearer to somebody else, is nobody: what others said in passing.
List<int> _dissolve(Stretches s, List<int> voice, Set<int> stay) {
  final gone = <int>[];
  while (true) {
    final sound = soundsOf(s, voice);
    if (sound.length < 2) return gone;
    (double, int)? worst;
    for (final v in sound.keys.toList()..sort()) {
      final solid = _solid(s, voice, v), seconds = _seconds(s, solid);
      if (stay.contains(v) || seconds > _small) continue;
      final same = _twoByTwo(s, solid);
      final gap = _own(s, solid) - [for (final o in sound.keys) if (o != v) _dot(sound[v]!, sound[o]!)].reduce(math.max);
      if ((same < _alikeLeast || gap < -.05 || seconds < _tiny && gap < .1) && same < (worst?.$1 ?? double.infinity)) worst = (same, v);
    }
    if (worst == null) return gone;
    final (_, v) = worst;
    final rest = [for (final o in sound.keys) if (o != v) o]..sort();
    for (var i = 0; i < voice.length; i++) {
      if (voice[i] != v) continue;
      voice[i] = rest[_largest(Float64List.fromList([for (final o in rest) _dot(s.prints[i], sound[o]!)]))];
    }
    gone.add(v);
  }
}

// ---------------------------------------------------------------- every stretch again

/// How often the speaker changes after a stretch, counted on seven recordings.
double _change(String mark, double pause) => switch (mark) {
      '?' => pause < .3 ? .20 : .40,
      '.' => pause < .3 ? .13 : .17,
      _ => pause < .3 ? .015 : pause < .8 ? .035 : pause < 1.6 ? .115 : pause < 3 ? .18 : .25,
    };

/// The voices in the room, and the chance of each for every stretch (a hidden Markov model, forward and backward).
(List<int>, List<Float64List>) _decide(Stretches s, List<int> was, Map<int, int> fixed) {
  final voice = [...was], voices = {...was}.toList()..sort(), n = was.length, k = voices.length;
  if (k == 1) return (voices, [for (var i = 0; i < n; i++) Float64List(1)..[0] = 1]);
  final sim = [for (var i = 0; i < n; i++) Float64List(k)], best = List.filled(n, 0), clear = List.filled(n, false);
  void compare(List<Float64List> sounds) {
    for (var i = 0; i < n; i++) {
      final row = sim[i];
      for (var j = 0; j < k; j++) {
        row[j] = _dot(s.prints[i], sounds[j]);
      }
      best[i] = _largest(row);
    }
  }

  for (var round = 0; round < 3; round++) {
    final sounds = [for (final v in voices) _soundOf(s, voice, v)];
    compare(sounds);
    final theirs = [for (var j = 0; j < k; j++) <int>[]];
    for (var i = 0; i < n; i++) {
      final row = sim[i], top = row[best[i]];
      clear[i] = s.talk[i] >= _clearTalk;
      for (var j = 0; j < k; j++) {
        if (j != best[i] && top - row[j] < _clearGap) clear[i] = false;
      }
      if (clear[i]) theirs[best[i]].add(i);
    }
    compare([for (var j = 0; j < k; j++) theirs[j].length >= 3 ? _centre(s, theirs[j]) : sounds[j]]);
    for (var i = 0; i < n; i++) {
      if (clear[i]) voice[i] = voices[best[i]];
    }
  }

  // What was heard: 1 for the voice it is nearest to.
  final seen = [
    for (var i = 0; i < n; i++)
      () {
        final row = sim[i], top = row[best[i]], weight = _weight + _weightPerSecond * math.min(s.talk[i], 4);
        return Float64List.fromList([for (var j = 0; j < k; j++) math.exp(weight * (row[j] - top)) + 1e-6]);
      }(),
  ];
  for (final MapEntry(key: i, value: v) in fixed.entries) {
    final j = voices.indexOf(v);
    if (j < 0) continue;
    seen[i]
      ..fillRange(0, k, 1e-12)
      ..[j] = 1;
    best[i] = j;
  }

  // How much each voice talks around a stretch. Beyond nine widths of the bell curve nothing is left of it.
  final near = [for (var i = 0; i < n; i++) Float64List(k)..fillRange(0, k, _floor)];
  for (var i = 0; i < n; i++) {
    final row = near[i], mid = s.mid[i], mine = best[i], talk = s.talk[i];
    row[mine] += talk;
    for (var u = i + 1; u < n; u++) {
      final away = (s.mid[u] - mid) / _nearby;
      if (away > 9 || away < -9) continue;
      final share = math.exp(-.5 * away * away);
      row[best[u]] += share * s.talk[u];
      near[u][mine] += share * talk;
    }
  }

  // The chance to go from voice a to voice b after stretch i: when the speaker changes, to whoever talks more nearby.
  final weight = Float64List(k);
  final forward = [for (var i = 0; i < n; i++) Float64List(k)], backward = [for (var i = 0; i < n; i++) Float64List(k)];
  void part(Float64List row) {
    var sum = 0.0;
    for (var j = 0; j < k; j++) {
      sum += row[j];
    }
    for (var j = 0; j < k; j++) {
      row[j] /= sum;
    }
  }

  double weigh(int i) {
    var sum = 0.0;
    for (var j = 0; j < k; j++) {
      sum += weight[j] = math.sqrt(near[i][j]);
    }
    return sum;
  }

  for (var j = 0; j < k; j++) {
    forward[0][j] = seen[0][j] * near[0][j];
  }
  part(forward[0]);
  for (var i = 1; i < n; i++) {
    final p = _change(s.mark[i - 1], s.pause[i - 1]), all = weigh(i), from = forward[i - 1], to = forward[i];
    for (var b = 0; b < k; b++) {
      var sum = (1 - p) * from[b];
      for (var a = 0; a < k; a++) {
        if (a != b) sum += from[a] * p * weight[b] / (all - weight[a]);
      }
      to[b] = seen[i][b] * sum;
    }
    part(to);
  }
  backward[n - 1].fillRange(0, k, 1);
  for (var i = n - 2; i >= 0; i--) {
    final p = _change(s.mark[i], s.pause[i]), all = weigh(i + 1), after = backward[i + 1], heard = seen[i + 1], to = backward[i];
    for (var a = 0; a < k; a++) {
      var sum = (1 - p) * heard[a] * after[a];
      for (var b = 0; b < k; b++) {
        if (a != b) sum += p * weight[b] / (all - weight[a]) * heard[b] * after[b];
      }
      to[a] = sum;
    }
    part(to);
  }
  for (var i = 0; i < n; i++) {
    for (var j = 0; j < k; j++) {
      forward[i][j] *= backward[i][j];
    }
    part(forward[i]);
  }
  return (voices, forward);
}
