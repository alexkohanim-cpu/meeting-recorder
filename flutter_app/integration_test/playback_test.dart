// Plays a recording through the app's own Player, as a meeting's Play button does: fresh, after the
// microphones were listed, and after a recording (which leaves the iPad's audio session in record
// mode). CI runs it on an iPad simulator. Sound itself cannot be heard here: the test checks that
// playback moves forward and that no error is shown.
import 'dart:io';
import 'dart:math';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/record/recorder.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  late Directory dir;
  late String wav;
  late Player player;
  final recorder = Recorder();

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('playback');
    wav = p.join(dir.path, 'audio.wav');
    File(wav).writeAsBytesSync(wavBytes([for (var i = 0; i < 16000 * 20; i++) 0.2 * sin(2 * pi * 440 * i / 16000)]));
  });
  tearDownAll(() => dir.deleteSync(recursive: true));
  setUp(() => player = Player()..prepare = recorder.readyToPlay);
  tearDown(() => player.unload());

  Future<void> plays(String when) async {
    await player.load(wav);
    expect(player.error, isNull, reason: when);
    expect(player.length, closeTo(20, 0.1), reason: when);
    await player.playFrom(5);
    await Future<void>.delayed(const Duration(seconds: 2));
    // ignore: avoid_print
    print('PLAYBACK $when: playing ${player.playing}, at ${player.position}, error ${player.error}');
    expect(player.error, isNull, reason: when);
    expect(player.playing, isTrue, reason: when);
    expect(player.position, greaterThan(6), reason: when);
  }

  testWidgets('plays in a freshly opened app', (t) => t.runAsync(() => plays('fresh')));

  testWidgets('plays after the microphones were listed', (t) => t.runAsync(() async {
        await recorder.refreshMics();
        await plays('after listing microphones');
      }));

  testWidgets('a recording that cannot be opened says so, and Play tries again', (t) => t.runAsync(() async {
        final late = p.join(dir.path, 'late.wav');
        await player.load(late);
        expect(player.error, contains('Could not open the recording'));
        File(wav).copySync(late);
        await player.playFrom(0);
        expect(player.error, isNull);
        expect(player.playing, isTrue);
      }));

  testWidgets('plays after a recording', (t) => t.runAsync(() async {
        final error = await recorder.start(p.join(dir.path, 'notes')).timeout(const Duration(seconds: 20), onTimeout: () => 'no answer');
        // ignore: avoid_print
        print('RECORD error: $error');
        await Future<void>.delayed(const Duration(seconds: 3));
        // ignore: avoid_print
        print('RECORDED ${recorder.seconds} s');
        if (error != 'no answer') await recorder.stop();
        await plays('after a recording');
      }));
}
