import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/ui/meeting_history.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:path/path.dart' as p;

class _Player extends Player {
  double? requested;

  @override
  Future<void> load(String? file) async {
    path = file;
    length = 20;
  }

  @override
  Future<void> playFrom(double seconds) async {
    requested = seconds;
  }
}

void main() {
  testWidgets(
    'generate notes, follow a decision to playback, and find it in the library',
    (tester) async {
      tester.view.physicalSize = const Size(1100, 850);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final folder = Directory.systemTemp.createTempSync(
        'synthetic-workspace-',
      );
      addTearDown(() => folder.deleteSync(recursive: true));
      File(p.join(folder.path, 'audio.wav')).createSync();
      File(p.join(folder.path, 'transcript.json')).writeAsStringSync(
        jsonEncode({
          'seconds': 20.0,
          'title': 'Synthetic weekly review',
          'names': {'0': 'Jordan Lee'},
          'turns': [
            {
              'start': 1.0,
              'end': 4.0,
              'spk': 0,
              'text': 'Our main topic is library opening hours.',
            },
            {
              'start': 12.0,
              'end': 15.0,
              'spk': 0,
              'text': 'We agreed to extend library opening hours.',
            },
          ],
        }),
      );
      final meeting = readMeeting(folder)!;
      final player = _Player();
      void noop() {}
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: MeetingView(
              meeting: meeting,
              player: player,
              onTranscribe: noop,
              onChanged: noop,
              onDeleted: noop,
              onLearn: noop,
              onRespeak: noop,
              onAddSecond: noop,
              missingModels: const [],
              modelsFolder: folder.path,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Summary'), findsOneWidget);
      expect(find.text('Transcript'), findsOneWidget);
      expect(find.text('Files & links'), findsOneWidget);
      await tester.tap(find.text('Generate summary'));
      await tester.pumpAndSettle();
      expect(find.text('Library opening hours'), findsOneWidget);
      expect(find.text('Possible decisions'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, '0:12'));
      await tester.pumpAndSettle();
      expect(player.requested, 12);
      expect(find.text('Correct transcript words'), findsNothing);
      await tester.tap(find.text('Files & links'));
      await tester.pumpAndSettle();
      expect(find.text('Attachments'), findsOneWidget);
      expect(find.text('Match event'), findsOneWidget);

      (Meeting, double)? selected;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () => showLibraryReference(
                  context,
                  meetings: [meeting],
                  openPassage: (item, seconds) => selected = (item, seconds),
                ),
                child: const Text('Ask your meeting library'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Ask your meeting library'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byType(TextField),
        'When did we agree to extend library hours?',
      );
      await tester.tap(find.widgetWithText(TextButton, 'Search'));
      await tester.runAsync(() async {
        for (var attempt = 0; attempt < 80; attempt++) {
          await tester.pump(const Duration(milliseconds: 20));
          if (find
              .text('We agreed to extend library opening hours.')
              .evaluate()
              .isNotEmpty) {
            return;
          }
          await Future<void>.delayed(const Duration(milliseconds: 20));
        }
      });
      await tester.pumpAndSettle();
      expect(
        find.text('Meetings where the decision was recorded'),
        findsOneWidget,
      );
      await tester.tap(find.textContaining('Jordan Lee said'));
      await tester.pumpAndSettle();
      expect(selected?.$1.id, meeting.id);
      expect(selected?.$2, 12.0);
      player.dispose();
    },
  );
}
