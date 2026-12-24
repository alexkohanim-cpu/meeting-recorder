// What a long recording needs: it goes on after a call, a dead microphone stream and a full disk, the
// speech models leave memory, and the library and sync do not read everything again and again.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/audio.dart';
import 'package:meeting_recorder/engine/file_hash.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/library_index.dart';
import 'package:meeting_recorder/engine/preview_text.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/preview.dart' show PreviewLine;
import 'package:meeting_recorder/engine/wav_writer.dart';
import 'package:meeting_recorder/record/recorder.dart';
import 'package:meeting_recorder/record/recording_log.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';

class _Mic implements AudioRecorder {
  final states = StreamController<RecordState>.broadcast(sync: true);
  StreamController<Uint8List>? sound;
  RecordConfig? config;
  int opened = 0, resumed = 0;
  bool callGoingOn = false, on = false, broken = false;
  Completer<void>? slow; // opening the microphone waits for this

  void hear([int samples = 1600]) => sound!.add(Uint8List(samples * 2)..fillRange(0, samples * 2, 40));

  @override
  Future<bool> hasPermission({bool request = true}) async => true;
  @override
  Future<List<InputDevice>> listInputDevices() async => const [InputDevice(id: 'built-in', label: 'Built-in')];
  @override
  Future<Stream<Uint8List>> startStream(RecordConfig c) async {
    await slow?.future;
    if (broken) throw StateError('no microphone');
    config = c;
    opened++;
    on = true;
    sound = StreamController<Uint8List>(sync: true);
    return sound!.stream;
  }

  @override
  Stream<RecordState> onStateChanged() => states.stream;
  @override
  Future<void> pause() async => states.add(RecordState.pause);
  @override
  Future<void> resume() async {
    resumed++;
    if (callGoingOn) throw StateError('in a call');
    states.add(RecordState.record);
  }

  @override
  Future<String?> stop() async {
    on = false;
    states.add(RecordState.stop);
    return null;
  }

  @override
  Future<void> dispose() async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late Directory notes;
  setUp(() => notes = Directory.systemTemp.createTempSync('synthetic-long-'));
  tearDown(() => notes.deleteSync(recursive: true));

  List<String> logged(String folder) => [
        for (final line in File(p.join(folder, RecordingLog.fileName)).readAsLinesSync()) (jsonDecode(line) as Map)['what'] as String,
      ];

  group('recorder', () {
    test('a call interrupts, the screen says so, and recording goes on after it', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: false);
      expect(await r.start(notes.path), isNull);
      expect(mic.config!.audioInterruption, AudioInterruptionMode.pauseResume);
      expect(mic.config!.audioRouteChange, AudioRouteChangeMode.follow);
      mic.hear(16000);
      expect(r.elapsed.value, 1);

      mic.states.add(RecordState.pause);
      expect(r.interrupted, isTrue);
      expect(r.note, contains('A call or another app'));
      mic.states.add(RecordState.record);
      expect(r.interrupted, isFalse);
      expect(r.note, startsWith('Recording from'));
      mic.hear(16000);
      final folder = (await r.stop())!;
      expect(readWav(p.join(folder, 'audio.wav')).samples.length, 32000);
      expect(logged(folder), containsAllInOrder(['started', 'interrupted', 'recording again', 'stopped']));
      r.dispose();
    });

