// The whole window over a made-up library, with the microphone plugin answered by the test.
// It uses the folders the app would, so it runs only where they are scratch ones (Linux):
//   MEETING_NOTES_DIR=/tmp/x/notes XDG_CONFIG_HOME=/tmp/x/config XDG_DATA_HOME=/tmp/x/data flutter test test/home_page_test.dart
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/semantics.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/model_download.dart';
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/recognizer.dart' show missingModels;
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/record/recorder.dart';
import 'package:meeting_recorder/sync/voice_sync.dart';
import 'package:meeting_recorder/ui/home.dart';
import 'package:meeting_recorder/ui/meeting_list.dart';
import 'package:meeting_recorder/ui/meeting_notes.dart' show MeetingSummary;
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:meeting_recorder/ui/record_bar.dart';
import 'package:meeting_recorder/ui/recording_panel.dart';
import 'package:meeting_recorder/ui/theme.dart';
import 'package:path/path.dart' as p;
import 'package:record/record.dart';
import 'scratch_folders.dart';

/// A microphone that opens and stays silent.
class _Mic extends RecordPlatform {
  @override
  Future<void> create(String id) async {}
  @override
  Future<bool> hasPermission(String id, {bool request = true}) async => true;
  @override
  Future<List<InputDevice>> listInputDevices(String id) async => const [InputDevice(id: 'built-in', label: 'Built-in')];
  @override
  Future<Stream<Uint8List>> startStream(String id, RecordConfig config) async => const Stream.empty();
  @override
  Stream<RecordState> onStateChanged(String id) => const Stream.empty();
  @override
  Future<String?> stop(String id) async => null;
  @override
  Future<void> dispose(String id) async {}
  @override
  dynamic noSuchMethod(Invocation i) => super.noSuchMethod(i);
}

/// Isolates and files need real time; frames need a pump.
Future<void> settle(WidgetTester t, bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await t.pump(const Duration(milliseconds: 20));
  }
  expect(done(), isTrue);
}

Future<Recorder> open(WidgetTester t, Size size) async {
  await t.binding.setSurfaceSize(size);
  addTearDown(() => t.binding.setSurfaceSize(null));
  t.binding.defaultBinaryMessenger.setMockMethodCallHandler(const MethodChannel('com.llfbandit.record/messages'),
      (call) async => call.method == 'listInputDevices' ? <Object>[] : null);
  await t.pumpWidget(MaterialApp(theme: appTheme(Brightness.light), home: const HomePage()));
  await settle(t, () => find.byType(RecordBar).evaluate().isNotEmpty && find.text('Opening your meetings…').evaluate().isEmpty);
  return t.widget<RecordBar>(find.byType(RecordBar)).recorder;
}

Future<void> ctrl(WidgetTester t, LogicalKeyboardKey key) async {
  await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
  await t.sendKeyEvent(key);
  await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
  await t.pump();
}

/// Its timers stop with it.
Future<void> close(WidgetTester t) async {
  await t.pumpWidget(const SizedBox());
  await t.pump(const Duration(seconds: 1));
}

