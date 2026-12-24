import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/record/player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a recording that cannot play says what to do, and Play tries again', () async {
    final player = Player();
    var told = 0;
    player.addListener(() => told++);
    await player.load('/nowhere/audio.wav');
    // A computer without sound says the first, one with sound the second: there is no such file.
    expect(player.error, anyOf(startsWith('No sound output was found.'), startsWith('This recording could not be opened.')));
    expect(player.error, allOf(contains('Play'), isNot(contains('Exception'))));
    expect(player.path, '/nowhere/audio.wav');
    final before = told;
    await player.toggle();
    expect(told, greaterThan(before));
    expect((player.playing, player.path), (false, '/nowhere/audio.wav'));
    player.dispose();
    await player.toggle();
  });
}