    test('Pause and Resume are not mistaken for an interruption', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: false);
      await r.start(notes.path);
      await r.pause();
      expect(r.state, RecState.paused);
      expect(r.interrupted, isFalse);
      mic.callGoingOn = true;
      await r.resume();
      expect(r.state, RecState.paused, reason: 'the microphone did not come back');
      expect(r.note, contains('Press Resume'));
      mic.callGoingOn = false;
      await r.resume();
      expect(r.state, RecState.recording);
      await r.stop();
      r.dispose();
    });

    test('Pause during a call stays paused after it: nothing is recorded until Resume', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: false);
      addTearDown(r.dispose);
      expect(await r.start(notes.path), isNull);
      mic.hear();
      mic.states.add(RecordState.pause); // a call
      await r.pause();
      final before = r.seconds;
      mic.states.add(RecordState.record); // the call is over and the system starts the microphone
      mic.hear();
      expect(r.state, RecState.paused);
      expect(r.seconds, before);
      await r.resume();
      expect(r.state, RecState.recording);
      mic.hear();
      expect(r.seconds, greaterThan(before));
      await r.stop();
    });

    test('where Pause closes the microphone, nothing said during it reaches the recording', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: true);
      addTearDown(r.dispose);
      await r.start(notes.path);
      mic.hear();
      await r.pause();
      expect(mic.on, isFalse);
      mic.hear(); // still arriving from the old stream
      await r.resume();
      expect(r.state, RecState.recording);
      expect((mic.on, mic.opened), (true, 2));
      mic.hear();
      expect(readWav(p.join((await r.stop())!, 'audio.wav')).samples.length, 3200);
    });

    test('a stream that ended during a pause is opened again by Resume', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: false);
      addTearDown(r.dispose);
      await r.start(notes.path);
      await r.pause();
      mic.states.add(RecordState.stop);
      await r.resume();
      expect((r.state, mic.opened, mic.resumed), (RecState.recording, 2, 0));
      await r.stop();
    });

    for (final pause in [false, true]) {
      test('${pause ? 'Pause' : 'Stop'} while the microphone is being changed leaves it closed', () async {
        final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: false);
        addTearDown(r.dispose);
        await r.start(notes.path);
        mic.slow = Completer();
        await mic.sound!.close(); // the 2 s check opens it again, slowly
        await Future.delayed(const Duration(milliseconds: 2300));
        final done = pause ? r.pause() : r.stop();
        mic.slow!.complete();
        await done;
        expect(mic.on, isFalse);
        expect(r.state, pause ? RecState.paused : RecState.idle);
        if (!pause) return;
        expect(r.note, startsWith('Paused'));
        await r.resume();
        expect((r.state, mic.on), (RecState.recording, true));
        await r.stop();
      });
    }

    test('Stop while Resume is opening the microphone leaves it closed', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: true);
      addTearDown(r.dispose);
      await r.start(notes.path);
      await r.pause();
      mic.slow = Completer();
      final resuming = r.resume(), stopping = r.stop();
      mic.slow!.complete();
      await Future.wait([resuming, stopping]);
      expect((r.state, mic.on), (RecState.idle, false));
      mic.slow = null;
      expect(await r.start(notes.path), isNull); // and the next one starts
      expect(r.state, RecState.recording);
      await r.stop();
    });

    test('a recording that never started leaves nothing behind', () async {
      final mic = _Mic()..broken = true, r = Recorder(recorder: mic);
      addTearDown(r.dispose);
      expect(await r.start(notes.path), contains('Could not start'));
      expect(notes.listSync(), isEmpty);
      expect(r.busy, isFalse);
    });

    test('a folder that cannot be written says so when Record is pressed', () async {
      final mic = _Mic(), r = Recorder(recorder: mic);
      addTearDown(r.dispose);
      final file = File('${notes.path}/not-a-folder')..writeAsStringSync('');
      expect(await r.start(file.path), 'Could not start recording. Try again.');
      expect((r.busy, r.folder, mic.opened), (false, null, 0));
      expect(await r.start(notes.path), isNull); // and the next one starts
      await r.stop();
    });

    test('a microphone that does not start says what to do, not what the system said', () async {
      final mic = _Mic()..broken = true, r = Recorder(recorder: mic, closeToPause: true);
      addTearDown(r.dispose);
      expect(await r.start(notes.path),
          'Could not start recording. Check that a microphone is connected and no other app is using it, then press Record again.');
      expect((await r.testMic()).$2, startsWith('The microphone did not start. Connect it again'));
      mic.broken = false;
      await r.start(notes.path);
      await r.pause();
      mic.broken = true;
      await r.resume();
      expect(r.note, 'Could not start the microphone again. Press Resume to try once more, or Stop to keep what is recorded.');
      await r.stop();
    });

    test('a microphone stream that dies is opened again', () async {
      final mic = _Mic(), r = Recorder(recorder: mic, closeToPause: false);
      await r.start(notes.path);
      mic.hear();
      await mic.sound!.close(); // the platform ended it without a word
      await Future.delayed(const Duration(milliseconds: 2500)); // the next 2 s check
      expect(mic.opened, 2);
      mic.hear();
      expect(r.note, contains('stopped answering'));
      final folder = (await r.stop())!;
      expect(readWav(p.join(folder, 'audio.wav')).samples.length, 3200);
      r.dispose();
    });

    test('a recording cut short is reported once, with its length, and one still running is left alone', () async {
      final folder = Directory(p.join(notes.path, '2026-01-05_090000'))..createSync();
      File(p.join(folder.path, 'meeting.json')).writeAsStringSync('{"started":"2026-01-05T09:00:00","finished":false}');
      final wav = File(p.join(folder.path, 'audio.wav'))
        ..writeAsBytesSync([...WavWriter.header(0, 16000), ...List.filled(64000, 1)]);
      expect(recoverUnfinished(notes.path), isEmpty, reason: 'written to a moment ago');
      wav.setLastModifiedSync(DateTime.now().subtract(const Duration(minutes: 5)));
      final found = recoverUnfinished(notes.path);
      expect(found.single.seconds, 2);
      expect(readMeetingMetadata(folder.path), containsPair('interrupted', true));
      expect(recoverUnfinished(notes.path), isEmpty);
    });
  });

  test('live text: paragraphs end, and hours of talk stay a bounded amount of text', () {
    final live = PreviewText(longest: 100, most: 50);
    for (var i = 0; i < 5000; i++) {
      live.add(PreviewLine('Synthetic sentence number $i.', 'Jordan Lee'));
    }
    expect(live.lines, hasLength(50));
    expect(live.lines.every((l) => l.text.length < 140), isTrue);
    expect(live.lines.last.text, endsWith('number 4999.'));
  });

  group('library index', () {
    Directory meeting(String id, String title) {
      final d = Directory(p.join(notes.path, id))..createSync();
      File(p.join(d.path, 'audio.wav')).writeAsBytesSync(WavWriter.header(0, 16000));
      File(p.join(d.path, 'transcript.json')).writeAsStringSync(jsonEncode({'title': title, 'seconds': 1.0, 'turns': []}));
      return d;
    }

    test('reads only what changed, and lists the same meetings as a full scan', () async {
      final a = meeting('2026-01-05_090000', 'One');
      meeting('2026-01-06_090000', 'Two');
      final index = LibraryIndex(notes.path);
      expect(await index.refresh(), isTrue);
      final first = index.meetings;
      expect([for (final m in first) m.title], ['Two', 'One']);
      expect(await index.refresh(), isFalse);
      expect(identical(index.meetings, first), isTrue);

      File(p.join(a.path, 'transcript.json')).writeAsStringSync(jsonEncode({'title': 'One, renamed', 'seconds': 1.0, 'turns': []}));
      expect(await index.refresh(), isTrue);
      expect([for (final m in index.meetings) m.title], [for (final m in scanLibrary(notes.path)) m.title]);
      expect(identical(index.meetings.first, first.first), isTrue, reason: 'the other meeting is not read again');

      a.deleteSync(recursive: true);
      expect(await index.refresh(), isTrue);
      expect(index.meetings.single.title, 'Two');
    });

    test('a refresh asked for during another one sees what was written before it', () async {
      final index = LibraryIndex(notes.path);
      final early = index.refresh();
      meeting('2026-01-07_090000', 'Just written');
      await Future.wait([early, index.refresh(), index.refresh()]);
      expect(index.meetings.single.title, 'Just written');
    });
  });

  test('hash cache: unchanged files are not read again, changed ones are', () async {
    final file = File(p.join(notes.path, 'audio.wav'))..writeAsStringSync('first');
    final old = DateTime.now().subtract(const Duration(hours: 1));
    file.setLastModifiedSync(old);
    final store = File(p.join(notes.path, 'hashes.json'));
    final cache = HashCache(store);
    final first = await cache.read(file, 'm/audio.wav');
    expect(first.hash, (await hashFile(file.path)).hash);
    cache.save(complete: true);

    // Same size and time: the remembered hash answers, which shows the file was not read.
    file.writeAsStringSync('FIRST');
    file.setLastModifiedSync(old);
    expect((await HashCache(store).read(file, 'm/audio.wav')).hash, first.hash);
    // A new time: read again.
    file.setLastModifiedSync(old.add(const Duration(minutes: 1)));
    expect((await HashCache(store).read(file, 'm/audio.wav')).hash, isNot(first.hash));
    // Written just now: right, but not remembered.
    file.writeAsStringSync('fresh');
    final again = HashCache(store);
    await again.read(file, 'm/audio.wav');
    again.save(complete: true);
    expect((jsonDecode(store.readAsStringSync()) as Map)['files'], isEmpty);
  });

  test('levelling a stretch at a time gives the same samples as levelling the whole recording', () {
    final random = Random(7);
    for (final loud in [40, 900, 30000, 0]) {
      final q = Int16List.fromList([for (var i = 0; i < 50000; i++) loud == 0 ? 0 : random.nextInt(2 * loud) - loud]);
      final whole = normalize(toFloat(q)), parts = Levelled(q);
      expect(parts.length, q.length);
      for (final (a, b) in [(0, 50000), (123, 4567), (49999, 50000), (7, 7)]) {
        expect(parts.slice(a, b), whole.sublist(a, b));
      }
    }
  });

  test('the app\'s own WAV and one with extra chunks read the same', () {
    final q = Int16List.fromList([for (var i = 0; i < 999; i++) i * 7 - 3000]);
    final data = q.buffer.asUint8List();
    final plain = File(p.join(notes.path, 'a.wav'))..writeAsBytesSync([...WavWriter.header(data.length, 16000), ...data]);
    final head = WavWriter.header(data.length, 16000);
    final extra = File(p.join(notes.path, 'b.wav'))
      ..writeAsBytesSync([...head.sublist(0, 36), ...utf8.encode('LIST'), 4, 0, 0, 0, 1, 2, 3, 4, ...head.sublist(36), ...data]);
    final unfinished = File(p.join(notes.path, 'c.wav'))..writeAsBytesSync([...WavWriter.header(0, 16000), ...data]);
    for (final f in [plain, extra, unfinished]) {
      expect(readWav(f.path).samples, q);
      expect(readWav(f.path).rate, 16000);
    }
  });
}
