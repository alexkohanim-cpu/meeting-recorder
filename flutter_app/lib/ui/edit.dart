// Editing a transcript as the desktop app does (app.rename_speaker, move_words, speaker_picker,
// rename_popup, show_voices): the same changes to transcript.json, then transcript.md is rewritten.
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart' show listEquals, mergeSort;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import '../engine/library.dart';
import '../engine/naming.dart';
import '../engine/plain_error.dart';
import '../engine/pyjson.dart' show pyEquals;
import 'package:path/path.dart' as pth;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import '../engine/voice_export.dart';
import '../engine/voices.dart' as voices;
import '../sync/voice_sync.dart';
import 'devices_help.dart';
import 'paths.dart' show onMobile;
import 'meeting_view.dart' show speakerColor;

const _changed = 'The transcript changed meanwhile, so this was not saved. Try again.';

/// Whether [spk] is still the voice it was in the meeting as [seen], now that the transcript is [data]. While a dialog
/// is open another computer can sort the speakers out again, and the numbers then mean others. Some of the voice's
/// passages may have been given away since.
bool _sameVoice(Map data, Meeting seen, int spk) {
  Object? now(Map passage) => (data['turns'] as List).lastWhere((t) => t['start'] <= passage['start'], orElse: () => const {})['spk'];
  final theirs = seen.turns.where((t) => t['spk'] == spk);
  return theirs.where((t) => now(t) == spk).length * 2 >= theirs.length;
}

/// app.rename_speaker: a typed or confirmed name is yours now (no longer a suggestion). [seen]: the meeting in which it
/// was asked for.
String? renameSpeaker(String folder, int spk, String name, {Meeting? seen}) {
  try {
    final data = readTranscript(folder);
    if (seen != null && !_sameVoice(data, seen, spk)) return _changed;
    final names = (data['names'] as Map?)?.cast<String, dynamic>() ?? <String, dynamic>{};
    if (name.isNotEmpty) {
      names['$spk'] = name;
    } else {
      names.remove('$spk');
    }
    data['names'] = names;
    ((data['guessed'] ??= <String, dynamic>{}) as Map).remove('$spk');
    (data['automaticNames'] as Map?)?.remove('$spk');
    ((data['introduced'] ??= <String, dynamic>{}) as Map).remove('$spk');
    writeTranscript(folder, data);
    render(folder);
    return null;
  } catch (e) {
    return plainError('The name was not saved.', e);
  }
}

/// app.move_words: give words first..last to a speaker already in the meeting, or to a new name. [seen], [said]: the
/// meeting and those words as they were when it was asked.
String? moveWords(String folder, int first, int last, {int? spk, String? name, Meeting? seen, List? said}) {
  try {
    final data = readTranscript(folder);
    List told(Iterable words) => [for (final w in words) (w['t'], w['w'])];
    if (said != null && !listEquals(told(said), told((data['words'] as List).take(last + 1).skip(first)))) return _changed;
    if (seen != null && spk != null && !_sameVoice(data, seen, spk)) return _changed;
    reassign(data, first, last, spk: spk ?? _voiceOf(data, name!));
    writeTranscript(folder, data);
    render(folder);
    return null;
  } catch (e) {
    return plainError('The speaker was not changed.', e);
  }
}

/// Whose words are [name]'s: the voice that surely has the name, else a new one. Not a voice the app only thinks is them
/// (engine.reassign takes that one too): should it be someone else, its next name would replace the one given here.
int _voiceOf(Map<String, dynamic> data, String name) {
  Map table(String key) => (data[key] ??= <String, dynamic>{}) as Map;
  final names = table('names');
  for (final MapEntry(key: spk, value: theirs) in names.entries) {
    final sure = !table('guessed').containsKey(spk) || (data['automaticNames'] as Map?)?[spk] == theirs;
    if (sure && _plain(theirs as String) == _plain(name)) return int.parse(spk as String);
  }
  final spk = 1 + (data['words'] as List).fold<int>(0, (most, w) => math.max(most, (w['spk'] as num).toInt()));
  names['$spk'] = name;
  return spk;
}

