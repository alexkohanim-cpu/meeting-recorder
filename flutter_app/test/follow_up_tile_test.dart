import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_history.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/ui/follow_up_tile.dart';
import 'package:meeting_recorder/ui/you.dart';

final today = DateTime(2026, 1, 7); // a Wednesday

const plan = 'Send the garden plan to the whole team before the meeting.';

/// [said] at 1:12 by the second voice, who is called [name].
FollowUp item({String said = plan, String? name, bool guess = false, String? owner, DateTime? due, bool done = false}) =>
    FollowUp(
      Meeting('', DateTime(2026, 1, 5), 'Garden', 90, [
        {'start': 0.0, 'end': 60.0, 'spk': 0, 'text': 'The garden day is in May.'},
        {'start': 72.0, 'end': 80.0, 'spk': 1, 'text': said},
      ], {'0': 'Jordan Lee', '1': ?name}, {if (guess) '1': .7}),
      MeetingNoteExcerpt(
        id: 'one',
        kind: MeetingNoteKind.action,
        sourceText: said,
        start: 72,
        owner: owner,
        due: due,
        approved: true,
      ),
      done: done,
    );

/// "\uFFFC" stands for a name that is a button, or "You".
Finder says(String text) => find.text(text, findRichText: true);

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
        item: item(owner: 'Jordan Lee', due: DateTime(2026, 1, 5)),
        today: today,
        onDone: (value) => did.add('done $value'),
        onEdit: () => did.add('edit'),
        onRemove: () => did.add('remove'),
        onOpen: () => did.add('open'),
      ),
      text: 2,
    );
    expect(tester.takeException(), isNull);
    expect(says('Jordan Lee: $plan'), findsOneWidget);
    expect(says('Jan 5 · overdue · 1:12'), findsOneWidget, reason: 'the name is not said twice');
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
        item: item(name: 'Sam Park'),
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
    expect(says('Said by Sam Park · Budget review · Jan 5'), findsOneWidget);
    expect(tester.getSize(find.byType(IconButton)).shortestSide, greaterThanOrEqualTo(44));
    await tester.tap(find.text('Keep'));
    await tester.tap(find.text('Remove'));
    await tester.tap(find.byTooltip('Edit'));
    expect(did, ['keep', 'remove', 'edit']);
  });

  testWidgets('who has it comes first, in bold', (tester) async {
    await show(tester, FollowUpTile(item: item(owner: 'Sam Park'), today: today));
    final text = tester.widget<RichText>(says('Sam Park: $plan')).text;
    FontWeight? weight(int at) => text.getSpanForPosition(TextPosition(offset: at))!.style?.fontWeight;
    expect(weight('Sam'.length), FontWeight.w700);
    expect(weight('Sam Park: Send'.length), isNot(FontWeight.w700));
  });

  for (final (name, guess, shown, asks) in [
    (null, false, 'Speaker 2', 'Name speaker 2'),
    ('Sam Park', true, 'Sam Park?', 'Is this Sam Park?'),
  ]) {
    testWidgets('a tap on $shown asks who it is, and the rest of the line still opens the moment', (tester) async {
      final reader = tester.ensureSemantics();
      final did = <Object>[];
      for (final said in ["I'll order the paint for the library shelves.", 'We need to order the paint for the library shelves.']) {
        for (final large in [1.0, 2.0]) {
          did.clear();
          await show(
            tester,
            FollowUpTile(
              item: item(said: said, name: name, guess: guess),
              today: today,
              onDone: (_) {},
              onNameVoice: did.add,
              onOpen: () => did.add('open'),
            ),
            text: large,
          );
          expect(tester.takeException(), isNull);
          final button = find.ancestor(of: find.text(shown), matching: find.byType(InkWell)).first;
          await tester.tap(button);
          await tester.tap(find.textContaining('library shelves', findRichText: true));
          expect(did, [1, 'open']);
          expect(tester.getRect(button).height, greaterThanOrEqualTo(24));
          // It grows with the words around it, once: 14 or 12 points and the room between two lines.
          final line = said.startsWith('I') ? 14 * 1.4 : 16;
          expect(tester.getRect(find.text(shown)).height, closeTo(line * large, 1), reason: 'text x$large');
          expect(tester.getSemantics(button), isSemantics(label: asks, isButton: true, hasTapAction: true));
        }
      }
      reader.dispose();
    });
  }

  testWidgets('a screen reader hears who has it, once, on the tick box and on the line', (tester) async {
    final reader = tester.ensureSemantics();
    const promise = "I'll order the paint for the library shelves.";
    for (final (given, you, person) in [
      (item(said: promise, name: 'Sam Park'), null, 'Sam Park: '),
      (item(said: promise, name: 'Sam Park'), 'Sam Park', 'You: '),
      (item(said: promise, name: 'Sam Park', guess: true), 'Sam Park', 'Maybe Sam Park: '),
      (item(said: promise), 'Sam Park', 'Speaker 2: '),
    ]) {
      for (final onNameVoice in [null, (int _) {}]) {
        await show(
          tester,
          FollowUpTile(item: given, you: you, today: today, onDone: (_) {}, onOpen: () {}, onNameVoice: onNameVoice),
        );
        expect(tester.getSemantics(find.byType(Checkbox)), isSemantics(label: '$person$promise', hasCheckedState: true));
        expect(
          tester.getSemantics(find.byTooltip('Listen from here')),
          isSemantics(label: '$person$promise\n1:12', tooltip: 'Listen from here', isButton: true, hasTapAction: true),
        );
      }
    }
    // Nobody has it: who said it, again as one sentence.
    for (final (given, you, by) in [
      (item(name: 'Sam Park'), null, 'Said by Sam Park · 1:12'),
      (item(name: 'Sam Park'), 'Sam Park', 'Said by you\n · 1:12'),
      (item(name: 'Sam Park', guess: true), null, 'Maybe said by Sam Park · 1:12'),
    ]) {
      await show(tester, FollowUpTile(item: given, you: you, today: today, onDone: (_) {}, onOpen: () {}));
      expect(tester.getSemantics(find.byType(Checkbox)), isSemantics(label: plan));
      expect(tester.getSemantics(find.byTooltip('Listen from here')), isSemantics(label: '$plan\n$by'));
    }
    reader.dispose();
  });

  testWidgets('it says "You" on the screen, and the name in what someone copies from it', (tester) async {
    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') copied = (call.arguments as Map)['text'] as String;
      return null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null));
    Future<String?> copy(FollowUp item, {ValueChanged<int>? onNameVoice}) async {
      await show(
        tester,
        SelectionArea(key: UniqueKey(), child: FollowUpTile(item: item, you: 'Sam Park', today: today, onNameVoice: onNameVoice)),
      );
      await tester.pumpAndSettle();
      tester.state<SelectableRegionState>(find.byType(SelectableRegion)).selectAll();
      await tester.pump();
      Actions.invoke(tester.element(find.textContaining('the', findRichText: true).first), CopySelectionTextIntent.copy);
      await tester.pump();
      return copied;
    }

    const promise = "I'll order the paint for the library shelves.";
    expect(await copy(item(said: promise, name: 'Sam Park')), 'Sam Park: $promise');
    expect(find.text('You'), findsOneWidget);
    expect(await copy(item(name: 'Sam Park')), '${plan}Said by Sam Park');
    expect(find.text('you'), findsOneWidget);
    expect(await copy(item(said: promise), onNameVoice: (_) {}), 'Speaker 2: $promise');
  });

  testWidgets('"me" typed as the owner is saved as the name', (tester) async {
    addTearDown(() => You.instance = You());
    You.instance = You()..load(name: 'Jordan Lee');
    ({String text, String? owner, DateTime? due})? answer;
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async => answer = await askFollowUp(context, text: 'Call the office', today: today),
          child: const Text('Ask'),
        ),
      ),
    );
    for (final (typed, saved) in [('Me', 'Jordan Lee'), ('you', 'Jordan Lee'), ('Sam Park', 'Sam Park')]) {
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Owner'), typed);
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(answer!.owner, saved);
    }
  });

  testWidgets('"me" typed before the app knows who that is asks for the name, once', (tester) async {
    addTearDown(() => You.instance = You());
    ({String text, String? owner, DateTime? due})? answer;
    await show(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () async =>
              answer = await askFollowUp(context, text: 'Call the office', people: const ['Jordan Lee', 'Sam Park'], today: today),
          child: const Text('Ask'),
        ),
      ),
    );
    Future<void> me() async {
      answer = null;
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      await tester.enterText(find.widgetWithText(TextField, 'Owner'), 'Me');
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
    }

    You.instance = You()..load(ask: false); // "Don't ask again"
    await me();
    expect(answer!.owner, 'Me');

    You.instance = You()..load();
    await me();
    expect(find.text('Your name'), findsOneWidget);
    await tester.tap(find.text('Cancel').last);
    await tester.pumpAndSettle();
    expect((answer!.owner, You.instance.name), ('Me', null));

    await me();
    await tester.tap(find.text('Jordan Lee').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save').last);
    await tester.pumpAndSettle();
    expect((answer!.owner, You.instance.name), ('Jordan Lee', 'Jordan Lee'));
    await me();
    expect(answer!.owner, 'Jordan Lee');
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