void main() {
  final env = ownFolders('home_page');
  final skip = !Platform.isLinux ||
      ['MEETING_NOTES_DIR', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME'].any((name) => !(env[name] ?? '').startsWith('/tmp/'));
  final notes = Directory(env['MEETING_NOTES_DIR'] ?? '');

  setUpAll(() async {
    Player.startSound = () async => throw StateError('no sound here');
    if (!skip) await VoiceSync.instance.start(); // its timer lives as long as the app, not one test
  });
  setUp(() {
    if (skip) return;
    if (notes.existsSync()) notes.deleteSync(recursive: true);
    notes.createSync(recursive: true);
    for (var i = 0; i < 12; i++) {
      final day = DateTime.now().subtract(Duration(days: i)).toIso8601String().substring(0, 10);
      final d = Directory('${notes.path}/${day}_090000')..createSync();
      File('${d.path}/transcript.json').writeAsStringSync(jsonEncode({
        'title': 'Meeting $i',
        'seconds': 60.0,
        'turns': [
          {'spk': 0, 'start': 3.0, 'end': 5.0, 'text': i == 7 ? 'The projector is new.' : 'Hello there.'}
        ],
      }));
      if (i < 2) addMeetingNote(readMeeting(d)!, kind: MeetingNoteKind.action, text: 'Order the chairs');
    }
  });

  testWidgets('a screen reader hears what Test mic does on its button, not on the whole window', (t) async {
    final semantics = t.ensureSemantics();
    await open(t, const Size(1100, 800));
    final said = <String>[];
    bool look(SemanticsNode node) {
      final data = node.getSemanticsData();
      if (data.tooltip == 'Records 5 seconds and plays them back') said.add(data.label);
      node.visitChildren(look);
      return true;
    }

    var top = t.getSemantics(find.byType(RecordBar));
    while (top.parent != null) {
      top = top.parent!;
    }
    look(top);
    expect(said, ['Test mic']);
    await close(t);
    semantics.dispose();
  }, skip: skip);

  testWidgets('wide: follow-ups, menu, search opens the meeting at what was looked for', (t) async {
    final recorder = await open(t, const Size(1100, 800));
    expect(find.text('Follow-ups · 2'), findsOneWidget);
    expect(find.text('Choose a meeting'), findsOneWidget);

    final rebuilt = <Type>[];
    debugOnRebuildDirtyWidget = (e, _) => rebuilt.add(e.widget.runtimeType);
    // ignore: invalid_use_of_protected_member, invalid_use_of_visible_for_testing_member
    recorder.notifyListeners();
    await t.pump();
    debugOnRebuildDirtyWidget = null;
    expect(rebuilt, contains(RecordBar));
    expect(rebuilt.where((w) => w == MeetingRow || w == MeetingList || w == ListTile), isEmpty);

    await t.tap(find.byTooltip('More'));
    await t.pumpAndSettle();
    expect(find.text('Summary settings…'), findsOneWidget);
    expect(find.text('Voices…'), findsOneWidget);
    await t.tap(find.text('Keyboard shortcuts'));
    await t.pumpAndSettle();
    expect(find.text('Ctrl+K'), findsOneWidget);
    expect(find.text('Mark this moment'), findsOneWidget);
    await t.tap(find.text('Close'));
    await t.pumpAndSettle();

    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyK);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await t.pump();
    t.testTextInput.enterText('projector');
    await settle(t, () => find.text('1 meeting').evaluate().isNotEmpty);
    expect(find.byType(MeetingRow), findsOneWidget);
    await t.testTextInput.receiveAction(TextInputAction.search); // Enter opens the first one
    await settle(t, () => find.byType(MeetingView).evaluate().isNotEmpty);
    final view = t.widget<MeetingView>(find.byType(MeetingView));
    expect((view.meeting.title, view.find), ('Meeting 7', 'projector'));
    expect(find.byType(FocusScope).evaluate().where((e) => (e.widget as FocusScope).focusNode?.hasFocus ?? false).map((e) => e.widget),
        contains(t.widget(find.ancestor(of: find.byType(MeetingView), matching: find.byType(FocusScope)).first)),
        reason: "the meeting's own shortcuts come first");
    expect(find.text('Follow-ups · 2'), findsNothing, reason: 'a search shows only what it found');
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('the follow-ups open on the person chosen last, also after the app was closed', (t) async {
    final newest = (notes.listSync()..sort((a, b) => a.path.compareTo(b.path))).last as Directory;
    addMeetingNote(readMeeting(newest)!, kind: MeetingNoteKind.action, text: 'Call the office', owner: 'Sam Park');
    Future<void> list() async {
      await t.tap(find.textContaining('Follow-ups · '));
      await t.pumpAndSettle();
    }

    await open(t, const Size(1100, 800));
    await list();
    await t.tap(find.widgetWithText(ChoiceChip, 'Sam Park'));
    await t.pumpAndSettle();
    await close(t);
    await open(t, const Size(1100, 800));
    await list();
    expect(find.text('No date (1)'), findsOneWidget);
    await t.tap(find.widgetWithText(ChoiceChip, 'Everyone'));
    await t.pumpAndSettle();
    expect(find.text('No date (3)'), findsOneWidget);
    await close(t);
  }, skip: skip);

  testWidgets('who you are: asked once, kept after the app was closed, and changed under More', (t) async {
    final folders = [for (final d in notes.listSync().cast<Directory>()) d]..sort((a, b) => b.path.compareTo(a.path));
    // Jordan Lee is in four meetings, Sam Park in one.
    for (final (i, said) in const [(2, "I'll send the permit form."), (3, "I'll call the painter."), (4, 'Good morning.'), (5, 'Good morning.')]) {
      File('${folders[i].path}/transcript.json').writeAsStringSync(jsonEncode({
        'title': 'Meeting $i',
        'seconds': 60.0,
        'turns': [
          {'spk': i == 3 ? 1 : 0, 'start': 3.0, 'end': 5.0, 'text': said},
          {'spk': 0, 'start': 6.0, 'end': 7.0, 'text': 'Thanks.'},
        ],
        'names': {'0': 'Jordan Lee', if (i == 3) '1': 'Sam Park'},
      }));
      final m = readMeeting(folders[i])!, made = generateMeetingNotes(m);
      saveMeetingNotes(m, made.copyWith(excerpts: [
        for (final line in made.excerpts) line.kind == MeetingNoteKind.action ? line.copyWith(approved: true) : line,
      ]));
    }
    final file = File('${env['XDG_CONFIG_HOME']}/meeting-recorder/flutter-settings.json');
    Map<String, dynamic> settings() => jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
    addTearDown(() => file.existsSync() ? file.writeAsStringSync(jsonEncode(settings()..remove('your_name')..remove('your_name_ask'))) : null);
    Future<void> says(String button, String hint, List<String> lines) async {
      await settle(t, () => find.text(button).evaluate().isNotEmpty);
      expect(find.byTooltip(hint), findsOneWidget);
      for (final line in lines) {
        await settle(t, () => find.text(line).evaluate().isNotEmpty);
      }
    }

    Future<void> window() async {
      await t.tap(find.byTooltip('More'));
      await t.pumpAndSettle();
      await t.tap(find.text('Your name…'));
      await t.pumpAndSettle();
    }

    await open(t, const Size(1100, 1600));
    await says('Follow-ups · 4', '4 still open from all meetings', ['Jordan Lee: Send the permit form', 'Sam Park: Call the painter']);
    await t.tap(find.text('Follow-ups · 4'));
    await t.pumpAndSettle();
    expect(find.text('Are you Jordan Lee?'), findsOneWidget);
    await t.tap(find.text('Yes'));
    await t.pumpAndSettle();
    expect((settings()['your_name'], settings()['your_name_ask']), ('Jordan Lee', false));
    await t.tap(find.descendant(of: find.byType(Dialog), matching: find.byType(CloseButton)));
    await t.pumpAndSettle();
    const mine = '1 for you and 2 with no name yet. Someone else has 1.';
    await says('Follow-ups · 3', mine, ['To do: Send the permit form', 'Sam Park: Call the painter']);
    await close(t);

    await open(t, const Size(1100, 1600));
    await says('Follow-ups · 3', mine, ['To do: Send the permit form']);
    await t.tap(find.text('Follow-ups · 3'));
    await t.pumpAndSettle();
    expect(find.text('Are you Jordan Lee?'), findsNothing);
    expect(t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, 'Yours')).selected, isTrue);
    await t.tap(find.descendant(of: find.byType(Dialog), matching: find.byType(CloseButton)));
    await t.pumpAndSettle();

    await window();
    await t.tap(find.widgetWithText(ChoiceChip, 'Sam Park'));
    await t.pump();
    await t.tap(find.text('Save'));
    await t.pumpAndSettle();
    expect(settings()['your_name'], 'Sam Park');
    await says('Follow-ups · 3', mine, ['Jordan Lee: Send the permit form', 'To do: Call the painter']);

    await window();
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), '');
    await t.pump();
    await t.tap(find.text('Remove my name'));
    await t.pumpAndSettle();
    expect(settings().containsKey('your_name'), isFalse);
    await says('Follow-ups · 4', '4 still open from all meetings', ['Sam Park: Call the painter']);
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('Enter right after the last letter opens the first result', (t) async {
    await open(t, const Size(1100, 800));
    await t.enterText(find.byType(TextField), 'projector');
    await t.testTextInput.receiveAction(TextInputAction.search);
    await settle(t, () => find.byType(MeetingView).evaluate().isNotEmpty);
    expect(t.widget<MeetingView>(find.byType(MeetingView)).meeting.title, 'Meeting 7');
    await close(t);
  }, skip: skip);

  testWidgets('the same result opened again goes back to the words, also from the summary', (t) async {
    await open(t, const Size(1100, 800));
    await t.enterText(find.byType(TextField), 'projector');
    await settle(t, () => find.text('1 meeting').evaluate().isNotEmpty);
    await t.tap(find.byType(MeetingRow));
    await settle(t, () => find.byType(Passage).evaluate().isNotEmpty);
    await t.tap(find.widgetWithText(ChoiceChip, 'Summary'));
    await t.pump();
    expect(find.byType(Passage), findsNothing);
    await t.tap(find.byType(MeetingRow));
    await settle(t, () => find.byType(Passage).evaluate().isNotEmpty);
    expect(find.text('1 of 1'), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('meetings without a summary, or with one from an earlier version, get one without being opened', (t) async {
    await open(t, const Size(1100, 800));
    MeetingNotes? of(int day) {
      final name = DateTime.now().subtract(Duration(days: day)).toIso8601String().substring(0, 10);
      return readMeetingNotes(readMeeting(Directory('${notes.path}/${name}_090000'))!);
    }
    expect(of(11), isNull);
    await settle(t, () => of(11) != null);
    expect([for (var day = 0; day < 12; day++) of(day)?.revision], everyElement(quickSummaryRevision));
    expect(of(0)!.shown.where((line) => line.added).single.text, 'Order the chairs');
    await close(t);
  }, skip: skip);

  final models = Directory('${env['MEETING_DATA'] ?? '${env['XDG_DATA_HOME']}/meeting-recorder'}/models');

  /// The names of the speech models, without the models.
  void putModels() {
    for (final m in modelFiles) {
      File(m.proof == null ? '${models.path}/${m.name}' : '${models.path}/${m.name}/${m.proof}').createSync(recursive: true);
    }
    for (final file in missingModels(models.path)) {
      File('${models.path}/$file').createSync(recursive: true);
    }
  }

  testWidgets('recordings left without a transcript are offered in one line, and written one after the other', (t) async {
    putModels();
    addTearDown(() => models.deleteSync(recursive: true));
    final earlier = DateTime.now().subtract(const Duration(minutes: 5));
    Directory recording(int daysAgo, String time, {DateTime? written}) {
      final day = DateTime.now().subtract(Duration(days: daysAgo)).toIso8601String().substring(0, 10);
      final folder = Directory('${notes.path}/${day}_$time')..createSync();
      File('${folder.path}/audio.wav')
        ..writeAsBytesSync(wavBytes(List.filled(1600, .1)))
        ..setLastModifiedSync(written ?? earlier);
      return folder;
    }
    final two = [recording(1, '100000'), recording(2, '100000')];
    recording(40, '100000'); // too long ago to bring up again
    final elsewhere = recording(3, '100000'); // another computer is writing this one
    File('${elsewhere.path}/.working').writeAsStringSync(jsonEncode({'pid': 1, 'host': 'another-computer', 'what': 'transcribing'}));
    recording(3, '110000', written: DateTime.now().add(const Duration(seconds: 6))); // still being recorded in another window

    for (final size in const [Size(1100, 800), Size(360, 640)]) {
      await open(t, size);
      await settle(t, () => find.text('2 recordings have no transcript yet.').evaluate().isNotEmpty);
      expect(t.takeException(), isNull);
      if (size.width < 720) break;
      await t.tap(find.descendant(of: find.byType(MeetingList), matching: find.byTooltip('Close')));
      await t.pump();
      expect(find.textContaining('no transcript yet.'), findsNothing);
      await close(t);
    }
    final home = t.state(find.byType(HomePage)) as dynamic;
    await t.tap(find.text('Write them now'));
    await settle(t, () {
      expect((home.jobs as Map).length, lessThan(2), reason: 'one after the other');
      return (home.errors as Map).length == 2; // there is no speech engine in a test
    });
    expect((home.errors as Map).keys.toSet(), {for (final d in two) d.path.split('/').last});
    await t.pump();
    expect(find.textContaining('no transcript yet.'), findsNothing, reason: 'each says on its own page what went wrong');
    await close(t);
  }, skip: skip);

  testWidgets('a recording made before the speech models are here waits for them, without an error', (t) async {
    final folder = Directory('${notes.path}/${DateTime.now().toIso8601String().substring(0, 10)}_235900')..createSync();
    File('${folder.path}/audio.wav').writeAsBytesSync(const []);
    if (models.existsSync()) models.deleteSync(recursive: true);
    addTearDown(() => models.existsSync() ? models.deleteSync(recursive: true) : null);
    await open(t, const Size(1100, 800));
    final home = t.state(find.byType(HomePage)) as dynamic;
    final made = readMeeting(folder)!;
    await settle(t, () => (home.meetings as List).any((m) => m.id == made.id));
    home.openMeetingReference(made, null);
    unawaited(home.transcribeMeeting(made) as Future<void>); // what Stop does
    await settle(t, () => (home.jobs as Map).isEmpty);
    expect(home.errors, isEmpty);
    final button = find.descendant(of: find.byType(MeetingView), matching: find.widgetWithText(FilledButton, 'Download models'));
    await settle(t, () => button.evaluate().isNotEmpty);
    expect(find.textContaining('The transcript failed'), findsNothing);

    // The download ends: the transcript starts by itself. (There is no speech engine in a test, so it fails.)
    putModels();
    unawaited(home.getModels() as Future<void>);
    await settle(t, () => (home.errors as Map).containsKey(made.id));
    await close(t);
  }, skip: skip);

  testWidgets("a phone without the speech models: a meeting's own page has the download", (t) async {
    final folder = Directory('${notes.path}/${DateTime.now().toIso8601String().substring(0, 10)}_235900')..createSync();
    File('${folder.path}/audio.wav').writeAsBytesSync(const []);
    if (models.existsSync()) models.deleteSync(recursive: true);
    addTearDown(() => models.existsSync() ? models.deleteSync(recursive: true) : null);
    await open(t, const Size(360, 640));
    final home = t.state(find.byType(HomePage)) as dynamic;
    home.openMeetingReference(readMeeting(folder)!, null);
    await t.pumpAndSettle();
    final button = find.widgetWithText(FilledButton, 'Download models');
    expect(button, findsOneWidget);
    expect(find.text('Finish transcript'), findsNothing);
    expect(t.takeException(), isNull);

    void downloading(double? part) => home.setState(() {
          home.allJob = part == null ? null : 'Downloading speech models';
          home.allFraction = part;
        });
    downloading(.4);
    await t.pump();
    expect(find.text('Downloading speech models… 40%'), findsOneWidget);
    expect(button, findsNothing);
    downloading(null);
    await t.pump();

    putModels(); // nothing left to fetch: the download ends at once, and this meeting's transcript starts by itself
    await t.ensureVisible(button);
    await t.pump();
    await t.tap(button);
    await settle(t, () => (home.errors as Map).containsKey(folder.path.split('/').last));
    await close(t);
  }, skip: skip);

  testWidgets('a damaged transcript is written again from the recording, and the damaged file is kept', (t) async {
    putModels();
    addTearDown(() => models.deleteSync(recursive: true));
    final folders = [for (final d in notes.listSync()) d.path]..sort(), folder = folders.last, silent = folders[10];
    const torn = '{"title": "Garden day", "turns": [{"spk": 0, "sta';
    for (final f in [folder, silent]) {
      File('$f/transcript.json').writeAsStringSync(torn);
    }
    File('$folder/transcript.md').writeAsStringSync('Jordan Lee: Hello there.');
    File('$folder/transcript-damaged.json').writeAsStringSync('an earlier one');
    File('$folder/audio.wav').writeAsBytesSync(wavBytes(List.filled(1600, .1)));

    await open(t, const Size(1100, 800));
    final home = t.state(find.byType(HomePage)) as dynamic, id = folder.split('/').last;
    final button = find.widgetWithText(FilledButton, 'Write the transcript again');
    home.openMeetingReference(readMeeting(Directory(silent))!, null);
    await t.pumpAndSettle();
    expect(find.textContaining('There is no recording here'), findsOneWidget);
    expect(button, findsNothing);
    home.openMeetingReference(readMeeting(Directory(folder))!, null);
    await t.pumpAndSettle();
    await t.tap(button);
    await settle(t, () => (home.errors as Map).containsKey(id)); // there is no speech engine in a test
    expect(File('$folder/transcript.json').existsSync(), isFalse, reason: 'the new one starts from nothing');
    expect(File('$folder/transcript-damaged-2.json').readAsStringSync(), torn);
    expect(File('$folder/transcript-damaged-2.md').readAsStringSync(), contains('Jordan Lee'));
    expect(File('$folder/transcript-damaged.json').readAsStringSync(), 'an earlier one');
    await settle(t, () => find.text('Try again').evaluate().isNotEmpty);
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('a phone: the list, then the meeting as its own page', (t) async {
    await open(t, const Size(360, 640));
    expect(find.text('Follow-ups · 2'), findsOneWidget);
    await t.tap(find.byType(TextField));
    await t.pump();
    expect(find.byType(RecordBar), findsNothing, reason: 'room for what is found');
    await t.enterText(find.byType(TextField), 'projector');
    await settle(t, () => find.text('1 meeting').evaluate().isNotEmpty);
    await t.tap(find.byTooltip('Clear search'));
    FocusManager.instance.primaryFocus?.unfocus();
    await t.pump();
    await t.pump();
    expect(find.byType(RecordBar), findsOneWidget);
    await t.tap(find.text('Meeting 0'));
    await t.pumpAndSettle();
    expect(t.widget<MeetingView>(find.byType(MeetingView)).find, isNull);
    // The title shares its line with the way back; renaming is in the menu.
    expect((t.getCenter(find.byType(BackButton)).dy - t.getCenter(find.text('Meeting 0').last).dy).abs(), lessThan(24));
    await t.tap(find.byTooltip('More meeting actions'));
    await t.pumpAndSettle();
    await t.tap(find.text('Rename meeting'));
    await t.pumpAndSettle();
    await t.enterText(find.widgetWithText(TextField, 'Meeting 0'), 'Garden day');
    await t.testTextInput.receiveAction(TextInputAction.done);
    await settle(t, () => find.text('Garden day').evaluate().isNotEmpty);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    expect(find.byType(MeetingView), findsNothing);
    expect(find.byType(MeetingList), findsOneWidget);
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('a follow-up being typed is saved though the phone was turned under the dialog', (t) async {
    await open(t, const Size(1000, 800));
    await t.tap(find.text('Meeting 0'));
    await settle(t, () => find.byType(MeetingSummary).evaluate().isNotEmpty);
    await t.tap(find.widgetWithText(TextButton, 'Add').first);
    await t.pumpAndSettle();
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)).first, 'Bring the ladder');
    await t.binding.setSurfaceSize(const Size(400, 1000));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Save'));
    await t.pumpAndSettle();
    final meeting = readMeeting(Directory(([for (final d in notes.listSync()) d.path]..sort()).last))!;
    expect([for (final line in readMeetingNotes(meeting)!.shown) line.text], contains('Bring the ladder'));
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('a speaker can be someone from another meeting, and the name is saved though the phone was turned under the dialog', (t) async {
    final folders = [for (final d in notes.listSync()) d.path]..sort();
    final said = [for (var i = 0; i < 6; i++) {'w': 'word', 'spk': i ~/ 3, 't': i * .5, 'end': i * .5 + .4}];
    for (final (folder, names) in [(folders[3], {'0': 'Sam Park'}), (folders.last, <String, String>{})]) {
      writeTranscript(folder, {'title': p.basename(folder), 'seconds': 3.0, 'words': said, 'turns': turnsOf(said), 'names': names});
    }
    Map<String, String> names() => readMeeting(Directory(folders.last))!.names;
    Finder passage(String who) => find.descendant(of: find.byType(Passage), matching: find.text(who));

    await open(t, const Size(1000, 800));
    await t.tap(find.text(p.basename(folders.last)));
    await settle(t, () => find.byType(MeetingView).evaluate().isNotEmpty);
    await t.tap(find.text('Transcript'));
    await t.pumpAndSettle();
    await t.tap(passage('Speaker 1'));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(ActionChip, 'Sam Park'));
    await t.pumpAndSettle();
    expect(names(), {'0': 'Sam Park'});

    await t.tap(passage('Speaker 2'));
    await t.pumpAndSettle();
    await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Riley Chen');
    await t.binding.setSurfaceSize(const Size(400, 1000));
    await t.pumpAndSettle();
    await t.tap(find.widgetWithText(FilledButton, 'Save'));
    await t.pumpAndSettle();
    expect(names(), {'0': 'Sam Park', '1': 'Riley Chen'});
    await settle(t, () => passage('Riley Chen').evaluate().isNotEmpty);
    await t.tap(find.text('Undo'));
    await settle(t, () => passage('Speaker 2').evaluate().isNotEmpty);
    expect(names(), {'0': 'Sam Park'});
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('after a name is confirmed, Pause can still be pressed: the message is above the player', (t) async {
    final folder = ([for (final d in notes.listSync()) d.path]..sort()).last;
    File('$folder/audio.wav').writeAsBytesSync(wavBytes(List.filled(16000, .1)));
    final said = [for (var i = 0; i < 6; i++) {'w': 'word', 'spk': i ~/ 3, 't': i * .5, 'end': i * .5 + .4}];
    for (final size in const [Size(1100, 800), Size(400, 800), Size(800, 420)]) {
      writeTranscript(folder, {'title': 'Garden day', 'seconds': 3.0, 'words': said, 'turns': turnsOf(said), 'names': <String, String>{}});
      await open(t, size);
      (t.state(find.byType(HomePage)) as dynamic).openMeetingReference(readMeeting(Directory(folder))!, 0.0);
      await settle(t, () => find.byType(Passage).evaluate().isNotEmpty);
      await t.pumpAndSettle();
      await t.tap(find.descendant(of: find.byType(Passage), matching: find.text('Speaker 1')));
      await t.pumpAndSettle();
      await t.enterText(find.descendant(of: find.byType(AlertDialog), matching: find.byType(TextField)), 'Riley Chen');
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(FilledButton, 'Save'));
      await t.pumpAndSettle();

      final message = find.ancestor(of: find.text('Undo'), matching: find.byType(Material)).hitTestable();
      void inReach() {
        expect(find.text('Undo').hitTestable(), findsOneWidget, reason: '$size');
        final box = t.getSize(message.first);
        expect(box.width, lessThan(300), reason: 'no wider than its words at $size');
        expect(box.height, lessThanOrEqualTo(48), reason: '$size');
        for (final button in ['Play', 'Back 10 seconds', 'Forward 10 seconds', 'Playback speed']) {
          expect(find.byTooltip(RegExp('^$button(\$| \\()')).hitTestable(), findsOneWidget, reason: '$button at $size');
        }
        expect(t.getRect(message.first).overlaps(t.getRect(find.byType(Slider).hitTestable())), isFalse, reason: '$size');
      }

      inReach();
      if (size.width > 1000) {
        await t.binding.setSurfaceSize(const Size(400, 800)); // while it shows
        await t.pumpAndSettle();
        inReach();
      }
      await t.tap(find.text('Undo').hitTestable());
      await t.pumpAndSettle();
      expect(readMeeting(Directory(folder))!.names, isEmpty);
      expect(t.takeException(), isNull);
      await close(t);
    }
  }, skip: skip);

  testWidgets('a window made narrow and wide again: the meeting stays open where it was', (t) async {
    final folder = ([for (final d in notes.listSync()) d.path]..sort()).last;
    File('$folder/audio.wav').writeAsBytesSync(wavBytes(List.filled(16000, .1)));
    File('$folder/transcript.json').writeAsStringSync(jsonEncode({
      'title': 'Meeting 0',
      'seconds': 600.0,
      'turns': [
        for (var i = 0; i < 80; i++) {'spk': i % 2, 'start': i * 7.0, 'end': i * 7.0 + 5, 'text': 'Passage number $i.'}
      ],
    }));
    bool on(String page) => t.widget<ChoiceChip>(find.widgetWithText(ChoiceChip, page)).selected;
    Future<void> width(double w) async {
      await t.binding.setSurfaceSize(Size(w, 800));
      await t.pumpAndSettle();
      expect(find.byType(MeetingView), findsOneWidget);
      expect(find.byType(BackButton), w < 720 ? findsOneWidget : findsNothing);
      expect(find.byType(MeetingList), w < 720 ? findsNothing : findsOneWidget);
    }

    await open(t, const Size(1000, 800));
    final home = t.state(find.byType(HomePage)) as dynamic;
    home.openMeetingReference(readMeeting(Directory(folder))!, 280.0);
    await settle(t, () => find.text('Passage number 40.').evaluate().isNotEmpty);
    for (final w in [600.0, 1000.0]) {
      await width(w);
      expect(on('Transcript'), isTrue);
      expect(find.text('Passage number 40.'), findsOneWidget);
    }
    await t.tap(find.text('Files & links'));
    for (final w in [600.0, 1000.0]) {
      await width(w);
      expect(on('Files & links'), isTrue, reason: 'the passage it was opened at is not played again');
    }
    await width(600);
    await t.tap(find.text('Summary'));
    await t.pumpAndSettle();
    await t.enterText(find.byType(TextField), 'Bring the ladder');
    await width(1000);
    // Below what the meeting was about.
    await t.scrollUntilVisible(
      find.text('Bring the ladder'),
      200,
      scrollable: find.descendant(of: find.byType(MeetingSummary), matching: find.byType(Scrollable)).first,
    );
    expect(find.text('Bring the ladder'), findsOneWidget, reason: 'typed just before the window changed');
    expect(home.player.path, isNotNull);

    // Closed on a phone, then turned: the meeting is beside the list again, and quiet.
    home.openMeetingReference(readMeeting(Directory(folder))!, 280.0);
    await settle(t, () => on('Transcript'));
    await width(600);
    await t.tap(find.byType(BackButton));
    await t.pumpAndSettle();
    await width(1000);
    expect(on('Summary'), isTrue);
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('the sound of a meeting ends with its page on a phone, and plays again after a recording could not start', (t) async {
    for (final d in notes.listSync()) {
      File('${d.path}/audio.wav').writeAsBytesSync(wavBytes(List.filled(16000, .1)));
    }
    bool loaded() => (t.state(find.byType(HomePage, skipOffstage: false)) as dynamic).player.path != null;
    bool canPlay() =>
        loaded() && t.widget<IconButton>(find.ancestor(of: find.byTooltip('Play (Space)'), matching: find.byType(IconButton))).onPressed != null;

    await open(t, const Size(360, 640));
    await t.tap(find.text('Meeting 0'));
    await t.pumpAndSettle();
    await settle(t, canPlay);
    await t.pageBack();
    await settle(t, () => !loaded()); // the list has no button to stop it
    await t.pumpAndSettle();

    await t.binding.setSurfaceSize(const Size(1100, 800));
    await t.pump();
    await settle(t, canPlay);
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyEvent(LogicalKeyboardKey.keyR);
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t, () => find.textContaining('may not use the microphone').evaluate().isNotEmpty);
    await settle(t, canPlay);
    await close(t);
  }, skip: skip);

  testWidgets('Ctrl+R held down starts one recording and leaves it running', (t) async {
    final real = RecordPlatform.instance;
    addTearDown(() => RecordPlatform.instance = real);
    RecordPlatform.instance = _Mic();
    final recorder = await open(t, const Size(1100, 800));
    await t.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await t.sendKeyDownEvent(LogicalKeyboardKey.keyR);
    await settle(t, () => recorder.busy);
    for (var i = 0; i < 5; i++) {
      await t.sendKeyRepeatEvent(LogicalKeyboardKey.keyR);
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 30)));
      await t.pump(const Duration(milliseconds: 30));
      expect(recorder.busy, isTrue);
    }
    await t.sendKeyUpEvent(LogicalKeyboardKey.keyR);
    await t.sendKeyEvent(LogicalKeyboardKey.keyR); // pressed again: Stop
    await t.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await settle(t, () => !recorder.busy);
    await close(t);
  }, skip: skip);

  testWidgets('a narrow window: Ctrl+K and Ctrl+R also work on a page of its own', (t) async {
    final real = RecordPlatform.instance;
    addTearDown(() => RecordPlatform.instance = real);
    RecordPlatform.instance = _Mic();
    final recorder = await open(t, const Size(600, 900));
    await t.tap(find.text('Meeting 0'));
    await t.pumpAndSettle();
    await ctrl(t, LogicalKeyboardKey.keyK);
    await t.pumpAndSettle();
    expect(find.byType(MeetingView), findsNothing);
    expect(t.widget<EditableText>(find.byType(EditableText)).focusNode.hasPrimaryFocus, isTrue);

    await t.tap(find.text('Meeting 1'));
    await t.pumpAndSettle();
    await ctrl(t, LogicalKeyboardKey.keyR);
    await settle(t, () => recorder.busy && find.byType(RecordingPanel).evaluate().isNotEmpty);
    await ctrl(t, LogicalKeyboardKey.keyR);
    await settle(t, () => !recorder.busy);
    expect(t.takeException(), isNull);
    await close(t);
  }, skip: skip);

  testWidgets('a double click on Stop does not start another recording; Record works right after', (t) async {
    final real = RecordPlatform.instance;
    addTearDown(() => RecordPlatform.instance = real);
    RecordPlatform.instance = _Mic();
    final recorder = await open(t, const Size(1100, 800));
    await t.tap(find.widgetWithText(FilledButton, 'Record'));
    await settle(t, () => recorder.busy && find.text('Stop').evaluate().isNotEmpty);
    final stop = t.getCenter(find.text('Stop')), since = Stopwatch()..start();
    await t.tapAt(stop);
    await settle(t, () => find.widgetWithText(FilledButton, 'Record').evaluate().isNotEmpty);
    final quick = since.elapsedMilliseconds < 450; // else this computer is too slow for a double click
    await t.tapAt(stop);
    for (var i = 0; i < 30; i++) {
      await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
      await t.pump(const Duration(milliseconds: 20));
    }
    if (quick) expect(recorder.busy, isFalse);
    if (!recorder.busy) await t.tap(find.widgetWithText(FilledButton, 'Record'));
    await settle(t, () => recorder.busy && find.text('Stop').evaluate().isNotEmpty);
    await t.tap(find.text('Stop').first);
    await settle(t, () => !recorder.busy);
    await close(t);
  }, skip: skip);

  testWidgets('a meeting that reaches the Trash later leaves the one opened meanwhile alone', (t) async {
    await open(t, const Size(1100, 800));
    await t.tap(find.text('Meeting 0'));
    await settle(t, () => find.byType(MeetingView).evaluate().isNotEmpty);
    final deleted = t.widget<MeetingView>(find.byType(MeetingView)).onDeleted;
    await t.tap(find.text('Meeting 1'));
    await t.pump();
    deleted();
    await t.pump();
    expect(t.widget<MeetingView>(find.byType(MeetingView)).meeting.title, 'Meeting 1');
    await close(t);
  }, skip: skip);

  testWidgets('no meetings: the start screen, wide and on a phone', (t) async {
    notes.deleteSync(recursive: true);
    notes.createSync();
    for (final size in const [Size(1100, 800), Size(360, 640)]) {
      await open(t, size);
      expect(find.text('Record your first meeting'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(t.takeException(), isNull);
      await close(t);
    }
  }, skip: skip);
}
