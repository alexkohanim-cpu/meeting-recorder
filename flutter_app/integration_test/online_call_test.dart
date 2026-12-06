// Online call on Linux: the computer's own sound is mixed into audio.wav. Plays a 1 kHz tone into a
// silent null sink (nothing comes out of the speakers) and records its monitor as the computer sound:
//   pactl load-module module-null-sink sink_name=mr_test        (prints a module number)
//   MEETING_NOTES_DIR=/tmp/x XDG_CONFIG_HOME=/tmp/y MEETING_COMPUTER_SOUND=mr_test.monitor \
//     flutter test integration_test/online_call_test.dart -d linux
//   pactl unload-module <number>
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meeting_recorder/main.dart';
import 'package:path/path.dart' as p;

Future<void> waitFor(WidgetTester t, Finder f, {int seconds = 30}) async {
  for (var i = 0; i < seconds * 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
    if (f.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Timed out waiting for $f');
}

/// Strength of [hz] in [x] (Goertzel), as a fraction of full scale.
double tone(Int16List x, double hz) {
  final w = 2 * pi * hz / 16000, c = 2 * cos(w);
  var s1 = 0.0, s2 = 0.0;
  for (final v in x) {
    final s0 = v / 32768 + c * s1 - s2;
    s2 = s1;
    s1 = s0;
  }
  return sqrt(s1 * s1 + s2 * s2 - c * s1 * s2) * 2 / x.length;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Online call records the computer sound into audio.wav', (t) async {
    final env = Platform.environment;
    final notes = env['MEETING_NOTES_DIR'], source = env['MEETING_COMPUTER_SOUND'];
    expect(notes, isNotNull, reason: 'set MEETING_NOTES_DIR to a throwaway folder');
    expect(source, isNotNull, reason: 'set MEETING_COMPUTER_SOUND to a null sink monitor');
    expect(env['XDG_CONFIG_HOME'], isNotNull, reason: 'a throwaway settings folder: the test ticks Online call');
    await t.pumpWidget(const MeetingRecorderApp());
    await waitFor(t, find.text('Record'));
    await t.tap(find.text('Online call'));
    await t.pump();
    await t.tap(find.text('Record'));
    await waitFor(t, find.text('Stop and transcribe'));
    expect(find.textContaining("and the computer's sound"), findsOneWidget);
    final sink = source!.replaceFirst(RegExp(r'\.monitor$'), '');
    final play = await Process.start('pacat', ['--device=$sink', '--raw', '--format=s16le', '--rate=16000', '--channels=1']);
    final beep = Int16List(16000 * 3);
    for (var i = 0; i < beep.length; i++) {
      beep[i] = (8000 * sin(2 * pi * 1000 * i / 16000)).round();
    }
    play.stdin.add(beep.buffer.asUint8List());
    for (var i = 0; i < 50; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await play.stdin.close();
    final folder = Directory(notes!).listSync().whereType<Directory>().single.path;
    await t.tap(find.text('Stop and transcribe'));
    await t.pump(const Duration(milliseconds: 500));
    final bytes = File(p.join(folder, 'audio.wav')).readAsBytesSync();
    final x = Int16List.fromList(Int16List.sublistView(bytes, 44, 44 + ((bytes.length - 44) & ~1)));
    final strength = tone(x, 1000), other = tone(x, 1370);
    // ignore: avoid_print
    print('RECORDED ${(x.length / 16000).toStringAsFixed(1)} s; 1 kHz ${strength.toStringAsFixed(4)}, 1370 Hz ${other.toStringAsFixed(4)}');
    expect(x.length / 16000, greaterThan(4));
    expect(strength, greaterThan(0.02), reason: 'the tone played into the computer sound is in the recording');
    expect(strength, greaterThan(10 * other));
  });
}
