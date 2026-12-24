import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/ollama_recap.dart';
import 'package:meeting_recorder/ui/summary_model.dart';
import 'package:meeting_recorder/ui/summary_settings.dart';

class MadeUp extends Ollama {
  MadeUp(this.found);
  List<OllamaModel> found;
  @override
  Future<List<OllamaModel>> models() async => found;
}

class _Phone extends SummaryModel {
  @override
  bool get possible => false;
  @override
  Future<List<LocalModel>> installed() async => const [];
}

OllamaModel model(String name, int gigabytes) => OllamaModel(name, gigabytes * 1000000000);

void main() {
  final settings = SummaryModel.instance;
  final saved = <(String?, bool)>[];

  Future<void> open(WidgetTester tester, List<OllamaModel> found, {String? chosen, double text = 1, Brightness brightness = Brightness.light}) async {
    saved.clear();
    settings
      ..ollama = MadeUp(found)
      ..load(model: chosen, save: (model, automatic) => saved.add((model, automatic)));
    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData(brightness: brightness),
        builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
        home: Scaffold(
          body: Builder(builder: (context) => TextButton(onPressed: () => showSummarySettings(context), child: const Text('Open'))),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
  }

  tearDown(() => settings
    ..ollama = Ollama()
    ..load());

  final many = [model('made-up:20b', 14), model('huge:70b', 42), model('tiny:1b', 1), model('b:9b', 5), model('c:9b', 6)];

  testWidgets('choosing saves at once, and quick summary is one tap back', (tester) async {
    await open(tester, many);
    expect(find.text('Summary settings'), findsOneWidget);
    expect(find.text('14 GB · Suggested'), findsOneWidget);
    expect(find.text('Choose a model first.'), findsOneWidget);
    // Whoever picks a model wants its summaries: they come by themselves, and that is one tap to turn off.
    await tester.tap(find.text('made-up 20b'));
    await tester.pumpAndSettle();
    expect(settings.automatic, isTrue);
    await tester.tap(find.text('Write one after every transcript'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Quick summary'));
    await tester.pumpAndSettle();
    expect(saved, [('made-up:20b', true), ('made-up:20b', false), (null, false)]);
    expect(settings.automatic, isFalse);
  });

  testWidgets('other models wait behind one button', (tester) async {
    await open(tester, many, chosen: 'tiny:1b');
    expect(find.text('tiny 1b'), findsOneWidget);
    expect(find.text('huge 70b'), findsNothing);
    await tester.tap(find.text('Show 3 more'));
    await tester.pumpAndSettle();
    expect(find.text('huge 70b'), findsOneWidget);
  });

  testWidgets('a phone is not told to install a program it cannot run', (tester) async {
    final before = SummaryModel.instance;
    addTearDown(() => SummaryModel.instance = before);
    SummaryModel.instance = _Phone();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: Builder(builder: (context) => TextButton(onPressed: () => showSummarySettings(context), child: const Text('Open')))),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Ollama'), findsNothing);
    expect(find.textContaining('this computer'), findsNothing);
    expect(find.text('Look again'), findsNothing);
    expect(find.textContaining('needs a computer'), findsOneWidget);
  });

  testWidgets('without models it says how to get one, and looks again', (tester) async {
    await open(tester, []);
    expect(find.textContaining('install Ollama'), findsOneWidget);
    expect(find.byType(SwitchListTile), findsNothing);
    (settings.ollama as MadeUp).found = [model('made-up:20b', 14)];
    await tester.tap(find.text('Look again'));
    await tester.pumpAndSettle();
    expect(find.text('made-up 20b'), findsOneWidget);
  });

  testWidgets('a chosen model that is not there now is said, not forgotten', (tester) async {
    await open(tester, [], chosen: 'made-up:20b');
    expect(find.textContaining('Not found right now'), findsOneWidget);
    expect(find.textContaining('install Ollama'), findsNothing);
    expect(settings.chosen, 'made-up:20b');
  });

  for (final brightness in Brightness.values) {
    testWidgets('fits a narrow window with double-size text, ${brightness.name}', (tester) async {
      tester.view
        ..physicalSize = const Size(360, 640)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await open(tester, many, text: 2, brightness: brightness);
      expect(tester.takeException(), isNull);
      await tester.scrollUntilVisible(find.textContaining('not sent anywhere'), 100, scrollable: find.byType(Scrollable).last);
      expect(tester.takeException(), isNull);
      await expectLater(tester, meetsGuideline(textContrastGuideline));
      await expectLater(tester, meetsGuideline(androidTapTargetGuideline));
    });
  }
}