/// Runs [change] (renameSpeaker, moveWords) on the meeting in [folder]. Returns its error, or how to undo it, which
/// returns an error too: the transcript as it was, letter for letter. When something else was written since (a title,
/// say) only what [change] did is taken back.
(String?, String? Function()?) undoable(String folder, String? Function() change) {
  final file = File(pth.join(folder, 'transcript.json'));
  final String before, after;
  try {
    before = file.readAsStringSync();
    if (change() case final error?) return (error, null);
    after = file.readAsStringSync();
  } catch (e) {
    return (plainError('The change was not saved.', e), null);
  }
  return (null, () {
    try {
      if (file.readAsStringSync() == after) {
        File('${file.path}.partial')
          ..writeAsStringSync(before)
          ..renameSync(file.path);
      } else {
        final was = jsonDecode(before) as Map, left = jsonDecode(after) as Map, now = readTranscript(folder);
        bool same(Map a, Map b, Object? key) => a.containsKey(key) == b.containsKey(key) && pyEquals(a[key], b[key]);
        for (final key in {...was.keys, ...left.keys}) {
          if (same(was, left, key)) continue;
          if (!same(left, now, key)) return 'The speakers were changed again since, so this was not undone.';
          was.containsKey(key) ? now[key as String] = was[key] : now.remove(key);
        }
        writeTranscript(folder, now);
      }
      render(folder);
      return null;
    } catch (e) {
      return plainError('This was not undone.', e, next: 'Change it back by hand.');
    }
  });
}

/// The name of [spk] was typed or confirmed, or the app is certain of the voice. Not one it only suggests ("Sam Park?").
bool nameIsSure(Meeting m, int spk) => _sure(m, '$spk');
bool _sure(Meeting m, String spk) => (m.names[spk] ?? '').isNotEmpty && (!m.guessed.containsKey(spk) || m.automatic.contains(spk));

/// "Sam Park", "Sam Park?" while the app only suggests it, "Speaker 3" while nobody has said.
String shownName(Meeting m, int spk) => (m.names['$spk'] ?? '').isEmpty || nameIsSure(m, spk) ? m.nameOf(spk) : '${m.nameOf(spk)}?';

String _tidy(String name) => name.trim().replaceAll(RegExp(r'\s+'), ' ');

/// The same for one person however the name was typed. Phones write O’Neil.
String _plain(String name) => _tidy(name).toLowerCase().replaceAll('’', "'");

/// What a name is found by: "zoe" finds Zoë, "oneil" O'Neil, "anne marie" Anne-Marie.
String _letters(String name) => [for (final c in _plain(name).split('')) _onKeyboard[c] ?? c].join().trim();
final _onKeyboard = {
  "'": '',
  '-': ' ',
  for (var mark = 0x300; mark < 0x370; mark++) String.fromCharCode(mark): '', // an accent written after its letter
  for (final MapEntry(key: plain, value: accented) in const {
    'a': 'àáâãäåāăą', 'ae': 'æ', 'c': 'çćĉċč', 'd': 'ďđð', 'e': 'èéêëēĕėęě', 'g': 'ĝğġģ', 'h': 'ĥħ', 'i': 'ìíîïĩīĭįı',
    'j': 'ĵ', 'k': 'ķ', 'l': 'ĺļľŀł', 'n': 'ñńņňŋ', 'o': 'òóôõöøōŏő', 'oe': 'œ', 'r': 'ŕŗř', 's': 'śŝşšș', 'ss': 'ß',
    't': 'ţťŧț', 'u': 'ùúûüũūŭůűų', 'w': 'ŵ', 'y': 'ýÿŷ', 'z': 'źżž',
  }.entries)
    for (final letter in accented.split('')) letter: plain,
};

/// Names the library knows, then colleagues' names (app.name_completer): the same spelling every
/// time keeps one person one person. Of the library only the small person.json files are read: the
/// voice prints beside them take a fifth of a second on a fast computer.
List<String> knownNames() {
  final out = <String>[];
  try {
    for (final person in Directory(voices.libraryDir()).listSync().whereType<Directory>()) {
      try {
        out.add((jsonDecode(File(pth.join(person.path, 'person.json')).readAsStringSync()) as Map)['name'] as String);
      } catch (_) {} // not all of it synced yet
    }
  } catch (_) {} // no library yet
  return out..addAll(voices.staffNames());
}

