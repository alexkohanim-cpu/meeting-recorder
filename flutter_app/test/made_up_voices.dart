// Made-up people for the tests of the second look: what their voice prints look like, and a meeting they talk in.
import 'dart:math';
import 'dart:typed_data';

import 'package:meeting_recorder/engine/again.dart';

Float64List _unit(Float64List v) {
  final norm = sqrt(v.fold(0.0, (sum, x) => sum + x * x));
  return Float64List.fromList([for (final x in v) x / norm]);
}

Float64List _anything(Random r) => _unit(Float64List.fromList([
      for (var i = 0; i < 192; i++) sqrt(-2 * log(1 - r.nextDouble())) * cos(2 * pi * r.nextDouble()),
    ]));

Float64List _mix(double a, Float64List x, double b, Float64List y) =>
    _unit(Float64List.fromList([for (var i = 0; i < x.length; i++) a * x[i] + b * y[i]]));

/// [count] people whose voices are about [like] alike.
List<Float64List> people(int count, {double like = .45, int seed = 1}) {
  final r = Random(seed), base = _anything(r);
  return [for (var i = 0; i < count; i++) _mix(sqrt(like), base, sqrt(1 - like), _anything(r))];
}

/// Somebody who sounds [like] alike to [voice].
Float64List soundsLike(Float64List voice, double like, {int seed = 5}) {
  final r = Random(seed), other = _anything(r);
  final along = [for (var i = 0; i < 192; i++) voice[i] * other[i]].reduce((a, b) => a + b);
  return _mix(like, voice, sqrt(1 - like * like), _mix(1, other, -along, voice));
}

/// What a recording has of each stretch: the voice of who spoke for [seconds], and noise, more of it in short ones.
List<Float64List> heard(List<int> who, List<double> seconds, List<Float64List> voices, {double noise = .75, int seed = 2}) {
  final r = Random(seed);
  return [
    for (var i = 0; i < who.length; i++) _mix(1, voices[who[i]], noise * sqrt(min(2 / max(seconds[i], .3), 4)), _anything(r)),
  ];
}

/// A meeting: who really spoke in each stretch, and for how long. Person 0 leads it.
class Talk {
  Talk(this.who, this.seconds, List<Float64List> voices, {double noise = .75}) : prints = heard(who, seconds, voices, noise: noise);

  /// [count] stretches, most of them the leader's; the others answer, often in a word or two.
  factory Talk.of(List<Float64List> voices, {int count = 400, double leader = .7}) {
    final r = Random(7);
    final who = [for (var i = 0; i < count; i++) r.nextDouble() < leader ? 0 : 1 + r.nextInt(voices.length - 1)];
    return Talk(who, [for (final w in who) w == 0 ? 1 + 7 * r.nextDouble() : .4 + 2.6 * r.nextDouble()], voices);
  }

  final List<int> who;
  final List<double> seconds;
  final List<Float64List> prints;

  Stretches get stretches {
    var clock = 0.0;
    return Stretches(
      prints: prints,
      talk: Float64List.fromList([for (final s in seconds) s + .3]),
      mark: [for (final _ in who) '.'],
      pause: Float64List(who.length)..fillRange(0, who.length, .6),
      mid: Float64List.fromList([for (final s in seconds) (clock += s + .6) - .6 - s / 2]),
    );
  }

  /// transcript.json's words: each stretch is one sentence. [voice]: who the app says spoke, per stretch.
  List<Map<String, dynamic>> words(List<int> voice) {
    const say = ['ladder', 'nine', 'chairs', 'red', 'keys', 'lunch', 'window'];
    final out = <Map<String, dynamic>>[];
    var clock = 0.0;
    for (final (i, s) in seconds.indexed) {
      final count = max(1, (s * 2.6).round());
      for (var k = 0; k < count; k++) {
        final t = clock + s * k / count;
        out.add({'t': t, 'end': t + s / count * .8, 'w': '${say[(i + k) % say.length]}${k == count - 1 ? '.' : ''}', 'spk': voice[i]});
      }
      clock += s + .6;
    }
    return out;
  }
}
