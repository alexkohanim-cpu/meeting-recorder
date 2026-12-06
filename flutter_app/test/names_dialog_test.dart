// Names list…: the dialog lists the names, removes one, and clears them all.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/names_list.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/ui/names_dialog.dart';

void main() {
  testWidgets('lists, removes and clears names', (t) async {
    final lib = Directory.systemTemp.createTempSync('names-ui').path;
    addTearDown(() => Directory(lib).deleteSync(recursive: true));
    final saved = voices.Places.env;
    voices.Places.env = {...saved, 'MEETING_VOICES': lib};
    addTearDown(() => voices.Places.env = saved);
    addNames(['Jordan Lee', 'Sam Park', 'Riley Chen'], 'test');
    await t.pumpWidget(const MaterialApp(home: Scaffold(body: NamesDialog())));
    expect(find.text('Jordan Lee'), findsOneWidget);
    expect(find.text('Add from a file…'), findsOneWidget);
    await t.tap(find.widgetWithIcon(IconButton, Icons.close).first); // Jordan Lee, first in order
    await t.pump();
    expect(find.text('Jordan Lee'), findsNothing);
    expect(voices.staffNames(lib), ['Riley Chen', 'Sam Park']);
    await t.tap(find.text('Clear all'));
    await t.pumpAndSettle();
    await t.tap(find.text('Remove all'));
    await t.pumpAndSettle();
    expect(find.text('No names yet.'), findsOneWidget);
    expect(voices.staffNames(lib), isEmpty);
  });
}