/// Everyone in [meetings] (newest first), whoever is in the most of them first. Names the app only suggests do not count.
List<String> peopleIn(Iterable<Meeting> meetings) {
  final count = <String, int>{}, written = <String, String>{};
  for (final m in meetings) {
    final here = {for (final e in m.names.entries) if (_sure(m, e.key)) _plain(e.value): e.value};
    for (final MapEntry(:key, :value) in here.entries) {
      count[key] = (count[key] ?? 0) + 1;
      written[key] ??= value;
    }
  }
  final order = count.keys.toList();
  mergeSort(order, compare: (a, b) => count[b]! - count[a]!); // among equals the ones seen last stay first
  return [for (final key in order) written[key]!];
}

/// The names a naming dialog offers. It reads files: made once, when the dialog opens.
class NameBook {
  /// [_often]: the people in all meetings, as peopleIn has them.
  NameBook(this._meeting, this._often) {
    final written = <String, String>{}; // the first spelling counts: the voice library's, then the Names list's
    for (final name in [...knownNames(), ..._meeting.names.values, ..._often]) {
      written.putIfAbsent(_plain(name), () => _tidy(name));
    }
    for (final key in {..._often.map(_plain), ...written.keys.toList()..sort()}) {
      if (key.isNotEmpty) _names[key] = (written[key]!, _letters(key));
    }
  }
  final Meeting _meeting;
  final List<String> _often;
  final _names = <String, (String, String)>{}; // as it is written, and what it is found by

  /// What to offer for the letters in [typed]: first the names with a first or last name that starts with them.
  /// [not]: a name that cannot be the answer.
  List<String> like(String typed, {String not = ''}) {
    final letters = _letters(typed);
    if (letters.isEmpty) return const [];
    final found = [for (final e in _names.entries) if (e.value.$2.contains(letters) && e.key != _plain(not)) e.value];
    bool starts((String, String) name) => ' ${name.$2}'.contains(' $letters');
    return [for (final (name, _) in [...found.where(starts), ...found.where((name) => !starts(name))].take(8)) name];
  }

  /// [typed] as this person is written everywhere else.
  String spelled(String typed) => _names[_plain(typed)]?.$1 ?? _tidy(typed);

  /// Worth a tap before anything is typed: the name the app suggests for [spk], then whoever is in the most meetings
  /// and is not a voice in this one yet.
  List<String> likely(int spk) {
    final here = {for (final name in _meeting.names.values) _plain(name)};
    return [
      if (_meeting.names['$spk'] case final name? when name.isNotEmpty && !nameIsSure(_meeting, spk)) name,
      for (final name in _often)
        if (!here.contains(_plain(name))) spelled(name),
    ].take(6).toList();
  }
}

/// Where a name is typed. The known names that fit are listed under it, from the first letter on.
class NameField extends StatefulWidget {
  const NameField({super.key, required this.controller, required this.names, required this.onDone, this.autofocus = true});
  final TextEditingController controller;

  /// The names to offer for what is typed (NameBook.like).
  final List<String> Function(String typed) names;

  /// A name in the list was chosen, or Enter pressed with this text.
  final ValueChanged<String> onDone;
  final bool autofocus;

  @override
  State<NameField> createState() => _NameFieldState();
}

class _NameFieldState extends State<NameField> {
  late final _focus = FocusNode(onKeyEvent: _keys);
  late String _typed;
  List<String> _names = const [];
  BuildContext? _list; // the list on the screen, or the last one

  /// The name the arrow keys are on, -1 until they are used. RawAutocomplete has its own, which starts on the first
  /// name: Enter would then save someone nobody chose.
  final _at = ValueNotifier(-1);

  @override
  void initState() {
    super.initState();
    _typed = widget.controller.text; // the name that is there already is not a search
  }

  @override
  void dispose() {
    _focus.dispose();
    _at.dispose();
    super.dispose();
  }

  bool get _open => _list?.mounted ?? false;

  /// Asked again whenever the cursor moves, too.
  List<String> _fitting(TextEditingValue now) {
    if (now.text != _typed && (_at.value < 0 || now.text != _names[_at.value])) {
      _typed = now.text;
      _at.value = -1;
      _names = widget.names(_typed);
    }
    return _names;
  }

