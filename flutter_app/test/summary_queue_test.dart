import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/quick_summary.dart';
import 'package:meeting_recorder/ui/summary_model.dart';
import 'package:meeting_recorder/ui/summary_queue.dart';

/// Writes when the test says so.
class _Writer implements SummaryWriter {
  final started = <String>[];
  Completer<void> go = Completer();
  bool failing = false;
  @override
  String get label => 'made-up';
  @override
  Future<MeetingNotes> summarize(Meeting meeting, MeetingNotes? previous, void Function(int, int) progress) async {
    started.add(meeting.title);
    await go.future;
    if (failing) throw const FormatException('made up');
    return MeetingNotes(sourceDigest: meetingNotesSourceDigest(meeting), template: MeetingNotesTemplate.general, excerpts: const [], overview: 'Written.', model: 'made-up');
  }

  @override
  void cancel() => go.completeError(StateError('stopped'));
}

class _Model extends SummaryModel {
  _Model(this.made);
  final _Writer made;
  @override
  SummaryWriter writer() => made;
}

Future<void> until(bool Function() done) async {
  for (var i = 0; i < 500 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(done(), isTrue);
}

void main() {
  late Directory notes;
  late _Writer writer;
  late _Model model;
  late SummaryQueue queue;
  var recording = false, transcribing = false, waits = 0;
  String? onScreen; // the folder of the meeting someone has open
  final finished = <(String, String?)>[];

  String meeting(String title) {
    final d = Directory('${notes.path}/$title')..createSync();
    File('${d.path}/transcript.json').writeAsStringSync(jsonEncode({
      'title': title,
      'turns': [
        {'spk': 0, 'start': 0.0, 'end': 5.0, 'text': 'We decided to move the workshop.'}
      ],
    }));
    return d.path;
  }

  setUp(() {
    notes = Directory.systemTemp.createTempSync('queue');
    recording = transcribing = false;
    onScreen = null;
    waits = 0;
    finished.clear();
    model = _Model(writer = _Writer())..load(model: 'made-up', automatic: true);
    queue = SummaryQueue(model: model, recording: () => recording, transcribing: () => transcribing, onDone: (m, error) => finished.add((m.title, error)), onWait: () => waits++, open: (folder) => folder == onScreen);
  });

  void rename(String folder, String name) {
    final file = File('$folder/transcript.json');
    file.writeAsStringSync(jsonEncode({...jsonDecode(file.readAsStringSync()) as Map, 'names': {'0': name}}));
  }
  tearDown(() {
    queue.dispose();
    notes.deleteSync(recursive: true);
  });

  test('waits for the transcript, then writes one after another', () async {
    final one = meeting('One'), two = meeting('Two');
    transcribing = true;
    queue
      ..add(one)
      ..add(two);
    await queue.look();
    expect(writer.started, isEmpty);
    transcribing = false;
    unawaited(queue.look());
    await until(() => writer.started.length == 1);
    writer.go.complete();
    await until(() => finished.length == 2);
    expect(finished, [('One', null), ('Two', null)]);
    expect(readMeetingNotes(readMeeting(Directory(two))!)!.overview, 'Written.');
  });

  test('a corrected name is in the summary after the meeting is closed, and only then', () async {
    writer.go.complete();
    final one = meeting('One'), quick = meeting('Quick');
    queue.add(one);
    await queue.look();
    expect(writer.started, ['One']);

    queue
      ..changed(one) // somebody only read it
      ..changed(quick); // no model wrote this one
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(writer.started, ['One']);

    onScreen = one;
    rename(one, 'Jordan Lee');
    queue.changed(one);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(writer.started, ['One'], reason: 'there may be more to correct');
    onScreen = null;
    queue.changed(one);
    await until(() => finished.length == 2);
    expect(writer.started, ['One', 'One']);
    final now = readMeeting(Directory(one))!;
    expect(readMeetingNotes(now)!.isStale(now), isFalse);
  });

  test('corrections made while it is being written are no error: it is written once more', () async {
    final one = meeting('One');
    queue.add(one);
    unawaited(queue.look());
    await until(() => writer.started.length == 1);
    onScreen = one;
    rename(one, 'Jordan Lee');
    writer.go.complete();
    await until(() => model.run == null);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(finished, isEmpty);
    expect(writer.started, hasLength(1));
    onScreen = null;
    // The page wrote its quick summary meanwhile; the real one is still to come.
    expect(await writeQuickSummary(one), isTrue);
    queue.changed(one);
    await until(() => finished.isNotEmpty);
    expect((finished.single, writer.started.length), (('One', null), 2));
  });

  test('a recording from another device gets a real summary too, once everything has arrived', () async {
    writer.go.complete();
    final here = meeting('Here');
    queue.arrived([here], settled: false); // the app has just been opened
    final phone = meeting('Phone'), told = meeting('Told');
    // Another computer wrote this one.
    final meant = readMeeting(Directory(told))!;
    saveMeetingNotes(meant, MeetingNotes(sourceDigest: meetingNotesSourceDigest(meant), template: MeetingNotesTemplate.general, excerpts: const [], overview: 'Theirs.', model: 'made-up'));
    queue.arrived([here, phone, told], settled: false);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(writer.started, isEmpty, reason: 'the other device may still be sending');
    queue.arrived([here, phone, told], settled: true);
    await until(() => finished.isNotEmpty);
    queue.arrived([here, phone, told], settled: true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(writer.started, ['Phone']);
    expect(readMeetingNotes(readMeeting(Directory(told))!)!.overview, 'Theirs.');
  });

  test('recordings from another device keep their quick summary when nobody asked for more', () async {
    model.load(model: 'made-up');
    queue.arrived([], settled: true);
    final phone = meeting('Phone');
    queue.arrived([phone], settled: true);
    model.load(model: 'made-up', automatic: true);
    queue.arrived([phone], settled: true);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(writer.started, isEmpty);
  });

  test('older meetings wait for new ones, are counted, and stop on request or when the model is gone', () async {
    final old = [for (var i = 1; i < 6; i++) meeting('Old $i')];
    queue.addOlder(old);
    await until(() => writer.started.length == 1);
    expect(queue.older, (done: 0, all: 5));
    queue.add(meeting('New'));
    writer.go.complete();
    await until(() => writer.started.length >= 3);
    expect(writer.started.take(3), ['Old 1', 'New', 'Old 2']);
    await until(() => queue.older == null);
    expect(writer.started, hasLength(6));

    // They have real summaries now: nothing to do.
    queue.addOlder(old);
    await until(() => queue.older == null);
    expect(writer.started, hasLength(6));

    for (final folder in old) {
      rename(folder, 'Sam Park');
    }
    writer.go = Completer();
    queue.addOlder(old);
    await until(() => writer.started.length == 7);
    queue.stopOlder();
    writer.go = Completer()..complete();
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect((queue.older, model.run, writer.started.length), (null, null, 7));
    finished.clear();

    writer.failing = true;
    queue.addOlder(old);
    await until(() => queue.older == null);
    expect(writer.started, hasLength(9), reason: 'two in a row is enough');
    expect(finished.map((f) => f.$2), [isNotNull], reason: 'said once');
  });

  test('makes way for a recording and starts again after it', () async {
    queue.add(meeting('One'));
    unawaited(queue.look());
    await until(() => writer.started.length == 1);
    recording = true;
    await queue.look();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(model.run, isNull);
    expect(finished, isEmpty);
    expect(writer.started, hasLength(1));
    recording = false;
    writer.go = Completer()..complete();
    unawaited(queue.look());
    await until(() => finished.isNotEmpty);
    expect(finished, [('One', null)]);
    expect(writer.started, ['One', 'One']);
  });

  test('one that someone asked for also waits for the recording and its transcript, then carries on', () async {
    model.choose('made-up', automatic: false);
    final asked = model.write(readMeeting(Directory(meeting('One')))!);
    await until(() => writer.started.length == 1);
    recording = true;
    await queue.look();
    expect((await asked, model.run, waits), (null, null, 1));
    recording = false;
    transcribing = true;
    await queue.look();
    expect(writer.started, hasLength(1));
    transcribing = false;
    writer.go = Completer()..complete();
    unawaited(queue.look());
    await until(() => finished.isNotEmpty);
    expect((finished.single, waits), (('One', null), 1));
    await queue.look();
    expect(writer.started, ['One', 'One']);
  });

  test('a meeting deleted while its summary is written is left without a word, and the next one starts', () async {
    final one = meeting('One');
    queue
      ..add(one)
      ..add(meeting('Two'));
    unawaited(queue.look());
    await until(() => writer.started.length == 1);
    Directory(one).deleteSync(recursive: true);
    final next = Completer<void>();
    final stopped = writer.go;
    scheduleMicrotask(() => writer.go = next);
    model.forget(one);
    expect(stopped.isCompleted, isTrue);
    await until(() => writer.started.length == 2);
    expect(writer.started.last, 'Two');
    expect(finished, [('One', null)]);
    next.complete();
    await until(() => finished.length == 2);
    expect(Directory(one).existsSync(), isFalse);

    final three = meeting('Three'); // gone without this app deleting it: a synced folder
    writer.go = Completer();
    queue.add(three);
    unawaited(queue.look());
    await until(() => writer.started.length == 3);
    Directory(three).deleteSync(recursive: true);
    writer.go.complete();
    await until(() => finished.length == 3);
    expect(finished.last, ('Three', null));
  });

  test('stopped by hand stays stopped, and nothing is written when it is turned off', () async {
    queue.add(meeting('One'));
    unawaited(queue.look());
    await until(() => writer.started.length == 1);
    model.stop();
    await until(() => finished.isNotEmpty);
    expect(writer.started, hasLength(1));
    model.choose('made-up', automatic: false);
    queue.add(meeting('Two'));
    await queue.look();
    expect(writer.started, hasLength(1));
  });
}
