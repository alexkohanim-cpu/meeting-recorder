// The windows behind the menu, on a small phone with double-size text: everything can be reached.
import 'dart:io';
import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/meeting_attachments.dart';
import 'package:meeting_recorder/engine/voices.dart';
import 'package:meeting_recorder/ui/devices_help.dart';
import 'package:meeting_recorder/ui/edit.dart';
import 'package:meeting_recorder/ui/meeting_attachments.dart';
import 'package:meeting_recorder/ui/names_dialog.dart';
import 'package:meeting_recorder/ui/you.dart';

void main() {
  late Directory root;
  setUp(() {
    root = Directory.systemTemp.createTempSync('windows-');
    Places.dataDirOverride = root.path;
    Places.configDirOverride = root.path;
  });
  tearDown(() {
    Places.dataDirOverride = null;
    Places.configDirOverride = null;
    root.deleteSync(recursive: true);
  });

  for (final (name, window, last) in [
    ('Voices', const VoicesDialog(), 'Folder:'),
    ('Names list', const NamesDialog(), 'No names yet.'),
    ('Using several devices', const DevicesHelp(), 'How this works'),
  ]) {
    testWidgets('$name fits', (t) async {
      t.view
        ..physicalSize = const Size(360, 740)
        ..devicePixelRatio = 1;
      addTearDown(t.view.reset);
      await t.pumpWidget(MaterialApp(
        home: MediaQuery(
          data: const MediaQueryData(size: Size(360, 740), textScaler: TextScaler.linear(2)),
          child: Scaffold(body: window),
        ),
      ));
      expect(t.takeException(), isNull);
      final page = find.byType(Scrollable).first;
      await t.scrollUntilVisible(find.textContaining(last), 200, scrollable: page);
      await t.drag(page, const Offset(0, -5000));
      await t.pumpAndSettle();
      expect(find.text('Done').hitTestable(), findsOneWidget);
      expect(t.getBottomLeft(find.textContaining(last)).dy, lessThanOrEqualTo(t.getTopLeft(find.text('Done')).dy));
    });
  }

  testWidgets('Files fits, title and all', (t) async {
    final semantics = t.ensureSemantics();
    t.view
      ..physicalSize = const Size(360, 740)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final meeting = Directory('${root.path}/meeting')..createSync();
    File('${meeting.path}/meeting.json').writeAsStringSync('{}');
    await t.runAsync(() => addMeetingAttachment(meeting.path, File('${root.path}/agenda.txt')..writeAsStringSync('Agenda'), displayName: 'agenda.txt'));
    await t.pumpWidget(MaterialApp(
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)), child: child!),
      home: Scaffold(body: MeetingAttachmentsButton(folder: meeting.path, canEdit: () => true, onChanged: () {})),
    ));
    await t.tap(find.text('Add or open files'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final title = t.renderObject<RenderParagraph>(find.text('Files'));
    expect(title.size.height, lessThan(title.text.style!.fontSize! * 2 * 2)); // one line
    expect(find.byTooltip('Remove agenda.txt'), findsOneWidget);
    expect(find.text('Add a file').hitTestable(), findsOneWidget);
    expect(find.textContaining(RegExp('ttach')), findsNothing);
    semantics.dispose();
  });

  testWidgets('Your name fits: every name to pick, and the button', (t) async {
    t.view
      ..physicalSize = const Size(360, 640)
      ..devicePixelRatio = 1;
    addTearDown(t.view.reset);
    final names = ['Jordan Lee', 'Sam Park', 'Riley Chen', for (var i = 4; i <= 12; i++) 'Volunteer $i'];
    String? answer;
    await t.pumpWidget(MaterialApp(
      builder: (context, child) =>
          MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: const TextScaler.linear(2)), child: child!),
      home: Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () async => answer = await askYourName(context, names), child: const Text('Open')))),
    ));
    await t.tap(find.text('Open'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    final last = find.widgetWithText(ChoiceChip, names.last);
    await t.ensureVisible(last);
    await t.pumpAndSettle();
    await t.tap(last);
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(answer, names.last);
  });

  testWidgets('Voices, Names list and Using several devices speak in short, plain sentences', (t) async {
    for (final window in [const VoicesDialog(), const NamesDialog(), const DevicesHelp()]) {
      await t.pumpWidget(MaterialApp(home: Scaffold(body: window)));
      if (window is DevicesHelp) {
        await t.ensureVisible(find.text('How this works'));
        await t.tap(find.text('How this works'));
        await t.pumpAndSettle();
      }
      for (final text in t.widgetList<Text>(find.byType(Text))) {
        expect(text.data ?? '', isNot(matches(RegExp('voice print|librar', caseSensitive: false))));
        for (final sentence in (text.data ?? '').split(RegExp(r'[.?!:] '))) {
          expect(sentence.split(' ').length, lessThanOrEqualTo(20), reason: sentence);
        }
      }
    }
  });

  testWidgets('a phone has no folder to choose for the voices', (t) async {
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: VoicesDialog(mobile: true))));
    expect(find.textContaining('older'), findsNothing); // folder, Folder
    expect(find.text('Import…'), findsOneWidget);
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: VoicesDialog(key: ValueKey('computer'), mobile: false))));
    expect(find.text('Use another folder…'), findsOneWidget);
  });
}