  KeyEventResult _keys(FocusNode node, KeyEvent event) {
    if (event is KeyUpEvent || !_open) return KeyEventResult.ignored;
    switch (event.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        if (_at.value < _names.length - 1) _choose(_at.value + 1);
      case LogicalKeyboardKey.arrowUp:
        if (_at.value >= 0) _choose(_at.value - 1);
      default:
        return KeyEventResult.ignored; // Escape closes the list, and the next one the dialog
    }
    return KeyEventResult.handled;
  }

  /// The name the arrow keys are on is written in the field, so that Save takes it as Enter does. Above the first name
  /// are the letters that were typed.
  void _choose(int at) {
    _at.value = at;
    final text = at < 0 ? _typed : _names[at];
    widget.controller.value = TextEditingValue(text: text, selection: TextSelection.collapsed(offset: text.length));
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return RawAutocomplete<String>(
      textEditingController: widget.controller,
      focusNode: _focus,
      optionsBuilder: _fitting,
      optionsViewOpenDirection: OptionsViewOpenDirection.mostSpace, // above it when the keyboard is right below
      fieldViewBuilder: (context, c, f, submit) => TextField(
        controller: c,
        focusNode: f,
        autofocus: widget.autofocus,
        autocorrect: false,
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.done,
        decoration: const InputDecoration(hintText: 'Type a name', isDense: true, border: OutlineInputBorder()),
        // Else Enter leaves the field even when there is nothing to save yet. On a phone that puts the keyboard away.
        onEditingComplete: onMobile ? null : () {},
        onSubmitted: widget.onDone,
      ),
      optionsViewBuilder: (context, select, names) {
        _list = context;
        return Material(
          elevation: 4,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              child: ValueListenableBuilder(
                valueListenable: _at,
                builder: (context, at, _) => Column(mainAxisSize: MainAxisSize.min, children: [
                  for (final (i, name) in names.indexed)
                    Builder(builder: (context) {
                      if (i == at) {
                        WidgetsBinding.instance.addPostFrameCallback((_) {
                          if (!context.mounted) return;
                          Scrollable.of(context).position.ensureVisible(context.findRenderObject()!, alignment: .5);
                        });
                      }
                      return ListTile(
                        dense: true,
                        selected: i == at,
                        selectedTileColor: scheme.secondaryContainer,
                        selectedColor: scheme.onSecondaryContainer,
                        title: Text(name),
                        onTap: () => widget.onDone(name),
                      );
                    }),
                ]),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// A speaker's longest passages, longest first: (passage index, start, seconds, opening words).
List<(int, double, double, String)> longestPassages(Meeting m, int spk, {int count = 3}) {
  final out = <(int, double, double, String)>[];
  for (var i = 0; i < m.turns.length; i++) {
    final t = m.turns[i];
    if ((t['spk'] as num).toInt() != spk) continue;
    final start = (t['start'] as num).toDouble(), end = (t['end'] as num).toDouble();
    final words = (t['text'] as String).split(' ');
    out.add((i, start, end - start, words.take(14).join(' ') + (words.length > 14 ? '…' : '')));
  }
  out.sort((a, b) => b.$3.compareTo(a.$3));
  return out.take(count).toList();
}

/// app.rename_popup: rename a speaker, or Confirm the library's suggestion. Returns the name, '' to remove it, or null
/// when cancelled. [play] plays one of the speaker's longest passages (and shows it in the transcript), the easiest way
/// to tell who it is. [often]: the people in all meetings (peopleIn). [onOnlyThis]: asked from one passage, which may be
/// the only thing that is wrong.
Future<String?> askSpeakerName(BuildContext context, Meeting m, int spk,
        {List<String> often = const [], void Function(int passage, double start)? play, VoidCallback? onOnlyThis}) =>
    _showNameDialog(context, _NameDialog(m, spk, often, play, onOnlyThis));

/// A dialog gives way to the keyboard a moment after it opened, too late for its field to be scrolled back into sight.
/// This makes room at once.
Future<T?> _showNameDialog<T>(BuildContext context, Widget dialog) {
  final overlay = Overlay.of(context, rootOverlay: true);
  _OneClick.on(overlay);
  return showDialog<T>(
    context: context,
    builder: (context) => Padding(
      padding: MediaQuery.viewInsetsOf(context),
      child: MediaQuery.removeViewInsets(context: context, removeBottom: true, child: dialog),
    ),
  ).whenComplete(() => _OneClick.on(overlay));
}

/// The dialog comes up under the mouse and goes away under it. The second click of a double click would close it again,
/// name somebody or, after it, play what is beneath: for as long as that click can take, none counts.
class _OneClick extends StatefulWidget {
  const _OneClick(this.over);
  final VoidCallback over;

  static void on(OverlayState overlay) {
    if (!overlay.mounted) return;
    late final OverlayEntry entry;
    entry = OverlayEntry(builder: (_) => _OneClick(() => entry..remove()..dispose()));
    overlay.insert(entry);
  }

  @override
  State<_OneClick> createState() => _OneClickState();
}

class _OneClickState extends State<_OneClick> with SingleTickerProviderStateMixin {
  // As long for a person who wants no animations.
  late final _time = AnimationController(
      vsync: this, duration: const Duration(milliseconds: 400), animationBehavior: AnimationBehavior.preserve);

  @override
  void initState() {
    super.initState();
    _time.forward().whenComplete(widget.over);
  }

  @override
  void dispose() {
    _time.dispose();
    super.dispose();
  }

  // On top of everything it is the first to be offered a click, and takes it. Scrolling goes to what is beneath.
  @override
  Widget build(BuildContext context) =>
      GestureDetector(behavior: HitTestBehavior.translucent, excludeFromSemantics: true, onTap: () {});
}

class _NameDialog extends StatefulWidget {
  const _NameDialog(this.meeting, this.spk, this.often, this.play, this.onOnlyThis);
  final Meeting meeting;
  final int spk;
  final List<String> often;
  final void Function(int passage, double start)? play;
  final VoidCallback? onOnlyThis;

  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final String current = widget.meeting.names['${widget.spk}'] ?? '';
  late final bool sure = nameIsSure(widget.meeting, widget.spk);
  late final c = TextEditingController.fromValue(TextEditingValue(
      text: current, selection: TextSelection(baseOffset: 0, extentOffset: current.length))); // typing replaces it
  late final book = NameBook(widget.meeting, widget.often);
  late final likely = book.likely(widget.spk);
  late final longest = widget.play == null ? const [] : longestPassages(widget.meeting, widget.spk);

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  /// [name] as everywhere else. This voice's own name in other letters stays as typed: that corrects it.
  String spelled(String name) => sure && _plain(name) == _plain(current) ? _tidy(name) : book.spelled(name);

  void done(String typed) {
    final name = spelled(typed);
    if (name.isNotEmpty || current.isNotEmpty) Navigator.pop(context, name);
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.meeting, spk = widget.spk, theme = Theme.of(context);
    final automatic = m.automatic.contains('$spk'), guessed = m.guessed.containsKey('$spk');
    final passages = m.turns.where((t) => (t['spk'] as num).toInt() == spk).length;
    return AlertDialog(
      scrollable: true,
      title: Text(sure ? 'Change name' : guessed ? 'Is this $current?' : 'Who is ${m.nameOf(spk)}?'),
      content: SizedBox(
        width: 340,
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('This ${sure ? 'changes the name in' : 'names'} ${passages == 1 ? 'the only passage' : 'all $passages passages'} of this voice.'),
          const SizedBox(height: 12),
          NameField(controller: c, names: book.like, onDone: done),
          if (likely.isNotEmpty) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 8, runSpacing: 4, children: [
              for (final name in likely) ActionChip(label: Text(name, overflow: TextOverflow.ellipsis), onPressed: () => done(name)),
            ]),
          ],
          if (widget.onOnlyThis case final onlyThis?) _OtherWay('Only this passage was someone else', onlyThis),
          if (longest.isNotEmpty) ...[
            const SizedBox(height: 12),
            Text('Their longest passages: listen to tell who it is.', style: theme.textTheme.labelMedium),
            for (final (i, start, secs, words) in longest)
              ListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                leading: IconButton(icon: const Icon(Icons.play_circle_outline), tooltip: 'Play from ${clock(start)}', onPressed: () => widget.play!(i, start)),
                title: Text('${secs.round()} s at ${clock(start)}'),
                subtitle: Text(words, maxLines: 2, overflow: TextOverflow.ellipsis),
                onTap: () => widget.play!(i, start),
              ),
          ],
          const SizedBox(height: 8),
          Text(
            automatic
                ? 'The app knows this voice from earlier meetings. Type another name if it is wrong.'
                : guessed
                ? 'The app thinks it knows this voice. Press Confirm if it is right, or type another name.'
                : 'The app remembers this voice for later meetings. If one person shows up as two voices, give both the same name.',
            style: theme.textTheme.bodySmall,
          ),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ListenableBuilder(
          listenable: c,
          builder: (context, _) {
            final name = spelled(c.text), confirming = guessed && name == current;
            return FilledButton(
              onPressed: name.isEmpty && current.isEmpty ? null : () => done(c.text),
              child: Text(name.isEmpty && current.isNotEmpty ? 'Remove name' : confirming ? (automatic ? 'Teach voice' : 'Confirm') : 'Save'),
            );
          },
        ),
      ],
    );
  }
}

/// From naming a voice to correcting one passage, and back.
class _OtherWay extends StatelessWidget {
  const _OtherWay(this.label, this.onPressed);
  final String label;
  final VoidCallback onPressed;

  @override
  Widget build(BuildContext context) => Align(
    alignment: AlignmentDirectional.centerStart,
    child: TextButton(
      style: TextButton.styleFrom(padding: const EdgeInsets.symmetric(horizontal: 4)),
      onPressed: () {
        Navigator.pop(context);
        onPressed();
      },
      child: Text(label),
    ),
  );
}

/// app.speaker_picker: who said these words? Same as before / after first, then everyone else, or a
/// typed name. Returns (speaker) or (name), or null when cancelled. [onRename]: the name itself may be
/// what is wrong, in the whole meeting.
Future<(int?, String?)?> pickSpeaker(BuildContext context, Meeting m, List words, int first, int last, String what,
        {List<String> often = const [], VoidCallback? onRename}) =>
    _showNameDialog(context, _PickDialog(m, words, first, last, what, often, onRename));

class _PickDialog extends StatefulWidget {
  const _PickDialog(this.meeting, this.words, this.first, this.last, this.what, this.often, this.onRename);
  final Meeting meeting;
  final List words;
  final int first, last;
  final String what;
  final List<String> often;
  final VoidCallback? onRename;

  @override
  State<_PickDialog> createState() => _PickDialogState();
}

class _PickDialogState extends State<_PickDialog> {
  final c = TextEditingController();
  late final now = {for (var i = widget.first; i <= widget.last; i++) (widget.words[i]['spk'] as num).toInt()};
  late final book = NameBook(widget.meeting, widget.often);
  late final String own = now.length == 1 && nameIsSure(widget.meeting, now.single) ? widget.meeting.names['${now.single}']! : '';

  /// Who it is now is no answer, nor is another voice of the same person.
  bool _other(int s) =>
      now.length > 1 || !now.contains(s) && (own.isEmpty || _plain(widget.meeting.names['$s'] ?? '') != _plain(own));

  @override
  void dispose() {
    c.dispose();
    super.dispose();
  }

  void done(String typed) {
    final name = book.spelled(typed);
    if (name.isNotEmpty) Navigator.pop(context, (null, name));
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.meeting, words = widget.words, order = m.speakerOrder;
    final near = <(int, String)>[];
    for (final (where, j) in [('Same as before', widget.first - 1), ('Same as after', widget.last + 1)]) {
      if (j >= 0 && j < words.length) {
        final s = (words[j]['spk'] as num).toInt();
        if (_other(s) && !near.any((n) => n.$1 == s)) near.add((s, where));
      }
    }
    final others = order.where((s) => _other(s) && !near.any((n) => n.$1 == s));
    Widget voice(int s, [String where = '']) => ListTile(
          dense: true,
          leading: CircleAvatar(radius: 6, backgroundColor: speakerColor(context, order.indexOf(s).clamp(0, 99))),
          title: Text('$where${shownName(m, s)}'),
          onTap: () => Navigator.pop(context, (s, null)),
        );
    return AlertDialog(
      scrollable: true,
      title: Text('Who said ${widget.what}?'),
      content: SizedBox(
        width: 360,
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text('This changes only ${widget.what}.'),
          if (widget.onRename case final rename?) _OtherWay('Rename ${m.nameOf(now.first)} in the whole meeting', rename),
          const SizedBox(height: 12),
          // On a phone the keyboard would hide the people below.
          NameField(controller: c, names: (typed) => book.like(typed, not: own), onDone: done, autofocus: !onMobile),
          const SizedBox(height: 8),
          for (final (s, where) in near) voice(s, '$where: '),
          if (near.isNotEmpty && others.isNotEmpty) const Divider(),
          for (final s in others) if (!m.isBrief(s)) voice(s),
          for (final s in others) if (m.isBrief(s)) voice(s), // coughs and scraps
        ]),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: const Text('Cancel')),
        ListenableBuilder(
          listenable: c,
          builder: (context, _) =>
              FilledButton(onPressed: c.text.trim().isEmpty ? null : () => done(c.text), child: const Text('Save')),
        ),
      ],
    );
  }
}

