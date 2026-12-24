// Saying who is who in a meeting: the names that are offered, naming from a passage, and Undo.
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/names_list.dart';
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/voices.dart' as voices;
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/ui/edit.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:path/path.dart' as p;
import 'package:scrollable_positioned_list/scrollable_positioned_list.dart';

class _Player extends Player {
  final asked = <double>[];
  @override
  Future<void> load(String? file) async {
    path = file;
    length = 6000;
  }

  @override
  Future<void> playFrom(double seconds) async {
    asked.add(seconds);
    playing = true;
    at(seconds);
  }

  void at(double seconds) {
    position = seconds;
    notifyListeners();
  }
}

/// Counts every file looked at.
base class _Disk extends IOOverrides {
  int files = 0;
  @override
  File createFile(String path) {
    files++;
    return super.createFile(path);
  }
}

/// What was [said], each time by which voice, a word every half second.
Directory _meeting(List<(int, String)> said,
    {Map<String, String> names = const {},
    Map<String, double> guessed = const {},
    Map<String, String> automatic = const {},
    Map<String, Object> introduced = const {}}) {
  final folder = Directory.systemTemp.createTempSync('synthetic-naming-');
  addTearDown(() => folder.deleteSync(recursive: true));
  File(p.join(folder.path, 'audio.wav')).createSync();
  final words = <Map<String, Object>>[];
  for (final (spk, text) in said) {
    for (final w in text.split(' ')) {
      final t = words.length * .5;
      words.add({'w': w, 'spk': spk, 't': t, 'end': t + .4});
    }
  }
  writeTranscript(folder.path, {
    'title': 'Synthetic review',
    'seconds': words.length * .5,
    'words': words,
    'names': names,
    'guessed': guessed,
    'automaticNames': automatic,
    'introduced': introduced,
    'turns': turnsOf(words),
    'segments': segmentsOfWords(words),
  });
  render(folder.path);
  return folder;
}

const _said = [
  (0, 'We looked at the small room.'),
  (1, 'The ladder is still outside.'),
  (2, 'Please order nine chairs.'),
  (0, 'Lunch is at noon.'),
  (1, 'Then we will meet here again.'),
  (2, 'The keys are with me.'),
];

String _file(Directory folder, [String name = 'transcript.json']) => File(p.join(folder.path, name)).readAsStringSync();

/// Another computer works on the meeting.
File _workedOn(Directory folder) => File(p.join(folder.path, workingFile))
  ..writeAsStringSync(jsonEncode({'what': 'speakers', 'host': 'another computer', 'pid': 1}));

