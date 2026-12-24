import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/bookmarks.dart';
import 'package:meeting_recorder/engine/flac.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';

import '../tool/demo_library.dart';

void main() {
  late Directory notes;
  late List<Meeting> meetings;
  final today = DateTime(2026, 12, 23);
  setUpAll(() {
    notes = Directory.systemTemp.createTempSync('demo-library-');
    makeDemoLibrary(notes, today);
    meetings = scanLibrary(notes.path);
  });
  tearDownAll(() => notes.deleteSync(recursive: true));

  test('the app reads every made-up meeting', () {
    expect(meetings, hasLength(demoMeetings.length));
    expect(meetings.where((m) => !m.ready).single.seconds, 8 * 60);
    for (final m in meetings.where((m) => m.ready)) {
      expect(m.turns, isNotEmpty, reason: m.title);
      expect(m.passageWords().last.last['w'], (m.turns.last['text'] as String).split(' ').last, reason: m.title);
      expect(m.turns.last['end'] as num, lessThan(m.seconds!), reason: m.title);
      expect(m.playable, isNotNull);
    }
    final long = meetings.firstWhere((m) => m.seconds == 62 * 60);
    expect(long.turns.length, inInclusiveRange(420, 480));
    expect(meetings.where((m) => m.guessed.length > m.automatic.length), hasLength(1));
    expect(meetings.where((m) => m.automatic.isNotEmpty), hasLength(1));
    expect(previousSeriesMeetings(meetings.firstWhere((m) => m.title.contains('glacier')), meetings), hasLength(2));
  });

  test('one summary looks written by a language model', () {
    final written = [for (final m in meetings) ?readMeetingNotes(m)].singleWhere((n) => n.overview != null);
    expect(written.model, isNotNull);
    expect(written.topics, hasLength(4));
    expect([for (final t in written.topics) t.start], [...[for (final t in written.topics) t.start]..sort()]);
  });

  test('follow-ups are overdue, due soon, without a day and done', () {
    final all = [for (final m in meetings) ...readFollowUps(m).where((f) => f.line.approved)];
    final open = [for (final f in all) if (!f.done) f.line];
    expect(all.every((f) => f.line.hasSource), isTrue);
    expect(open.where((e) => e.due?.isBefore(today) ?? false), isNotEmpty);
    expect(open.where((e) => e.due != null && !e.due!.isBefore(today) && e.due!.isBefore(DateTime(2026, 12, 30))), isNotEmpty);
    expect(open.where((e) => e.due == null), isNotEmpty);
    expect(all.where((f) => f.done), isNotEmpty);
    expect(meetings.where((m) => readMeetingNotes(m)?.personalNotes.isNotEmpty ?? false), hasLength(2));
    expect(meetings.expand((m) => readMeetingBookmarks(m.folder)).where((b) => b.note.isNotEmpty), hasLength(3));
  });

  test('the silent recording is as long as it says', () {
    final audio = readFlac(meetings.firstWhere((m) => m.seconds == 5 * 60).playable!);
    expect(audio.rate, 16000);
    expect(audio.samples, hasLength(5 * 60 * 16000));
    expect(audio.samples.every((s) => s == 0), isTrue);
  });
}
