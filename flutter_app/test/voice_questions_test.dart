// "Check who said what" on the screen: the line above the transcript, the window that plays what the check could not
// tell, and both in the whole app. The check itself is played by the test: it saves what a check would find.
import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/gestures.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:meeting_recorder/engine/job.dart';
import 'package:meeting_recorder/engine/library.dart';
import 'package:meeting_recorder/engine/meeting_metadata.dart';
import 'package:meeting_recorder/engine/meeting_notes.dart';
import 'package:meeting_recorder/engine/model_download.dart' show modelFiles;
import 'package:meeting_recorder/engine/naming.dart';
import 'package:meeting_recorder/engine/recognizer.dart' show missingModels;
import 'package:meeting_recorder/engine/voice_check.dart';
import 'package:meeting_recorder/record/player.dart';
import 'package:meeting_recorder/sync/voice_sync.dart';
import 'package:meeting_recorder/ui/edit.dart';
import 'package:meeting_recorder/ui/home.dart';
import 'package:meeting_recorder/ui/meeting_list.dart';
import 'package:meeting_recorder/ui/meeting_view.dart';
import 'package:meeting_recorder/ui/theme.dart';
import 'package:meeting_recorder/ui/voice_questions.dart';
import 'package:path/path.dart' as p;
import 'home_page_test.dart' show close, open, settle;
import 'scratch_folders.dart';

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

  @override
  Future<void> toggle() async {
    playing = !playing;
    notifyListeners();
  }

  @override
  void seek(double seconds) => at(seconds);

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

/// Who said what in the made-up meeting, a word every half second. The numbers are those of the words.
const _said = [
  (0, 'We looked at the small room today.'), //          0 to 6
  (1, 'The ladder is still outside.'), //                7 to 11
  (2, 'I can bring the long table and the lamp.'), //   12 to 20
  (0, 'Is it the long one? Yes, the red one.'), //      21 to 29: from "Yes," on it was Sam Park
  (2, 'Please order nine chairs.'), //                  30 to 33
  (0, 'Lunch is at noon.'), //                          34 to 37
  (3, 'Fine with me.'), //                              38 to 40
  (1, 'Then we will meet here again on Monday.'), //    41 to 48
  (2, 'The keys are with me until then.'), //           49 to 55
  (3, 'Thank you all.'), //                             56 to 58
];
const _red = 'Yes, the red one.', _lunch = 'Lunch is at noon.', _chairs = 'Please order nine chairs.';

/// Speaker 3 (voice 2) has no name.
const _names = {'0': 'Jordan Lee', '1': 'Sam Park', '3': 'Riley Chen'};

Directory _meeting(
    {List<(int, String)> said = _said, Map<String, String> names = _names, Map<String, double> guessed = const {}, double? seconds, bool sound = true, Directory? at}) {
  final folder = at ?? Directory.systemTemp.createTempSync('synthetic-questions-');
  if (at == null) addTearDown(() => folder.deleteSync(recursive: true));
  if (sound) File(p.join(folder.path, 'audio.wav')).createSync(recursive: true);
  final words = <Map<String, Object>>[];
  for (final (spk, text) in said) {
    for (final w in text.split(' ')) {
      words.add({'w': w, 'spk': spk, 't': words.length * .5, 'end': words.length * .5 + .4});
    }
  }
  writeTranscript(folder.path, {
    'title': 'Synthetic review',
    'seconds': seconds ?? words.length * .5,
    'words': words,
    'names': {...names},
    'guessed': {...guessed},
    'turns': turnsOf(words),
    'segments': segmentsOfWords(words),
  });
  render(folder.path);
  return folder;
}

List<Map> _words(Directory folder) => (readTranscript(folder.path)['words'] as List).cast<Map>();

/// Where [said] is: the numbers of its first and its last word.
(int, int) _at(Directory folder, String said) {
  final words = [for (final w in _words(folder)) w['w'] as String], n = said.split(' ').length;
  final first = [for (var i = 0; i + n <= words.length; i++) i].firstWhere((i) => words.sublist(i, i + n).join(' ') == said);
  return (first, first + n - 1);
}

/// The names of whoever says these words now.
Set<String> _who(Directory folder, String said) {
  final (first, last) = _at(folder, said);
  final m = readMeeting(folder)!;
  return {for (final w in _words(folder).sublist(first, last + 1)) shownName(m, w['spk'] as int)};
}

/// A question about these words. [likely]: the voices that fit, best first.
VoiceQuestion _ask(Directory folder, String said, List<int> likely, {bool whole = false}) {
  final (first, last) = _at(folder, said);
  return VoiceQuestion(first: first, last: last, voice: _words(folder)[first]['spk'] as int, likely: likely, atStake: 3, whole: whole);
}

/// What a check leaves: words that went to another voice, and its questions. Returns how many short passages moved.
int _checked(Directory folder, {List<VoiceQuestion> questions = const [], Map<String, int> moves = const {}}) {
  final speakers = [for (final w in _words(folder)) w['spk'] as int];
  moves.forEach((said, spk) {
    final (first, last) = _at(folder, said);
    speakers.fillRange(first, last + 1, spk);
  });
  saveVoiceCheck(folder.path, readTranscript(folder.path), speakers, stretches: moves.length, questions: questions);
  return moves.length;
}

VoiceCheck _check(Directory folder) => readMeeting(folder)!.voiceCheck!;

/// Another computer works on the meeting.
File _workedOn(Directory folder) => File(p.join(folder.path, workingFile))
  ..writeAsStringSync(jsonEncode({'what': 'speakers', 'host': 'another computer', 'pid': 1}));