void main() {
  late _Player player;
  var lessons = 0;
  final env = voices.Places.env;

  /// Someone the voice library knows.
  void known(String name) => File(p.join(voices.libraryDir(), voices.keyOf(name), 'person.json'))
    ..createSync(recursive: true)
    ..writeAsStringSync(jsonEncode({'name': name}));

  setUp(() {
    player = _Player();
    lessons = 0;
    final library = Directory.systemTemp.createTempSync('synthetic-voices-');
    voices.Places.env = {...env, 'MEETING_VOICES': library.path};
    addTearDown(() {
      voices.Places.env = env;
      library.deleteSync(recursive: true);
    });
  });

  /// The transcript of the meeting in [folder], read again after every change as the library does.
  Future<void> show(WidgetTester t, Directory folder,
      {Size size = const Size(1100, 850), double text = 1, List<String> people = const [], bool busy = false}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    void noop() {}
    await t.pumpWidget(MaterialApp(
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
      home: Scaffold(
        body: StatefulBuilder(
          builder: (context, set) => MeetingView(
            meeting: readMeeting(folder)!,
            player: player,
            people: () => people,
            libraryBusy: busy,
            onTranscribe: noop,
            onChanged: () => set(noop),
            onDeleted: noop,
            onLearn: () => lessons++,
            onRespeak: noop,
            onAddSecond: noop,
            missingModels: const [],
            modelsFolder: '',
          ),
        ),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Transcript'));
    await t.pumpAndSettle();
  }

  Finder inPassage(int i, Finder what) =>
      find.descendant(of: find.byWidgetPredicate((w) => w is Passage && w.index == i), matching: what);
  final dialog = find.byType(AlertDialog);
  Finder inDialog(Finder what) => find.descendant(of: dialog, matching: what);

  Future<void> tap(WidgetTester t, Finder what) async {
    await t.tap(what);
    await t.pumpAndSettle();
  }

  /// As a keyboard does: only into a field that still has the focus.
  Future<void> type(WidgetTester t, String text) async {
    t.testTextInput.enterText(text);
    await t.pumpAndSettle();
  }

  Future<void> enter(WidgetTester t) async {
    await t.testTextInput.receiveAction(TextInputAction.done);
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  /// The names listed under the field, or only the one the arrow keys are on.
  List<String> offered(WidgetTester t, {bool chosen = false}) => [
        for (final tile in t.widgetList<ListTile>(find.byType(ListTile)))
          if (tile.leading == null && (!chosen || tile.selected)) (tile.title! as Text).data!,
      ];

  group('typing a name', () {
    testWidgets('offers the people the app knows from the first letter on, and a tap on one is the answer', (t) async {
      addNames(['Jordan Lee', 'Sam Park', 'Riley Chen'], 'test');
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, inPassage(1, find.text('Speaker 2')));
      for (final typed in ['s', 'sa', 'sam']) {
        await type(t, typed);
        expect(offered(t), ['Sam Park'], reason: typed);
      }
      await tap(t, find.text('Sam Park'));
      expect(dialog, findsNothing);
      expect(readMeeting(folder)!.names, {'1': 'Sam Park'});
    });

    testWidgets('and Enter saves what was typed, unless the arrow keys chose from the list', (t) async {
      addNames(['Riley Chen', 'Riley Park'], 'test');
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      await type(t, 'Riley');
      expect(offered(t), ['Riley Chen', 'Riley Park']);
      expect(offered(t, chosen: true), isEmpty);
      await enter(t);
      expect(readMeeting(folder)!.names, {'0': 'Riley'});

      await tap(t, inPassage(1, find.text('Speaker 2')));
      await type(t, 'riley ');
      await press(t, LogicalKeyboardKey.arrowDown);
      expect(offered(t, chosen: true), ['Riley']); // named a moment ago
      await press(t, LogicalKeyboardKey.arrowDown);
      await press(t, LogicalKeyboardKey.arrowDown);
      await press(t, LogicalKeyboardKey.arrowDown); // the last one stays chosen
      expect(offered(t, chosen: true), ['Riley Park']);
      await enter(t);
      expect(readMeeting(folder)!.names, {'0': 'Riley', '1': 'Riley Park'});

      await tap(t, inPassage(2, find.text('Speaker 3')));
      await type(t, 'ri');
      await press(t, LogicalKeyboardKey.arrowDown);
      await press(t, LogicalKeyboardKey.arrowUp); // back to what was typed
      expect(offered(t, chosen: true), isEmpty);
      await press(t, LogicalKeyboardKey.arrowDown);
      await type(t, 'ril'); // another letter: nobody is chosen any more
      expect(offered(t, chosen: true), isEmpty);
      await enter(t);
      expect(readMeeting(folder)!.names['2'], 'ril');
    });

    testWidgets('in small letters or with two spaces gives the name as the app knows it', (t) async {
      addNames(['Sam Park'], 'test');
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      await type(t, ' sam  park');
      expect(offered(t), ['Sam Park']);
      await enter(t);
      expect(readMeeting(folder)!.names, {'0': 'Sam Park'});
    });

    testWidgets('again in other letters corrects how it is written', (t) async {
      known('Jordan lee');
      final folder = _meeting(_said, names: {'0': 'Jordan lee'});
      await show(t, folder);
      await tap(t, find.textContaining('Jordan lee · '));
      expect(find.text('Change name'), findsOneWidget);
      await type(t, 'Jordan Lee');
      await tap(t, find.text('Save'));
      expect(readMeeting(folder)!.names, {'0': 'Jordan Lee'});
      expect(find.text('Name changed to Jordan Lee'), findsOneWidget);
    });

    testWidgets('Escape closes the list first, then the dialog', (t) async {
      addNames(['Sam Park'], 'test');
      final folder = _meeting(_said), before = _file(folder);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      await type(t, 'sam');
      await press(t, LogicalKeyboardKey.arrowDown);
      await press(t, LogicalKeyboardKey.escape);
      expect(offered(t), isEmpty);
      expect(dialog, findsOneWidget);
      await press(t, LogicalKeyboardKey.escape);
      expect(dialog, findsNothing);
      expect((_file(folder), lessons), (before, 0));
    });

    testWidgets('reads the names once, when the dialog opens', (t) async {
      addNames(['Sam Park', 'Sam Chen'], 'test');
      known('Jordan Lee');
      await show(t, _meeting(_said));
      final disk = _Disk();
      IOOverrides.global = disk;
      addTearDown(() => IOOverrides.global = null);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      final once = disk.files;
      expect(once, greaterThan(0));
      for (final typed in ['s', 'sa', 'sam', 'sa', 'j', 'jo']) {
        await type(t, typed);
      }
      expect(offered(t), ['Jordan Lee']);
      expect(disk.files, once);
    });
  });

  test('names that start with the letters come first, eight at most, each person once', () {
    known('Sam Park');
    Directory(p.join(voices.libraryDir(), 'still-on-its-way')).createSync(); // a synced folder without its files
    addNames(['sam  park', 'Riley Chen', 'Jordan Lee', 'Riley Park', 'Jordan Park', 'Sam Lee'], 'test');
    final meeting = readMeeting(_meeting(_said, names: {'0': 'SAM PARK', '1': 'Sam Chen'}))!;
    final book = NameBook(meeting, ['Riley Lee', 'Jordan Lee', 'riley chen']);
    // Whoever is in the most meetings, then the others by name. A first or last name comes before a letter inside one.
    expect(book.like('l'), ['Riley Lee', 'Jordan Lee', 'Sam Lee', 'Riley Chen', 'Riley Park']);
    expect(book.like('P'), ['Jordan Park', 'Riley Park', 'Sam Park']);
    expect(book.like('sam p'), ['Sam Park']);
    expect(book.like('sam', not: 'sam park'), ['Sam Chen', 'Sam Lee']);
    expect([book.like(''), book.like(' '), book.like('x')], [isEmpty, isEmpty, isEmpty]);
    expect(NameBook(meeting, [for (var i = 10; i < 30; i++) 'Sam Park $i']).like('sam'), hasLength(8));
    expect([book.spelled(' riley   LEE'), book.spelled('sam park'), book.spelled(' Riley  P ')], ['Riley Lee', 'Sam Park', 'Riley P']);
  });

  test('the people of all meetings: whoever is in the most of them first, without what the app only suggests', () {
    Meeting meeting(Map<String, String> names, {Map<String, double> guessed = const {}, Map<String, String> automatic = const {}}) =>
        readMeeting(_meeting(_said, names: names, guessed: guessed, automatic: automatic))!;
    expect(
      peopleIn([
        meeting({'0': 'Riley Chen', '1': 'riley chen', '2': 'Sam Park'}, guessed: {'2': .7}), // one person as two voices
        meeting({'0': 'Jordan Lee', '1': 'Sam Park'}, guessed: {'1': .9}, automatic: {'1': 'Sam Park'}),
        meeting({'0': 'jordan lee', '1': 'Sam Lee'}),
      ]),
      ['Jordan Lee', 'riley chen', 'Sam Park', 'Sam Lee'],
    );
  });

  testWidgets('before anything is typed, the most likely names are one tap away', (t) async {
    final folder = _meeting(_said, names: {'0': 'Jordan Lee', '1': 'Sam Park'}, guessed: {'1': .7});
    List<String> chips() => [for (final chip in t.widgetList<ActionChip>(inDialog(find.byType(ActionChip)))) (chip.label as Text).data!];
    await show(t, folder, people: ['Jordan Lee', 'Riley Chen', 'Sam Lee', 'Riley Lee', 'Sam Chen', 'Riley Park', 'Jordan Park', 'Sam Park']);
    await tap(t, inPassage(1, find.text('Sam Park?')));
    expect(offered(t), isEmpty); // the name that is there is not a search, and typing replaces it
    expect(t.widget<TextField>(find.byType(TextField)).controller!.selection, const TextSelection(baseOffset: 0, extentOffset: 8));
    // The suggestion, then who is in the most meetings and is no voice here yet.
    expect(chips(), ['Sam Park', 'Riley Chen', 'Sam Lee', 'Riley Lee', 'Sam Chen', 'Riley Park']);
    await tap(t, inDialog(find.text('Riley Chen')));
    expect(dialog, findsNothing);
    expect(readMeeting(folder)!.names, {'0': 'Jordan Lee', '1': 'Riley Chen'});
    expect(readMeeting(folder)!.guessed, isEmpty);

    await show(t, folder, people: ['Jordan Lee', 'Riley Chen']);
    await tap(t, inPassage(2, find.text('Speaker 3')));
    expect(find.text('Who is Speaker 3?'), findsOneWidget);
    expect(chips(), isEmpty); // nobody else is known
  });

  group('the name on a passage', () {
    testWidgets('of a voice without a name says who that voice is everywhere, and Undo takes it back', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'}), before = _file(folder), text = _file(folder, 'transcript.md');
      await show(t, folder);
      await tap(t, inPassage(4, find.text('Speaker 2')));
      expect(find.text('Who is Speaker 2?'), findsOneWidget);
      expect(find.text('This names all 2 passages of this voice.'), findsOneWidget);
      await type(t, 'Sam Park');
      await enter(t);
      expect(readMeeting(folder)!.names, {'0': 'Riley Chen', '1': 'Sam Park'});
      expect(inPassage(1, find.text('Sam Park')), findsOneWidget);
      expect(inPassage(4, find.text('Sam Park')), findsOneWidget);
      expect(find.text('Speaker 2 is now Sam Park'), findsOneWidget);
      expect(lessons, 1);
      ScaffoldMessenger.of(t.element(find.byType(MeetingView))).showSnackBar(const SnackBar(content: Text('It knows the voice now.')));
      await tap(t, find.text('Undo'));
      expect(inPassage(1, find.text('Speaker 2')), findsOneWidget);
      expect((_file(folder), _file(folder, 'transcript.md')), (before, text));
      expect(lessons, 2); // so that the voice is forgotten again
      expect(find.byType(SnackBar), findsNothing); // what waited is not true any more
    });

    testWidgets('that the app only suggests asks whether it is right, and Undo makes it a suggestion again', (t) async {
      final folder = _meeting(_said, names: {'0': 'Sam Park', '1': 'Riley Chen'}, guessed: {'0': .7, '1': .6}, introduced: {
        '0': {'quote': 'Sam here with the keys', 't': 1.5}
      });
      final before = _file(folder);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Sam Park?')));
      expect(find.text('Is this Sam Park?'), findsOneWidget);
      await tap(t, find.text('Confirm'));
      expect(readMeeting(folder)!.guessed, {'1': .6});
      expect(inPassage(3, find.text('Sam Park')), findsOneWidget);
      expect(find.text('Sam Park confirmed'), findsOneWidget);
      await tap(t, find.text('Undo'));
      expect(inPassage(3, find.text('Sam Park?')), findsOneWidget);
      expect(_file(folder), before);
    });

    testWidgets('that is sure corrects only this passage, and Undo brings every name back as it was', (t) async {
      final folder = _meeting(_said,
          names: {'0': 'Riley Chen', '1': 'Sam Park', '2': 'Jordan Lee'}, guessed: {'1': .9, '2': .6}, automatic: {'1': 'Sam Park'});
      final before = _file(folder), text = _file(folder, 'transcript.md');
      await show(t, folder);
      for (final (i, name) in ['Riley Chen', 'Sam Park'].indexed) { // one was typed, of the other the app is certain
        await tap(t, inPassage(i, find.text(name)));
        expect(find.text('Who said this passage?'), findsOneWidget);
        expect(find.text('This changes only this passage.'), findsOneWidget);
        await tap(t, find.text('Cancel'));
      }
      expect(_file(folder), before);
      await tap(t, inPassage(1, find.text('Sam Park')));
      await tap(t, find.text('Same as after: Jordan Lee?'));
      final now = readMeeting(folder)!;
      expect([for (final turn in now.turns) turn['spk']], [0, 2, 0, 1, 2]);
      expect(now.turns[1]['text'], '${_said[1].$2} ${_said[2].$2}');
      expect(find.text('Changed to Jordan Lee'), findsOneWidget);
      await tap(t, find.text('Undo'));
      expect((_file(folder), _file(folder, 'transcript.md'), lessons), (before, text, 2));
      expect(inPassage(1, find.text('Sam Park')), findsOneWidget);
    });

    testWidgets('leads from the whole voice to only this passage, and back', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'});
      await show(t, folder);
      await tap(t, inPassage(4, find.text('Speaker 2')));
      await tap(t, find.text('Only this passage was someone else'));
      expect(find.text('Who said this passage?'), findsOneWidget);
      expect(find.textContaining('in the whole meeting'), findsNothing); // it has no name to change
      await type(t, 'Sam Park');
      await tap(t, find.text('Save'));
      expect(readMeeting(folder)!.names, {'0': 'Riley Chen', '3': 'Sam Park'});
      expect(inPassage(1, find.text('Speaker 2')), findsOneWidget);
      expect(inPassage(4, find.text('Sam Park')), findsOneWidget);
      expect(find.text('Changed to Sam Park'), findsOneWidget);

      await tap(t, inPassage(3, find.text('Riley Chen')));
      await tap(t, find.text('Rename Riley Chen in the whole meeting'));
      expect(find.text('This changes the name in all 2 passages of this voice.'), findsOneWidget);
      expect(find.text('Only this passage was someone else'), findsOneWidget);
      await type(t, 'Jordan Lee');
      await enter(t);
      expect(readMeeting(folder)!.names['0'], 'Jordan Lee');
      expect(find.text('Name changed to Jordan Lee'), findsOneWidget);
      expect(find.text('Changed to Sam Park'), findsNothing); // its Undo would be for something else
    });

    testWidgets('changes nothing when it is the same person again', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'}), before = _file(folder);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Riley Chen')));
      await type(t, 'riley chen');
      expect(offered(t), isEmpty); // everyone but who it is now
      await enter(t);
      expect(dialog, findsNothing);
      await tap(t, find.textContaining('Riley Chen · '));
      await tap(t, find.text('Save'));
      expect(dialog, findsNothing);
      expect((_file(folder), lessons), (before, 0));
      expect(find.byType(SnackBar), findsNothing);
    });

    testWidgets('can be taken away again', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'});
      await show(t, folder);
      await tap(t, find.textContaining('Riley Chen · '));
      await type(t, '');
      await tap(t, find.text('Remove name'));
      expect(readMeeting(folder)!.names, isEmpty);
      expect(find.text('Name removed'), findsOneWidget);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      expect(t.widget<FilledButton>(find.widgetWithText(FilledButton, 'Save')).onPressed, isNull); // there is nothing to save
      await enter(t);
      expect(dialog, findsOneWidget);
    });

    testWidgets('is only text while the app works on the meeting, and the menu does not offer to name it', (t) async {
      await show(t, _meeting(_said), busy: true);
      await t.tap(inPassage(0, find.text('Speaker 1')), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(dialog, findsNothing);
      expect(inPassage(0, find.byTooltip('Say who this is')), findsNothing);
      await tap(t, inPassage(0, find.byTooltip('More for this passage')));
      PopupMenuItem<Object?> item(String label) =>
          t.widget(find.ancestor(of: find.text(label), matching: find.bySubtype<PopupMenuItem<Object?>>()));
      expect((item('Name Speaker 1').enabled, item('Copy text').enabled), (false, true));
    });

    testWidgets('waits while another computer works on the meeting, and so does Undo', (t) async {
      const busy = 'This meeting is being worked on. Try again when that is done.';
      final folder = _meeting(_said), before = _file(folder);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      var marker = _workedOn(folder);
      await type(t, 'Sam Park');
      await enter(t);
      expect(find.text(busy), findsOneWidget);
      expect((_file(folder), lessons), (before, 0));
      marker.deleteSync();
      await tap(t, inPassage(0, find.text('Speaker 1')));
      await type(t, 'Sam Park');
      await enter(t);
      marker = _workedOn(folder);
      await tap(t, find.text('Undo'));
      expect(find.text(busy), findsOneWidget);
      expect(readMeeting(folder)!.names, {'0': 'Sam Park'});
      marker.deleteSync();
      await tap(t, find.text('Undo')); // still offered
      expect(_file(folder), before);
    });
  });

  testWidgets('the menu of a passage starts with its name: to give, to confirm, to change', (t) async {
    await show(t, _meeting(_said, names: {'1': 'Sam Park', '2': 'Riley Chen'}, guessed: {'1': .7}));
    for (final (i, label, title) in [
      (0, 'Name Speaker 1', 'Who is Speaker 1?'),
      (1, 'Is this Sam Park?', 'Is this Sam Park?'),
      (2, 'Change name', 'Change name'),
    ]) {
      await tap(t, inPassage(i, find.byTooltip('More for this passage')));
      expect((t.widget<PopupMenuItem<Object?>>(find.bySubtype<PopupMenuItem<Object?>>().first).child! as Text).data, label);
      await tap(t, find.text(label));
      expect(inDialog(find.text(title)), findsOneWidget);
      expect(find.text('Only this passage was someone else'), findsOneWidget);
      await tap(t, find.text('Cancel'));
    }
  });

  test('correcting one passage leaves the names the app is certain of as they are', () {
    final folder = _meeting([..._said, (3, 'Yes.')],
        names: {'0': 'Riley Chen', '1': 'Sam Park', '3': 'Jordan Lee'},
        guessed: {'1': .9, '3': .9}, automatic: {'1': 'Sam Park', '3': 'Jordan Lee'});
    expect([for (final spk in [0, 1, 2, 3]) shownName(readMeeting(folder)!, spk)], ['Riley Chen', 'Sam Park', 'Speaker 3', 'Jordan Lee']);
    expect(moveWords(folder.path, 0, 5, spk: 1), isNull);
    expect(shownName(readMeeting(folder)!, 1), 'Sam Park');
    final last = readTranscript(folder.path)['words'].length - 1 as int;
    expect(moveWords(folder.path, last, last, spk: 0), isNull); // all that voice 3 said
    expect(readTranscript(folder.path)['automaticNames'], {'1': 'Sam Park'});
  });

  group('Undo', () {
    test('keeps a title given since, and says so when the speakers were changed again', () {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'});
      final was = readTranscript(folder.path);
      final (error, undo) = undoable(folder.path, () => moveWords(folder.path, 0, 5, name: 'Sam Park'));
      expect(error, isNull);
      setTitle(readMeeting(folder)!, 'Chairs');
      expect(undo!(), isNull);
      expect(readTranscript(folder.path), {...was, 'title': 'Chairs'});
      expect(_file(folder, 'transcript.md'), startsWith('# Chairs'));

      final (_, late) = undoable(folder.path, () => renameSpeaker(folder.path, 1, 'Sam Park'));
      renameSpeaker(folder.path, 2, 'Jordan Lee');
      final now = _file(folder);
      expect(late!(), 'The speakers were changed again since, so this was not undone.');
      expect(_file(folder), now);
    });

    test('also takes back what the app learned about the voice', () async {
      final folder = _meeting([for (var i = 0; i < 6; i++) (i % 3, '${'word ' * 19}end.')], names: {'0': 'Riley Chen', '1': 'Jordan Lee'});
      const numbers = 192; // in one voice print
      final prints = Float32List(6 * numbers);
      for (var i = 0; i < 6; i++) {
        prints[i * numbers + i % 3] = 1;
      }
      voices.savePrints(folder.path, voices.Prints(prints, Float32List.fromList([for (var i = 0; i < 6; i++) ...[i * 10.0, i * 10 + 9.5]])));
      Future<List<String>> learn() => learnMeeting(folder.path, now: DateTime(2026, 12, 23), computer: 'here');
      Map<String, String> library() => {
            for (final f in Directory(voices.libraryDir()).listSync(recursive: true).whereType<File>())
              p.relative(f.path, from: voices.libraryDir()): f.readAsStringSync()
          };

      expect(await learn(), ['Riley Chen', 'Jordan Lee']);
      final before = library();
      expect(before, hasLength(4));
      // Someone new, then one of them under another name, which takes the first name's voice out.
      for (final spk in [2, 0]) {
        final (_, undo) = undoable(folder.path, () => renameSpeaker(folder.path, spk, 'Sam Park'));
        expect(await learn(), contains('Sam Park'));
        expect(library().keys, contains(startsWith('sam-park')));
        expect(undo!(), isNull);
        await learn();
        expect(library(), before);
      }
    });
  });

  group('the place in the transcript', () {
    /// Where the line with [word] is on the screen.
    double line(WidgetTester t, String word) {
      final text = t.renderObject<RenderParagraph>(
          find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().split(' ').contains(word), skipOffstage: false));
      final at = ' ${text.text.toPlainText()} '.indexOf(' $word ');
      return text.localToGlobal(text.getBoxesForSelection(TextSelection(baseOffset: at, extentOffset: at + 1)).first.toRect().topLeft).dy;
    }

    /// Passages of three voices, each with its number in the first and in the last word.
    Directory long({int passages = 30, int words = 60}) =>
        _meeting([for (var i = 0; i < passages; i++) (i % 3, 'a$i ${'word ' * words}z$i')]);

    Future<void> scroll(WidgetTester t, double by) async {
      await t.sendEventToBinding(PointerScrollEvent(position: const Offset(500, 400), scrollDelta: Offset(0, by)));
      await t.pumpAndSettle();
    }

    double top(WidgetTester t) => t.getTopLeft(find.byType(ScrollablePositionedList)).dy;

    /// Scrolls on until [what] is the first thing in sight.
    Future<void> scrollTo(WidgetTester t, Finder what) => scroll(t, t.getRect(what).top - top(t) - 4);

    testWidgets('stays when the names above it take fewer lines', (t) async {
      await show(t, long(), size: const Size(1048, 850));
      double names() => t.getSize(find.ancestor(
          of: find.textContaining('Speaker 3 · ', skipOffstage: false), matching: find.byType(Wrap, skipOffstage: false)).first).height;
      final tall = names();
      await scroll(t, 700);
      final before = line(t, 'a3');
      await tap(t, inPassage(3, find.text('Speaker 1')));
      await type(t, 'Sam Park');
      await enter(t);
      expect(names(), lessThan(tall));
      expect(line(t, 'a3'), moreOrLessEquals(before, epsilon: 1));
      await tap(t, find.text('Undo'));
      expect(names(), tall);
      expect(line(t, 'a3'), moreOrLessEquals(before, epsilon: 1));
    });

    testWidgets('stays when the longest passage of a voice in a long recording was someone else', (t) async {
      final folder = long(words: 200);
      await show(t, folder);
      // As it was reported: from the voice to its longest passage, and there something is to be changed.
      await tap(t, find.textContaining('Speaker 3 · '));
      await tap(t, inDialog(find.textContaining(' s at ')).last);
      await tap(t, find.text('Cancel'));
      final at = readMeeting(folder)!.turns.lastIndexWhere((turn) => (turn['start'] as num) <= player.asked.single);
      expect(at, greaterThan(1));
      final before = line(t, 'z${at - 1}');
      await tap(t, inPassage(at, find.text('Speaker 3')));
      await tap(t, find.text('Only this passage was someone else'));
      for (var i = 0; i < 200 && dialog.evaluate().isEmpty; i++) { // the words of a long recording are read on the side
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pumpAndSettle();
      }
      await tap(t, find.text('Same as before: Speaker 2'));
      expect(readMeeting(folder)!.turns, hasLength(29));
      expect(line(t, 'z${at - 1}'), moreOrLessEquals(before, epsilon: 1));
      expect(find.text('Speaker changed'), findsOneWidget);
      await tap(t, find.text('Undo'));
      expect(readMeeting(folder)!.turns, hasLength(30));
      expect(line(t, 'z${at - 1}'), moreOrLessEquals(before, epsilon: 1));
      expect(player.asked, hasLength(1)); // nothing was played again
    });

    testWidgets('stays when the first passage in sight joins the one before it', (t) async {
      final folder = long();
      await show(t, folder);
      await scroll(t, 1500);
      final name = inPassage(7, find.text('Speaker 2'));
      await scrollTo(t, name);
      expect(line(t, 'z6'), lessThan(top(t)));
      final before = line(t, 'a8');
      await tap(t, name);
      await tap(t, find.text('Only this passage was someone else'));
      await tap(t, find.text('Same as before: Speaker 1'));
      expect(readMeeting(folder)!.turns, hasLength(29));
      expect(line(t, 'a8'), moreOrLessEquals(before, epsilon: 1));
    });

    testWidgets('stays when nothing but the passage that joins the one before it is in sight', (t) async {
      await show(t, long(passages: 6, words: 500));
      await scroll(t, 2500);
      final name = inPassage(2, find.text('Speaker 3'));
      await scrollTo(t, name);
      final before = line(t, 'z2');
      expect(before, greaterThan(850));
      await tap(t, name);
      await tap(t, find.text('Only this passage was someone else'));
      await tap(t, find.text('Same as before: Speaker 2'));
      expect(line(t, 'z2'), moreOrLessEquals(before, epsilon: 1));
    });

    testWidgets('and the recording stay where they are when the passage being heard is corrected', (t) async {
      await show(t, long(passages: 6, words: 500));
      await scroll(t, 2500);
      final name = inPassage(2, find.text('Speaker 3'));
      await scrollTo(t, name);
      await tap(t, inPassage(2, find.byTooltip('Play from here')));
      player.at(player.position + 30);
      await t.pumpAndSettle();
      final before = line(t, 'z2'), position = player.position;
      await tap(t, name);
      await tap(t, find.text('Only this passage was someone else'));
      await tap(t, find.text('Same as before: Speaker 2')); // what is heard is in the passage before it now
      player.at(position + .5);
      await t.pumpAndSettle();
      expect(line(t, 'z2'), moreOrLessEquals(before, epsilon: 60)); // one line with a name less above it
      expect((player.position, player.playing, player.asked.length), (position + .5, true, 1));
    });
  });

  testWidgets('the keys play again after a name, and no name is a stop of the Tab key', (t) async {
    await show(t, _meeting(_said));
    await tap(t, inPassage(0, find.text('Speaker 1')));
    await type(t, 'Sam Park');
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.asked, isEmpty); // it belongs to the name
    await enter(t);
    await t.sendKeyEvent(LogicalKeyboardKey.space);
    expect(player.asked, [0]);

    final stops = <int>[];
    for (var i = 0; i < 60; i++) {
      await t.sendKeyEvent(LogicalKeyboardKey.tab);
      await t.pump();
      final at = FocusManager.instance.primaryFocus!.context!.findAncestorWidgetOfExactType<Passage>()?.index;
      if (at == null && stops.isNotEmpty) break;
      if (at != null) stops.add(at);
    }
    expect(stops, [for (var i = 0; i < _said.length; i++) ...[i, i]]); // Play from here and More, as before
  });

  testWidgets('a screen reader hears a button with the name and what it does', (t) async {
    final reader = t.ensureSemantics();
    await show(t, _meeting(_said, names: {'1': 'Sam Park', '2': 'Riley Chen'}, guessed: {'1': .7}));
    for (final (i, name, does) in [
      (0, 'Speaker 1', 'Say who this is'),
      (1, 'Sam Park?', 'The app thinks this is Sam Park. Confirm or change the name.'),
      (2, 'Riley Chen', 'Change who said this'),
    ]) {
      expect(t.getSemantics(inPassage(i, find.text(name))), isSemantics(label: name, tooltip: does, isButton: true, hasTapAction: true));
    }
    reader.dispose();
  });

  testWidgets('a long press on the name opens the menu, as on the rest of the passage', (t) async {
    await show(t, _meeting(_said));
    await t.longPress(inPassage(1, find.text('Speaker 2')));
    await t.pumpAndSettle();
    expect(find.text('Name Speaker 2'), findsOneWidget);
    expect(find.text('Say who this is'), findsNothing);
  });

  testWidgets('a name can be given on a small phone with the keyboard open, also in double text', (t) async {
    addNames(['Jordan Lee', 'Sam Park', 'Sam Chen', 'Riley Chen'], 'test');
    const size = Size(360, 640);
    for (final text in [1.0, 2.0]) {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'}, guessed: {'0': .7});
      await show(t, folder, size: size, text: text, people: ['Jordan Lee', 'Sam Chen']);
      final name = inPassage(0, find.text('Riley Chen?'));
      await t.dragUntilVisible(name, find.byType(ScrollablePositionedList), const Offset(0, -60));
      await t.pumpAndSettle();
      await tap(t, name);
      t.view.viewInsets = const FakeViewPadding(bottom: 250);
      await t.pumpAndSettle();
      final room = Offset.zero & Size(size.width, size.height - 250), field = find.byType(TextField);
      bool seen(Finder what) => what.hitTestable().evaluate().isNotEmpty && room.expandToInclude(t.getRect(what)) == room;
      expect([seen(field), seen(find.text('Confirm')), seen(find.text('Cancel'))], [true, true, true], reason: 'text $text');
      await type(t, 'sam');
      expect([seen(field), seen(find.text('Sam Park'))], [true, true], reason: 'text $text');
      await tap(t, find.text('Sam Park'));
      expect(readMeeting(folder)!.names, {'0': 'Sam Park'});
      expect(t.takeException(), isNull);
      t.view.viewInsets = FakeViewPadding.zero;
      await t.pumpWidget(const SizedBox()); // its message too
    }
  });
}
