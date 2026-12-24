import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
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

  test('stops as soon as something else needs the computer', () async {
    final all = [for (var day = 20; day > 15; day--) meeting(DateTime(2026, 2, day))];
    var asked = 0;
    expect(await refreshQuickSummaries(all, idle: () => ++asked < 4, now: now), 1);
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
