import 'dart:convert';
import 'dart:io';
import 'package:archive/archive_io.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/import.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:path/path.dart' as p;

void main() {
  group('meetingTime (engine.meeting_time)', () {
    final saved = DateTime(2026, 12, 6, 0, 10, 12);
    test('a Pixel Recorder name gives the meeting time, this year', () {
      expect(meetingTime('/d/Oct 7 at 15-09.m4a', saved: saved), DateTime(2026, 10, 7, 15, 9));
    });
    test('a name later than the file (by more than two days) is last year', () {
      expect(meetingTime('/d/Dec 20 at 09-32.zip', saved: saved), DateTime(2025, 12, 20, 9, 32));
    });
    test('within two days of the file still counts as this year', () {
      expect(meetingTime('/d/Dec 7 at 09-32.m4a', saved: saved), DateTime(2026, 12, 7, 9, 32));
    });
    test('no date in the name, or an impossible one: the file time', () {
      expect(meetingTime('/d/AI Impact and Program Restructuring.mp3', saved: saved), saved);
      expect(meetingTime('/d/Feb 30 at 10-00.m4a', saved: saved), saved);
      expect(meetingTime('/d/Oct 7 at 25-09.m4a', saved: saved), saved);
    });
  });

  test('folder name: the import time, then the file name with odd characters as dashes, 40 at most', () {
    final now = DateTime(2026, 12, 6, 0, 55, 16);
    expect(importFolderName('/d/Oct 7 at 15-09.m4a', now), '2026-12-06_005516_Oct-7-at-15-09');
    expect(importFolderName('/d/AI Impact and Program Restructuring_otter_ai.zip', now),
        '2026-12-06_005516_AI-Impact-and-Program-Restructuring_otte');
    expect(importFolderName('/d/Réunion (équipe).mp3', now), '2026-12-06_005516_Réunion-équipe-');
  });

  final hasFfmpeg = () {
    try {
      return Process.runSync('ffmpeg', ['-version']).exitCode == 0;
    } catch (_) {
      return false;
    }
  }();

  group('importRecording', () {
    late Directory dir;
    late String notes, m4a;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('import_test');
      notes = p.join(dir.path, 'notes');
      m4a = p.join(dir.path, 'Nov 13 at 11-46.m4a');
      // 3 s of a 440 Hz tone in stereo at 48 kHz, as a phone records it.
      final r = Process.runSync('ffmpeg', ['-v', 'error', '-f', 'lavfi', '-i', 'sine=frequency=440:sample_rate=48000:duration=3',
        '-ac', '2', '-c:a', 'aac', '-y', m4a]);
      expect(r.exitCode, 0, reason: '${r.stderr}');
      File(m4a).setLastModifiedSync(DateTime(2026, 12, 5, 21, 0));
    });
    tearDown(() => dir.deleteSync(recursive: true));

    void checkMeeting(String folder) {
      expect(p.basename(folder), endsWith('_Nov-13-at-11-46'));
      final wav = readWav(p.join(folder, 'audio.wav'));
      expect(wav.rate, 16000);
      expect(wav.seconds, closeTo(3, 0.05));
      final loud = wav.samples.where((s) => s.abs() > 1000).length;
      expect(loud, greaterThan(wav.samples.length ~/ 3)); // the tone, not silence
      expect(jsonDecode(File(p.join(folder, 'meeting.json')).readAsStringSync()), {'started': '2026-11-13T11:46:00'});
      expect(File(p.join(folder, 'audio.wav')).lastModifiedSync(), DateTime(2026, 12, 5, 21, 0));
      expect(Directory(p.join(notes, '.importing')).existsSync(), isFalse);
      final listed = scanLibrary(notes);
      expect(listed.map((m) => m.folder), [folder]);
      expect(listed.first.audioToTranscribe, p.join(folder, 'audio.wav'));
      expect(listed.first.started, DateTime(2026, 11, 13, 11, 46));
    }

    test('an .m4a becomes a meeting with 16 kHz mono audio.wav and the meeting time', () async {
      checkMeeting(await importRecording(m4a, notes));
    }, skip: hasFfmpeg ? false : 'needs ffmpeg');

    test('a Pixel .zip download: the recording inside, not its transcript', () async {
      final zip = p.join(dir.path, 'Nov 13 at 11-46.zip');
      final txt = p.join(dir.path, 'Nov 13 at 11-46.txt');
      File(txt).writeAsStringSync('Speaker 1\n00:00 Hello there.\n');
      final enc = ZipFileEncoder()..create(zip);
      await enc.addFile(File(txt));
      await enc.addFile(File(m4a));
      await enc.close();
      File(zip).setLastModifiedSync(DateTime(2026, 12, 5, 21, 0));
      final folder = await importRecording(zip, notes);
      checkMeeting(folder);
      expect(File(p.join(folder, 'source.m4a')).existsSync(), isFalse);
    }, skip: hasFfmpeg ? false : 'needs ffmpeg');

    test('a file with no sound fails and leaves nothing behind', () async {
      final bad = p.join(dir.path, 'Nov 13 at 11-46.mp3');
      File(bad).writeAsStringSync('not audio');
      await expectLater(importRecording(bad, notes), throwsA(isA<StateError>()));
      expect(scanLibrary(notes), isEmpty);
      expect(Directory(p.join(notes, '.importing')).existsSync(), isFalse);
    }, skip: hasFfmpeg ? false : 'needs ffmpeg');
  });
}
