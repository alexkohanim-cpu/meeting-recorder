// Opens the real app on the real notes folder (read only), scrolls the meeting list to the end, and
// checks every meeting the library holds gets a row and no row fails to build.
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/main.dart';
import 'package:meeting_recorder/ui/meeting_list.dart';
import 'package:meeting_recorder/ui/paths.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('every meeting has a row', (t) async {
    final errors = <String>[];
    final old = FlutterError.onError;
    FlutterError.onError = (d) => errors.add(d.exceptionAsString());
    final expected = scanLibrary((await Paths.resolve()).notes).map((m) => m.id).toSet();
    await t.pumpWidget(const MeetingRecorderApp());
    for (var i = 0; i < 30; i++) {
      await t.pump(const Duration(milliseconds: 100));
    }
    final seen = <String>{};
    final list = find.descendant(of: find.byType(MeetingList), matching: find.byType(Scrollable)).first;
    for (var i = 0; i < 40; i++) {
      for (final e in find.byType(MeetingRow).evaluate()) {
        seen.add((e.widget as MeetingRow).entry.id);
      }
      await t.drag(list, const Offset(0, -300));
      await t.pump(const Duration(milliseconds: 100));
    }
    FlutterError.onError = old;
    // ignore: avoid_print
    print('LIBRARY ${expected.length} ROWS ${seen.length} MISSING ${expected.difference(seen).toList()..sort()} ERRORS ${errors.take(3).toList()}');
    expect(seen, expected);
    expect(errors, isEmpty);
  });
}
