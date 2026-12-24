// Drives the real app: Record, 6 s, Stop and transcribe, then checks the files and plays it back.
// Run with a throwaway notes folder:
//   MEETING_NOTES_DIR=/tmp/x flutter test integration_test/record_test.dart -d linux
import 'dart:convert';
import 'dart:io';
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

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('record, stop and transcribe, play back', (t) async {
    final notes = Platform.environment['MEETING_NOTES_DIR'];
    expect(notes, isNotNull, reason: 'set MEETING_NOTES_DIR to a throwaway folder');
    await t.pumpWidget(const MeetingRecorderApp());
    await waitFor(t, find.text('Record'));
    await t.tap(find.text('Record'));
    await waitFor(t, find.text('Stop and transcribe'));
    for (var i = 0; i < 60; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    await t.tap(find.text('Stop and transcribe'));
    await waitFor(t, find.text('Summary'), seconds: 120); // the transcript is written

    final folders = Directory(notes!).listSync().whereType<Directory>().toList();
    expect(folders, hasLength(1));
    final folder = folders.single.path;
    final wav = File(p.join(folder, 'audio.wav'));
    final seconds = (wav.lengthSync() - 44) / 32000;
    expect(seconds, greaterThan(4.5));
    final meta = jsonDecode(File(p.join(folder, 'meeting.json')).readAsStringSync());
    expect(meta['finished'], isTrue);
    final tj = jsonDecode(File(p.join(folder, 'transcript.json')).readAsStringSync());
    expect(tj['seconds'], closeTo(seconds, 0.01));
    // ignore: avoid_print
    print('RECORDED ${seconds.toStringAsFixed(1)} s, words: ${(tj['words'] as List).length}');

    await waitFor(t, find.byTooltip(RegExp('^Play \\(Space')));
    await t.tap(find.byTooltip(RegExp('^Play \\(Space')));
    for (var i = 0; i < 15; i++) {
      await t.pump(const Duration(milliseconds: 100));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(find.byTooltip(RegExp('^Pause')), findsOneWidget, reason: 'playback started');
    // ignore: avoid_print
    print('PLAYBACK ok');
  });
}
