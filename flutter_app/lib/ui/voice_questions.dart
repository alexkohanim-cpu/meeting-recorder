// "12 passages need your ear": what the check of who said what (engine/voice_check.dart) cannot tell by itself is
// played to somebody who was there, one question after the other. Every answer is saved at once, so the window can be
// closed at any time and goes on from there.
import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library.dart';
import '../engine/meeting_metadata.dart';
import '../engine/voice_check.dart';
import '../record/player.dart';
import 'edit.dart';
import 'meeting_view.dart' show speakerColor;
import 'paths.dart' show onMobile;

/// What the check is called while it runs.
const checkingVoices = 'Checking who said what';

const beingWorkedOn = 'This meeting is being worked on. Try again when that is done.';

/// The folder of the meeting whose questions are on the screen. Its summary waits: each answer can change it.
String? askingIn;

const _lineKey = 'askWhoSaidWhat';

/// Somebody put the line about who said what away in this meeting. That goes with the meeting to every device.
bool voiceLineAway(String folder) => readMeetingMetadata(folder)[_lineKey] == false;
void putVoiceLineAway(String folder, bool away) => writeMeetingMetadataValue(folder, _lineKey, away ? false : null);

/// What is said right before and after the words [first] to [last] of the meeting, and by which voice.
({List<(int, String)> before, List<(int, String)> after}) wordsAround(Meeting m, int first, int last, {int count = 16}) {
  final before = <(int, String)>[], after = <(int, String)>[];
  var at = 0; // the number of the passage's first word
  for (final turn in m.turns) {
    final words = (turn['text'] as String).split(' '), spk = (turn['spk'] as num).toInt();
    String? part(int from, int end) {
      final a = math.max(from - at, 0), b = math.min(end - at, words.length);
      if (a >= b) return null;
      return '${a > 0 && at + a <= first ? '…' : ''}${words.sublist(a, b).join(' ')}${b < words.length && at + b > last + 1 ? '…' : ''}';
    }

    if (part(first - count, first) case final said?) before.add((spk, said));
    if (part(last + 1, last + 1 + count) case final said?) after.add((spk, said));
    at += words.length;
  }
  return (before: before.sublist(math.max(0, before.length - 3)), after: after.take(2).toList());
}

/// Opens the window with the questions the last check of [meeting] left. [free]: nothing else works on the meeting.
/// Tells whether something was saved, whether that was the last question, and why the last answer could not be saved
/// when there is nothing left to ask. The [player] is afterwards where it was.
Future<({bool saved, bool done, String? problem})> askWhoSaidIt(BuildContext context, Meeting meeting, Player player,
    {required bool Function() free, List<String> often = const []}) async {
  final place = player.position;
  if (player.playing) unawaited(player.toggle());
  askingIn = meeting.folder;
  var saved = false;
  String? problem;
  try {
    final done = await showNameDialog<bool>(context, _Questions(meeting, player, free, often, () => saved = true, (why) => problem = why));
    return (saved: saved, done: done ?? false, problem: problem);
  } finally {
    askingIn = null;
    if (player.playing) unawaited(player.toggle());
    if (meeting.playable != null) player.seek(place);
  }
}

class _Questions extends StatefulWidget {
  const _Questions(this.meeting, this.player, this.free, this.often, this.onSaved, this.onLost);
  final Meeting meeting;
  final Player player;
  final bool Function() free;
  final List<String> often;
  final VoidCallback onSaved;
  final void Function(String why) onLost;

  @override
  State<_Questions> createState() => _QuestionsState();
}

class _QuestionsState extends State<_Questions> with SingleTickerProviderStateMixin {
  late Meeting m = widget.meeting; // read again after every answer
  VoiceQuestion get q => m.voiceCheck!.questions.first;
  Player get player => widget.player;

  /// Has the number keys and the space bar while no button or field has the focus.
  final _keys = FocusNode(debugLabel: 'who said it', skipTraversal: true);
  final _scroll = ScrollController();
  final _name = TextEditingController();
  NameBook? _book; // while a name is typed
  String? _problem;

