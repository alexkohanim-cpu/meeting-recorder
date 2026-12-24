import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/ui/summary_upkeep.dart';

void main() {
  late Directory root;
  final now = DateTime(2026, 3, 1);

  setUp(() => root = Directory.systemTemp.createTempSync('upkeep-'));
  tearDown(() => root.deleteSync(recursive: true));

  Meeting meeting(DateTime started) {
    final name = '${isoDay(started)}_090000';
    final folder = Directory('${root.path}/$name')..createSync();
    File('${folder.path}/meeting.json').writeAsStringSync(jsonEncode({'started': started.toIso8601String()}));
    File('${folder.path}/transcript.json').writeAsStringSync(
      jsonEncode({
        'turns': [
          {'start': 0.0, 'end': 9.0, 'spk': 0, 'text': 'I will send the garden budget on Friday.'},
          {'start': 10.0, 'end': 19.0, 'spk': 0, 'text': 'We decided to open the garden in April.'},
        ],
        'names': {'0': 'Jordan Lee'},
      }),
    );
    return readMeeting(folder)!;
  }

  void age(Meeting of) {
    final notes = Map<String, dynamic>.from(readMeetingMetadata(of.folder)['recorderNotes'] as Map)..remove('revision');
    writeMeetingMetadataValue(of.folder, 'recorderNotes', notes);
    writeMeetingMetadataValue(of.folder, 'recorderNotesBeside', null); // that version kept no second copy
  }

  test('writes missing and older quick summaries, keeps edits, and leaves the rest alone', () async {
    final missing = meeting(DateTime(2026, 2, 27));
    final older = meeting(DateTime(2026, 2, 20));
    putMeetingNotes(older, generateMeetingNotes(older));
    editMeetingNotes(older, (notes) => notes!.copyWith(personalNotes: 'Bring gloves'));
    age(older);
    final current = meeting(DateTime(2026, 2, 10));
    putMeetingNotes(current, generateMeetingNotes(current));
    final before = File('${current.folder}/meeting.json').readAsStringSync();
    final newer = meeting(DateTime(2026, 2, 5));
    writeMeetingMetadataValue(newer.folder, 'recorderNotes', {'version': 2, 'future': true});
    final longAgo = meeting(DateTime(2025, 10, 1));

    final changed = await refreshQuickSummaries([missing, older, current, newer, longAgo], idle: () => true, now: now);

    expect(changed, 2);
    expect(readMeetingNotes(missing)!.revision, quickSummaryRevision);
    expect((readMeetingNotes(older)!.revision, readMeetingNotes(older)!.personalNotes), (quickSummaryRevision, 'Bring gloves'));
    expect(File('${current.folder}/meeting.json').readAsStringSync(), before);
    expect(readMeetingMetadata(newer.folder)['recorderNotes'], {'version': 2, 'future': true});
    expect(readMeetingNotes(longAgo), isNull);
  });

  test('what someone does in the same second stays', () async {
    final typed = meeting(DateTime(2026, 2, 27)), chosen = meeting(DateTime(2026, 2, 26));
    for (final each in [typed, chosen]) {
      putMeetingNotes(each, generateMeetingNotes(each));
      age(each);
    }
    var asked = 0;
    // Asked before each of the two is read, and again before each of the two summaries is saved.
    await refreshQuickSummaries([typed, chosen], now: now, idle: () {
      asked++;
      if (asked == 3) {
        editMeetingNotes(typed, (notes) => notes!.copyWith(personalNotes: 'Bring gloves'));
        addMeetingNote(typed, kind: MeetingNoteKind.decision, text: 'Buy a shed');
        setActionDone(typed, readFollowUps(typed).single.line.id, true);
      }
      if (asked == 4) {
        putMeetingNotes(chosen, generateMeetingNotes(chosen, template: MeetingNotesTemplate.training));
      }
      return true;
    });
    final notes = readMeetingNotes(typed)!;
    expect((notes.revision, notes.personalNotes), (quickSummaryRevision, 'Bring gloves'));
    expect(notes.shown.where((e) => e.text == 'Buy a shed'), hasLength(1));
    expect(readFollowUps(typed).single.done, isTrue);
    expect(readMeetingNotes(chosen)!.template, MeetingNotesTemplate.training);
  });

  test('writes a few at a time, and stops as soon as something else needs the computer', () async {
    final all = [for (var day = 20; day > 8; day--) meeting(DateTime(2026, 2, day))];
    int written() => all.where((m) => readMeetingNotes(m) != null).length;
    // Before a group is read, while it is being written, and before the next one.
    for (final (stopAt, expected) in [(4, 0), (6, 0), (8, 2), (11, 5)]) {
      for (final m in all) {
        writeMeetingMetadataValue(m.folder, 'recorderNotes', null);
      }
      var asked = 0;
      expect(await refreshQuickSummaries(all, idle: () => ++asked < stopAt, now: now), expected);
      expect((asked, written()), (stopAt, expected));
    }
    expect(await refreshQuickSummaries(all, idle: () => true, now: now), 7);
    expect(written(), 12);
  });

  test('one that cannot be written does not keep the others from theirs', () async {
    final all = [for (var day = 20; day > 17; day--) meeting(DateTime(2026, 2, day))];
    writeMeetingMetadataValue(all[1].folder, 'recorderNotes', {'version': 2, 'future': true});
    final done = <Meeting>[];
    expect(await refreshQuickSummaries(all, idle: () => true, now: now, onDone: done.add), 2);
    expect(done, all);
    expect(readMeetingMetadata(all[1].folder)['recorderNotes'], {'version': 2, 'future': true});
  });

  test('two devices write the same bytes, so sync finds no conflict', () async {
    final here = meeting(DateTime(2026, 2, 27));
    await refreshQuickSummaries([here], idle: () => true, now: now);
    final first = File('${here.folder}/meeting.json').readAsBytesSync();
    final again = meeting(DateTime(2026, 2, 27)); // the same files on another device
    await refreshQuickSummaries([again], idle: () => true, now: now.add(const Duration(days: 1)));
    expect(File('${again.folder}/meeting.json').readAsBytesSync(), first);
  });
}