void main() {
  late _Player player;
  var checks = 0, undone = 0, lessons = 0;
  Progress? job;
  late void Function() again; // read the meeting again, as the library does after a change

  setUp(() {
    player = _Player();
    checks = undone = lessons = 0;
    job = null;
    askingIn = null; // a window that was open when the last test ended
  });

  Future<void> show(WidgetTester t, Directory folder,
      {Size size = const Size(1100, 850),
      double text = 1,
      Brightness look = Brightness.light,
      List<String> people = const [],
      List<String> missing = const [],
      Player? plays}) async {
    t.view.physicalSize = size;
    t.view.devicePixelRatio = 1;
    addTearDown(t.view.reset);
    void noop() {}
    await t.pumpWidget(MaterialApp(
      theme: appTheme(look),
      builder: (context, child) => MediaQuery(data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(text)), child: child!),
      home: Scaffold(
        body: StatefulBuilder(builder: (context, set) {
          again = () => set(noop);
          return MeetingView(
            meeting: readMeeting(folder)!,
            player: plays ?? player,
            job: job,
            people: () => people,
            onTranscribe: noop,
            onChanged: again,
            onDeleted: noop,
            onLearn: () => lessons++,
            onRespeak: noop,
            onCheckVoices: () => checks++,
            onUndoCheck: () => undone++,
            onAddSecond: noop,
            missingModels: missing,
            modelsFolder: '',
          );
        }),
      ),
    ));
    await t.pumpAndSettle();
    await t.tap(find.text('Transcript'));
    await t.pumpAndSettle();
  }

  Future<void> tap(WidgetTester t, Finder what) async {
    await t.tap(what);
    await t.pumpAndSettle();
  }

  Future<void> press(WidgetTester t, LogicalKeyboardKey key) async {
    await t.sendKeyEvent(key);
    await t.pumpAndSettle();
  }

  final window = find.byType(AlertDialog);
  Finder inWindow(Finder what) => find.descendant(of: window, matching: what);
  Finder button(String label) => inWindow(find.widgetWithText(OutlinedButton, label));

  /// The answers to choose from, in order.
  List<String> answers(WidgetTester t) => [
        for (final button in inWindow(find.byType(OutlinedButton)).evaluate())
          t.widgetList<Text>(find.descendant(of: find.byWidget(button.widget), matching: find.byType(Text))).last.data!,
      ];

  /// The line, whatever it says.
  final line = find.textContaining(RegExp('Passages under the wrong name|your ear|is not sure who said'));
  final offer = find.textContaining('Passages under the wrong name?');

  Future<Map<String, bool>> menu(WidgetTester t) async {
    await tap(t, find.byTooltip('More meeting actions'));
    return {
      for (final item in t.widgetList(find.byWidgetPredicate((w) => w is PopupMenuItem)).cast<PopupMenuItem>())
        if (item.child case Text(:final data?)) data: item.enabled,
    };
  }

  group('The line above the transcript', () {
    testWidgets('offers to check a recording nobody checked: what for, and how long it takes', (t) async {
      for (final (seconds, takes) in [(1800.0, 'less than a minute'), (9500.0, 'about 1 minute')]) {
        await show(t, _meeting(seconds: seconds));
        // A computer with less than six threads takes longer.
        final said = Platform.numberOfProcessors < 6 ? 'minute' : '($takes)';
        expect(t.widget<Text>(offer).data, allOf(startsWith('Passages under the wrong name? The app can check and move them ('), contains(said)));
      }
      await tap(t, find.text('Check now'));
      expect(checks, 1);
    });

    testWidgets('can be put away in this meeting for good, and brought back right then', (t) async {
      final folder = _meeting(), words = File(p.join(folder.path, 'transcript.json')).readAsStringSync();
      await show(t, folder);
      await tap(t, find.byTooltip('Don’t ask again'));
      expect(line, findsNothing);
      expect(find.text('You can still do this later: Check who said what in the ⋮ menu.'), findsOneWidget);
      await tap(t, find.text('Undo'));
      expect(offer, findsOneWidget);
      expect(voiceLineAway(folder.path), isFalse);
      await t.pumpAndSettle(const Duration(seconds: 1));

      await tap(t, find.byTooltip('Don’t ask again'));
      await t.pumpWidget(const SizedBox()); // the app is closed
      await show(t, folder);
      expect(line, findsNothing);
      // It goes with the meeting to other devices, and is no change to the transcript.
      expect(readMeetingMetadata(folder.path), containsPair('askWhoSaidWhat', false));
      expect(File(p.join(folder.path, 'transcript.json')).readAsStringSync(), words);
    });

    testWidgets('comes back with Undo also when another meeting is on the screen', (t) async {
      final folder = _meeting(), other = _meeting();
      await show(t, folder);
      await tap(t, find.byTooltip('Don’t ask again'));
      await show(t, other);
      expect(voiceLineAway(folder.path), isTrue);
      await tap(t, find.text('Undo'));
      expect((voiceLineAway(folder.path), voiceLineAway(other.path)), (false, false));
    });

    testWidgets('is not there for two people, without the sound or the speech models, or when there is nothing to ask', (t) async {
      final checked = _meeting();
      _checked(checked);
      for (final (why, folder, missing) in [
        ('two people', _meeting(said: const [(0, 'Good morning.'), (1, 'Good morning to you.')]), const <String>[]),
        ('no sound', _meeting(sound: false), const <String>[]),
        ('no models', _meeting(), const ['some model']),
        ('nothing to ask', checked, const <String>[]),
      ]) {
        await show(t, folder, missing: missing);
        expect(find.byType(Passage), findsWidgets);
        expect(line, findsNothing, reason: why);
      }
    });

    testWidgets('says how many passages need an ear, and goes away with the last of them', (t) async {
      final folder = _meeting();
      _checked(folder, questions: [_ask(folder, _red, [1, 0]), _ask(folder, _lunch, [3, 0])]);
      await show(t, folder);
      expect(find.text('2 passages need your ear: the app is not sure who said them.'), findsOneWidget);
      expect(skipVoiceQuestion(folder.path, _check(folder).questions.first), isNull);
      again();
      await t.pumpAndSettle();
      expect(find.text('1 passage needs your ear: the app is not sure who said it.'), findsOneWidget);
      expect(skipVoiceQuestion(folder.path, _check(folder).questions.first), isNull);
      again();
      await t.pumpAndSettle();
      expect(line, findsNothing);
    });

    testWidgets('makes room for the progress, and nothing can be changed until that is over', (t) async {
      final folder = _meeting();
      job = Progress(checkingVoices, .42);
      await show(t, folder);
      expect(find.text('Checking who said what… 42%'), findsOneWidget);
      expect(line, findsNothing);
      expect(await menu(t), containsPair('Check who said what', false));
    });

    testWidgets('waits while another computer works on the meeting', (t) async {
      final folder = _meeting();
      _checked(folder, questions: [_ask(folder, _red, [1, 0])]);
      await show(t, folder);
      final other = _workedOn(folder);
      await tap(t, find.text('Listen')); // it began a moment ago
      expect(window, findsNothing);
      expect(find.text(beingWorkedOn), findsOneWidget);
      again();
      await t.pump();
      expect(line, findsNothing);
      other.deleteSync();
      again();
      await t.pumpAndSettle();
      await tap(t, find.text('Listen'));
      expect(window, findsOneWidget);
    });
  });

  group("The meeting's menu", () {
    testWidgets('has the check next to Redo speakers, and Undo for as long as that is possible', (t) async {
      final folder = _meeting();
      await show(t, folder);
      var items = await menu(t);
      expect(items.keys, containsAllInOrder(['Redo speakers', 'Check who said what', 'Add second recording']));
      expect(items, allOf(containsPair('Check who said what', true), isNot(contains('Undo the check'))));
      await tap(t, find.text('Check who said what'));
      expect(checks, 1);

      _checked(folder, moves: {_red: 1});
      again();
      await t.pumpAndSettle();
      items = await menu(t);
      expect(items.keys, containsAllInOrder(['Check who said what', 'Undo the check', 'Add second recording']));
      await tap(t, find.text('Undo the check'));
      expect(undone, 1);

      forgetCheckCopies(folder.path);
      again();
      await t.pumpAndSettle();
      expect(await menu(t), isNot(contains('Undo the check')));
    });

    testWidgets('a check somebody asks for brings a line back that was put away, and says so away from the top', (t) async {
      final folder = _meeting();
      putVoiceLineAway(folder.path, true);
      await show(t, folder);
      expect(line, findsNothing);
      await menu(t);
      await tap(t, find.text('Check who said what'));
      expect((checks, voiceLineAway(folder.path)), (1, false));
      expect(find.textContaining('you can keep reading'), findsNothing); // its progress is in sight
      await tap(t, find.text('Summary'));
      await menu(t);
      await tap(t, find.text('Check who said what'));
      expect(checks, 2);
      expect(find.text('Checking who said what. That takes less than a minute, and you can keep reading.'), findsOneWidget);
    });
  });

  group('The window', () {
    /// The meeting with these questions, its window open.
    Future<Directory> asks(WidgetTester t, List<VoiceQuestion> Function(Directory folder) questions,
        {Directory? of, Size size = const Size(1100, 850), double text = 1, Brightness look = Brightness.light, List<String> people = const [], Player? plays}) async {
      final folder = of ?? _meeting();
      _checked(folder, questions: questions(folder));
      await show(t, folder, size: size, text: text, look: look, people: people, plays: plays);
      final open = find.widgetWithText(FilledButton, folder.listSync().any((f) => f.path.endsWith('audio.wav')) ? 'Listen' : 'Show me');
      await t.ensureVisible(open);
      await t.pumpAndSettle();
      await tap(t, open);
      return folder;
    }

    /// Two passages: one is Sam Park's, the other Riley Chen's.
    List<VoiceQuestion> two(Directory folder) => [_ask(folder, _red, [1, 0]), _ask(folder, _lunch, [3, 0])];

    /// One whole voice, then a passage.
    List<VoiceQuestion> whole(Directory folder) => [_ask(folder, _chairs, [1, 0], whole: true), _ask(folder, _lunch, [3, 0])];

    testWidgets('plays the passage, shows the words around it, and has everybody in the room to choose from, likeliest first', (t) async {
      final folder = await asks(t, two);
      expect(inWindow(find.text('Who says this?')), findsOneWidget);
      expect(inWindow(find.text('2 left')), findsOneWidget);
      expect(player.asked, [12.0]); // a second before "Yes,"
      expect(inWindow(find.byIcon(Icons.volume_up)), findsOneWidget);
      final end = _check(folder).questions.first.end;
      expect(end, closeTo(14.5 + .1 + .18 + .5, .01)); // half a second after "one."
      player.at(end - .05);
      expect(player.playing, isTrue);
      player.at(end);
      await t.pumpAndSettle();
      expect((player.playing, player.asked.length), (false, 1));
      expect(inWindow(find.byIcon(Icons.replay)), findsOneWidget);

      expect([for (final text in t.widgetList<Text>(inWindow(find.byType(Text)))) text.data ?? text.textSpan!.toPlainText()], containsAllInOrder([
        'Sam Park  …still outside.',
        'Speaker 3  I can bring the long table and the lamp.',
        'Jordan Lee  Is it the long one?',
        _red,
        'Speaker 3  $_chairs',
        'Jordan Lee  $_lunch',
        'Play again',
        'at 0:13',
      ]));
      expect(answers(t), ['Sam Park', 'Jordan Lee', 'Speaker 3', 'Riley Chen', 'Someone else…']);
    });

    testWidgets('an answer moves the words, and the next passage plays by itself', (t) async {
      final folder = await asks(t, two);
      await tap(t, button('Sam Park'));
      expect(_who(folder, _red), {'Sam Park'});
      expect(_who(folder, 'Is it the long one?'), {'Jordan Lee'});
      expect(player.asked, [12.0, 16.0]);
      expect(inWindow(find.text(_lunch)), findsOneWidget);
      expect(inWindow(find.text('Last one')), findsOneWidget);
      expect(answers(t).first, 'Riley Chen');
      expect(player.playing, isTrue);
      expect(lessons, 0); // the voices are learned once, when the window closes
      await tap(t, find.byTooltip('Close'));
      expect(window, findsNothing);
      expect((player.playing, lessons), (false, 1));
      expect(find.descendant(of: find.byType(Passage), matching: find.textContaining(_red)), findsOneWidget);
      expect(find.text('1 passage needs your ear: the app is not sure who said it.'), findsOneWidget);
    });

    testWidgets('the second tap of two is no answer to the next question', (t) async {
      final folder = await asks(t, two), at = t.getCenter(button('Jordan Lee'));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 40));
      await t.tapAt(at);
      await t.pump(const Duration(milliseconds: 40));
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(_check(folder).answered, 1);
      await t.tapAt(at);
      await t.pumpAndSettle();
      expect(_check(folder).answered, 2);
    });

    testWidgets('Skip changes nothing, Back asks the last one again, and closed it goes on from there', (t) async {
      final folder = await asks(t, two);
      expect(t.widget<TextButton>(inWindow(find.widgetWithText(TextButton, 'Back'))).onPressed, isNull); // nothing answered yet
      await tap(t, inWindow(find.text('Skip')));
      expect(_who(folder, _red), {'Jordan Lee'});
      expect(inWindow(find.text(_lunch)), findsOneWidget);
      await tap(t, inWindow(find.text('Back')));
      expect(inWindow(find.text(_red)), findsOneWidget);
      expect(player.asked, [12.0, 16.0, 12.0]);
      await tap(t, button('Sam Park'));
      await tap(t, find.byTooltip('Close'));

      await t.pumpWidget(const SizedBox()); // the app is closed
      await show(t, folder);
      expect(find.text('1 passage needs your ear: the app is not sure who said it.'), findsOneWidget);
      await tap(t, find.text('Listen'));
      expect(inWindow(find.text(_lunch)), findsOneWidget);
      await tap(t, inWindow(find.text('Back')));
      expect(inWindow(find.text('2 left')), findsOneWidget);
      expect(_who(folder, _red), {'Jordan Lee'});
    });

    testWidgets('someone who is not in the room yet: the name is typed or tapped as everywhere', (t) async {
      final folder = await asks(t, two, people: ['Casey Morgan', 'Alex Rivera']);
      await tap(t, button('Someone else…'));
      final field = inWindow(find.byType(TextField));
      expect(t.widget<TextField>(field).focusNode!.hasFocus, isTrue);
      await tap(t, inWindow(find.text('Cancel')));
      expect(answers(t), hasLength(5));
      await tap(t, button('Someone else…'));
      t.testTextInput.enterText('casey  morgan');
      await t.pumpAndSettle();
      await t.testTextInput.receiveAction(TextInputAction.done);
      await t.pumpAndSettle();
      expect(_who(folder, _red), {'Casey Morgan'});
      expect(inWindow(find.text(_lunch)), findsOneWidget);
      expect(answers(t), contains('Casey Morgan')); // in the room from now on
      await tap(t, button('Someone else…'));
      await tap(t, inWindow(find.widgetWithText(ActionChip, 'Alex Rivera')));
      expect(_who(folder, _lunch), {'Alex Rivera'});
    });

    testWidgets('a whole voice comes first: three of its passages play, and All of it settles everything it said', (t) async {
      final folder = await asks(t, whole);
      expect(inWindow(find.text('Is all of Speaker 3 Sam Park?')), findsOneWidget);
      expect(answers(t), ['All of it', 'Only this passage', 'No, someone else…']);
      expect(inWindow(find.text('More of Speaker 3')), findsOneWidget);
      final first = _check(folder).questions.first;
      expect(player.asked, [first.start]);
      player.at(first.end);
      await t.pumpAndSettle();
      expect(player.asked.last, 6.0); // its longest passage besides
      player.at(6.0 + 4.6);
      await t.pumpAndSettle();
      expect(player.asked.last, 24.5);
      player.at(24.5 + 3.6);
      await t.pumpAndSettle();
      expect((player.asked.length, player.playing), (3, false));
      await tap(t, inWindow(find.textContaining('I can bring the long table'))); // only that one again
      player.at(6.0 + 4.6);
      await t.pumpAndSettle();
      expect((player.asked.length, player.playing), (4, false));

      await tap(t, button('All of it'));
      for (final said in ['I can bring the long table and the lamp.', _chairs, 'The keys are with me until then.']) {
        expect(_who(folder, said), {'Sam Park'});
      }
      expect(inWindow(find.text('Who says this?')), findsOneWidget);
      expect(answers(t), isNot(contains('Speaker 3')));
      await tap(t, inWindow(find.text('Back')));
      expect(inWindow(find.text('Is all of Speaker 3 Sam Park?')), findsOneWidget);
      expect(_who(folder, _chairs), {'Speaker 3'});
    });

    testWidgets('of a whole voice only this passage can be someone else', (t) async {
      final folder = await asks(t, whole);
      await tap(t, button('Only this passage'));
      expect(_who(folder, _chairs), {'Sam Park'});
      expect(_who(folder, 'The keys are with me until then.'), {'Speaker 3'});
      expect(inWindow(find.text(_lunch)), findsOneWidget);
    });

    testWidgets('a whole voice can be another one in the room, somebody new, or stay open for good', (t) async {
      for (final (choice, name) in [('Riley Chen', 'Riley Chen'), (null, 'Casey Morgan'), ('I don’t know', 'Speaker 3')]) {
        final folder = await asks(t, whole);
        await tap(t, button('No, someone else…'));
        expect(inWindow(find.text('Who is Speaker 3?')), findsOneWidget);
        expect(find.widgetWithText(ActionChip, 'Sam Park'), findsNothing); // that was the answer No
        if (choice != null) {
          await tap(t, inWindow(find.widgetWithText(ActionChip, choice)));
        } else {
          t.testTextInput.enterText(name);
          await t.pumpAndSettle();
          await tap(t, inWindow(find.text('Save')));
        }
        expect({..._who(folder, _chairs), ..._who(folder, 'The keys are with me until then.')}, {name});
        expect(inWindow(find.text(_lunch)), findsOneWidget);
        expect(_check(folder).questions, hasLength(1));
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('a name the app only suggests is asked as one', (t) async {
      await asks(t, whole, of: _meeting(names: {..._names, '2': 'Casey Morgan'}, guessed: {'2': .7}));
      expect(inWindow(find.text('Is all of “Casey Morgan?” Sam Park?')), findsOneWidget);
    });

    testWidgets('says when that was the last one, and Undo asks it again', (t) async {
      final folder = await asks(t, (f) => [_ask(f, _red, [1, 0])]);
      await tap(t, button('Sam Park'));
      expect(window, findsNothing);
      expect(line, findsNothing);
      expect(find.text('That was the last one. Thank you.'), findsOneWidget);
      expect((_who(folder, _red).single, lessons), ('Sam Park', 1));
      await tap(t, find.text('Undo'));
      expect((_who(folder, _red).single, lessons), ('Jordan Lee', 2)); // what was learned from it goes too
      expect(find.text('1 passage needs your ear: the app is not sure who said it.'), findsOneWidget);
    });

    testWidgets('closed without an answer nothing is said and nothing is learned', (t) async {
      final folder = await asks(t, two), before = File(p.join(folder.path, 'transcript.json')).readAsStringSync();
      await press(t, LogicalKeyboardKey.escape);
      expect(window, findsNothing);
      expect(find.byType(SnackBar), findsNothing);
      expect((lessons, File(p.join(folder.path, 'transcript.json')).readAsStringSync()), (0, before));
      expect(find.textContaining('2 passages need your ear'), findsOneWidget);
    });

    testWidgets('keys: a number chooses, Space plays again, Escape closes', (t) async {
      final folder = await asks(t, (f) => [_ask(f, _chairs, [1, 0], whole: true), ...two(f)], people: ['Casey Morgan']);
      await press(t, LogicalKeyboardKey.digit2); // only this passage
      expect(_who(folder, _chairs), {'Sam Park'});
      expect(player.asked, [14.0, 12.0]);
      await press(t, LogicalKeyboardKey.space);
      expect(player.asked, [14.0, 12.0, 12.0]);
      await press(t, LogicalKeyboardKey.digit9); // nobody has that number
      expect(_check(folder).answered, 1);
      await press(t, LogicalKeyboardKey.numpad1);
      expect(_who(folder, _red), {'Sam Park'});

      await press(t, LogicalKeyboardKey.digit5); // someone else: numbers and spaces belong to the name now
      expect(inWindow(find.byType(TextField)), findsOneWidget);
      final played = player.asked.length;
      await press(t, LogicalKeyboardKey.digit1);
      await press(t, LogicalKeyboardKey.space);
      expect((_check(folder).answered, player.asked.length), (2, played));
      await tap(t, inWindow(find.text('Cancel')));
      await press(t, LogicalKeyboardKey.space);
      expect(player.asked.length, played + 1);

      Focus.of(t.element(inWindow(find.text('Back')))).requestFocus(); // on a button, Space presses that
      await t.pump();
      await press(t, LogicalKeyboardKey.space);
      expect(_check(folder).answered, 1);
      await press(t, LogicalKeyboardKey.escape);
      expect(window, findsNothing);
    });

    testWidgets('the recording and the transcript stay where they were', (t) async {
      final long = _meeting(said: [for (var i = 0; i < 60; i++) (i % 4, 'Passage number $i has these words in it.')]);
      _checked(long, questions: [_ask(long, 'Passage number 50 has these words in it.', [1, 0]), _ask(long, 'Passage number 40 has these words in it.', [1, 0])]);
      await show(t, long);
      await player.playFrom(9);
      await tap(t, find.text('Listen'));
      expect(player.asked.last, greaterThan(190)); // passage 50
      player.at(player.position + 1);
      await t.pumpAndSettle();
      expect(find.textContaining('Passage number 0 '), findsOneWidget); // behind the window
      await tap(t, button('Sam Park'));
      player.at(player.position + 1);
      await t.pumpAndSettle();
      await press(t, LogicalKeyboardKey.escape);
      expect((player.position, player.playing), (9, false));
      expect(find.textContaining('Passage number 0 '), findsOneWidget);
      expect(find.text('1 passage needs your ear: the app is not sure who said it.'), findsOneWidget);
    });

    testWidgets('nothing is saved while another computer works on the meeting, and it says so', (t) async {
      final folder = await asks(t, two), other = _workedOn(folder);
      await tap(t, button('Sam Park'));
      expect(inWindow(find.text(beingWorkedOn)), findsOneWidget);
      expect((_check(folder).answered, player.asked.length), (0, 1));
      other.deleteSync();
      await tap(t, button('Sam Park'));
      expect(inWindow(find.text(beingWorkedOn)), findsNothing);
      expect(_check(folder).answered, 1);
    });

    testWidgets('words somebody changed meanwhile are not asked any more, and it says so', (t) async {
      final folder = await asks(t, two);
      final (first, last) = _at(folder, _red);
      expect(moveWords(folder.path, first, last, spk: 3), isNull);
      await tap(t, button('Sam Park'));
      expect(_who(folder, _red), {'Riley Chen'});
      expect(inWindow(find.text('These words were changed in the meantime, so your answer was not saved.')), findsOneWidget);
      expect(inWindow(find.text(_lunch)), findsOneWidget);
      await tap(t, button('Riley Chen'));
      expect(window, findsNothing);
    });

    testWidgets('says so too when the last question went away meanwhile', (t) async {
      final folder = await asks(t, (f) => [_ask(f, _red, [1, 0])]);
      final (first, last) = _at(folder, _red);
      expect(moveWords(folder.path, first, last, spk: 3), isNull);
      await tap(t, button('Sam Park'));
      expect((_who(folder, _red).single, window.evaluate().length, lessons), ('Riley Chen', 0, 0));
      expect(find.text('These words were changed in the meantime, so your answer was not saved.'), findsOneWidget);
      expect(line, findsNothing); // what is on the screen was read again
    });

    testWidgets('without a sound device it says so and still takes the answer', (t) async {
      final start = Player.startSound;
      Player.startSound = () async => throw StateError('no sound here');
      addTearDown(() => Player.startSound = start);
      final silent = Player();
      addTearDown(silent.dispose);
      final folder = await asks(t, two, plays: silent);
      expect(inWindow(find.textContaining('There is no sound output right now.')), findsOneWidget);
      expect(inWindow(find.text('Play')), findsOneWidget);
      await tap(t, button('Sam Park'));
      expect(_who(folder, _red), {'Sam Park'});
      expect(inWindow(find.text(_lunch)), findsOneWidget);
    });

    testWidgets('without the sound file it can be told by reading', (t) async {
      final folder = await asks(t, whole, of: _meeting(sound: false));
      expect(find.text('The app is not sure who said 2 passages. Perhaps you can tell.'), findsOneWidget);
      expect(inWindow(find.text('There is no recording on this device. The words may tell you who it was.')), findsOneWidget);
      expect(inWindow(find.byIcon(Icons.play_circle_outline)), findsNothing);
      await press(t, LogicalKeyboardKey.space);
      await press(t, LogicalKeyboardKey.digit1);
      expect(_who(folder, _chairs), {'Sam Park'});
      expect(player.asked, isEmpty);
    });

    testWidgets('fits a small phone with double text, light and dark, and a finger finds every button', (t) async {
      const size = Size(360, 640);
      for (final (text, look) in [(1.0, Brightness.light), (2.0, Brightness.dark), (2.0, Brightness.light)]) {
        final folder = await asks(t, whole, size: size, text: text, look: look, people: ['Casey Morgan']);
        expect(t.takeException(), isNull, reason: '$text');
        Future<void> reach(Finder what) async {
          final height = t.getSize(what).height, width = t.getSize(what).width;
          expect(height, greaterThanOrEqualTo(44), reason: '$what $text');
          expect(width, greaterThanOrEqualTo(44), reason: '$what $text');
          await t.ensureVisible(what);
          await t.pumpAndSettle();
          expect(what.hitTestable(), findsOneWidget, reason: '$what $text');
          expect((Offset.zero & size).expandToInclude(t.getRect(what)), Offset.zero & size, reason: '$what $text');
        }

        Finder rows() => inWindow(find.byType(ListTile));
        for (final row in [rows().first, rows().last, inWindow(find.byWidgetPredicate((w) => w is FilledButton))]) {
          await reach(row);
        }
        for (final label in answers(t)) {
          await reach(button(label));
        }
        for (final what in ['Back', 'Skip']) {
          await reach(inWindow(find.widgetWithText(TextButton, what)));
        }
        await reach(inWindow(find.widgetWithIcon(IconButton, Icons.close)));

        await t.ensureVisible(button('No, someone else…'));
        await t.pumpAndSettle();
        await tap(t, button('No, someone else…'));
        t.view.viewInsets = const FakeViewPadding(bottom: 250); // the keyboard
        await t.pumpAndSettle();
        final room = Offset.zero & Size(size.width, size.height - 250);
        for (final what in [inWindow(find.byType(TextField)), inWindow(find.text('Save')), inWindow(find.text('Cancel'))]) {
          expect(what.hitTestable(), findsOneWidget, reason: '$what $text');
          expect(room.expandToInclude(t.getRect(what)), room, reason: '$what $text');
        }
        t.testTextInput.enterText('Casey');
        await t.pumpAndSettle();
        await tap(t, find.widgetWithText(ListTile, 'Casey Morgan').hitTestable());
        t.view.viewInsets = FakeViewPadding.zero;
        await t.pumpAndSettle();
        expect(_who(folder, _chairs), {'Casey Morgan'});
        for (final label in answers(t)) {
          await reach(button(label));
        }
        expect(t.takeException(), isNull, reason: '$text');
        await t.pumpWidget(const SizedBox());
      }
    });

    testWidgets('names read well on it, light and dark', (t) async {
      double ratio(Color a, Color b) {
        final x = a.computeLuminance(), y = b.computeLuminance();
        return ((x > y ? x : y) + .05) / ((x > y ? y : x) + .05);
      }

      for (final look in Brightness.values) {
        final scheme = appTheme(look).colorScheme;
        for (final color in look == Brightness.light ? speakerColors : speakerColorsDark) {
          expect(ratio(color, scheme.surfaceContainerHigh), greaterThanOrEqualTo(4.5), reason: '$look $color');
          expect(ratio(color, scheme.surface), greaterThanOrEqualTo(4.5), reason: '$look $color behind its number');
        }
      }
    });

    testWidgets('a screen reader hears the question, the passage, and what each button does', (t) async {
      final reader = t.ensureSemantics();
      await asks(t, whole);
      expect(find.bySemanticsLabel('Is all of Speaker 3 Sam Park?'), findsWidgets);
      expect(find.bySemanticsLabel('This passage: $_chairs'), findsOneWidget);
      expect(t.getSemantics(button('All of it')), isSemantics(label: 'All of it', isButton: true, hasTapAction: true)); // not "1 All of it"
      // Said by itself when the next question comes.
      expect(t.getSemantics(inWindow(find.text('2 left'))), isSemantics(label: 'Is all of Speaker 3 Sam Park?\n2 left', isLiveRegion: true));
      expect(t.getSemantics(inWindow(find.byTooltip('Close'))), isSemantics(tooltip: 'Close', isButton: true));
      expect(t.getSemantics(inWindow(find.widgetWithText(TextButton, 'Back'))),
          isSemantics(label: 'Back', tooltip: 'Take back the last answer', isButton: true, isEnabled: false));
      expect(t.getSemantics(inWindow(find.text('Play again'))), isSemantics(label: 'Play again', tooltip: '', isButton: true, hasTapAction: true));
      await tap(t, button('Only this passage'));
      expect(t.getSemantics(button('Riley Chen')), isSemantics(label: 'Riley Chen', isButton: true, hasTapAction: true));
      reader.dispose();
    });
  });

  group('The place in the transcript', () {
    /// Where the line with [word] is on the screen.
    double at(WidgetTester t, String word) {
      final text = t.renderObject<RenderParagraph>(
          find.byWidgetPredicate((w) => w is RichText && w.text.toPlainText().split(' ').contains(word), skipOffstage: false));
      final i = ' ${text.text.toPlainText()} '.indexOf(' $word ');
      return text.localToGlobal(text.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1)).first.toRect().topLeft).dy;
    }

    Future<void> scroll(WidgetTester t, double by) async {
      await t.sendEventToBinding(PointerScrollEvent(position: const Offset(500, 400), scrollDelta: Offset(0, by)));
      await t.pumpAndSettle();
    }

    testWidgets('stays while the check runs, when it moved passages above and in sight, and after its Undo', (t) async {
      final folder = _meeting(said: [for (var i = 0; i < 40; i++) (i % 4, 'a$i ${'word ' * 40}z$i')]);
      await show(t, folder);
      await scroll(t, 1500);
      // The first one that begins in sight and does not join another.
      final first = [for (var i = 0; i < 40; i += 2) i].firstWhere((i) => find.textContaining('a$i ').evaluate().isNotEmpty && at(t, 'a$i') > 200);
      final before = at(t, 'a$first');
      Future<void> stays(String when) async {
        again();
        await t.pumpAndSettle();
        expect(at(t, 'a$first'), moreOrLessEquals(before, epsilon: 1), reason: when);
      }

      job = Progress(checkingVoices, 0);
      await stays('it starts');
      // Every other passage joins the one before it, so nothing in sight begins where it did.
      _checked(folder, moves: {for (var i = 1; i < 40; i += 2) 'a$i ${'word ' * 40}z$i': (i - 1) % 4}, questions: [_ask(folder, 'a0 ${'word ' * 40}z0', [1, 0])]);
      job = null;
      await stays('it is done');
      expect(readMeeting(folder)!.turns, hasLength(20));
      await t.runAsync(() => undoVoiceCheck(folder.path));
      await stays('it was undone');
      expect(readMeeting(folder)!.turns, hasLength(40));
    });

    testWidgets('stays when a long passage that fills the screen was cut above that, or joins those around it', (t) async {
      String said(int i) => 'a$i ${'word ' * 400}b$i ${'word ' * 500}z$i';
      final folder = _meeting(said: [for (var i = 0; i < 6; i++) (i % 3, said(i))]);
      await show(t, folder);
      while (find.textContaining('a2 ').evaluate().isEmpty) {
        await scroll(t, 700);
      }
      await scroll(t, at(t, 'b2') - 400);
      expect(at(t, 'a2'), lessThan(0));
      expect(at(t, 'z2'), greaterThan(850));
      _checked(folder, moves: {'a2 word word': 0}); // the first words of it were somebody else's
      again();
      await t.pumpAndSettle();
      expect(readMeeting(folder)!.turns, hasLength(7));
      expect(at(t, 'b2'), moreOrLessEquals(400, epsilon: 80)); // three lines
      final before = at(t, 'b2');
      _checked(folder, moves: {for (final i in [1, 2, 3]) said(i): 1}); // and 4 has that voice already
      again();
      await t.pumpAndSettle();
      expect(readMeeting(folder)!.turns, hasLength(3));
      expect(at(t, 'b2'), moreOrLessEquals(before, epsilon: 80));
    });

    testWidgets('stays when the check was started from another page', (t) async {
      final folder = _meeting(said: [for (var i = 0; i < 40; i++) (i % 4, 'a$i ${'word ' * 40}z$i')]);
      await show(t, folder);
      await scroll(t, 1500);
      final first = [for (var i = 0; i < 40; i++) i].firstWhere((i) => find.textContaining('z$i').evaluate().isNotEmpty && at(t, 'z$i') > 200);
      await tap(t, find.text('Summary'));
      _checked(folder, moves: {for (var i = 1; i < 40; i += 2) 'a$i ${'word ' * 40}z$i': (i - 1) % 4});
      again();
      await t.pumpAndSettle();
      await tap(t, find.text('Transcript'));
      expect(find.textContaining('z$first'), findsOneWidget);
    });
  });

  testWidgets('scrolling 1,100 passages neither reads a file nor builds the line again', (t) async {
    final folder = _meeting(said: [for (var i = 0; i < 1100; i++) (i % 5, 'Passage $i ${'word ' * 16}end.')]);
    _checked(folder, questions: [for (var i = 0; i < 20; i++) _ask(folder, 'Passage ${i * 50 + 7} ${'word ' * 16}end.', [0, 1])]);
    final disk = _Disk();
    IOOverrides.global = disk;
    addTearDown(() => IOOverrides.global = null);
    await show(t, folder);
    expect(find.textContaining('20 passages need your ear'), findsOneWidget);
    await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 500))); // the words of a long recording
    await t.pumpAndSettle();
    Future<Set<Type>> built(Future<void> Function() what) async {
      final types = <Type>{};
      debugOnRebuildDirtyWidget = (e, before) => before ? types.add(e.widget.runtimeType) : null;
      await what();
      debugOnRebuildDirtyWidget = null;
      return types;
    }

    Future<void> scroll(double by) async {
      for (var i = 0; i < 30; i++) {
        await t.sendEventToBinding(PointerScrollEvent(position: const Offset(500, 400), scrollDelta: Offset(0, by)));
        await t.pump(const Duration(milliseconds: 16));
      }
    }

    disk.files = 0;
    for (final by in [5.0, 900.0]) { // the line in sight, then far away from it
      final again = await built(() => scroll(by));
      expect(again, isNot(anyOf(contains(MeetingView), contains(FilledButton))), reason: '$by');
      expect(find.text('Listen').hitTestable(), by == 5 ? findsOneWidget : findsNothing);
    }
    expect(disk.files, 0);

    await scroll(-1200);
    await t.pumpAndSettle();
    await tap(t, find.text('Listen'));
    disk.files = 0;
    final playing = await built(() async {
      for (var i = 0; i < 10; i++) {
        player.at(player.position + .1);
        await t.pump(const Duration(milliseconds: 100));
      }
    });
    expect(playing, isNot(anyOf(contains(MeetingView), contains(Passage), contains(AlertDialog)))); // only its button
    expect(disk.files, 0);
  });

  group('In the whole app', () {
    final env = ownFolders('voice_questions');
    final skip = !Platform.isLinux ||
        ['MEETING_NOTES_DIR', 'XDG_CONFIG_HOME', 'XDG_DATA_HOME'].any((name) => !(env[name] ?? '').startsWith('/tmp/'));
    final notes = Directory(env['MEETING_NOTES_DIR'] ?? '');
    final models = Directory('${env['MEETING_DATA'] ?? '${env['XDG_DATA_HOME']}/meeting-recorder'}/models');
    late Directory garden, chairs; // the newest meeting and the one before it
    final asked = <(JobKind, String)>[];
    late Completer<String?> check; // done when the test says so
    late void Function(Progress) progress;
    late void Function(String) found;

    setUpAll(() async {
      if (skip) return;
      Player.startSound = () async => throw StateError('no sound here');
      await VoiceSync.instance.start(); // its timer lives as long as the app, not one test
    });
    setUp(() {
      if (skip) return;
      if (notes.existsSync()) notes.deleteSync(recursive: true);
      Directory at(int daysAgo) {
        final day = DateTime.now().subtract(Duration(days: daysAgo)).toIso8601String().substring(0, 10);
        return Directory(p.join(notes.path, '${day}_090000'))..createSync(recursive: true);
      }

      void titled(Directory folder, String title) => writeTranscript(folder.path, readTranscript(folder.path)..['title'] = title);
      titled(garden = _meeting(at: at(0)), 'Garden day');
      titled(chairs = _meeting(at: at(1)), 'Chairs');
      for (final m in modelFiles) {
        File(m.proof == null ? '${models.path}/${m.name}' : '${models.path}/${m.name}/${m.proof}').createSync(recursive: true);
      }
      for (final file in missingModels(models.path)) {
        File('${models.path}/$file').createSync(recursive: true);
      }
      asked.clear();
      check = Completer();
      startJob = (kind, target, models, {second, people = 0, threads = 6, onProgress, onFound, stop}) {
        asked.add((kind, p.basename(target)));
        if (kind != JobKind.checkVoices) return Future.value();
        progress = onProgress!;
        found = onFound!;
        return check.future;
      };
      addTearDown(() {
        startJob = runJob;
        if (models.existsSync()) models.deleteSync(recursive: true);
      });
    });

    Finder passage(String who) => find.descendant(of: find.byType(Passage), matching: find.text(who));
    String transcript(Directory folder) => File(p.join(folder.path, 'transcript.json')).readAsStringSync();

    Future<void> openTranscript(WidgetTester t, String title) async {
      await t.tap(find.descendant(of: find.byType(MeetingList), matching: find.text(title)));
      await settle(t, () => find.byType(MeetingView).evaluate().isNotEmpty);
      await t.pumpAndSettle();
      await t.tap(find.widgetWithText(ChoiceChip, 'Transcript'));
      await t.pumpAndSettle();
    }

    /// The check of [folder] is over: it found [moves] and has [questions].
    Future<void> over(WidgetTester t, Directory folder, {Map<String, int> moves = const {}, List<VoiceQuestion> questions = const []}) async {
      found('${_checked(folder, moves: moves, questions: questions)}');
      check.complete(null);
      final home = t.state(find.byType(HomePage, skipOffstage: false)) as dynamic;
      await settle(t, () => (home.jobs as Map).isEmpty && (home.meetings as List<Meeting>).any((m) => m.folder == folder.path && m.voiceCheck != null));
      await t.pumpAndSettle();
    }

    testWidgets('the check shows its progress, says what moved, and Undo brings everything back', (t) async {
      for (final size in const [Size(1100, 800), Size(400, 800)]) {
        check = Completer();
        asked.clear();
        final before = transcript(garden);
        await open(t, size);
        await openTranscript(t, 'Garden day');
        await tap(t, find.text('Check now'));
        expect(asked, [(JobKind.checkVoices, p.basename(garden.path))]);
        progress(Progress('Finding the voices', .42)); // the engine's own words for its steps are not shown
        await t.pump();
        expect(find.text('Checking who said what… 42%'), findsOneWidget);
        expect(find.textContaining('Checking 42%'), size.width > 720 ? findsOneWidget : findsNothing); // in the list
        expect(jsonDecode(File(p.join(garden.path, workingFile)).readAsStringSync()), containsPair('what', 'speakers')); // for other devices
        expect(line, findsNothing);

        await over(t, garden, moves: {_red: 1, _lunch: 3}, questions: [_ask(garden, _chairs, [1, 0])]);
        expect(find.text('Moved 2 short passages to someone else.'), findsOneWidget);
        await settle(t, () => find.text('1 passage needs your ear: the app is not sure who said it.').evaluate().isNotEmpty);
        await settle(t, () => asked.length == 2);
        expect(asked.last, (JobKind.learn, p.basename(garden.path)));

        await tap(t, find.text('Undo'));
        await settle(t, () => transcript(garden) == before);
        await settle(t, () => find.text('The check was undone.').evaluate().isNotEmpty && line.evaluate().isEmpty);
        await t.pumpAndSettle();
        expect(line, findsNothing, reason: 'the same check is not offered again');
        expect(await menu(t), isNot(contains('Undo the check')));
        expect(t.takeException(), isNull);
        await close(t);
        putVoiceLineAway(garden.path, false);
      }
    }, skip: skip);

    testWidgets('Undo of a check leaves the questions there were before it', (t) async {
      _checked(garden, moves: {_lunch: 3}, questions: [_ask(garden, _red, [1, 0])]);
      await open(t, const Size(1100, 800));
      await openTranscript(t, 'Garden day');
      await menu(t);
      await tap(t, find.text('Check who said what'));
      await over(t, garden, moves: {_chairs: 1});
      await settle(t, () => find.text('Undo').evaluate().isNotEmpty);
      await tap(t, find.text('Undo'));
      await settle(t, () => find.text('The check was undone.').evaluate().isNotEmpty);
      final left = find.text('1 passage needs your ear: the app is not sure who said it.');
      await settle(t, () => left.evaluate().isNotEmpty);
      expect((voiceLineAway(garden.path), _check(garden).questions.length), (false, 1));
      expect(left, findsOneWidget);
      await close(t);
    }, skip: skip);

    testWidgets('its message fits what happened, and names a meeting that is not open', (t) async {
      await open(t, const Size(1100, 800));
      await openTranscript(t, 'Garden day');
      await tap(t, find.text('Check now'));
      await over(t, garden, moves: {_red: 1});
      expect(find.text('Moved 1 short passage to someone else.'), findsOneWidget);
      await t.pump(const Duration(seconds: 21));
      await t.pumpAndSettle();
      expect(find.byType(SnackBar), findsNothing, reason: 'it goes by itself; Undo stays in the menu');
      expect(await menu(t), containsPair('Undo the check', true));

      check = Completer();
      await tap(t, find.text('Check who said what'));
      await over(t, garden);
      expect(find.text('Checked: nothing had to move.'), findsOneWidget);
      expect(find.text('Undo'), findsNothing);

      check = Completer();
      await openTranscript(t, 'Chairs');
      await tap(t, find.text('Check now'));
      await openTranscript(t, 'Garden day');
      await over(t, chairs, moves: {_red: 1, _lunch: 3});
      await settle(t, () => find.text('Chairs: moved 2 short passages to someone else.').evaluate().isNotEmpty);
      await tap(t, find.text('Undo'));
      await settle(t, () => readMeeting(chairs)!.voiceCheck == null);
      expect(_who(chairs, _red), {'Jordan Lee'});
      expect(t.takeException(), isNull);
      await close(t);
    }, skip: skip);

    testWidgets('a check that fails says why and changes nothing', (t) async {
      final before = transcript(garden);
      await open(t, const Size(1100, 800));
      await openTranscript(t, 'Garden day');
      await tap(t, find.text('Check now'));
      check.complete('Who said what was not checked.');
      await settle(t, () => find.text('Garden day: Who said what was not checked.').evaluate().isNotEmpty);
      await t.pumpAndSettle();
      expect(offer, findsOneWidget);
      expect((asked.length, transcript(garden)), (1, before));
      await close(t);
    }, skip: skip);

    testWidgets('Undo waits for the next check to end', (t) async {
      _checked(garden, moves: {_red: 1});
      await open(t, const Size(1100, 800));
      await openTranscript(t, 'Garden day');
      final home = t.state(find.byType(HomePage)) as dynamic;
      await menu(t);
      await tap(t, find.text('Check who said what'));
      unawaited(home.undoCheckOf(readMeeting(garden)!) as Future<void>); // the message of the last check is still there
      await t.pump();
      expect(find.text(beingWorkedOn), findsOneWidget);
      expect(_check(garden).canUndo, isTrue);
      check.complete(null);
      await settle(t, () => (home.jobs as Map).isEmpty);
      await close(t);
    }, skip: skip);

    testWidgets('answers show in the transcript, are learned once, and no summary is written while the window is open', (t) async {
      _checked(garden, questions: [_ask(garden, _red, [1, 0]), _ask(garden, _lunch, [3, 0])]);
      await open(t, const Size(1100, 1600));
      await openTranscript(t, 'Garden day');
      await settle(t, () => readMeetingNotes(readMeeting(chairs)!) != null); // both have their quick summary
      asked.clear();
      await tap(t, find.text('Listen'));
      // Another device sends a meeting without a summary.
      final later = _meeting(at: Directory(p.join(notes.path, '${p.basename(garden.path).substring(0, 10)}_100000')));
      Future<void> wait() async {
        for (var i = 0; i < 60; i++) {
          await t.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
          await t.pump(const Duration(milliseconds: 100));
        }
      }

      final home = t.state(find.byType(HomePage)) as dynamic;
      unawaited(home.refresh() as Future<void>);
      await tap(t, button('Sam Park'));
      await wait();
      expect((home.meetings as List).length, 3);
      expect(readMeetingNotes(readMeeting(later)!), isNull);
      expect(asked, isEmpty);
      await tap(t, button('Riley Chen'));
      expect(find.text('That was the last one. Thank you.'), findsOneWidget);
      await settle(t, () => line.evaluate().isEmpty);
      expect((passage('Riley Chen').evaluate().length, passage('Sam Park').evaluate().length), (2, 3));
      await settle(t, () => asked.isNotEmpty);
      expect(asked, [(JobKind.learn, p.basename(garden.path))]);
      await settle(t, () => readMeetingNotes(readMeeting(later)!) != null);
      expect(t.takeException(), isNull);
      await close(t);
    }, skip: skip);

    testWidgets('an answer is saved though the phone was turned under the window', (t) async {
      _checked(garden, questions: [_ask(garden, _red, [1, 0]), _ask(garden, _lunch, [3, 0])]);
      await open(t, const Size(1000, 800));
      await openTranscript(t, 'Garden day');
      await tap(t, find.text('Listen'));
      await t.binding.setSurfaceSize(const Size(400, 1000));
      await t.pumpAndSettle();
      await tap(t, button('Sam Park'));
      expect(_who(garden, _red), {'Sam Park'});
      await tap(t, button('Riley Chen'));
      expect(_who(garden, _lunch), {'Riley Chen'});
      expect(window, findsNothing);
      expect(find.text('That was the last one. Thank you.'), findsOneWidget);
      expect(t.takeException(), isNull);
      await close(t);
    }, skip: skip);
  });
}
