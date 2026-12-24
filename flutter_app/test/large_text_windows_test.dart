// The windows behind the menu, on a small phone with double-size text: everything can be reached.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/voices.dart';
import 'package:meeting_recorder/ui/edit.dart';
import 'package:meeting_recorder/ui/names_dialog.dart';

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
    ('Voices', const VoicesDialog(), 'Keep it private'),
    ('Names list', const NamesDialog(), 'No names yet.'),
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
}
