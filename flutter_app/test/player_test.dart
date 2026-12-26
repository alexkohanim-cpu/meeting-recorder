import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/record/player.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final real = Player.startSound;
  tearDown(() => Player.startSound = real);

  test('no sound output: plain words, and Play looks for one again', () async {
    var tries = 0;
    Player.startSound = () async {
      tries++;
      throw StateError('miniaudio (on the C++ side)');
    };
    final player = Player();
    addTearDown(player.dispose);

    await player.load('/made-up/audio.flac');
    expect(player.error, 'There is no sound output right now. Connect speakers or headphones, then press Play.');
    expect(tries, 1);

    await player.toggle();
    expect((tries, player.playing, player.path), (2, false, '/made-up/audio.flac'));

    await player.load('/made-up/audio.flac'); // the same meeting, opened again
    expect(tries, 3);
  });

  test('a recording that cannot be opened is reported without the technical reason', () async {
    Player.startSound = () async {};
    final player = Player();
    addTearDown(player.dispose);
    await player.load('/made-up/audio.flac');
    expect(player.error, startsWith('This recording could not be opened. The file may be damaged,'));
    expect(player.error, isNot(matches(RegExp(r'Exception|Error|C\+\+|/made-up'))));
  });
}
