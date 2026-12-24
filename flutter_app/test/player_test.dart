// When a recording cannot play, the page says so in plain words, not in the program's own.
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/record/player.dart';

void main() {
  test('a recording that cannot play says why without the program error', () async {
    TestWidgetsFlutterBinding.ensureInitialized();
    final player = Player();
    await player.load('/nowhere/audio.flac');
    expect(player.error, isNotNull);
    expect(player.error, isNot(matches(RegExp(r'Exception|Error|C\+\+|/nowhere'))));
    player.dispose();
  });
}
