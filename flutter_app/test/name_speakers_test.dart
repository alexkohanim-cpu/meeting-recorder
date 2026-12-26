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

/// What was [said], each time by which voice, a word every half second. [again]: the meeting that is written anew.
Directory _meeting(List<(int, String)> said,
    {Map<String, String> names = const {},
    Map<String, double> guessed = const {},
    Map<String, String> automatic = const {},
    Map<String, Object> introduced = const {},
    Directory? again}) {
  final folder = again ?? Directory.systemTemp.createTempSync('synthetic-naming-');
  if (again == null) addTearDown(() => folder.deleteSync(recursive: true));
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
  late VoidCallback read; // the transcript, as the library does when something was written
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
          builder: (context, set) {
            read = () => set(noop);
            return MeetingView(
              meeting: readMeeting(folder)!,
              player: player,
              people: () => people,
              libraryBusy: busy,
              onTranscribe: noop,
              onChanged: read,
              onDeleted: noop,
              onLearn: () => lessons++,
              onRespeak: noop,
              onAddSecond: noop,
              missingModels: const [],
              modelsFolder: '',
            );
          },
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

    testWidgets('and Save takes the name the arrow keys are on, as Enter does', (t) async {
      addNames(['Sam Chen', 'Sam Park'], 'test');
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      await type(t, 'sam');
      await press(t, LogicalKeyboardKey.arrowDown);
      await press(t, LogicalKeyboardKey.arrowDown);
      expect(offered(t, chosen: true), ['Sam Park']);
      await t.tap(find.text('Save'), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      expect(readMeeting(folder)!.names, {'0': 'Sam Park'});
    });

    testWidgets('can start after Enter was pressed with nothing typed', (t) async {
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Speaker 1')));
      await enter(t);
      expect(dialog, findsOneWidget);
      expect(t.state<EditableTextState>(find.byType(EditableText)).widget.focusNode.hasFocus, isTrue);
      await type(t, 'Sam Park');
      await enter(t);
      expect(readMeeting(folder)!.names, {'0': 'Sam Park'});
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

  test('a name is found without its accents, apostrophe and hyphen, and an apostrophe typed on a phone is the same', () {
    addNames(['José Park', 'Zoë Chen', "Riley O'Neil", 'Łukasz Lee', 'Anne-Marie Park', 'Bjo\u0308rn Lee'], 'test');
    final book = NameBook(readMeeting(_meeting(_said))!, const []);
    for (final (typed, name) in [
      ('jose', 'José Park'), ('José', 'José Park'), ('zoe', 'Zoë Chen'), ('oneil', "Riley O'Neil"), ('o’n', "Riley O'Neil"),
      ('lukasz', 'Łukasz Lee'), ('anne m', 'Anne-Marie Park'), ('bjorn', 'Bjo\u0308rn Lee'),
    ]) {
      expect(book.like(typed), [name], reason: typed);
    }
    expect(book.like('-'), isEmpty);
    expect([book.spelled('riley o’neil'), book.spelled('jose park')], ["Riley O'Neil", 'jose park']); // perhaps someone else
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

    testWidgets('typed for one passage stays with it when the app was wrong about the voice it thought was them', (t) async {
      final folder = _meeting(_said, names: {'0': 'Sam Park', '1': 'Jordan Lee'}, guessed: {'0': .7}), before = _file(folder);
      await show(t, folder);
      await tap(t, inPassage(1, find.text('Jordan Lee')));
      await type(t, 'sam park');
      await enter(t);
      expect(inPassage(1, find.text('Sam Park')), findsOneWidget); // it was said, not guessed
      await tap(t, inPassage(0, find.text('Sam Park?')));
      await type(t, 'Riley Chen');
      await enter(t);
      expect(inPassage(0, find.text('Riley Chen')), findsOneWidget);
      expect(inPassage(1, find.text('Sam Park')), findsOneWidget);

      File(p.join(folder.path, 'transcript.json')).writeAsStringSync(before);
      read();
      await t.pumpAndSettle();
      await tap(t, inPassage(3, find.text('Sam Park?')));
      await tap(t, find.text('Only this passage was someone else'));
      await type(t, 'Sam Park'); // this one is, whoever says the others
      await enter(t);
      expect(inPassage(3, find.text('Sam Park')), findsOneWidget);
      expect(inPassage(0, find.text('Sam Park?')), findsOneWidget);
    });

    testWidgets('typed for one passage goes to the voice that surely has it', (t) async {
      final folder = _meeting(_said, names: {'0': 'Sam Park', '1': 'Jordan Lee', '2': 'Sam Park'}, guessed: {'0': .7});
      await show(t, folder);
      await tap(t, inPassage(4, find.text('Jordan Lee')));
      await type(t, 'Sam Park');
      await enter(t);
      expect(readMeeting(folder)!.turns.singleWhere((turn) => '${turn['text']}'.contains(_said[4].$2))['spk'], 2);
    });

    testWidgets('the app is certain of stays certain on the other passages when one was someone else', (t) async {
      final folder = _meeting(_said,
          names: {'0': 'Riley Chen', '1': 'Sam Park'}, guessed: {'0': .9, '1': .9}, automatic: {'0': 'Riley Chen', '1': 'Sam Park'});
      await show(t, folder);
      for (final (i, now) in [(1, 'Sam Park'), (3, 'Riley Chen')]) {
        await tap(t, inPassage(i, find.text(now)));
        expect(find.text('Who said this passage?'), findsOneWidget); // not again who it is in the whole meeting
        await type(t, 'Jordan Lee');
        await enter(t);
        expect(readMeeting(folder)!.automatic, {'0', '1'});
      }
      expect(find.textContaining('?', findRichText: true), findsNothing);
    });

    testWidgets('is not offered again for another voice of the same person', (t) async {
      await show(t, _meeting(_said, names: {'0': 'Sam Park', '1': 'Jordan Lee', '2': 'Sam Park'}));
      await tap(t, inPassage(3, find.text('Sam Park')));
      expect([for (final tile in t.widgetList<ListTile>(inDialog(find.byType(ListTile)))) (tile.title! as Text).data], ['Same as after: Jordan Lee']);
    });

    testWidgets('that is sure can be changed in the whole meeting when an old transcript has no time for each word', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'});
      writeTranscript(folder.path, readTranscript(folder.path)..remove('words'));
      await show(t, folder);
      await tap(t, inPassage(0, find.text('Riley Chen')));
      expect(find.text('This changes the name in all 2 passages of this voice.'), findsOneWidget);
      expect(find.text('Only this passage was someone else'), findsNothing); // that needs the words
      await type(t, 'Sam Park');
      await enter(t);
      expect(readMeeting(folder)!.names, {'0': 'Sam Park'});
    });

    testWidgets('clicked twice in a long recording asks once', (t) async {
      await show(t, _meeting([for (var i = 0; i < 30; i++) (i % 3, 'a$i ${'word ' * 200}z$i')], names: {'0': 'Riley Chen'}));
      final name = t.getCenter(inPassage(0, find.text('Riley Chen')));
      await t.tapAt(name);
      await t.pump(const Duration(milliseconds: 150));
      expect(dialog, findsNothing); // the words are still being read
      await t.tapAt(name);
      for (var i = 0; i < 200 && dialog.evaluate().isEmpty; i++) {
        await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
        await t.pumpAndSettle();
      }
      expect(dialog, findsOneWidget);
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

  group('while a name is asked for, the transcript can change:', () {
    List<Object?> voicesOf(Directory folder) => [for (final turn in readMeeting(folder)!.turns) turn['spk']];

    testWidgets('only the passage that was clicked goes to someone else, though it has another number now', (t) async {
      for (final way in ['name', 'menu']) {
        final folder = _meeting(_said);
        await show(t, folder);
        await tap(t, way == 'name' ? inPassage(4, find.text('Speaker 2')) : inPassage(4, find.byTooltip('More for this passage')));
        moveWords(folder.path, 6, 10, spk: 0); // the correction made just before arrives: three passages are one
        read();
        await t.pumpAndSettle();
        await tap(t, find.text(way == 'name' ? 'Only this passage was someone else' : 'Someone else said this'));
        await type(t, 'Sam Park');
        await enter(t);
        final now = readMeeting(folder)!;
        expect([for (final turn in now.turns) if (now.nameOf(turn['spk'] as int) == 'Sam Park') turn['text']], [_said[4].$2], reason: way);
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a passage that is another one now is left alone', (t) async {
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, inPassage(1, find.text('Speaker 2')));
      moveWords(folder.path, 6, 10, spk: 0);
      final now = _file(folder);
      read();
      await t.pumpAndSettle();
      await tap(t, find.text('Only this passage was someone else'));
      expect(dialog, findsNothing);
      expect(find.text('This passage changed meanwhile. Try again.'), findsOneWidget);
      expect(_file(folder), now);
    });

    testWidgets('a name is not put on another voice when the speakers were sorted out again', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen'});
      await show(t, folder);
      final swapped = [for (final (spk, text) in _said) (const [1, 0, 2][spk], text)];
      for (final (open, change) in [
        (inPassage(1, find.text('Speaker 2')), 'Who is Speaker 2?'),
        (inPassage(0, find.text('Riley Chen')), 'Who said this passage?'),
      ]) {
        _meeting(_said, names: {'0': 'Riley Chen'}, again: folder);
        read();
        await t.pumpAndSettle();
        await tap(t, open);
        expect(find.text(change), findsOneWidget);
        _meeting(swapped, names: {'1': 'Riley Chen'}, again: folder);
        final now = _file(folder);
        if (change.startsWith('Who is')) {
          await type(t, 'Sam Park');
          await enter(t);
        } else {
          await tap(t, find.text('Same as after: Speaker 2'));
        }
        expect((_file(folder), lessons), (now, 0), reason: change);
        expect(find.text('The transcript changed meanwhile, so this was not saved. Try again.'), findsOneWidget);
      }
      // What was wrong on the screen was read again: now it goes where it should.
      await tap(t, inPassage(1, find.text('Speaker 2')));
      await type(t, 'Sam Park');
      await enter(t);
      expect(readMeeting(folder)!.names, {'1': 'Riley Chen', '0': 'Sam Park'});
      expect(voicesOf(folder), [1, 0, 2, 1, 0, 2]);
    });

    testWidgets('a voice still gets its name when some of its passages went to someone else just before', (t) async {
      final folder = _meeting(_said);
      await show(t, folder);
      await tap(t, find.textContaining('Speaker 2 · '));
      moveWords(folder.path, 6, 10, spk: 0);
      await type(t, 'Sam Park');
      await enter(t);
      expect(readMeeting(folder)!.names, {'1': 'Sam Park'});
    });

    testWidgets('other words than those that were asked about are not given away', (t) async {
      final folder = _meeting(_said, names: {'0': 'Riley Chen', '1': 'Jordan Lee'});
      await show(t, folder);
      await tap(t, inPassage(1, find.text('Jordan Lee')));
      _meeting([(0, 'Good morning to all of you.'), ..._said], names: {'0': 'Riley Chen', '1': 'Jordan Lee'}, again: folder);
      final now = _file(folder);
      await type(t, 'Sam Park');
      await enter(t);
      expect(_file(folder), now);
      expect(find.text('The transcript changed meanwhile, so this was not saved. Try again.'), findsOneWidget);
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

    testWidgets('stays when a voice is listened to before it gets its name', (t) async {
      await show(t, long());
      await scroll(t, 4000);
      final at = t.widgetList<Passage>(find.byType(Passage)).elementAt(1).index, before = line(t, 'a$at');
      await tap(t, inPassage(at, find.text('Speaker ${at % 3 + 1}')));
      await tap(t, inDialog(find.textContaining(' s at ')).first);
      expect(player.asked, hasLength(1));
      player.at(player.position + 1);
      await type(t, 'Sam Park');
      await enter(t);
      expect(line(t, 'a$at'), moreOrLessEquals(before, epsilon: 1));
    });

    testWidgets('follows the finger when a saved name arrives while the list is scrolled', (t) async {
      final folder = long();
      renameSpeaker(folder.path, 1, 'Jordan Lee');
      await show(t, folder);
      await scroll(t, 1500);
      final at = t.widgetList<Passage>(find.byType(Passage)).last.index, finger = await t.startGesture(const Offset(500, 600));
      await finger.moveBy(const Offset(0, -40)); // it is a scroll now
      await t.pump();
      final before = line(t, 'a$at');
      renameSpeaker(folder.path, 1, 'Riley Chen'); // as long, so that the names at the top take the same lines
      read();
      for (var i = 0; i < 5; i++) {
        await finger.moveBy(const Offset(0, -40));
        await t.pump();
      }
      expect(line(t, 'a$at'), moreOrLessEquals(before - 200, epsilon: 1));
      await finger.up();
      await t.pumpAndSettle();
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

  testWidgets('the keys play after a name also when another field had the keyboard before', (t) async {
    await show(t, _meeting(_said, names: {'0': 'Riley Chen'}));
    for (final (i, name) in ['Riley Chen', 'Speaker 2'].indexed) {
      await tap(t, find.byTooltip(RegExp('^Find in transcript'))); // a Mac has other keys
      await t.tap(inPassage(i, find.text(name)), kind: PointerDeviceKind.mouse);
      await t.pumpAndSettle();
      await type(t, 'Sam Park');
      await enter(t);
      player.asked.clear();
      player.playing = false;
      await t.sendKeyEvent(LogicalKeyboardKey.space);
      expect(player.asked, hasLength(1), reason: name);
      await tap(t, find.text('Undo'));
      expect(FocusManager.instance.primaryFocus!.debugLabel, 'meeting');
    }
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

  testWidgets('the mouse on a name says what a click does, and a name costs a row next to nothing', (t) async {
    int parts(Finder of) {
      var n = 0;
      void count(Element part) {
        n++;
        part.visitChildren(count);
      }

      count(t.element(of));
      return n;
    }

    final folder = _meeting(_said);
    await show(t, folder, busy: true);
    final plain = parts(find.byType(Passage).first);
    await t.pumpWidget(const SizedBox());
    await show(t, folder);
    expect(parts(find.byType(Passage).first), lessThan(plain + 5)); // a long recording has a thousand rows

    final mouse = await t.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await mouse.moveTo(t.getCenter(inPassage(1, find.text('Speaker 2'))));
    await t.pumpAndSettle();
    expect(find.text('Say who this is'), findsOneWidget);
    await mouse.moveTo(t.getCenter(inPassage(1, find.textContaining('ladder'))));
    await t.pumpAndSettle();
    expect(find.text('Say who this is'), findsNothing);
    await mouse.moveTo(t.getCenter(inPassage(1, find.text('Speaker 2'))));
    await t.pumpAndSettle();
    await mouse.down(t.getCenter(inPassage(1, find.text('Speaker 2'))));
    await mouse.up();
    await t.pumpAndSettle();
    expect(find.text('Who is Speaker 2?'), findsOneWidget);
    await mouse.removePointer();
  });

  testWidgets('a double click does what one click does', (t) async {
    addNames(['Sam Park'], 'test');
    Future<void> twice(Finder what) async {
      final at = t.getCenter(what);
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 150));
      await t.tapAt(at);
      await t.pumpAndSettle();
    }

    for (final size in const [Size(1100, 850), Size(400, 800)]) {
      final folder = _meeting([for (var i = 0; i < 12; i++) (i % 6, 'a$i ${'word ' * 60}z$i')], names: {'0': 'Riley Chen'}), before = _file(folder);
      await show(t, folder, size: size, people: ['Jordan Lee', 'Riley Park', 'Sam Lee']);
      final name = inPassage(3, find.text('Speaker 4'));
      await t.dragUntilVisible(name, find.byType(ScrollablePositionedList), const Offset(0, -60));
      await t.pumpAndSettle();
      await twice(name);
      expect(find.text('Who is Speaker 4?'), findsOneWidget, reason: '$size'); // the second click did not close it
      await twice(find.text('Only this passage was someone else'));
      expect(find.text('Who said this passage?'), findsOneWidget, reason: '$size'); // nor answer for the person
      expect(_file(folder), before);
      await type(t, 'sam p');
      await twice(find.text('Sam Park'));
      expect(readMeeting(folder)!.names, {'0': 'Riley Chen', '6': 'Sam Park'});
      expect(dialog, findsNothing);
      expect(player.asked, isEmpty); // nor play the words beneath the list
      await t.tapAt(t.getTopLeft(inPassage(3, find.textContaining('a3 '))) + const Offset(20, 10));
      expect(player.asked, hasLength(1)); // a moment later a click plays as ever
      player.asked.clear();
      await t.pumpWidget(const SizedBox());
    }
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
