// "Transcribe a file…" inside the real app, with this computer's own decoder (the system decoder
// answers on the app's platform channel, so this needs the app, not a plain test):
//   flutter test integration_test/import_test.dart -d linux|windows|macos|<android device>
//   MEETING_DECODER=system (Windows, macOS: Media Foundation, AVFoundation), =gstreamer or =ffmpeg (Linux)
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/import.dart';
import 'package:meeting_recorder/engine/job.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/ui/decoder.dart';
import 'package:path/path.dart' as p;
import 'fixtures.dart';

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

  // Background jobs run in their own isolate, which must be told where a phone keeps the library
  // (Places.overrides): on Android 0.1.7 they looked elsewhere and never knew or learned a voice.
  testWidgets('background jobs suggest from and teach the voice library the app uses', (t) async {
    final dir = Directory.systemTemp.createTempSync('voices_it');
    final before = voices.Places.overrides;
    try {
      voices.Places.useOverrides([p.join(dir.path, 'data'), p.join(dir.path, 'config')]);
      final lib = voices.libraryDir();
      expect(p.isWithin(dir.path, lib), isTrue);
      final print = Float32List(192)..[0] = 1;
      final person = Directory(p.join(lib, 'jordan-lee'))..createSync(recursive: true);
      File(p.join(person.path, 'person.json')).writeAsStringSync(jsonEncode({'name': 'Jordan Lee'}));
      File(p.join(person.path, 'earlier.json')).writeAsStringSync(
          jsonEncode({'name': 'Jordan Lee', 'model': 'titanet-large', 'center': print, 'seconds': 60}));
      final meeting = Directory(p.join(dir.path, 'notes', '2026-12-06_120000_Test'))..createSync(recursive: true);
      final transcript = File(p.join(meeting.path, 'transcript.json'));
      final words = [for (var i = 0; i < 40; i++) {'t': i * 0.5, 'end': i * 0.5 + 0.4, 'w': 'word', 'spk': 0}];
      transcript.writeAsStringSync(jsonEncode({
        'seconds': 20.0, 'names': {}, 'guessed': {}, 'words': words, 'segments': [[0.0, 20.0, 0]], 'tidied': 0,
        'turns': [{'start': 0.0, 'end': 19.9, 'spk': 0, 'text': List.filled(40, 'word').join(' ')}],
      }));
      voices.savePrints(meeting.path, voices.Prints(print, Float32List.fromList([0, 20])));

      final found = <String>[];
      expect(await t.runAsync(() => runJob(JobKind.suggestAll, p.dirname(meeting.path), dir.path, onFound: found.add)), isNull);
      expect(found, ['${meeting.path}\tJordan Lee']);

      final named = jsonDecode(transcript.readAsStringSync()) as Map;
      transcript.writeAsStringSync(jsonEncode({...named, 'names': {'0': 'Sam Park'}, 'guessed': {}}));
      expect(await t.runAsync(() => runJob(JobKind.learn, meeting.path, dir.path)), isNull);
      expect(voices.people(lib).keys, contains('sam-park'));
    } finally {
      voices.Places.useOverrides(before);
      dir.deleteSync(recursive: true);
    }
  });

  for (final name in ['tone-1k.m4a', 'tone-1k.mp3']) {
    testWidgets('imports $name as 16 kHz mono audio.wav', (t) async {
      final dir = Directory.systemTemp.createTempSync('import_it');
      try {
        // A recording named the way the Pixel names its downloads, so the meeting gets that time.
        final source = p.join(dir.path, 'Nov 13 at 11-46${p.extension(name)}');
        final fixture = File(p.join('test', 'fixtures', name));
        if (fixture.existsSync()) {
          fixture.copySync(source);
        } else {
          File(source).writeAsBytesSync(base64Decode(fixtureFiles[name]!)); // a phone: no project files
        }
        var decoder = '';
        final folder = await importRecording(source, p.join(dir.path, 'notes'), native: systemDecode, onDecoder: (d) => decoder = d);
        final wav = readWav(p.join(folder, 'audio.wav'));
        final at1k = tone(wav.samples, 1000), at1370 = tone(wav.samples, 1370);
        // ignore: avoid_print
        print('IMPORTED $name with $decoder: ${wav.seconds.toStringAsFixed(2)} s, 1 kHz ${at1k.toStringAsFixed(3)}, 1370 Hz ${at1370.toStringAsFixed(4)}');
        expect(wav.rate, 16000);
        expect(wav.seconds, closeTo(3, 0.1));
        expect(at1k, greaterThan(0.05)); // the fixture tone is 0.125, stereo; about 0.088 once mono
        expect(at1k, greaterThan(20 * at1370));
        final wanted = Platform.environment['MEETING_DECODER'];
        if (wanted != null) expect(decoder.toLowerCase(), wanted);
        expect(scanLibrary(p.join(dir.path, 'notes')).single.started, DateTime(DateTime.now().year, 11, 13, 11, 46));
      } finally {
        dir.deleteSync(recursive: true);
      }
    });
  }
}