/// app.show_voices: everyone the library knows, how much taught it, Forget, Use another folder.
class VoicesDialog extends StatefulWidget {
  const VoicesDialog({super.key, this.mobile});
  final bool? mobile; // null: ask the system
  @override
  State<VoicesDialog> createState() => _VoicesDialogState();
}

class _VoicesDialogState extends State<VoicesDialog> {
  String? message;

  /// The whole library as one small zip: phones and the iPad hand it to the share sheet (e-mail,
  /// Drive, AirDrop), computers save it where you choose.
  Future<void> export() async {
    final (zip, people) = exportLibrary();
    final stamp = DateTime.now().toIso8601String().substring(0, 10);
    final name = 'voice-library-$stamp.zip';
    try {
      if (onMobile) {
        final file = File(pth.join((await getTemporaryDirectory()).path, name))..writeAsBytesSync(zip);
        await SharePlus.instance.share(ShareParams(files: [XFile(file.path, mimeType: 'application/zip')], subject: name));
        setState(() => message = 'Shared $people voice${people == 1 ? '' : 's'}. Import the file on the other device.');
      } else {
        final where = await FilePicker.saveFile(
            dialogTitle: 'Save the voices', fileName: name, bytes: zip, mimeType: 'application/zip');
        if (where == null) return;
        setState(() => message = 'Saved $people voice${people == 1 ? '' : 's'} as $name. Import it on the other device.');
      }
    } catch (e) {
      setState(() => message = plainError('The voices were not exported.', e));
    }
  }