  /// The next question fades in and takes no answer until it is there: the second tap of two was meant for the last one.
  late final _shown = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 300), animationBehavior: AnimationBehavior.preserve);

  /// What is played: the words in question, and for a whole voice the longest it says besides.
  late List<({double from, double to, String text})> _clips;
  int _clip = 0;
  bool _all = true; // one after the other

  @override
  void initState() {
    super.initState();
    player.addListener(_onPlayer);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _play();
    });
    _ask();
  }

  @override
  void dispose() {
    player.removeListener(_onPlayer);
    _shown.dispose();
    _keys.dispose();
    _scroll.dispose();
    _name.dispose();
    super.dispose();
  }

  void _ask() {
    final q = this.q;
    _clips = [
      // Ten seconds are enough to know a voice. A single passage is played to its end.
      (from: q.start, to: q.whole ? math.min(q.end, q.start + 10) : q.end, text: q.text),
      if (q.whole)
        for (final (_, start, seconds, words) in longestPassages(m, q.voice)
            .where((p) => p.$2 + p.$3 <= q.start + 1 || p.$2 >= q.end - .5).take(2))
          (from: start, to: start + math.min(seconds, 8), text: words),
    ];
    _shown.forward(from: 0);
  }

  void _play([int? only]) {
    if (m.playable == null) return;
    setState(() {
      _all = only == null;
      _clip = only ?? 0;
    });
    unawaited(player.playFrom(_clips[_clip].from));
  }

  void _onPlayer() {
    if (!player.playing || player.position < _clips[_clip].to) return;
    if (!_all || _clip + 1 == _clips.length) return unawaited(player.toggle());
    setState(() => _clip++);
    unawaited(player.playFrom(_clips[_clip].from));
  }

  /// Save an answer, a skip or the way back, then go on with what is open now.
  void _save(String? Function() change) {
    if (!_shown.isCompleted) return;
    final asked = q, problem = widget.free() ? change() : beingWorkedOn;
    if (problem == null) widget.onSaved();
    final now = readMeeting(Directory(m.folder)), check = now?.voiceCheck;
    if (check == null || check.questions.isEmpty) {
      if (problem != null) widget.onLost(problem); // nobody would see it here
      return Navigator.pop(context, check != null && problem == null);
    }
    setState(() {
      m = now!;
      _book = null;
      _problem = problem;
      if (_scroll.hasClients) _scroll.jumpTo(0);
    });
    _keys.requestFocus();
    if (q == asked) return; // it could not be saved, and says why
    _ask();
    _play();
  }

  void _answer({int? spk, String? name, bool all = false}) =>
      _save(() => answerVoiceQuestion(m.folder, q, spk: spk, name: name, all: all));

  void _someoneElse() {
    FocusManager.instance.primaryFocus?.unfocus(); // or the field does not take it by itself
    setState(() {
      _name.clear();
      _book = NameBook(m, widget.often);
    });
  }

  void _named(String typed) {
    final name = _book!.spelled(typed);
    if (name.isNotEmpty) _answer(name: name, all: q.whole);
  }

  /// The buttons in the order of their number keys. [spk]: whose color it has.
  List<({String label, int? spk, VoidCallback press})> get _answers => q.whole
      ? [
          (label: 'All of it', spk: null, press: () => _answer(spk: q.like, all: true)),
          (label: 'Only this passage', spk: null, press: () => _answer(spk: q.like)),
          (label: 'No, someone else…', spk: null, press: _someoneElse),
        ]
      : [
          for (final s in q.people) (label: shownName(m, s), spk: s, press: () => _answer(spk: s)),
          (label: 'Someone else…', spk: null, press: _someoneElse),
        ];

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final pressed = HardwareKeyboard.instance;
    if (_book != null || event is! KeyDownEvent || pressed.isControlPressed || pressed.isMetaPressed || pressed.isAltPressed) {
      return KeyEventResult.ignored;
    }
    if (event.logicalKey == LogicalKeyboardKey.space && _keys.hasPrimaryFocus) {
      _play();
      return KeyEventResult.handled;
    }
    final number = int.tryParse(event.logicalKey.keyLabel.split(' ').last) ?? 0; // "7", "Numpad 7"
    final answers = _answers;
    if (number < 1 || number > answers.length) return KeyEventResult.ignored;
    answers[number - 1].press();
    return KeyEventResult.handled;
  }

  /// The name of a voice as part of a sentence. One the app only suggests is still what the transcript calls it.
  String _called(int spk) => nameIsSure(m, spk) || (m.names['$spk'] ?? '').isEmpty ? m.nameOf(spk) : '“${shownName(m, spk)}”';

  String get _title => !q.whole
      ? 'Who says this?'
      : _book != null
      ? 'Who is ${_called(q.voice)}?'
      : 'Is all of ${_called(q.voice)} ${_called(q.like)}?';

  /// A finger finds every button: 44 px also where the buttons of a computer are lower.
  static const _roomy = ButtonStyle(
    minimumSize: WidgetStatePropertyAll(Size(64, 44)),
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context), quiet = theme.colorScheme.onSurfaceVariant;
    final check = m.voiceCheck!, left = check.questions.length, naming = _book != null, folder = m.folder;
    final narrow = MediaQuery.sizeOf(context).width < 480;
    return Focus(
      focusNode: _keys,
      autofocus: true,
      includeSemantics: false,
      onKeyEvent: _onKey,
      child: AlertDialog(
        insetPadding: narrow ? const EdgeInsets.symmetric(horizontal: 12, vertical: 16) : null,
        titlePadding: const EdgeInsets.fromLTRB(20, 14, 8, 0),
        contentPadding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
        actionsPadding: const EdgeInsets.fromLTRB(12, 4, 12, 10),
        actionsAlignment: MainAxisAlignment.spaceBetween,
        semanticLabel: _title,
        title: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                // Large text leaves the room to the words below.
                MediaQuery.withClampedTextScaling(maxScaleFactor: 1.4, child: Text(_title, style: theme.textTheme.titleLarge)),
                Semantics(
                  liveRegion: true,
                  child: Text(left == 1 ? 'Last one' : '$left left', style: theme.textTheme.bodyMedium?.copyWith(color: quiet)),
                ),
              ]),
            ),
          ),
          IconButton(
            tooltip: 'Close',
            style: const ButtonStyle(minimumSize: WidgetStatePropertyAll(Size.square(44))),
            icon: const Icon(Icons.close),
            onPressed: () => Navigator.pop(context),
          ),
        ]),
        content: SizedBox(
          width: 460,
          child: FadeTransition(
            opacity: _shown,
            child: SingleChildScrollView(
              controller: _scroll,
              child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
                if (_problem != null)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Semantics(liveRegion: true, child: Text(_problem!, style: TextStyle(color: theme.colorScheme.error))),
                  ),
                _words(context),
                const SizedBox(height: 8),
                _sound(context),
                const SizedBox(height: 16),
                ...naming ? _naming(context) : [_choices(context)],
                const SizedBox(height: 8),
              ]),
            ),
          ),
        ),
        actions: naming
            ? [
                TextButton(
                  style: _roomy,
                  onPressed: () {
                    setState(() => _book = null);
                    _keys.requestFocus();
                  },
                  child: const Text('Cancel'),
                ),
                ListenableBuilder(
                  listenable: _name,
                  builder: (context, _) => FilledButton(
                    style: _roomy,
                    onPressed: _name.text.trim().isEmpty ? null : () => _named(_name.text),
                    child: const Text('Save'),
                  ),
                ),
              ]
            : [
                MergeSemantics(
                  child: Tooltip(
                    message: 'Take back the last answer',
                    child: TextButton(
                      style: _roomy,
                      onPressed: check.answered == 0 ? null : () => _save(() => takeBackVoiceAnswer(folder)),
                      child: const Text('Back'),
                    ),
                  ),
                ),
                TextButton(style: _roomy, onPressed: () => _save(() => skipVoiceQuestion(folder, q)), child: const Text('Skip')),
              ],
      ),
    );
  }

  /// The words in question between those around them: who said it can often be told by reading.
  Widget _words(BuildContext context) {
    final theme = Theme.of(context), scheme = theme.colorScheme, words = q.text.split(' ');
    // Large text leaves more of the window to the names below.
    final around = wordsAround(m, q.first, q.last, count: MediaQuery.textScalerOf(context).scale(10) > 15 ? 8 : 16);
    final text = q.whole && words.length > 40 ? '${words.take(40).join(' ')}…' : q.text;
    Widget line((int, String) said) => Padding(
          padding: const EdgeInsets.fromLTRB(14, 2, 0, 2),
          child: Text.rich(
            TextSpan(children: [
              TextSpan(
                text: '${shownName(m, said.$1)}  ',
                style: TextStyle(fontWeight: FontWeight.w600, color: speakerColor(context, m.speakerOrder.indexOf(said.$1))),
              ),
              TextSpan(text: said.$2),
            ]),
            style: theme.textTheme.bodyMedium?.copyWith(color: scheme.onSurfaceVariant),
          ),
        );
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (final said in around.before) line(said),
      Semantics(
        label: 'This passage: $text',
        excludeSemantics: true,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(10, 8, 8, 8),
          decoration: BoxDecoration(
            color: scheme.primary.withValues(alpha: .08), // as the passage being played has it
            border: Border(left: BorderSide(color: scheme.primary, width: 4)),
          ),
          child: Text(text, style: theme.textTheme.bodyLarge?.copyWith(height: 1.4)),
        ),
      ),
      if (text == q.text)
        for (final said in around.after) line(said),
    ]);
  }

  /// The button that plays them again, and for a whole voice more of what it says.
  Widget _sound(BuildContext context) {
    final theme = Theme.of(context), quiet = theme.textTheme.bodyMedium?.copyWith(color: theme.colorScheme.onSurfaceVariant);
    if (m.playable == null) return Text('There is no recording on this device. The words may tell you who it was.', style: quiet);
    return ListenableBuilder(
      listenable: player,
      builder: (context, _) {
        IconData icon(int clip, IconData still) => player.playing && _clip == clip ? Icons.volume_up : still;
        return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          if (player.error != null) Text(player.error!, style: TextStyle(color: theme.colorScheme.error)),
          Wrap(spacing: 12, runSpacing: 4, crossAxisAlignment: WrapCrossAlignment.center, children: [
            Tooltip(
              message: onMobile ? '' : 'Play again (Space)',
              excludeFromSemantics: true, // the button says it
              child: FilledButton.tonalIcon(
                style: _roomy,
                icon: Icon(icon(0, Icons.replay)),
                label: Text(player.error == null ? 'Play again' : 'Play'),
                onPressed: _play,
              ),
            ),
            Text('at ${clock(q.start + 1)}', style: quiet),
          ]),
          if (_clips.length > 1) ...[
            const SizedBox(height: 8),
            Text('More of ${_called(q.voice)}', style: theme.textTheme.titleSmall),
            for (final (i, clip) in _clips.indexed.skip(1))
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                minTileHeight: 44,
                horizontalTitleGap: 12,
                leading: Icon(icon(i, Icons.play_circle_outline)),
                title: Text('${clock(clip.from)}  ${clip.text}', maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => _play(i),
              ),
          ],
        ]);
      },
    );
  }

  /// Everybody in the room, or the answers about a whole voice. On a computer each has its number key in front.
  Widget _choices(BuildContext context) {
    final scheme = Theme.of(context).colorScheme, scaler = MediaQuery.textScalerOf(context);
    return Wrap(spacing: 8, runSpacing: 8, children: [
      for (final (i, (:label, :spk, :press)) in _answers.indexed)
        OutlinedButton(
          style: _roomy.copyWith(padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12, vertical: 6))),
          onPressed: press,
          child: Row(mainAxisSize: MainAxisSize.min, children: [
            if (onMobile ? spk != null : spk != null || i < 9)
              Padding(
                padding: const EdgeInsets.only(right: 8),
                child: CircleAvatar(
                  radius: onMobile || i > 8 ? 6 : scaler.scale(10),
                  backgroundColor: spk == null ? scheme.onSurfaceVariant : speakerColor(context, m.speakerOrder.indexOf(spk)),
                  child: onMobile || i > 8
                      ? null
                      : ExcludeSemantics(
                          child: Text('${i + 1}',
                              style: TextStyle(fontSize: scaler.scale(12), fontWeight: FontWeight.w600, color: scheme.surface))),
                ),
              ),
            Flexible(child: Text(label)),
          ]),
        ),
    ]);
  }

  /// "Someone else…": the same field as everywhere. For a whole voice also the others in the room, and nobody known.
  List<Widget> _naming(BuildContext context) {
    final book = _book!, own = m.names['${q.voice}'];
    return [
      NameField(controller: _name, names: book.like, onDone: _named),
      const SizedBox(height: 8),
      Wrap(spacing: 8, runSpacing: 4, children: [
        if (q.whole)
          for (final s in q.people)
            if (s != q.voice && s != q.like) ActionChip(label: Text(shownName(m, s)), onPressed: () => _answer(spk: s, all: true)),
        for (final name in book.likely(q.voice))
          if (q.whole || name != own) ActionChip(label: Text(name), onPressed: () => _named(name)),
        if (q.whole) ActionChip(label: const Text('I don’t know'), onPressed: () => _answer(spk: q.voice, all: true)),
      ]),
    ];
  }
}
