import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/ui/follow_up_tile.dart';

final today = DateTime(2026, 1, 7); // a Wednesday

MeetingNoteExcerpt line({String? owner, DateTime? due}) => MeetingNoteExcerpt(
  id: 'one',
  kind: MeetingNoteKind.action,
  sourceText: 'Send the garden plan to the whole team before the meeting.',
  start: 72,
  owner: owner,
  due: due,
);

Future<void> show(WidgetTester tester, Widget child, {double text = 1}) async {
  tester.view.physicalSize = const Size(360, 740);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      builder: (context, page) => MediaQuery(
        data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)),
        child: page!,
      ),
      home: Scaffold(body: SingleChildScrollView(child: child)),
    ),
  );
}

void main() {
  test('says when something is due in plain words', () {
    expect(dueText(DateTime(2026, 1, 7), today), 'Today');
    expect(dueText(DateTime(2026, 1, 8), today), 'Tomorrow');
    expect(dueText(DateTime(2026, 1, 9), today), 'Fri, Jan 9');
    expect(dueText(DateTime(2026, 1, 5), today), 'Jan 5 · overdue');
    expect(dueText(DateTime(2027, 1, 5), today), 'Tue, Jan 5, 2027');
    expect(dueText(DateTime(2027, 1, 5), DateTime(2026, 12, 23, 18)), 'Tue, Jan 5');
  });

  testWidgets('a kept line can be ticked, opened, edited and removed', (tester) async {
    final did = <String>[];
    await show(
      tester,
      FollowUpTile(
        line: line(owner: 'Jordan Lee', due: DateTime(2026, 1, 5)),
        done: false,
        today: today,
        onDone: (value) => did.add('done $value'),
        onEdit: () => did.add('edit'),
        onRemove: () => did.add('remove'),
        onOpen: () => did.add('open'),
      ),
      text: 2,
    );
    expect(tester.takeException(), isNull);
    expect(find.text('Jordan Lee · Jan 5 · overdue · 1:12', findRichText: true), findsOneWidget);
    expect(tester.getSize(find.byType(PopupMenuButton<VoidCallback>)).height, greaterThanOrEqualTo(44));
    await tester.tap(find.byType(Checkbox));
    await tester.tap(find.textContaining('1:12', findRichText: true));
    await tester.tap(find.byTooltip('Edit or remove'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Remove'));
    await tester.pumpAndSettle();
    expect(did, ['done true', 'open', 'remove']);
  });

  testWidgets('a suggested line asks to keep, remove or correct it', (tester) async {
    final did = <String>[];
    await show(
      tester,
      FollowUpTile(
        line: line(),
        done: false,
        today: today,
        from: 'Budget review · Jan 5',
        onKeep: () => did.add('keep'),
        onRemove: () => did.add('remove'),
        onEdit: () => did.add('edit'),
      ),
      text: 2,
    );
    expect(tester.takeException(), isNull);
    expect(find.byType(Checkbox), findsNothing);
    expect(find.text('Budget review · Jan 5'), findsOneWidget);
    expect(tester.getSize(find.byType(IconButton)).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(find.text('Keep'));
    await tester.tap(find.text('Remove'));
    await tester.tap(find.byTooltip('Edit'));
    expect(did, ['keep', 'remove', 'edit']);
  });

  testWidgets('the day of next week can be read when it is chosen, also with large text', (tester) async {
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => askFollowUp(context, due: DateTime(2026, 1, 12), today: today),
          child: const Text('Ask'),
        ),
      ),
      text: 1.4,
    );
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    final label = tester.renderObject<RenderParagraph>(
      find.descendant(of: find.text('Next week (Mon, Jan 12)'), matching: find.byType(RichText)),
    );
    expect(label.didExceedMaxLines, isFalse);
    expect(label.size.height, greaterThanOrEqualTo(label.textSize.height));
  });

  testWidgets('the edit dialog offers people and days, and fits a narrow screen', (tester) async {
    ({String text, String? owner, DateTime? due})? answer;
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => answer = await askFollowUp(
            context,
            text: 'Send the plan',
            owner: 'Sam Park',
            people: const ['Jordan Lee', 'Sam Park'],
            today: today,
          ),
          child: const Text('Ask'),
        ),
      ),
      text: 2,
    );
    await tester.tap(find.text('Ask'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    Future<void> tap(String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('Jordan Lee');
    await tap('Friday');
    await tap('Save');
    expect(answer, (text: 'Send the plan', owner: 'Jordan Lee', due: DateTime(2026, 1, 9)));

    await tap('Ask');
    await tap('Next week (Mon, Jan 12)');
    await tap('No date');
    await tester.enterText(find.widgetWithText(TextField, 'What to do'), ' ');
    await tester.pump();
    expect(tester.widget<FilledButton>(find.byType(FilledButton)).onPressed, isNull);
    await tester.enterText(find.widgetWithText(TextField, 'What to do'), 'Call the office');
    await tester.enterText(find.widgetWithText(TextField, 'Owner'), '');
    await tester.pump();
    await tap('Save');
    expect(answer, (text: 'Call the office', owner: null, due: null));
  });
}