  /// A library exported elsewhere, merged in: new people and meetings are added, nothing here is
  /// replaced, and the Names list gets the names it lacked.
  Future<void> import() async {
    final picked = await FilePicker.pickFiles(
        dialogTitle: 'Choose the voices file from the other device', type: FileType.custom, allowedExtensions: ['zip']);
    final path = picked.where((f) => f.path != null).firstOrNull?.path;
    if (path == null) return;
    try {
      final r = importLibrary(File(path).readAsBytesSync());
      VoiceSync.instance.soon();
      setState(() => message = r.people + r.added + r.names == 0
          ? 'Nothing new: this device already has every voice in that file.'
          : 'Added ${r.people} new ${r.people == 1 ? 'person' : 'people'}, ${r.added} more meeting'
              '${r.added == 1 ? '' : 's'} of voice${r.names > 0 ? ' and ${r.names} name${r.names == 1 ? '' : 's'}' : ''}.'
              '${r.kept > 0 ? ' ${r.kept} already here were kept as they are.' : ''}');
    } on FormatException {
      setState(() => message = 'There are no voices in that file. Choose the .zip file that Export made on the other device.');
    } catch (e) {
      setState(() => message = plainError('The voices were not imported.', e));
    }
  }

  @override
  Widget build(BuildContext context) {
    final folks = voices.people().values.toList()..sort((a, b) => b.seconds.compareTo(a.seconds));
    final where = voices.libraryDir(), mobile = widget.mobile ?? onMobile;
    return AlertDialog(
      title: const Text('Voices'),
      content: SizedBox(
        width: 460,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Flexible(child: SingleChildScrollView(child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(
            folks.isEmpty
                ? 'No voices yet. Name a speaker in a meeting and the app learns that voice.'
                : 'The app recognizes these voices in new meetings and fills in the names.',
            style: Theme.of(context).textTheme.bodySmall,
          ),
          const SizedBox(height: 8),
          ConstrainedBox(
            constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * .4),
            child: ListView(shrinkWrap: true, children: [
              for (final p in folks)
                ListTile(
                  dense: true,
                  title: Text(p.name),
                  subtitle: Text('${p.samples.length} meeting${p.samples.length == 1 ? '' : 's'}, ${clock(p.seconds.toDouble())} of speech'),
                  trailing: TextButton(
                    child: const Text('Forget'),
                    onPressed: () async {
                      final yes = await showDialog<bool>(
                        context: context,
                        builder: (c) => AlertDialog(
                          title: Text('Forget ${p.name}?'),
                          content: const Text('The app will not recognize this voice any more. Names already in meetings stay.'),
                          actions: [
                            TextButton(onPressed: () => Navigator.pop(c, false), child: const Text('Cancel')),
                            FilledButton(onPressed: () => Navigator.pop(c, true), child: const Text('Forget')),
                          ],
                        ),
                      );
                      if (yes == true) {
                        setState(() => voices.forget(p.name));
                        VoiceSync.instance.soon();
                      }
                    },
                  ),
                ),
            ]),
          ),
          const Divider(),
          if (VoiceSync.instance.available) const _DriveSync(),
          if (!mobile) SelectableText('Folder: $where', style: Theme.of(context).textTheme.bodySmall),
          ]))),
          if (message != null) Padding(padding: const EdgeInsets.only(top: 8), child: Text(message!)),
        ]),
      ),
      actions: [
        TextButton(onPressed: () => DevicesHelp.show(context), child: const Text('Several devices?')),
        TextButton(onPressed: import, child: const Text('Import…')),
        TextButton(onPressed: folks.isEmpty ? null : export, child: const Text('Export…')),
        if (!mobile) TextButton(
          child: const Text('Use another folder…'),
          onPressed: () async {
            final uri = await FilePicker.pickDirectory(dialogTitle: 'Folder for the voices');
            if (uri == null) return;
            final dir = uri.isScheme('file') ? uri.toFilePath() : uri.path;
            try {
              final now = voices.setLibraryDir(dir);
              setState(() => message = 'The voices are now in $now.');
            } catch (e) {
              setState(() => message = plainError('The voices stay where they were.', e, next: 'Choose another folder.'));
            }
          },
        ),
        FilledButton(onPressed: () => Navigator.pop(context), child: const Text('Done')),
      ],
    );
  }
}

