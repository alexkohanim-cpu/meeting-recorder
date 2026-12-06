import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/mix.dart';

Uint8List pcm(List<int> s) => Int16List.fromList(s).buffer.asUint8List();
List<int> samples(Uint8List b) => Int16List.sublistView(b).toList();

void main() {
  test('no computer sound yet: the mic passes through', () {
    expect(samples(SoundMixer().mix(pcm([1, -2, 3]))), [1, -2, 3]);
  });
  test('mic + computer, summed and clipped like engine.load', () {
    final m = SoundMixer()..addComputer(pcm([10, 30000, -30000, 7]));
    expect(samples(m.mix(pcm([5, 10000, -10000]))), [15, 32767, -32768]);
    expect(samples(m.mix(pcm([1, 1]))), [8, 1]); // the rest carries over, then runs out
  });
  test('chunks of different sizes line up sample for sample', () {
    final m = SoundMixer()
      ..addComputer(pcm([1, 2]))
      ..addComputer(pcm([3]))
      ..addComputer(pcm([4, 5, 6]));
    expect(samples(m.mix(pcm([0, 0, 0, 0]))), [1, 2, 3, 4]);
    expect(samples(m.mix(pcm([100, 100, 100]))), [105, 106, 100]);
  });
  test('the computer sound held back is at most the limit, newest kept', () {
    final m = SoundMixer(rate: 4, keep: 1); // 4 samples
    m.addComputer(pcm([1, 2, 3]));
    m.addComputer(pcm([4, 5, 6]));
    expect(samples(m.mix(pcm([0, 0, 0, 0, 0]))), [3, 4, 5, 6, 0]);
  });
  test('chunks split halfway through a sample', () {
    final m = SoundMixer();
    final c = pcm([300, -2]);
    m.addComputer(Uint8List.sublistView(c, 0, 3));
    m.addComputer(Uint8List.sublistView(c, 3));
    final mic = pcm([1, 1, 1]);
    expect(samples(m.mix(Uint8List.sublistView(mic, 0, 3))), [301]);
    expect(samples(m.mix(Uint8List.sublistView(mic, 3))), [-1, 1]);
  });
  test('clear: nothing from before a pause', () {
    final m = SoundMixer()..addComputer(pcm([9, 9]));
    m.clear();
    expect(samples(m.mix(pcm([1, 1]))), [1, 1]);
  });
}