/// Voices… > Sync: sign in once to Google Drive or OneDrive, and every device signed in to the same
/// account keeps the same voices (sync/voice_sync.dart).
class _DriveSync extends StatelessWidget {
  const _DriveSync();

  @override
  Widget build(BuildContext context) {
    final sync = VoiceSync.instance;
    final small = Theme.of(context).textTheme.bodySmall;
    return ListenableBuilder(
      listenable: sync,
      builder: (context, _) {
        String status;
        final where = sync.provider?.label ?? 'cloud storage';
        if (!sync.signedIn) {
          status = 'To have the same voices on all your devices, sign in to your Google Drive or OneDrive on each.';
        } else if (sync.busy) {
          status = 'Syncing with $where (${sync.email ?? '?'})…';
        } else if (sync.last != null) {
          final mins = DateTime.now().difference(sync.last!).inMinutes;
          status = 'Synced with $where (${sync.email ?? '?'}) ${mins < 1 ? 'just now' : '$mins min ago'}.';
        } else {
          status = 'Signed in to $where as ${sync.email ?? '?'}.';
        }
        return Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            SizedBox(
              width: double.infinity,
              child: Wrap(alignment: WrapAlignment.spaceBetween, crossAxisAlignment: WrapCrossAlignment.center, children: [
                Row(mainAxisSize: MainAxisSize.min, children: [
                  const Icon(Icons.cloud_sync_outlined, size: 18),
                  const SizedBox(width: 6),
                  Text(sync.signedIn ? where : 'Sync', style: Theme.of(context).textTheme.titleSmall),
                ]),
                Wrap(children: [
                  if (!sync.signedIn)
                    for (final c in sync.offered)
                      TextButton(onPressed: sync.busy ? null : () => sync.signIn(c), child: Text(c.label))
                  else ...[
                    TextButton(onPressed: sync.busy ? null : sync.syncNow, child: const Text('Sync now')),
                    TextButton(onPressed: sync.busy ? null : sync.signOut, child: const Text('Sign out')),
                  ],
                ]),
              ]),
            ),
            Text(status, style: small),
            if (sync.error != null)
              Text(sync.error!, style: small?.copyWith(color: Theme.of(context).colorScheme.error)),
          ]),
        );
      },
    );
  }
}

